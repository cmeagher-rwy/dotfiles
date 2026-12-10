#!/usr/bin/env pwsh
# The agent distro's start script, run as root by agent-host.service through wsl.exe: hides the interop sockets and
# other users' processes, binds each client's folder (id-mapped to its client user) and the read-only shares at the
# developer's paths, then runs sshd in the foreground, which holds the distro open.
[CmdletBinding(SupportsShouldProcess)]
param([string]$ConfigPath = '/etc/agent-host/config.json', [string]$MountInfoPath = '/proc/self/mountinfo')
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# Installed, the modules are in lib/ beside this script; in the repo they're in agent-host/lib and the repo's lib/.
$lib = @("$PSScriptRoot/lib", "$PSScriptRoot/../lib") | Where-Object { Test-Path "$_/AgentHost.psm1" } | Select-Object -First 1
Import-Module "$lib/AgentHost.psm1"
Import-Module (@("$PSScriptRoot/lib/Common.psm1", "$PSScriptRoot/../../lib/Common.psm1") | Where-Object { Test-Path $_ } | Select-Object -First 1)
Set-DryRun ([bool]$WhatIfPreference)
$WhatIfPreference = $false

$config = Read-AgentHostConfig -Path $ConfigPath
$agents = '/mnt/wsl/agents'
# The developer's uid on disk, which each client's id map shows as that client user.
$developer = 1000
$mounted = @(Get-Content -LiteralPath $MountInfoPath -ErrorAction SilentlyContinue | ForEach-Object { $_.Split(' ')[4] })

# A share Debian didn't bind (its folder was missing) is skipped, so sshd still starts for the rest. Debian's binds
# under /mnt/wsl may not be listed in this distro's mount table, so a folder with something in it counts as bound.
function Test-Staged {
  param([string]$Path)
  if ((Test-DryRun) -or $mounted -contains $Path) { return $true }
  if (Test-Path -LiteralPath $Path -PathType Container) {
    if (@(Get-ChildItem -LiteralPath $Path -Force -ErrorAction SilentlyContinue | Select-Object -First 1).Count -gt 0) { return $true }
  }
  Write-Warn "$Path isn't bound in Debian, so it isn't shared"
  $false
}

# Creates each missing folder along $Path as root 711, so a client user can pass through but not list it.
function New-PassThroughPath {
  param([string]$Path)
  $current = ''
  foreach ($part in $Path.Split('/', [StringSplitOptions]::RemoveEmptyEntries)) {
    $current = "$current/$part"
    if (-not (Test-Path -LiteralPath $current)) { Invoke-Step "install -d -m 711 -o 0 -g 0 $(ConvertTo-ShellArgument $current)" }
  }
}

# A client user talking to the interop sockets directly is untested, so they're kept from every user but root.
Invoke-Step 'chmod 700 /run/WSL'
# One client's agent mustn't read another's command lines (the az shim passes a secret as an argument).
Invoke-Step 'mount -o remount,hidepid=invisible /proc'
Invoke-Step "install -d -m 711 -o 0 -g 0 $(ConvertTo-ShellArgument $config.home) $(ConvertTo-ShellArgument "$($config.home)/projects")"

foreach ($client in @($config.clients)) {
  $target = "$($config.home)/projects/$($client.name)"
  if ($mounted -contains $target -or -not (Test-Staged "$agents/$($client.name)")) { continue }
  Invoke-Step "install -d -m 700 -o 0 -g 0 $(ConvertTo-ShellArgument $target)"
  # The on-disk id comes first: b:1000:<uid>:1 shows the developer's files as the client user's, and files the client
  # user creates are the developer's on disk (mount(8) describes the opposite order).
  Invoke-Step "mount --bind -o X-mount.idmap=b:${developer}:$($client.uid):1 $(ConvertTo-ShellArgument "$agents/$($client.name)") $(ConvertTo-ShellArgument $target)"
}

$shared = @($config.shared)
for ($i = 0; $i -lt $shared.Count; $i++) {
  if ($mounted -contains $shared[$i] -or -not (Test-Staged "$agents/.shared/$i")) { continue }
  New-PassThroughPath $shared[$i]
  Invoke-Step "mount --bind -o ro $(ConvertTo-ShellArgument "$agents/.shared/$i") $(ConvertTo-ShellArgument $shared[$i])"
}

# WSL doesn't create sshd's runtime folder.
Invoke-Step 'mkdir -p /run/sshd'
if (Test-DryRun) {
  Write-Dry '/usr/sbin/sshd -D -e'
  exit 0
}
& /usr/sbin/sshd -D -e
exit $LASTEXITCODE
