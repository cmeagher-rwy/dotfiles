#!/usr/bin/env pwsh
<#
.SYNOPSIS
Sets up, or brings up to date, the agent distro and the developer's side of it. Run with sudo, as yourself:
  sudo pwsh ./agent-host/setup.ps1 -OpPath "$(command -v op.exe)" [-WhatIf]

.DESCRIPTION
Reads the client folders from ~/.config/agent-host/clients, works out what's already there, and runs only the
steps still needed: the agent distro and its packages on the first run, then a user, key and authorized key per new
client, and each time the scripts, the config and a restart of agent-host.service. See agent-host/README.md.

.PARAMETER OpPath
op.exe's absolute path, for the broker's user unit, whose PATH has no Windows folders; sudo drops yours, so give
it from your own shell as above.
#>
[CmdletBinding(SupportsShouldProcess)]
param([Parameter(Mandatory)][string]$OpPath)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $false

Import-Module (Join-Path $PSScriptRoot '../lib/Common.psm1')
Import-Module (Join-Path $PSScriptRoot 'lib/AgentHost.psm1')
Import-Module (Join-Path $PSScriptRoot 'lib/AgentSetup.psm1')
Set-DryRun ([bool]$WhatIfPreference)
$WhatIfPreference = $false
if (Test-DryRun) { Write-Host "`e[0;34mDry-run mode — no changes will be made`e[0m" }

# AGENT_WSL stands in for wsl.exe in the tests; WSL mounts Windows' own copy here.
$wsl = if ($env:AGENT_WSL) { $env:AGENT_WSL } else { '/mnt/c/WINDOWS/system32/wsl.exe' }
# wsl.exe's own messages are UTF-16 unless this is set.
$env:WSL_UTF8 = '1'
$stage = Get-AgentStagingPath

# How every command reaches the agent distro: as root, from / (wsl.exe would otherwise start in the current folder,
# which has no path there, and say it failed to translate it), and with --exec, which passes the arguments as they
# are, where wsl.exe would otherwise join them into one shell command line.
function Get-DistroArguments {
  param([string]$Distro)
  @('-d', $Distro, '-u', 'root', '--cd', '/', '--exec')
}

# Runs a read-only command in the agent distro.
function Invoke-InDistro {
  param([string]$Distro, [string[]]$Command)
  $arguments = Get-DistroArguments $Distro
  & $wsl @arguments @Command 2>$null
}

function Get-ExistingState {
  param([string]$Distro, [string[]]$ClientUsers)
  $distros = @(& $wsl --list --quiet 2>$null | ForEach-Object { $_.Replace("`0", '').Trim() } | Where-Object { $_ })
  $state = @{ Distro = $distros -contains $Distro; Base = $false; ReadyUsers = @(); Users = @{}; UsedIds = @() }
  if (-not $state.Distro) { return $state }
  # uid 1000 owns the developer's files and the shares under /mnt/wsl, so no account in the agent distro may have it.
  if (@(Invoke-InDistro $Distro @('getent', 'passwd', '1000')).Count -gt 0) { throw "the $Distro distro has a uid 1000 account; it must have none" }
  Invoke-InDistro $Distro @('test', '-f', '/etc/agent-host/config.json') | Out-Null
  $state.Base = $LASTEXITCODE -eq 0
  $ids = [System.Collections.Generic.List[int]]::new()
  foreach ($line in @(Invoke-InDistro $Distro @('getent', 'passwd'))) {
    $fields = "$line".Split(':')
    if ($fields.Count -lt 4) { continue }
    $ids.Add([int]$fields[2]); $ids.Add([int]$fields[3])
    if ($fields[0] -like 'agent-*') { $state.Users[$fields[0]] = [int]$fields[2] }
  }
  foreach ($line in @(Invoke-InDistro $Distro @('getent', 'group'))) {
    $fields = "$line".Split(':')
    if ($fields.Count -ge 3) { $ids.Add([int]$fields[2]) }
  }
  $state.UsedIds = @($ids)
  # A client user's set-up ends with Claude Code's install, so its claude marks the set-up finished.
  $state.ReadyUsers = @(foreach ($name in $ClientUsers) {
      if ($state.Users.ContainsKey($name)) {
        Invoke-InDistro $Distro @('test', '-x', "/home/$name/.local/bin/claude") | Out-Null
        if ($LASTEXITCODE -eq 0) { $name }
      }
    })
  $state
}

# Copies what the steps install into the staging folder, which only root reaches.
function Write-Staging {
  param($Config, [string]$Repo)
  $agentHost = Join-Path $Repo 'agent-host'
  Invoke-Step "rm -rf $stage && install -d -m 700 $stage $stage/steps $stage/debian/lib $stage/distro/lib $stage/distro/bin"
  if (Test-DryRun) { return }
  Write-TextFile "$stage/config.json" (($Config | ConvertTo-Json -Depth 5) + "`n")
  $unit = (Read-TextFile "$agentHost/systemd/agent-host.service").Replace('@WSL@', $wsl).Replace('@DISTRO@', $Config.distro)
  Write-TextFile "$stage/agent-host.service" $unit
  Write-TextFile "$stage/op.conf" "[Service]`nEnvironment=`"AGENT_BROKER_OP=$OpPath`"`n"
  Copy-Item "$agentHost/distro/wsl.conf", "$agentHost/distro/sshd_config", "$agentHost/distro/managed-settings.json" $stage
  Copy-Item "$agentHost/agent-host-start.ps1" "$stage/debian/"
  Copy-Item "$agentHost/lib/AgentHost.psm1", "$Repo/lib/Common.psm1" "$stage/debian/lib/"
  Copy-Item "$agentHost/distro/*.ps1" "$stage/distro/"
  Copy-Item "$agentHost/lib/AgentHost.psm1", "$agentHost/lib/BrokerClient.psm1", "$Repo/lib/Common.psm1" "$stage/distro/lib/"
  Copy-Item "$agentHost/distro/bin/*" "$stage/distro/bin/"
}

function Invoke-SetupStep {
  param($Step, [int]$Number, [string]$Distro)
  Write-Status $Step.Name
  if (Test-DryRun) {
    Write-Dry $(if ($Step.Where -eq 'debian') { 'in Debian, as root:' } else { "in the $Distro distro, as root:" })
    foreach ($line in $Step.Command.Split("`n")) { Write-Dry "  $line" }
    return
  }
  if ($Step.Where -eq 'debian') {
    Invoke-Step $Step.Command
    return
  }
  # In the agent distro, a step runs as a script from the staging folder, so its quoting needn't survive wsl.exe.
  $script = '{0}/steps/{1:d2}.sh' -f $stage, $Number
  Write-TextFile $script ($Step.Command + "`n")
  # pipefail: a failed download in 'curl … | bash' must fail the step, as Invoke-Step does in Debian.
  Invoke-Step "$(ConvertTo-ShellArgument $wsl) $((Get-DistroArguments $Distro) -join ' ') bash -o pipefail $script"
}

try {
  Assert-Linux
  $user = $env:SUDO_USER
  if (-not $user) { throw "run this with sudo, as yourself: sudo pwsh $PSCommandPath -OpPath `"`$(command -v op.exe)`"" }
  if (-not (Test-DryRun) -and "$(id -u)" -ne '0') { throw 'run this with sudo' }
  $passwd = "$(getent passwd $user)".Split(':')
  if ($passwd.Count -lt 6) { throw "no user $user in /etc/passwd" }
  # The id maps and the shares' owners assume the developer is uid 1000, as WSL makes its first user.
  if ($passwd[2] -ne '1000') { throw "$user is uid $($passwd[2]); the agent set-up expects the developer to be uid 1000" }
  $homePath = $passwd[5]

  $clientsFile = "$homePath/.config/agent-host/clients"
  if (-not (Test-Path -LiteralPath $clientsFile)) {
    throw "write the client folders to share, one per line, to $clientsFile (each a folder under $homePath/projects)"
  }
  $clients = @(Get-Content -LiteralPath $clientsFile | ForEach-Object { $_.Trim() } | Where-Object { $_ -and -not $_.StartsWith('#') })
  if ($clients.Count -eq 0) { throw "$clientsFile lists no client folders" }
  foreach ($client in $clients) {
    if (-not (Test-Path -LiteralPath "$homePath/projects/$client" -PathType Container)) { throw "$homePath/projects/$client doesn't exist" }
  }

  # sync puts the broker's user unit in place; set-up only enables it.
  if (-not (Test-Path -LiteralPath "$homePath/.config/systemd/user/agent-broker.service")) {
    throw "the broker's unit isn't in $homePath/.config/systemd/user yet; run pwsh ./sync.ps1 first, as yourself"
  }
  $distro = (New-AgentHostConfig -User $user -HomePath $homePath -Clients $clients).distro
  $existing = Get-ExistingState $distro @($clients | ForEach-Object { Get-AgentUserName -Client $_ })
  # The broker folders in Debian carry each client's gid, so ids taken in Debian count as well.
  $debianIds = @(@(getent passwd) + @(getent group) | ForEach-Object { "$_".Split(':')[2] } | Where-Object { $_ -match '^\d+$' } | ForEach-Object { [int]$_ })
  $shared = @(foreach ($path in Get-AgentSharedCandidates -HomePath $homePath -PluginDirs (Get-ClaudePluginDirs -HomePath $homePath)) {
      if (Test-Path -LiteralPath $path -PathType Container) { $path } else { Write-Skip "$path doesn't exist, so it isn't shared" }
    })
  $config = New-AgentHostConfig -User $user -HomePath $homePath -Clients $clients -ExistingUsers $existing.Users `
    -UsedIds (@($existing.UsedIds) + $debianIds) -Shared $shared
  $steps = @(Get-AgentSetupSteps -Config $config -Existing $existing -Wsl $wsl)

  Write-Status 'client folders:'
  foreach ($client in $config.clients) {
    Write-Host "    $($client.name): $homePath/projects/$($client.name), read-write, as $($client.user) (uid $($client.uid))"
  }
  Write-Status 'shared read-only with the client users:'
  if ($config.shared.Count -eq 0) { Write-Host '    nothing' }
  foreach ($path in $config.shared) { Write-Host "    $path" }

  Write-Status "staging files in $stage"
  Write-Staging $config (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
  for ($i = 0; $i -lt $steps.Count; $i++) { Invoke-SetupStep $steps[$i] ($i + 1) $distro }
  if (-not (Test-DryRun)) { Write-Ok 'agent set-up done; run agent status to check it' }
} catch {
  Write-StopReason $_
  exit 1
} finally {
  if (-not (Test-DryRun) -and (Test-Path -LiteralPath $stage)) { Remove-Item -LiteralPath $stage -Recurse -Force }
}
