#!/usr/bin/env pwsh
# agent-host.service's Debian side, as root: before the agent distro starts, makes the folders under /mnt/wsl that
# it reaches (each client's folder bound under /mnt/wsl/agents, the read-only shares, and each client's broker
# folder); with -Stop, after the unit stops, removes the binds.
[CmdletBinding(SupportsShouldProcess)]
param([string]$ConfigPath = '/etc/agent-host/config.json', [switch]$Stop, [string]$MountInfoPath = '/proc/self/mountinfo')
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# Installed, the modules are in lib/ beside this script; in the repo, Common.psm1 is in the repo's own lib/.
Import-Module (Join-Path $PSScriptRoot 'lib/AgentHost.psm1')
Import-Module (@("$PSScriptRoot/lib/Common.psm1", "$PSScriptRoot/../lib/Common.psm1") | Where-Object { Test-Path $_ } | Select-Object -First 1)
Set-DryRun ([bool]$WhatIfPreference)
$WhatIfPreference = $false

$config = Read-AgentHostConfig -Path $ConfigPath
$agents = '/mnt/wsl/agents'
$broker = '/mnt/wsl/agent-broker'
# The developer owns the shared files; the agent distro's id map turns this uid into each client user's.
$developer = 1000
$mounted = @(Get-Content -LiteralPath $MountInfoPath -ErrorAction SilentlyContinue | ForEach-Object { $_.Split(' ')[4] })

$binds = @(
  foreach ($client in @($config.clients)) {
    [pscustomobject]@{ Source = "$($config.home)/projects/$($client.name)"; Target = "$agents/$($client.name)"; ReadOnly = $false }
  }
  $shared = @($config.shared)
  for ($i = 0; $i -lt $shared.Count; $i++) {
    [pscustomobject]@{ Source = $shared[$i]; Target = "$agents/.shared/$i"; ReadOnly = $true }
  }
)

if ($Stop) {
  foreach ($bind in $binds) {
    if ($mounted -contains $bind.Target) { Invoke-Step "umount -l $(ConvertTo-ShellArgument $bind.Target)" }
  }
  exit 0
}

Invoke-Step "install -d -m 700 -o $developer -g $developer $agents"
Invoke-Step "install -d -m 700 -o $developer -g $developer $agents/.shared"
# Each client's broker folder lets in the developer (the broker) and that client's group, and no one else.
Invoke-Step "install -d -m 755 -o 0 -g 0 $broker"
foreach ($client in @($config.clients)) {
  Invoke-Step "install -d -m 750 -o $developer -g $($client.gid) $broker/$($client.name)"
}
foreach ($bind in $binds) {
  if ($mounted -contains $bind.Target) { continue }
  if (-not (Test-DryRun) -and -not (Test-Path -LiteralPath $bind.Source)) { Write-Warn "$($bind.Source) is missing, so it isn't shared"; continue }
  $target = ConvertTo-ShellArgument $bind.Target
  Invoke-Step "install -d -m 700 -o $developer -g $developer $target"
  $options = if ($bind.ReadOnly) { ' -o ro' } else { '' }
  Invoke-Step "mount --bind$options $(ConvertTo-ShellArgument $bind.Source) $target"
}
