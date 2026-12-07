Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# The developer's Claude Code config as a client user gets it: a fixed base, then the developer's settings.json, then
# their agent overlay (settings.agent.json), with what can't or mustn't come along left out and logged by name. The
# same rules as the claude-user-config sbx kit, whose bash runs inside sandboxes that have no PowerShell.

# A hook that can't run on Linux: its command starts with powershell or cmd, or names a Windows drive path (C:\ or
# C:/). pwsh is kept, as PowerShell also runs on Linux.
$script:WindowsOnlyCommand = '(?i)^\s*(powershell|cmd)(\.exe)?(\s|$)|(^|[\s"''=])[A-Za-z]:[\\/]'
# Settings in the developer's own file that may hold a credential: env entries whose name suggests one, and the
# helpers Claude Code runs to fetch one. The overlay can still set them for client users.
$script:CredentialName = '(?i)TOKEN|KEY|SECRET|PASSWORD|CREDENTIAL'
$script:CredentialHelpers = 'apiKeyHelper', 'awsAuthRefresh', 'awsCredentialExport', 'otelHeadersHelper'

function Read-JsonFile {
  param([string]$Path)
  if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return $null }
  Get-Content -Raw -LiteralPath $Path | ConvertFrom-Json -AsHashtable
}

# A deep copy, so merging never changes the caller's objects (the base is reused for every client).
function Copy-JsonValue {
  param($Value)
  if ($Value -is [System.Collections.IDictionary]) {
    $copy = [ordered]@{}
    foreach ($key in $Value.Keys) { $copy[$key] = Copy-JsonValue $Value[$key] }
    return $copy
  }
  if ($Value -is [System.Collections.IList]) { return , @($Value | ForEach-Object { Copy-JsonValue $_ }) }
  $Value
}

# A null in the developer's files means "not set", so it mustn't replace the value beneath it.
function Remove-NullValue {
  param([System.Collections.IDictionary]$Object)
  foreach ($key in @($Object.Keys)) {
    if ($null -eq $Object[$key]) { $Object.Remove($key) }
    elseif ($Object[$key] -is [System.Collections.IDictionary]) { Remove-NullValue $Object[$key] }
  }
}

# $Over's values over $Under's: objects merge key by key, anything else is replaced.
function Merge-JsonObject {
  param([System.Collections.IDictionary]$Under, [System.Collections.IDictionary]$Over)
  foreach ($key in $Over.Keys) {
    if ($Under.Contains($key) -and $Under[$key] -is [System.Collections.IDictionary] -and $Over[$key] -is [System.Collections.IDictionary]) {
      Merge-JsonObject $Under[$key] $Over[$key]
    } else {
      $Under[$key] = $Over[$key]
    }
  }
}

function Remove-WindowsHook {
  param([System.Collections.IDictionary]$Settings, [System.Collections.Generic.List[string]]$Log)
  if (-not $Settings.Contains('hooks') -or $Settings.hooks -isnot [System.Collections.IDictionary]) { return }
  foreach ($eventName in @($Settings.hooks.Keys)) {
    foreach ($group in @($Settings.hooks[$eventName])) {
      if ($group -isnot [System.Collections.IDictionary] -or -not $group.Contains('hooks')) { continue }
      $kept = @(foreach ($hook in @($group.hooks)) {
          if ("$($hook['command'])" -match $script:WindowsOnlyCommand) {
            $Log.Add("left out $eventName hook (runs only on Windows): $($hook['command'])")
          } else { $hook }
        })
      $group.hooks = $kept
    }
  }
}

function Remove-Credential {
  param([System.Collections.IDictionary]$Settings, [System.Collections.Generic.List[string]]$Log)
  if ($Settings.Contains('env') -and $Settings.env -is [System.Collections.IDictionary]) {
    foreach ($name in @($Settings.env.Keys)) {
      if ($name -match $script:CredentialName) {
        $Settings.env.Remove($name)
        $Log.Add("left out env.$name (may hold a credential)")
      }
    }
  }
  foreach ($helper in $script:CredentialHelpers) {
    if ($Settings.Contains($helper)) {
      $Settings.Remove($helper)
      $Log.Add("left out $helper (may hold a credential)")
    }
  }
}

# Hook lists joined per event, in order, keeping the first of any hook whose matcher and command repeat.
function Join-Hooks {
  param([System.Collections.IDictionary[]]$Sources)
  $joined = [ordered]@{}
  $seen = @{}
  foreach ($source in $Sources) {
    if (-not $source.Contains('hooks') -or $source.hooks -isnot [System.Collections.IDictionary]) { continue }
    foreach ($eventName in $source.hooks.Keys) {
      foreach ($group in @($source.hooks[$eventName])) {
        $matcher = if ($group -is [System.Collections.IDictionary] -and $group.Contains('matcher')) { "$($group.matcher)" } else { '' }
        $new = @(foreach ($hook in @($group['hooks'])) {
            $key = "$eventName`n$matcher`n$($hook['command'])"
            if (-not $seen.ContainsKey($key)) { $seen[$key] = $true; $hook }
          })
        if ($new.Count -eq 0) { continue }
        $copy = Copy-JsonValue $group
        $copy.hooks = $new
        if (-not $joined.Contains($eventName)) { $joined[$eventName] = [System.Collections.Generic.List[object]]::new() }
        $joined[$eventName].Add($copy)
      }
    }
  }
  $result = [ordered]@{}
  foreach ($eventName in $joined.Keys) { $result[$eventName] = @($joined[$eventName]) }
  $result
}

# A GitHub SSH URL as its HTTPS one: client users have no SSH key for GitHub.
function ConvertTo-HttpsSource {
  param([string]$Source)
  if ($Source -match '^(?:git@github\.com:|ssh://git@github\.com/)(.+)$') { return "https://github.com/$($Matches[1])" }
  $Source
}

function Get-ClaudeMarketplaces {
  [OutputType([pscustomobject[]])]
  param([Parameter(Mandatory)][System.Collections.IDictionary]$Settings, [Parameter(Mandatory)][System.Collections.IDictionary]$KnownMarketplaces)
  $extra = if ($Settings.Contains('extraKnownMarketplaces')) { $Settings.extraKnownMarketplaces } else { @{} }
  $names = [System.Collections.Generic.List[string]]::new()
  foreach ($name in $extra.Keys) { if (-not $names.Contains($name)) { $names.Add($name) } }
  if ($Settings.Contains('enabledPlugins')) {
    foreach ($plugin in $Settings.enabledPlugins.Keys) {
      if ($Settings.enabledPlugins[$plugin] -eq $true -and $plugin.Contains('@')) {
        $name = $plugin.Split('@')[-1]
        if (-not $names.Contains($name)) { $names.Add($name) }
      }
    }
  }
  foreach ($name in $names) {
    $source = $null
    foreach ($entry in @($extra[$name], $KnownMarketplaces[$name])) {
      $s = if ($entry -is [System.Collections.IDictionary] -and $entry.Contains('source')) { $entry.source } else { $null }
      if ($s -isnot [System.Collections.IDictionary]) { continue }
      if ($s['source'] -eq 'github' -and $s['repo']) { $source = $s.repo; break }
      if ($s['source'] -eq 'git' -and $s['url']) { $source = ConvertTo-HttpsSource $s.url; break }
    }
    [pscustomobject]@{ Name = $name; Source = $source }
  }
}

function New-ClaudeAgentConfig {
  [OutputType([hashtable])]
  param([Parameter(Mandatory)][string]$ClaudeDir, [Parameter(Mandatory)][System.Collections.IDictionary]$BaseSettings)
  $log = [System.Collections.Generic.List[string]]::new()
  $base = Copy-JsonValue $BaseSettings
  $layers = foreach ($name in 'settings.json', 'settings.agent.json') {
    $layer = Read-JsonFile (Join-Path $ClaudeDir $name)
    if ($null -eq $layer) { $log.Add("skipped $name`: not found"); $layer = [ordered]@{} }
    else { $log.Add("merged $name") }
    Remove-NullValue $layer
    Remove-WindowsHook $layer $log
    if ($name -eq 'settings.json') { Remove-Credential $layer $log }
    , $layer
  }
  $hooks = Join-Hooks @($base, $layers[0], $layers[1])
  $settings = $base
  foreach ($layer in $layers) { Merge-JsonObject $settings $layer }
  if ($hooks.Count -gt 0) { $settings.hooks = $hooks } elseif ($settings.Contains('hooks')) { $settings.Remove('hooks') }

  if ($settings.Contains('permissions') -and $settings.permissions['defaultMode'] -eq 'bypassPermissions') {
    $settings.permissions.Remove('defaultMode')
    $log.Add('dropped defaultMode bypassPermissions, as bypass mode is off')
  }
  # Client users have no SSH key for GitHub, so Claude Code skips its SSH probe and clones over HTTPS.
  if (-not $settings.Contains('env')) { $settings.env = [ordered]@{} }
  if (-not $settings.env.Contains('CLAUDE_CODE_PLUGIN_PREFER_HTTPS')) { $settings.env.CLAUDE_CODE_PLUGIN_PREFER_HTTPS = '1' }

  $parts = @(foreach ($name in 'CLAUDE.md', 'CLAUDE.agent.md') {
      $path = Join-Path $ClaudeDir $name
      if (Test-Path -LiteralPath $path -PathType Leaf) { $log.Add("merged $name"); (Get-Content -Raw -LiteralPath $path).TrimEnd() }
      else { $log.Add("skipped $name`: not found") }
    })
  $claudeMd = if ($parts.Count -gt 0) { "# The user's own instructions`n`n" + ($parts -join "`n`n") + "`n" } else { '' }

  $known = Read-JsonFile (Join-Path $ClaudeDir 'plugins/known_marketplaces.json')
  $marketplaces = @(Get-ClaudeMarketplaces -Settings $settings -KnownMarketplaces $(if ($known) { $known } else { @{} }))

  @{ Settings = $settings; ClaudeMd = $claudeMd; Marketplaces = $marketplaces; Log = @($log) }
}

Export-ModuleMember -Function New-ClaudeAgentConfig, Get-ClaudeMarketplaces
