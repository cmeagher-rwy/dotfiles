#!/usr/bin/env pwsh
# Applies the developer's Claude config to this client user for one project: reads one JSON object from stdin
# (settings, claudeMd, marketplaces, mcp, commands), writes ~/.claude, replaces the project's command shims, adds
# missing marketplaces and plugins, and re-registers the project's MCP servers. A step that fails is logged and the
# rest still run, so a session can start with what did apply; it always exits 0.
param([Parameter(Mandatory)][string]$ProjectPath)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# Installed, the modules are in lib/ beside the scripts; in the repo they're in ../lib.
$lib = @("$PSScriptRoot/lib", "$PSScriptRoot/../lib") | Where-Object { Test-Path "$_/AgentHost.psm1" } | Select-Object -First 1
Import-Module "$lib/AgentHost.psm1"

# The shim folder's prefix is also what agent-secrets strips from PATH, so a shim finds the real command.
$shimsRoot = "$env:HOME/.local/share/agent-host/shims"
$mcpState = "$env:HOME/.config/agent-host/mcp-servers.json"

function Invoke-Claude {
  param([string]$Action, [string[]]$Arguments, [switch]$Quiet)
  $output = & claude @Arguments 2>&1
  if ($LASTEXITCODE -ne 0) {
    if (-not $Quiet) { "failed: $Action (claude exited $LASTEXITCODE): $(($output | Out-String).Trim())" }
    return
  }
  "added: $Action"
}

function ConvertTo-ShellQuoted {
  param([string]$Value)
  "'" + $Value.Replace("'", "'\''") + "'"
}

try {
  $config = Read-AgentHostConfig
  $location = Get-AgentLocation -Path $ProjectPath -ProjectsRoot "$($config.home)/projects"
  $received = [Console]::In.ReadToEnd() | ConvertFrom-Json -AsHashtable
} catch {
  "failed: reading the config: $($_.Exception.Message)"
  exit 0
}
$commands = if ($received['commands']) { $received['commands'] } else { @{} }
$names = @($commands.Keys | Sort-Object)

try {
  New-Item -ItemType Directory -Force -Path "$env:HOME/.claude" | Out-Null
  $received['settings'] | ConvertTo-Json -Depth 50 | Set-Content -LiteralPath "$env:HOME/.claude/settings.json"
  $claudeMd = "$($received['claudeMd'])"
  if ($names.Count -gt 0) {
    $lines = foreach ($name in $names) {
      $files = (@($commands[$name]) | ForEach-Object { "--env-file $_" }) -join ' '
      "- ``$name``: agent-secrets run $files -- $name …"
    }
    $claudeMd = $claudeMd.TrimEnd() + "`n`n## Commands with secrets`n`nIn this project these commands get their secrets through a shim, which runs each one as shown. ``npx`` and ``npm run`` bypass the shims, so through them, run the command as shown, e.g. ``agent-secrets run --env-file <file> -- npx <command>``.`n`n" + ($lines -join "`n") + "`n"
  }
  Set-Content -LiteralPath "$env:HOME/.claude/CLAUDE.md" -Value $claudeMd -NoNewline
  'added: settings and CLAUDE.md'
} catch {
  "failed: writing settings and CLAUDE.md: $($_.Exception.Message)"
}

try {
  $shims = "$shimsRoot/$($location.Project)"
  Remove-Item -LiteralPath $shims -Recurse -Force -ErrorAction SilentlyContinue
  New-Item -ItemType Directory -Force -Path $shims | Out-Null
  foreach ($name in $names) {
    # A command name becomes a file name in the shim folder.
    if ($name -notmatch '^[A-Za-z0-9_][A-Za-z0-9._+-]*$') { "skipped: the command shim $name, as it isn't a plain command name"; continue }
    $files = (@($commands[$name]) | ForEach-Object { '--env-file ' + (ConvertTo-ShellQuoted "$($location.ProjectPath)/$_") }) -join ' '
    $path = "$shims/$name"
    Set-Content -LiteralPath $path -Value "#!/bin/sh`nexec agent-secrets run $files -- $(ConvertTo-ShellQuoted $name) `"`$@`""
    [IO.File]::SetUnixFileMode($path, [IO.UnixFileMode]'UserRead, UserWrite, UserExecute, GroupRead, GroupExecute, OtherRead, OtherExecute')
    "added: the command shim $name"
  }
} catch {
  "failed: writing the command shims: $($_.Exception.Message)"
}

try {
  $knownPath = "$env:HOME/.claude/plugins/known_marketplaces.json"
  $known = if (Test-Path -LiteralPath $knownPath) { Get-Content -Raw -LiteralPath $knownPath | ConvertFrom-Json -AsHashtable } else { @{} }
  foreach ($marketplace in @($received['marketplaces'])) {
    if (-not $marketplace -or $known.ContainsKey($marketplace['Name'])) { continue }
    if (-not $marketplace['Source']) { "skipped: the marketplace $($marketplace['Name']), as it has no source to add it from"; continue }
    Invoke-Claude "the marketplace $($marketplace['Name'])" @('plugin', 'marketplace', 'add', $marketplace['Source'])
  }

  $enabled = $received['settings']['enabledPlugins']
  if ($enabled -and @($enabled.Values | Where-Object { $_ -eq $true }).Count -gt 0) {
    $listed = & claude plugin list --json 2>$null
    $installed = if ($LASTEXITCODE -eq 0 -and $listed) { @(($listed | Out-String) | ConvertFrom-Json | ForEach-Object id) } else { @() }
    foreach ($plugin in @($enabled.Keys | Sort-Object)) {
      if ($enabled[$plugin] -ne $true -or $installed -contains $plugin) { continue }
      # Without a terminal the install is refused unless -y confirms it.
      Invoke-Claude "the plugin $plugin" @('plugin', 'install', $plugin, '-y')
    }
  }
} catch {
  "failed: adding marketplaces and plugins: $($_.Exception.Message)"
}

try {
  $state = if (Test-Path -LiteralPath $mcpState) { Get-Content -Raw -LiteralPath $mcpState | ConvertFrom-Json -AsHashtable } else { @{} }
  $servers = if ($received['mcp']) { $received['mcp'] } else { @{} }
  $previous = if ($state.ContainsKey($location.ProjectPath)) { @($state[$location.ProjectPath]) } else { @() }
  # Local-scope servers belong to the folder claude runs in.
  Push-Location -LiteralPath $location.ProjectPath
  try {
    foreach ($name in @($previous | Where-Object { $servers.Keys -notcontains $_ })) {
      Invoke-Claude "removing the mcp server $name" @('mcp', 'remove', '--scope', 'local', $name) -Quiet | Out-Null
      "removed: the mcp server $name"
    }
    foreach ($name in @($servers.Keys | Sort-Object)) {
      # add-json isn't documented to replace a server of the same name, so the old one goes first.
      Invoke-Claude "removing the mcp server $name" @('mcp', 'remove', '--scope', 'local', $name) -Quiet | Out-Null
      $server = [ordered]@{ type = $servers[$name]['type']; url = $servers[$name]['url']; headersHelper = "agent-secrets headers $name" }
      Invoke-Claude "the mcp server $name" @('mcp', 'add-json', '--scope', 'local', $name, ($server | ConvertTo-Json -Compress))
    }
  } finally {
    Pop-Location
  }
  $state[$location.ProjectPath] = @($servers.Keys | Sort-Object)
  New-Item -ItemType Directory -Force -Path (Split-Path -Parent $mcpState) | Out-Null
  $state | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $mcpState
} catch {
  "failed: registering mcp servers: $($_.Exception.Message)"
}
exit 0
