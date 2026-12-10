Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# The agent host's shared rules: the machine's layout, where a client's project is, the broker's lists and the env
# files that hold references. It's installed on its own in the agent distro, so it doesn't import the repo's lib/.

$script:ReferencePrefix = 'op://'
$script:ReferencePattern = '^' + [regex]::Escape($script:ReferencePrefix) + '\S'

function Read-AgentHostConfig {
  [OutputType([object])]
  # AGENT_HOST_CONFIG points at another config, for the tests; set-up writes the real one here.
  param([string]$Path = $(if ($env:AGENT_HOST_CONFIG) { $env:AGENT_HOST_CONFIG } else { '/etc/agent-host/config.json' }))
  if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) {
    throw "agent host config not found at $Path; setup.ps1 writes it"
  }
  Get-Content -Raw -LiteralPath $Path | ConvertFrom-Json
}

# The path with every symbolic link in it resolved, so a path reached through a link compares as its target.
function Resolve-RealPath {
  [OutputType([string])]
  param([Parameter(Mandatory)][string]$Path, [int]$Depth = 0)
  if ($Depth -gt 40) { throw "too many levels of symbolic links: $Path" }
  $current = ''
  foreach ($part in [IO.Path]::GetFullPath($Path).Split('/', [StringSplitOptions]::RemoveEmptyEntries)) {
    $next = "$current/$part"
    $target = ([IO.FileInfo]::new($next)).LinkTarget
    if ($target) {
      if (-not [IO.Path]::IsPathRooted($target)) { $target = "$current/$target" }
      $next = Resolve-RealPath $target ($Depth + 1)
    }
    $current = $next
  }
  if ($current) { $current } else { '/' }
}

function Get-AgentLocation {
  [OutputType([pscustomobject])]
  param([Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)][string]$ProjectsRoot)
  $root = Resolve-RealPath $ProjectsRoot
  $real = Resolve-RealPath $Path
  $parts = @(if ($real.StartsWith("$root/")) { $real.Substring($root.Length + 1).Split('/') })
  if ($parts.Count -lt 3 -or $parts[1] -ne 'repos') {
    throw "run agent from inside a repo under $ProjectsRoot/<client>/repos/"
  }
  [pscustomobject]@{
    Client = $parts[0]
    Project = $parts[2]
    ProjectPath = "$root/$($parts[0])/repos/$($parts[2])"
    ClientPath = "$root/$($parts[0])"
  }
}

function Get-AgentUserName {
  [OutputType([string])]
  param([Parameter(Mandatory)][string]$Client)
  $name = "agent-$Client"
  if ($Client -notmatch '^[a-z_][a-z0-9_-]*$' -or $name.Length -gt 32) {
    throw "client folder '$Client' doesn't make a valid Linux user name ($name): use lower-case letters, digits, - and _, starting with a letter, up to 26 characters"
  }
  $name
}

# Each key a list may hold, and what its values are. A reference is an op:// reference; header values may have a
# prefix before theirs (e.g. "Bearer ").
$script:ListShape = @{
  az = @{ tenant = 'reference'; clientId = 'reference'; secret = 'reference' }
  storyblok = @{ login = 'plain'; token = 'reference'; region = 'plain' }
  mcpServer = @{ type = 'plain'; url = 'plain'; headers = 'headers' }
}
$script:ProjectKeys = 'env', 'az', 'storyblok', 'mcp', 'commands', 'elevated'
# Commands the agent distro provides itself, which a list can't replace with a shim.
$script:ReservedCommands = '^(az|storyblok|claude|agent-.*)$'

function Assert-ListKeys {
  param([string]$File, [string]$Where, [System.Collections.IDictionary]$Object, [string[]]$Allowed)
  foreach ($key in $Object.Keys) {
    if ($key -notin $Allowed) { throw "$File`: unknown key $Where.$key (expected one of: $($Allowed -join ', '))" }
  }
}

function Assert-ListReference {
  param([string]$File, [string]$Where, $Value)
  if ($Value -isnot [string] -or $Value -notmatch $script:ReferencePattern) {
    throw "$File`: $Where should be an op:// reference"
  }
}

function Assert-ListFixed {
  param([string]$File, [string]$Where, $Object, [hashtable]$Shape)
  if ($Object -isnot [System.Collections.IDictionary]) { throw "$File`: $Where should be an object" }
  Assert-ListKeys $File $Where $Object $Shape.Keys
  foreach ($key in $Shape.Keys) {
    if (-not $Object.Contains($key)) { throw "$File`: $Where is missing $key" }
    $value = $Object[$key]
    switch ($Shape[$key]) {
      'reference' { Assert-ListReference $File "$Where.$key" $value }
      'plain' {
        if ($value -isnot [string] -or $value -eq '') { throw "$File`: $Where.$key should be a plain value" }
      }
      'headers' {
        if ($value -isnot [System.Collections.IDictionary]) { throw "$File`: $Where.$key should be an object" }
        foreach ($header in $value.Keys) {
          if (-not (Split-HeaderReference -Value "$($value[$header])")) {
            throw "$File`: $Where.$key.$header should hold an op:// reference"
          }
        }
      }
    }
  }
}

# One project's entries, or its elevated ones; $EnvFiles are the env files a command may name.
function Assert-ListEntries {
  param([string]$File, [string]$Where, [System.Collections.IDictionary]$Entry, [string[]]$Allowed, [string[]]$EnvFiles)
  Assert-ListKeys $File $Where $Entry $Allowed
  if ($Entry.Contains('env')) {
    foreach ($envFile in $Entry.env.Keys) {
      foreach ($reference in @($Entry.env[$envFile])) { Assert-ListReference $File "$Where.env.$envFile" $reference }
    }
  }
  if ($Entry.Contains('az')) { Assert-ListFixed $File "$Where.az" $Entry.az $script:ListShape.az }
  if ($Entry.Contains('storyblok')) { Assert-ListFixed $File "$Where.storyblok" $Entry.storyblok $script:ListShape.storyblok }
  if ($Entry.Contains('mcp')) {
    foreach ($server in $Entry.mcp.Keys) { Assert-ListFixed $File "$Where.mcp.$server" $Entry.mcp[$server] $script:ListShape.mcpServer }
  }
  if ($Entry.Contains('commands')) {
    foreach ($command in $Entry.commands.Keys) {
      if ($command -notmatch '^[A-Za-z0-9._-]+$' -or $command -match '^\.+$' -or $command -match $script:ReservedCommands) {
        throw "$File`: $Where.commands.$command isn't a command a list can shim"
      }
      foreach ($envFile in @($Entry.commands[$command])) {
        if ($envFile -notin $EnvFiles) {
          throw "$File`: $Where.commands.$command names $envFile, which isn't in the project's env"
        }
      }
    }
  }
}

function Read-AgentClientList {
  [OutputType([System.Collections.IDictionary])]
  param([Parameter(Mandatory)][string]$Path)
  $list = Get-Content -Raw -LiteralPath $Path | ConvertFrom-Json -AsHashtable
  Assert-ListKeys $Path 'list' $list 'projects'
  if (-not $list.Contains('projects') -or $list.projects -isnot [System.Collections.IDictionary]) {
    throw "$Path`: expected a projects object"
  }
  foreach ($project in $list.projects.Keys) {
    $entry = $list.projects[$project]
    $where = "projects.$project"
    $envFiles = @(if ($entry.Contains('env')) { $entry.env.Keys })
    $elevated = if ($entry.Contains('elevated')) { $entry.elevated } else { $null }
    $elevatedFiles = @(if ($elevated -and $elevated.Contains('env')) { $elevated.env.Keys })
    Assert-ListEntries $Path $where $entry $script:ProjectKeys $envFiles
    if ($elevated) {
      Assert-ListEntries $Path "$where.elevated" $elevated ($script:ProjectKeys -ne 'elevated') ($envFiles + $elevatedFiles)
    }
  }
  $list
}

function Get-AgentProjectList {
  [OutputType([System.Collections.IDictionary])]
  param([Parameter(Mandatory)][System.Collections.IDictionary]$List, [Parameter(Mandatory)][string]$Project, [switch]$Elevated)
  if (-not $List.projects.Contains($Project)) { throw "project $Project isn't on the client's list" }
  $source = $List.projects[$Project]
  $entry = [ordered]@{}
  foreach ($key in $source.Keys) {
    if ($key -eq 'elevated') { continue }
    # Copies of the nested objects, so merging elevated entries leaves the list itself unchanged.
    $entry[$key] = if ($source[$key] -is [System.Collections.IDictionary]) { [ordered]@{} + $source[$key] } else { $source[$key] }
  }
  if ($Elevated -and $source.Contains('elevated')) {
    $extra = $source.elevated
    foreach ($key in $extra.Keys) {
      switch ($key) {
        'env' {
          if (-not $entry.Contains('env')) { $entry.env = [ordered]@{} }
          foreach ($envFile in $extra.env.Keys) {
            $joined = @(if ($entry.env.Contains($envFile)) { $entry.env[$envFile] }) + @($extra.env[$envFile])
            $entry.env[$envFile] = @($joined | Select-Object -Unique)
          }
        }
        { $_ -in 'mcp', 'commands' } {
          if (-not $entry.Contains($key)) { $entry[$key] = [ordered]@{} }
          foreach ($name in $extra[$key].Keys) { $entry[$key][$name] = $extra[$key][$name] }
        }
        default { $entry[$key] = $extra[$key] }
      }
    }
  }
  $entry
}

# Reads NAME=value lines as dotenv files are commonly written: optional "export ", single quotes kept literally,
# double quotes without escapes, and a " #" comment after an unquoted value.
function Read-EnvFile {
  [OutputType([object[]])]
  param([Parameter(Mandatory)][string]$Path)
  $lines = @(Get-Content -LiteralPath $Path)
  for ($i = 0; $i -lt $lines.Count; $i++) {
    $line = $lines[$i].Trim()
    if ($line -eq '' -or $line.StartsWith('#')) { continue }
    if ($line -notmatch '^(?:export\s+)?([A-Za-z_][A-Za-z0-9_]*)\s*=\s*(.*)$') {
      throw "${Path}:$($i + 1): expected NAME=value"
    }
    $name = $Matches[1]
    $raw = $Matches[2]
    $value = if ($raw -match '^''([^'']*)''') { $Matches[1] }
    elseif ($raw -match '^"([^"]*)"') { $Matches[1] }
    else { ($raw -replace '\s+#.*$', '').Trim() }
    [pscustomobject]@{
      Name = $name
      Value = $value
      Reference = if ($value -match $script:ReferencePattern) { $value } else { $null }
    }
  }
}

function Split-HeaderReference {
  [OutputType([hashtable])]
  param([Parameter(Mandatory)][AllowEmptyString()][string]$Value)
  $at = $Value.IndexOf($script:ReferencePrefix)
  if ($at -lt 0 -or $Value.Substring($at) -notmatch $script:ReferencePattern) { return $null }
  @{ Prefix = $Value.Substring(0, $at); Reference = $Value.Substring($at) }
}

function ConvertFrom-Duration {
  [OutputType([timespan])]
  param([Parameter(Mandatory)][string]$Text)
  if ($Text -notmatch '^([1-9][0-9]*)([mh])$') { throw "duration '$Text' isn't minutes or hours, e.g. 30m or 8h" }
  if ($Matches[2] -eq 'm') { [timespan]::FromMinutes([int]$Matches[1]) } else { [timespan]::FromHours([int]$Matches[1]) }
}

# The folders the developer's Claude Code loads plugins from: -Value (their CLAUDE_CODE_PLUGIN_DIRS) when given,
# else the variable in their settings.json's env. Claude Code separates them with : on Linux and expands a leading ~.
function Get-ClaudePluginDirs {
  [OutputType([string[]])]
  param([Parameter(Mandatory)][string]$HomePath, [string]$Value = '')
  if (-not $Value) {
    $settings = "$HomePath/.claude/settings.json"
    if (Test-Path -LiteralPath $settings) {
      $json = Get-Content -Raw -LiteralPath $settings | ConvertFrom-Json -AsHashtable
      if ($json.Contains('env') -and $json.env -is [System.Collections.IDictionary] -and $json.env.Contains('CLAUDE_CODE_PLUGIN_DIRS')) {
        $Value = $json.env.CLAUDE_CODE_PLUGIN_DIRS
      }
    }
  }
  @("$Value".Split(':', [StringSplitOptions]::RemoveEmptyEntries) | ForEach-Object { $_ -replace '^~(?=/|$)', $HomePath })
}

Export-ModuleMember -Function Read-AgentHostConfig, Resolve-RealPath, Get-AgentLocation, Get-AgentUserName, Read-AgentClientList,
  Get-AgentProjectList, Read-EnvFile, Split-HeaderReference, ConvertFrom-Duration, Get-ClaudePluginDirs
