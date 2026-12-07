#!/usr/bin/env pwsh
# agent-session <path> [-- <claude args>]: starts Claude Code for a client user in a project folder, with the
# project's Node version, the project's command shims and the user's own Docker daemon. Arguments are read from
# $args, with no param() block, so --flags after -- reach claude unchanged.
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# Installed, the modules are in lib/ beside the scripts; in the repo they're in ../lib.
$lib = @("$PSScriptRoot/lib", "$PSScriptRoot/../lib") | Where-Object { Test-Path "$_/AgentHost.psm1" } | Select-Object -First 1
Import-Module "$lib/AgentHost.psm1"

if ($args.Count -lt 1 -or ($args.Count -gt 1 -and $args[1] -ne '--')) {
  [Console]::Error.WriteLine('usage: agent-session <path> [-- <claude args>]')
  exit 2
}
$path = $args[0]
$claudeArgs = @($args | Select-Object -Skip 2)

try {
  $config = Read-AgentHostConfig
  $location = Get-AgentLocation -Path $path -ProjectsRoot "$($config.home)/projects"
} catch {
  [Console]::Error.WriteLine("agent-session: $($_.Exception.Message)")
  exit 1
}

# The nearest .nvmrc or .node-version names the Node version; fnm's default applies without one, or when the version
# isn't installed.
$nodeBin = "$($config.fnmDir)/aliases/default/bin"
$dir = Resolve-RealPath $path
while ($dir) {
  $file = @('.nvmrc', '.node-version' | ForEach-Object { "$dir/$_" } | Where-Object { Test-Path -LiteralPath $_ -PathType Leaf }) | Select-Object -First 1
  if ($file) {
    # Trimmed, as .nvmrc files can have CRLF endings.
    $version = (Get-Content -Raw -LiteralPath $file).Trim()
    if ($version -and -not $version.StartsWith('v')) { $version = "v$version" }
    $candidate = "$($config.fnmDir)/node-versions/$version/installation/bin"
    if (Test-Path -LiteralPath $candidate) { $nodeBin = $candidate }
    else { [Console]::Error.WriteLine("agent-session: Node $version from $file isn't in fnm's folder; using fnm's default") }
    break
  }
  $dir = if ($dir -eq '/') { $null } else { Split-Path -Parent $dir }
}

$env:PATH = (@('/usr/local/bin', "$env:HOME/.local/share/agent-host/shims/$($location.Project)", "$env:HOME/.local/bin", $nodeBin) + @($env:PATH -split ':')) -join ':'
if (-not $env:XDG_RUNTIME_DIR) { $env:XDG_RUNTIME_DIR = "/run/user/$(id -u)" }
$env:DOCKER_HOST = "unix://$env:XDG_RUNTIME_DIR/docker.sock"

Set-Location -LiteralPath $path
# AGENT_CLAUDE stands in for claude in the tests.
$claude = if ($env:AGENT_CLAUDE) { $env:AGENT_CLAUDE } else { 'claude' }
& $claude @claudeArgs
exit $LASTEXITCODE
