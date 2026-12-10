Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# The set-up's plan of steps, the set-up script in dry-run against fakes, and the two start-up scripts in dry-run.

BeforeDiscovery {
  $script:NotLinux = -not $IsLinux
}

BeforeAll {
  Set-StrictMode -Version Latest
  $ErrorActionPreference = 'Stop'

  Import-Module "$PSScriptRoot/../agent-host/lib/AgentHost.psm1" -Force
  Import-Module "$PSScriptRoot/../agent-host/lib/AgentSetup.psm1" -Force
  $script:AgentHost = Join-Path $PSScriptRoot '../agent-host'
  $script:FixtureConfig = Join-Path $PSScriptRoot 'fixtures/agent-host/config.json'

  function New-Fake {
    param([string]$Path, [string]$Body)
    New-Item -ItemType Directory -Force -Path (Split-Path $Path) | Out-Null
    Set-Content -LiteralPath $Path -Value "#!/bin/sh`n$Body"
    chmod 755 $Path
  }

  # Runs a script with pwsh in a clean environment plus $Environment, returning its exit code and output.
  function Invoke-Script {
    param([string]$Path, [string[]]$Arguments = @(), [hashtable]$Environment = @{})
    $info = [System.Diagnostics.ProcessStartInfo]::new('pwsh')
    foreach ($arg in @('-NoProfile', '-File', $Path) + $Arguments) { $info.ArgumentList.Add($arg) }
    $info.RedirectStandardOutput = $true
    $info.RedirectStandardError = $true
    $info.Environment.Remove('SUDO_USER') | Out-Null
    foreach ($key in $Environment.Keys) { $info.Environment[$key] = $Environment[$key] }
    $process = [System.Diagnostics.Process]::Start($info)
    $out = $process.StandardOutput.ReadToEndAsync()
    $err = $process.StandardError.ReadToEndAsync()
    if (-not $process.WaitForExit(60000)) { $process.Kill($true); throw "$Path didn't finish within 60 s" }
    $process.WaitForExit()
    [pscustomobject]@{ ExitCode = $process.ExitCode; Out = ($out.Result -replace "`e\[[0-9;]*m", ''); Err = $err.Result }
  }

  function New-TestConfig {
    param([string[]]$Clients = @('client-a', 'client-b'), [hashtable]$Existing = @{}, [int[]]$UsedIds = @())
    New-AgentHostConfig -User 'dev' -HomePath '/home/dev' -Clients $Clients -ExistingUsers $Existing -UsedIds $UsedIds `
      -Shared (Get-AgentSharedCandidates -HomePath '/home/dev' -PluginDirs '/home/dev/plugins')
  }
}

Describe 'New-AgentHostConfig' {
  It "gives new clients the next uid and gid free in both, and keeps an existing client's" {
    $config = New-TestConfig -Clients 'client-a', 'client-b', 'client-c' -Existing @{ 'agent-client-b' = 2001 } -UsedIds 2002, 2003
    @($config.clients | ForEach-Object { "$($_.name) $($_.user) $($_.uid) $($_.gid)" }) |
      Should -Be 'client-a agent-client-a 2004 2004', 'client-b agent-client-b 2001 2001', 'client-c agent-client-c 2005 2005'
  }

  It 'shares the fnm folder, the hooks folder and each plugin folder, and refuses a name Linux would refuse' {
    $config = New-TestConfig
    $config.shared | Should -Be '/home/dev/.local/share/fnm', '/home/dev/.claude/hooks', '/home/dev/plugins'
    $config.fnmDir | Should -Be '/home/dev/.local/share/fnm'
    $config.distro, $config.port | Should -Be 'agents', 2223
    { New-TestConfig -Clients 'Client A' } | Should -Throw '*valid Linux user name*'
  }
}

Describe 'Get-AgentSetupSteps' {
  It 'gives every step on a fresh machine, in order' {
    $steps = @(Get-AgentSetupSteps -Config (New-TestConfig) -Existing @{ Distro = $false; Base = $false; ReadyUsers = @() })
    $names = @($steps.Name)
    $expected = 'create the agents distro', 'write wsl.conf', 'restart the agents distro', 'install packages', 'configure sshd',
      'write managed settings', 'set up agent-client-a', 'create the key for agent-client-a', 'authorise the key for agent-client-a',
      'set up agent-client-b', 'create the key for agent-client-b', 'authorise the key for agent-client-b',
      'install the scripts and config in Debian', 'install the scripts in the agents distro', 'install agent-host.service',
      'enable the broker', 'trust the agents distro''s host key', 'write the config in the agents distro', 'restart agent-host.service'
    foreach ($name in $expected) { $names | Should -Contain $name }
    @($names | Where-Object { $_ -in $expected }) | Should -Be $expected
    @($steps | Where-Object { $_.Where -notin 'debian', 'distro' }).Count | Should -Be 0
  }

  It "with one client set up and a second listed, gives only the second client's steps and those run every time" {
    $steps = @(Get-AgentSetupSteps -Config (New-TestConfig) -Existing @{ Distro = $true; Base = $true; ReadyUsers = @('agent-client-a') })
    $steps.Name | Should -Be 'set up agent-client-b', 'create the key for agent-client-b', 'authorise the key for agent-client-b',
      'install the scripts and config in Debian', 'install the scripts in the agents distro', 'install agent-host.service', 'enable the broker',
      'copy out the agents distro''s host key', 'trust the agents distro''s host key', 'write the config in the agents distro',
      'restart agent-host.service'
  }

  It "maps each client's uid in the set-up commands and sets its folder to 700" {
    $config = New-TestConfig
    $text = (Get-AgentSetupSteps -Config $config -Existing @{ Distro = $true; Base = $true; ReadyUsers = @() }).Command -join "`n"
    $text | Should -BeLike '*useradd*-u 2001*agent-client-a*'
    $text | Should -BeLike '*chmod 700*/home/dev/projects/client-a*'
    $text | Should -BeLike '*cgroupfs*'
  }
}

Describe 'The agent distro''s config files' {
  It 'the sshd drop-in has each required line' {
    $lines = @(Get-Content (Join-Path $script:AgentHost 'distro/sshd_config') | Where-Object { $_ -and $_ -notmatch '^\s*#' })
    foreach ($line in 'Port 2223', 'ListenAddress 127.0.0.1', 'PasswordAuthentication no', 'KbdInteractiveAuthentication no', 'PermitRootLogin no',
      'AllowUsers agent-*', 'DisableForwarding yes', 'PermitUserEnvironment no', 'AuthorizedKeysFile /etc/ssh/agents/%u') {
      $lines | Should -Contain $line
    }
  }

  It 'wsl.conf turns off interop and the Windows drives, and turns on systemd' {
    $text = Get-Content -Raw (Join-Path $script:AgentHost 'distro/wsl.conf')
    foreach ($pattern in '(?ms)\[interop\][^\[]*enabled\s*=\s*false', '(?ms)\[interop\][^\[]*appendWindowsPath\s*=\s*false',
      '(?ms)\[automount\][^\[]*enabled\s*=\s*false', '(?ms)\[automount\][^\[]*mountFsTab\s*=\s*false',
      '(?ms)\[boot\][^\[]*systemd\s*=\s*true', '(?ms)\[user\][^\[]*default\s*=\s*root') {
      $text | Should -Match $pattern
    }
  }
}

Describe 'setup.ps1' -Skip:$NotLinux {
  BeforeEach {
    $script:Root = Join-Path $TestDrive ([guid]::NewGuid())
    $script:Bin = "$Root/bin"
    $script:Log = "$Root/calls.log"
    $devHome = "$Root/home/dev"
    New-Item -ItemType Directory -Path "$devHome/projects/client-a", "$devHome/.config/agent-host", "$devHome/.local/share/fnm" | Out-Null
    New-Item -ItemType File -Force -Path "$devHome/.config/systemd/user/agent-broker.service" | Out-Null
    Set-Content "$devHome/.config/agent-host/clients" -Value "# one client folder per line`nclient-a"
    New-Fake "$Bin/getent" "echo 'dev:x:1000:1000::${devHome}:/bin/bash'"
    # wsl.exe answers the read-only checks: no agents distro yet.
    New-Fake "$Bin/wsl.exe" "echo `"wsl.exe `$*`" >> '$Log'; [ `"`$1`" = '--list' ] && echo Debian; exit 0"
    foreach ($tool in 'systemctl', 'useradd', 'ssh-keygen', 'runuser', 'mount', 'install', 'chmod') {
      New-Fake "$Bin/$tool" "echo `"$tool `$*`" >> '$Log'"
    }
    $script:Environment = @{ PATH = "${Bin}:$env:PATH"; AGENT_WSL = "$Bin/wsl.exe"; SUDO_USER = 'dev' }
  }

  It 'with -WhatIf only reads, and lists what it would do' {
    $result = Invoke-Script "$script:AgentHost/setup.ps1" @('-OpPath', '/mnt/c/op.exe', '-WhatIf') -Environment $Environment
    $result.ExitCode | Should -Be 0 -Because $result.Err
    $result.Out | Should -BeLike '*create the agents distro*'
    $result.Out | Should -BeLike '*set up agent-client-a*'
    $result.Out | Should -BeLike '*Dry-run mode — no changes will be made*'
    $result.Out | Should -Not -BeLike '*set-up done*'
    $result.Out | Should -BeLike '*/.claude/hooks doesn''t exist, so it isn''t shared*'
    $result.Out | Should -Not -BeLike '*/.local/share/fnm doesn''t exist*'
    $result.Out | Should -Match 'shared read-only with the client users:\s+\S+/home/dev/\.local/share/fnm\s'
    $result.Out | Should -Match 'client-a: \S+/home/dev/projects/client-a, read-write, as agent-client-a \(uid 2001\)'
    $calls = @(if (Test-Path $Log) { Get-Content $Log })
    @($calls | Where-Object { $_ -notlike 'wsl.exe --list*' }) | Should -BeNullOrEmpty
  }

  It 'runs its commands in the agents distro from /, as the current folder has no path there' {
    New-Fake "$Bin/wsl.exe" "echo `"wsl.exe `$*`" >> '$Log'; [ `"`$1`" = '--list' ] && { echo Debian; echo agents; exit 0; }; exit 1"
    $result = Invoke-Script "$script:AgentHost/setup.ps1" @('-OpPath', '/mnt/c/op.exe', '-WhatIf') -Environment $Environment
    $result.ExitCode | Should -Be 0 -Because $result.Err
    $inDistro = @(Get-Content $Log | Where-Object { $_ -like 'wsl.exe -d agents *' })
    $inDistro | Should -Not -BeNullOrEmpty
    $inDistro | Where-Object { $_ -notlike 'wsl.exe -d agents -u root --cd / --exec *' } | Should -BeNullOrEmpty
  }

  It 'refuses without SUDO_USER' {
    $Environment.Remove('SUDO_USER')
    $result = Invoke-Script "$script:AgentHost/setup.ps1" @('-OpPath', '/mnt/c/op.exe', '-WhatIf') -Environment $Environment
    $result.ExitCode | Should -Be 1
    ($result.Out + $result.Err) | Should -BeLike '*sudo*'
    Test-Path $Log | Should -BeFalse
  }
}

Describe 'agent-host-start.ps1' -Skip:$NotLinux {
  BeforeEach {
    # The machine's own mount table would hide binds the test expects, once agent-host.service has run there.
    $script:MountInfo = Join-Path $TestDrive "mountinfo-$([guid]::NewGuid())"
    New-Item -ItemType File -Path $MountInfo | Out-Null
  }

  It 'with -WhatIf lists every folder, mode and bind on the fixture config' {
    $result = Invoke-Script "$script:AgentHost/agent-host-start.ps1" @('-ConfigPath', $script:FixtureConfig, '-MountInfoPath', $MountInfo, '-WhatIf')
    $result.ExitCode | Should -Be 0 -Because $result.Err
    $result.Out | Should -BeLike '*install -d -m 700 -o 1000 -g 1000 /mnt/wsl/agents*'
    foreach ($client in @(@{ Name = 'client-a'; Gid = 2001 }, @{ Name = 'client-b'; Gid = 2002 })) {
      $result.Out | Should -BeLike "*install -d -m 750 -o 1000 -g $($client.Gid) /mnt/wsl/agent-broker/$($client.Name)*"
      $result.Out | Should -BeLike "*mount --bind '/home/<user>/projects/$($client.Name)' '/mnt/wsl/agents/$($client.Name)'*"
    }
    foreach ($i in 0..2) { $result.Out | Should -BeLike "*mount --bind -o ro '*' '/mnt/wsl/agents/.shared/$i'*" }
  }

  It 'leaves a bind that is already in place, so a restart doesn''t stack binds' {
    Set-Content $MountInfo -Value '100 50 0:1 / /mnt/wsl/agents/client-a rw,relatime shared:1 - ext4 /dev/sdc rw'
    $result = Invoke-Script "$script:AgentHost/agent-host-start.ps1" @('-ConfigPath', $script:FixtureConfig, '-MountInfoPath', $MountInfo, '-WhatIf')
    $result.ExitCode | Should -Be 0 -Because $result.Err
    $result.Out | Should -Not -BeLike "*'/mnt/wsl/agents/client-a'*"
    $result.Out | Should -BeLike "*mount --bind '/home/<user>/projects/client-b' '/mnt/wsl/agents/client-b'*"
  }
}

Describe 'agent-distro-start.ps1' -Skip:$NotLinux {
  It 'with -WhatIf maps each client''s uid from 1000, hides processes, and starts sshd' {
    $mountInfo = Join-Path $TestDrive "mountinfo-$([guid]::NewGuid())"
    New-Item -ItemType File -Path $mountInfo | Out-Null
    $result = Invoke-Script "$script:AgentHost/distro/agent-distro-start.ps1" @('-ConfigPath', $script:FixtureConfig, '-MountInfoPath', $mountInfo, '-WhatIf')
    $result.ExitCode | Should -Be 0 -Because $result.Err
    $result.Out | Should -BeLike "*mount --bind -o X-mount.idmap=b:1000:2001:1 '/mnt/wsl/agents/client-a' '/home/<user>/projects/client-a'*"
    $result.Out | Should -BeLike "*X-mount.idmap=b:1000:2002:1 '/mnt/wsl/agents/client-b' '/home/<user>/projects/client-b'*"
    $result.Out | Should -BeLike '*hidepid=invisible*'
    $result.Out | Should -BeLike '*chmod 700 /run/WSL*'
    $result.Out | Should -BeLike "*mount --bind -o ro '/mnt/wsl/agents/.shared/0' '/home/<user>/.local/share/fnm'*"
    $result.Out | Should -BeLike '*sshd -D -e*'
  }
}
