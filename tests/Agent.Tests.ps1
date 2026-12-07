Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# The wrapper, run as the developer would, against a fake control socket, a fake ssh and wsl.exe, and a listener
# standing in for the agent distro's sshd, in a temp layout.

BeforeDiscovery {
  $script:NotLinux = -not $IsLinux
}

BeforeAll {
  Set-StrictMode -Version Latest
  $ErrorActionPreference = 'Stop'

  Import-Module "$PSScriptRoot/TestHelpers.psm1" -Force
  $script:AgentScript = Join-Path $PSScriptRoot '../agent-host/agent.ps1'
  $script:Fixtures = Join-Path $PSScriptRoot 'fixtures/agent-host'

  function New-Fake {
    param([string]$Path, [string]$Body)
    New-Item -ItemType Directory -Force -Path (Split-Path $Path) | Out-Null
    Set-Content -LiteralPath $Path -Value "#!/bin/sh`n$Body"
    chmod 755 $Path
  }

  # A temp layout: the developer's home with a project, their Claude config and client-a's list; the config; fakes
  # for ssh and wsl.exe; a listener on the config's port when -Sshd; and a fake broker on the control socket.
  function New-Case {
    param([hashtable]$Responses = @{}, [switch]$NoSshd)
    $root = Join-Path $TestDrive ([guid]::NewGuid())
    $case = [pscustomobject]@{
      Root = $root; Home = "$root/dev"; Project = "$root/dev/projects/client-a/repos/repo-a"; Bin = "$root/bin"
      Log = "$root/calls.log"; Shared = "$root/dev/.local/share/fnm"; Sshd = $null; Broker = $null; Port = 0
    }
    New-Item -ItemType Directory -Path "$($case.Project)/src", "$($case.Home)/projects/client-b", "$($case.Home)/.config/agent-broker",
      "$($case.Home)/.ssh/agents", $case.Shared | Out-Null
    chmod 700 "$($case.Home)/projects/client-a" "$($case.Home)/projects/client-b"
    Copy-Item -Recurse "$script:Fixtures/claude" "$($case.Home)/.claude"
    Copy-Item "$script:Fixtures/agent-broker/client-a.json" "$($case.Home)/.config/agent-broker/"

    $listener = [System.Net.Sockets.TcpListener]::new([System.Net.IPAddress]::Loopback, 0)
    $listener.Start()
    $case.Port = $listener.LocalEndpoint.Port
    if ($NoSshd) { $listener.Stop() } else { $case.Sshd = $listener }

    @{
      user = 'dev'; home = $case.Home; distro = 'agents'; port = $case.Port; fnmDir = $case.Shared; shared = @($case.Shared)
      clients = @(@{ name = 'client-a'; user = 'agent-client-a'; uid = 2001; gid = 2001 }, @{ name = 'client-b'; user = 'agent-client-b'; uid = 2002; gid = 2002 })
    } | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath "$root/config.json"

    # Records each call as one line per argument, and stdin for the non-interactive one; answers the subordinate id
    # read; exits 7 for the interactive one, standing in for Claude's exit code.
    New-Fake "$($case.Bin)/ssh" @"
{ echo '--- ssh'; for a in "`$@"; do echo "`$a"; done; } >> '$($case.Log)'
case "`$*" in
  *BatchMode=yes*subuid*) cat '$root/subids' ;;
  *BatchMode=yes*) echo '--- stdin' >> '$($case.Log)'; cat >> '$($case.Log)'; echo >> '$($case.Log)'; echo 'added: settings and CLAUDE.md' ;;
  *) exit 7 ;;
esac
"@
    Set-Content -LiteralPath "$root/subids" -Value "agent-client-a:100000:65536`nagent-client-b:165536:65536`n--`nagent-client-a:100000:65536`nagent-client-b:165536:65536"
    New-Fake "$($case.Bin)/wsl.exe" "echo 'agents'"
    $case.Broker = Start-FakeBroker -Socket "$root/agent-broker.sock" -Responses $Responses
    $case
  }

  function Remove-Case {
    param($Case)
    if ($Case.Broker) { Stop-FakeBroker $Case.Broker }
    if ($Case.Sshd) { $Case.Sshd.Stop() }
  }

  function Invoke-Agent {
    param($Case, [string[]]$Arguments, [string]$WorkingDirectory = $Case.Project, [string]$Stdin = '', [hashtable]$Environment = @{})
    $info = [System.Diagnostics.ProcessStartInfo]::new('pwsh')
    foreach ($arg in @('-NoProfile', '-File', $script:AgentScript) + $Arguments) { $info.ArgumentList.Add($arg) }
    $info.WorkingDirectory = $WorkingDirectory
    $info.RedirectStandardOutput = $true
    $info.RedirectStandardError = $true
    $info.RedirectStandardInput = $true
    $info.Environment['HOME'] = $Case.Home
    $info.Environment['AGENT_HOST_CONFIG'] = "$($Case.Root)/config.json"
    $info.Environment['XDG_RUNTIME_DIR'] = $Case.Root
    $info.Environment['AGENT_WSL'] = "$($Case.Bin)/wsl.exe"
    $info.Environment['PATH'] = "$($Case.Bin):$env:PATH"
    $info.Environment.Remove('CLAUDE_CODE_PLUGIN_DIRS') | Out-Null
    foreach ($key in $Environment.Keys) { $info.Environment[$key] = $Environment[$key] }
    $process = [System.Diagnostics.Process]::Start($info)
    $process.StandardInput.Write($Stdin)
    $process.StandardInput.Close()
    $out = $process.StandardOutput.ReadToEndAsync()
    $err = $process.StandardError.ReadToEndAsync()
    if (-not $process.WaitForExit(60000)) { $process.Kill($true); throw "agent didn't finish within 60 s" }
    $process.WaitForExit()
    [pscustomobject]@{ ExitCode = $process.ExitCode; Out = ($out.Result -replace "`e\[[0-9;]*m", ''); Err = $err.Result }
  }

  # The ssh calls, each as its list of arguments, plus Stdin for the one that had it.
  function Get-SshCalls {
    param($Case)
    if (-not (Test-Path $Case.Log)) { return }
    $calls = [System.Collections.Generic.List[object]]::new()
    $current = $null
    $inStdin = $false
    foreach ($line in Get-Content -LiteralPath $Case.Log) {
      if ($line -eq '--- ssh') { $current = [pscustomobject]@{ Args = [System.Collections.Generic.List[string]]::new(); Stdin = '' }; $calls.Add($current); $inStdin = $false }
      elseif ($line -eq '--- stdin') { $inStdin = $true }
      elseif ($inStdin) { $current.Stdin += "$line`n" }
      else { $current.Args.Add($line) }
    }
    $calls
  }

  $script:NoGrant = @{
    grants = @{ ok = $true; grants = @() }
    kinds = @{ ok = $true; kinds = @('env .env.local (2)', 'az') }
    open = @{ ok = $true; expires = '2026-12-07T18:00:00Z' }
  }
  $script:OpenGrant = @{ grants = @{ ok = $true; grants = @(@{ client = 'client-a'; project = 'repo-a'; expires = '2026-12-07T18:00:00Z'; elevatedUntil = $null }) } }
}

Describe 'agent claude' -Skip:$NotLinux {
  AfterEach { Remove-Case $script:Case }

  It "asks before opening a grant, and doesn't when one is open" {
    $script:Case = New-Case $script:NoGrant
    $result = Invoke-Agent $Case @('claude') -Stdin "y`n"
    $result.ExitCode | Should -Be 7 -Because $result.Err
    $result.Out | Should -BeLike '*env .env.local (2)*[y/N]*'
    $open = @($Case.Broker.Requests | Where-Object { $_.op -eq 'open' })
    $open.Count | Should -Be 1
    $open[0].client, $open[0].project, $open[0].duration | Should -Be 'client-a', 'repo-a', '8h'
    Remove-Case $Case

    $script:Case = New-Case $script:OpenGrant
    $result = Invoke-Agent $Case @('claude')
    $result.ExitCode | Should -Be 7 -Because $result.Err
    $result.Out | Should -Not -BeLike '*y/N*'
    @($Case.Broker.Requests | Where-Object { $_.op -eq 'open' }).Count | Should -Be 0
  }

  It 'answering no starts nothing' {
    $script:Case = New-Case $script:NoGrant
    $result = Invoke-Agent $Case @('claude') -Stdin "n`n"
    $result.ExitCode | Should -Be 1
    @($Case.Broker.Requests | Where-Object { $_.op -eq 'open' }).Count | Should -Be 0
    @(Get-SshCalls $Case).Count | Should -Be 0
  }

  It '--grant 2h opens a 2h grant' {
    $script:Case = New-Case $script:NoGrant
    $result = Invoke-Agent $Case @('claude', '--grant', '2h') -Stdin "y`n"
    $result.ExitCode | Should -Be 7 -Because $result.Err
    ($Case.Broker.Requests | Where-Object { $_.op -eq 'open' }).duration | Should -Be '2h'
  }

  It "sends the merged config on stdin, never the developer's settings file" {
    $script:Case = New-Case $script:OpenGrant
    $result = Invoke-Agent $Case @('claude')
    $result.ExitCode | Should -Be 7 -Because $result.Err
    $calls = @(Get-SshCalls $Case)
    $send = $calls[0]
    $send.Args | Should -Contain 'BatchMode=yes'
    $send.Args | Should -Contain "$($Case.Home)/.ssh/agents/client-a"
    $send.Args | Should -Contain 'agent-client-a@127.0.0.1'
    $send.Args[-1] | Should -Be "agent-receive-config -ProjectPath '$($Case.Project)'"
    $send.Stdin | Should -Not -BeLike '*EXAMPLE_API_TOKEN*'
    $send.Stdin | Should -Not -BeLike '*op://*'
    $config = $send.Stdin | ConvertFrom-Json -AsHashtable
    $config.settings.permissions.disableBypassPermissionsMode | Should -Be 'disable'
    $config.mcp.docs.url | Should -Be 'https://docs.example.com/mcp'
    $config.mcp.docs.headers | Should -Be @('Authorization')
    $config.commands.wrangler | Should -Be @('.env.cloudflare')
    $result.Out | Should -BeLike '*added: settings and CLAUDE.md*'
  }

  It 'starts agent-session with the same absolute path and quoted arguments' {
    $script:Case = New-Case $script:OpenGrant
    $result = Invoke-Agent $Case @('claude', '-p', "it's here") -WorkingDirectory "$($Case.Project)/src"
    $result.ExitCode | Should -Be 7 -Because $result.Err
    $start = @(Get-SshCalls $Case)[1]
    $start.Args | Should -Contain '-t'
    $start.Args | Should -Not -Contain 'BatchMode=yes'
    $start.Args[-1] | Should -Be "agent-session '$($Case.Project)/src' -- '-p' 'it'\''s here'"
  }

  It "stops before ssh when sshd doesn't answer" {
    $script:Case = New-Case $script:OpenGrant -NoSshd
    $result = Invoke-Agent $Case @('claude')
    $result.ExitCode | Should -Be 1
    $result.Err | Should -BeLike '*agent status*'
    @(Get-SshCalls $Case).Count | Should -Be 0
    $Case.Broker.Requests.Count | Should -Be 0
  }

  It 'refuses outside a repo' {
    $script:Case = New-Case $script:OpenGrant
    $result = Invoke-Agent $Case @('claude') -WorkingDirectory "$($Case.Home)/projects/client-a"
    $result.ExitCode | Should -Be 1
    $result.Err | Should -BeLike '*inside a repo*'
    @(Get-SshCalls $Case).Count | Should -Be 0
    $Case.Broker.Requests.Count | Should -Be 0
  }
}

Describe 'agent elevate, revoke and log' -Skip:$NotLinux {
  AfterEach { Remove-Case $script:Case }

  It 'sends the project, or the client given, to the broker' -ForEach @(
    @{ Arguments = @('elevate'); Op = 'elevate'; Expected = @{ client = 'client-a'; project = 'repo-a'; duration = '30m' } }
    @{ Arguments = @('elevate', '--for', '1h'); Op = 'elevate'; Expected = @{ client = 'client-a'; project = 'repo-a'; duration = '1h' } }
    @{ Arguments = @('revoke'); Op = 'revoke'; Expected = @{ client = 'client-a'; project = 'repo-a' } }
    @{ Arguments = @('revoke', 'client-b'); Op = 'revoke'; Expected = @{ client = 'client-b'; project = $null } }
    @{ Arguments = @('log', 'client-a', '--lines', '5'); Op = 'log'; Expected = @{ client = 'client-a'; lines = 5 } }
  ) {
    $script:Case = New-Case @{
      elevate = @{ ok = $true; expires = '2026-12-07T18:00:00Z' }; revoke = @{ ok = $true; closed = @('repo-a') }
      log = @{ ok = $true; lines = @('a log line') }
    }
    $result = Invoke-Agent $Case $Arguments
    $result.ExitCode | Should -Be 0 -Because $result.Err
    $request = $Case.Broker.Requests | Where-Object { $_.op -eq $Op }
    foreach ($key in $Expected.Keys) { $request[$key] | Should -Be $Expected[$key] -Because $key }
  }
}

Describe 'agent status' -Skip:$NotLinux {
  AfterEach { Remove-Case $script:Case }

  It 'flags a client folder that isn''t 700, overlapping subordinate ids, and a plugin or hooks folder not shared' {
    $script:Case = New-Case @{ grants = @{ ok = $true; grants = @() } }
    chmod 755 "$($Case.Home)/projects/client-a"
    New-Item -ItemType Directory -Path "$($Case.Home)/.claude/hooks" | Out-Null
    Set-Content -LiteralPath "$($Case.Root)/subids" -Value "agent-client-a:100000:65536`nagent-client-b:150000:65536`n--`nagent-client-a:1000:10`nagent-client-b:200000:65536"
    $result = Invoke-Agent $Case @('status') -WorkingDirectory $Case.Home -Environment @{ CLAUDE_CODE_PLUGIN_DIRS = "$($Case.Shared):$($Case.Home)/plugins-x" }
    $result.ExitCode | Should -Be 1
    $warnings = @($result.Out -split "`n" | Where-Object { $_ -like '*!*' })
    ($warnings -join "`n") | Should -BeLike "*projects/client-a*700*"
    ($warnings -join "`n") | Should -Not -BeLike "*projects/client-b*"
    ($warnings -join "`n") | Should -BeLike '*subuid*agent-client-a*agent-client-b*overlap*' -Because ($result.Out + $result.Err)
    ($warnings -join "`n") | Should -BeLike '*subgid*agent-client-a*1000*'
    ($warnings -join "`n") | Should -BeLike "*$($Case.Home)/plugins-x*"
    ($warnings -join "`n") | Should -BeLike "*$($Case.Home)/.claude/hooks*"
    ($warnings -join "`n") | Should -Not -BeLike "*$($Case.Shared) *"
    @(Get-SshCalls $Case)[0].Args | Should -Contain 'agent-client-a@127.0.0.1'
  }
}
