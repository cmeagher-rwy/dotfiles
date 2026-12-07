#!/usr/bin/env pwsh
# The developer's wrapper for agents that run as a client's own user in the agent distro:
#   agent claude [--grant <duration>] [<claude args>…]  start Claude in this project, opening a grant if none is open
#   agent elevate [--for <duration>]                     add this project's elevated list to its grant
#   agent revoke [<client>]                              close this project's grant, or every grant of a client
#   agent log [<client>] [--lines <n>]                   show the broker's log
#   agent status                                         check the agent distro, its shares and the broker
# Arguments are read from $args, with no param() block, so Claude's own flags pass through unchanged.
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $false

Import-Module (Join-Path $PSScriptRoot '../lib/Common.psm1')
Import-Module (Join-Path $PSScriptRoot 'lib/AgentHost.psm1')
Import-Module (Join-Path $PSScriptRoot 'lib/BrokerClient.psm1')
Import-Module (Join-Path $PSScriptRoot 'lib/ClaudeAgentConfig.psm1')

$usage = 'usage: agent claude [--grant <duration>] [<claude args>…] | elevate [--for <duration>] | revoke [<client>] | log [<client>] [--lines <n>] | status'
$defaultGrant = '8h'
$defaultElevation = '30m'
# Opening a grant can wait on 1Password, which the broker gives 20 s; anything else answers at once.
$openTimeout = 25
$controlTimeout = 8
# AGENT_WSL stands in for wsl.exe in the tests; WSL mounts Windows' own copy here.
$wsl = if ($env:AGENT_WSL) { $env:AGENT_WSL } else { '/mnt/c/WINDOWS/system32/wsl.exe' }
$runtimeDir = if ($env:XDG_RUNTIME_DIR) { $env:XDG_RUNTIME_DIR } else { "/run/user/$(id -u)" }
$controlSocket = "$runtimeDir/agent-broker.sock"

function Invoke-Control {
  param([hashtable]$Request, [int]$TimeoutSeconds = $controlTimeout)
  Assert-BrokerAnswer (Invoke-BrokerClient -Socket $controlSocket -TimeoutSeconds $TimeoutSeconds -Request $Request)
}

function Get-Client {
  param($Config, [string]$Name)
  $client = @($Config.clients | Where-Object { $_.name -eq $Name }) | Select-Object -First 1
  if (-not $client) { throw "$Name isn't a client in the agent-host config; run the set-up script to add it" }
  $client
}

function Get-ProjectLocation {
  param($Config)
  Get-AgentLocation -Path $PWD.Path -ProjectsRoot "$($Config.home)/projects"
}

function Test-Sshd {
  param($Config)
  $tcp = [System.Net.Sockets.TcpClient]::new()
  try { $tcp.ConnectAsync('127.0.0.1', [int]$Config.port).Wait(3000) -and $tcp.Connected } catch { $false } finally { $tcp.Dispose() }
}

# The options both ssh calls share: no agent, X11 or port forwarding, the client's own key, and the agent distro's
# host key from a known_hosts set-up writes.
function Get-SshOptions {
  param($Config, $Client)
  @('-a', '-x', '-o', 'ClearAllForwardings=yes', '-o', 'StrictHostKeyChecking=yes',
    '-o', "UserKnownHostsFile=$env:HOME/.ssh/agents/known_hosts", '-p', "$($Config.port)", '-i', "$env:HOME/.ssh/agents/$($Client.name)")
}

# Asks before opening a grant, showing what it would let the agent's tools get. Returns whether one is open.
function Confirm-Grant {
  param($Client, $Location, [string]$Duration)
  $grants = @((Invoke-Control @{ op = 'grants' }).grants)
  if (@($grants | Where-Object { $_.client -eq $Client.name -and $_.project -eq $Location.Project }).Count -gt 0) { return $true }
  $kinds = @((Invoke-Control @{ op = 'kinds'; client = $Client.name; project = $Location.Project }).kinds)
  Write-Host "No grant is open for $($Client.name)/$($Location.Project). One lets the agent's tools get:"
  foreach ($kind in $kinds) { Write-Host "  $kind" }
  Write-Host "Open a grant for ${Duration}? [y/N] " -NoNewline
  $answer = [Console]::In.ReadLine()
  if ("$answer".Trim() -notmatch '^(y|yes)$') { return $false }
  $opened = Invoke-Control -TimeoutSeconds $openTimeout @{
    op = 'open'; client = $Client.name; project = $Location.Project; duration = $Duration; purpose = 'agent claude'
  }
  Write-Ok "grant open until $(([datetime]$opened.expires).ToLocalTime().ToString('HH:mm'))"
  $true
}

# The merged config agent-receive-config applies: the developer's Claude settings as a client user gets them, and the
# project's MCP servers and commands without their references, which stay with the broker.
function Get-AgentConfig {
  param($Client, $Location)
  $merged = New-ClaudeAgentConfig -ClaudeDir "$env:HOME/.claude" -BaseSettings @{ permissions = @{ disableBypassPermissionsMode = 'disable' } }
  foreach ($line in $merged.Log) { Write-Skip $line }
  $list = Read-AgentClientList -Path "$env:HOME/.config/agent-broker/$($Client.name).json"
  $entry = Get-AgentProjectList -List $list -Project $Location.Project
  $mcp = [ordered]@{}
  if ($entry.Contains('mcp')) {
    foreach ($name in $entry.mcp.Keys) {
      $server = $entry.mcp[$name]
      $mcp[$name] = [ordered]@{
        type = $server['type']; url = $server['url']
        headers = @(if ($server.Contains('headers')) { $server.headers.Keys })
      }
    }
  }
  [ordered]@{
    settings = $merged.Settings; claudeMd = $merged.ClaudeMd; marketplaces = $merged.Marketplaces; mcp = $mcp
    commands = if ($entry.Contains('commands')) { $entry.commands } else { @{} }
  }
}

function Invoke-Claude {
  param([string[]]$Arguments)
  $duration = $defaultGrant
  if ($Arguments.Count -gt 0 -and $Arguments[0] -eq '--grant') {
    if ($Arguments.Count -lt 2) { throw $usage }
    $duration = $Arguments[1]
    $Arguments = @($Arguments | Select-Object -Skip 2)
  }
  ConvertFrom-Duration -Text $duration | Out-Null
  $config = Read-AgentHostConfig
  $location = Get-ProjectLocation $config
  $client = Get-Client $config $location.Client
  if (-not (Test-Sshd $config)) { throw "the agent distro's sshd isn't answering on port $($config.port); run agent status" }
  if (-not (Confirm-Grant $client $location $duration)) { Write-Host 'No grant opened; nothing started.'; exit 1 }

  $options = Get-SshOptions $config $client
  $target = "$($client.user)@127.0.0.1"
  $json = Get-AgentConfig $client $location | ConvertTo-Json -Depth 50 -Compress
  $json | & ssh @options -o BatchMode=yes $target "agent-receive-config -ProjectPath $(ConvertTo-ShellArgument $location.ProjectPath)"
  if ($LASTEXITCODE -ne 0) { throw "sending the Claude config to $($client.user) failed (ssh exited $LASTEXITCODE)" }

  # The agent distro binds the projects at the developer's paths, so the session starts in the same folder.
  $path = Resolve-RealPath $PWD.Path
  $quoted = @($Arguments | ForEach-Object { ConvertTo-ShellArgument $_ })
  & ssh @options -t $target ("agent-session $(ConvertTo-ShellArgument $path) --" + $(if ($quoted) { ' ' + ($quoted -join ' ') }))
  exit $LASTEXITCODE
}

# Checks a subordinate id file: no two ranges overlap, and none includes 1000 or a client's uid or gid, as a
# client could become that user inside a user namespace.
function Test-SubordinateIds {
  param([string]$File, [string[]]$Lines, [int[]]$Reserved)
  $ranges = @(foreach ($line in $Lines) {
      $name, $start, $count = $line.Split(':')
      if ($count) { [pscustomobject]@{ Name = $name; Start = [long]$start; End = [long]$start + [long]$count - 1 } }
    })
  $problems = @(
    for ($i = 0; $i -lt $ranges.Count; $i++) {
      for ($j = $i + 1; $j -lt $ranges.Count; $j++) {
        if ($ranges[$i].Start -le $ranges[$j].End -and $ranges[$j].Start -le $ranges[$i].End) {
          "${File}: $($ranges[$i].Name)'s and $($ranges[$j].Name)'s ranges overlap"
        }
      }
      foreach ($id in $Reserved) {
        if ($id -ge $ranges[$i].Start -and $id -le $ranges[$i].End) { "${File}: $($ranges[$i].Name)'s range includes $id" }
      }
    }
  )
  foreach ($problem in $problems) { Write-Warn $problem }
  if ($problems.Count -eq 0) { Write-Ok "$File ranges don't overlap or include a client's id" }
  $problems.Count
}

function Get-PluginDirs {
  $value = $env:CLAUDE_CODE_PLUGIN_DIRS
  if (-not $value) {
    $settings = "$env:HOME/.claude/settings.json"
    if (Test-Path -LiteralPath $settings) {
      $json = Get-Content -Raw -LiteralPath $settings | ConvertFrom-Json -AsHashtable
      if ($json.Contains('env') -and $json.env.Contains('CLAUDE_CODE_PLUGIN_DIRS')) { $value = $json.env.CLAUDE_CODE_PLUGIN_DIRS }
    }
  }
  # Claude Code separates the folders with : on Linux and expands a leading ~.
  @("$value".Split(':', [StringSplitOptions]::RemoveEmptyEntries) | ForEach-Object { $_ -replace '^~(?=/|$)', $env:HOME })
}

function Invoke-Status {
  $config = Read-AgentHostConfig
  $script:warnings = 0
  function Report { param([bool]$Ok, [string]$Good, [string]$Bad) if ($Ok) { Write-Ok $Good } else { Write-Warn $Bad; $script:warnings++ } }

  $env:WSL_UTF8 = '1'
  $running = @(& $wsl --list --running --quiet 2>$null | ForEach-Object { $_.Replace("`0", '').Trim() })
  Report ($running -contains $config.distro) "the $($config.distro) distro is running" "the $($config.distro) distro isn't running; check agent-host.service"
  $sshd = Test-Sshd $config
  Report $sshd "sshd answers on port $($config.port)" "sshd isn't answering on port $($config.port)"

  $mounts = @(Get-Content -LiteralPath '/proc/self/mountinfo' -ErrorAction SilentlyContinue | ForEach-Object { $_.Split(' ')[4] })
  foreach ($client in @($config.clients)) {
    $folder = "$($config.home)/projects/$($client.name)"
    if (Test-Path -LiteralPath $folder) {
      $mode = [Convert]::ToString([int][IO.File]::GetUnixFileMode($folder), 8)
      Report ($mode -eq '700') "$folder is mode 700" "$folder is mode $mode; it should be 700, or other clients can read it"
    } else {
      Report $false '' "$folder is missing"
    }
    Report ($mounts -contains "/mnt/wsl/agents/$($client.name)") "$($client.name)'s folder is bound for the agent distro" "/mnt/wsl/agents/$($client.name) isn't bound; check agent-host.service"
    $socket = "/mnt/wsl/agent-broker/$($client.name)/broker.sock"
    Report (Test-Path -LiteralPath $socket) "$($client.name)'s broker socket is present" "$socket is missing; check agent-broker.service"
  }

  # Read in the agent distro, as the first client, since that's where the ranges apply; both files are world-readable.
  $first = @($config.clients) | Select-Object -First 1
  if ($sshd -and $first) {
    $out = @(& ssh @(Get-SshOptions $config $first) -o BatchMode=yes "$($first.user)@127.0.0.1" 'cat /etc/subuid; echo --; cat /etc/subgid' 2>$null)
    if ($LASTEXITCODE -eq 0) {
      $split = [array]::IndexOf($out, '--')
      if ($split -lt 0) { $split = $out.Count }
      $reserved = @(1000) + @($config.clients | ForEach-Object { [int]$_.uid; [int]$_.gid })
      $script:warnings += Test-SubordinateIds '/etc/subuid' @($out | Select-Object -First $split) $reserved
      $script:warnings += Test-SubordinateIds '/etc/subgid' @($out | Select-Object -Skip ($split + 1)) $reserved
    } else {
      Report $false '' "couldn't read the subordinate ids in the agent distro as $($first.user) (ssh exited $LASTEXITCODE)"
    }
  }

  foreach ($dir in Get-PluginDirs) {
    Report (@($config.shared) -contains $dir) "$dir is shared with the agent distro" "$dir (in CLAUDE_CODE_PLUGIN_DIRS) isn't shared with the agent distro; re-run the set-up script"
  }
  # The merged settings' hook commands name scripts in the developer's hooks folder, at its own path.
  $hooks = "$env:HOME/.claude/hooks"
  if (Test-Path -LiteralPath $hooks -PathType Container) {
    Report (@($config.shared) -contains $hooks) "$hooks is shared with the agent distro" "$hooks isn't shared with the agent distro, so hooks that run its scripts fail there; re-run the set-up script"
  }

  try {
    $grants = @((Invoke-Control @{ op = 'grants' }).grants)
    if ($grants.Count -eq 0) { Write-Ok 'no grants open' }
    foreach ($grant in $grants) {
      $until = ([datetime]$grant.expires).ToLocalTime().ToString('HH:mm')
      $elevated = if ($grant.elevatedUntil) { ", elevated until $(([datetime]$grant.elevatedUntil).ToLocalTime().ToString('HH:mm'))" }
      Write-Ok "grant open for $($grant.client)/$($grant.project) until $until$elevated"
    }
  } catch {
    Report $false '' $_.Exception.Message
  }
  exit $(if ($script:warnings -gt 0) { 1 } else { 0 })
}

try {
  $rest = @($args | Select-Object -Skip 1)
  switch ("$($args[0])") {
    'claude' { Invoke-Claude $rest }
    'elevate' {
      $duration = $defaultElevation
      if ($rest.Count -gt 0) {
        if ($rest.Count -ne 2 -or $rest[0] -ne '--for') { throw $usage }
        $duration = $rest[1]
      }
      $config = Read-AgentHostConfig
      $location = Get-ProjectLocation $config
      $response = Invoke-Control @{ op = 'elevate'; client = $location.Client; project = $location.Project; duration = $duration; purpose = 'agent elevate' }
      Write-Ok "$($location.Client)/$($location.Project) elevated until $(([datetime]$response.expires).ToLocalTime().ToString('HH:mm'))"
    }
    'revoke' {
      if ($rest.Count -gt 1) { throw $usage }
      $config = Read-AgentHostConfig
      $request = if ($rest.Count -eq 1) {
        @{ op = 'revoke'; client = (Get-Client $config $rest[0]).name; purpose = 'agent revoke' }
      } else {
        $location = Get-ProjectLocation $config
        @{ op = 'revoke'; client = $location.Client; project = $location.Project; purpose = 'agent revoke' }
      }
      $closed = @((Invoke-Control $request).closed)
      if ($closed.Count -eq 0) { Write-Ok 'no grants were open' } else { Write-Ok "closed: $($closed -join ', ')" }
    }
    'log' {
      $request = @{ op = 'log' }
      for ($i = 0; $i -lt $rest.Count; $i++) {
        if ($rest[$i] -eq '--lines' -and $i + 1 -lt $rest.Count) { $request.lines = [int]$rest[$i + 1]; $i++ }
        elseif (-not $request.Contains('client') -and -not "$($rest[$i])".StartsWith('-')) { $request.client = (Get-Client (Read-AgentHostConfig) $rest[$i]).name }
        else { throw $usage }
      }
      foreach ($line in @((Invoke-Control $request).lines)) { $line }
    }
    'status' { Invoke-Status }
    default { [Console]::Error.WriteLine($usage); exit 2 }
  }
} catch {
  [Console]::Error.WriteLine("agent: $($_.Exception.Message)")
  exit 1
}
