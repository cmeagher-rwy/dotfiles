Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# The broker's decisions: which grants are open, what a request may resolve, and the log of each request. Sockets
# and 1Password are agent-broker.ps1's; this module gets a resolver and the time, so it runs the same in tests.

Import-Module "$PSScriptRoot/AgentHost.psm1"

$script:ClientOps = 'grant-status', 'resolve'
$script:ControlOps = 'open', 'elevate', 'revoke', 'grants', 'log', 'kinds'

function New-BrokerState {
  [OutputType([hashtable])]
  param([Parameter(Mandatory)][string]$ListDir, [Parameter(Mandatory)][string]$LogPath)
  @{ ListDir = $ListDir; LogPath = $LogPath; Grants = @{} }
}

# Replaces control characters (including newlines and escape sequences) with ?, so caller text stays on one line
# and can't fake a log line or colour a terminal.
function ConvertTo-LogText {
  [OutputType([string])]
  param([AllowNull()][AllowEmptyString()][string]$Text)
  "$Text" -replace '[\x00-\x1f\x7f]', '?'
}

function Write-BrokerLog {
  param(
    [Parameter(Mandatory)][string]$Path, [string]$Client, [string]$Project, [string]$Purpose,
    [string[]]$Refs = @(), [Parameter(Mandatory)][string]$Outcome
  )
  $dir = Split-Path -Parent $Path
  if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
  $refText = (@($Refs) | ForEach-Object { '"' + (ConvertTo-LogText $_) + '"' }) -join ' '
  $line = '{0} client={1} project={2} purpose="{3}" refs=[{4}] {5}' -f [datetime]::UtcNow.ToString('o'),
    (ConvertTo-LogText $Client), (ConvertTo-LogText $Project), (ConvertTo-LogText $Purpose), $refText, (ConvertTo-LogText $Outcome)
  Add-Content -LiteralPath $Path -Value $line
}

function Get-BrokerList {
  param([hashtable]$State, [string]$Client)
  $path = Join-Path $State.ListDir "$Client.json"
  if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { throw "no list for client $Client" }
  Read-AgentClientList -Path $path
}

# The open grant for a client's project at $Now, or $null; an expired grant is closed on the way.
function Get-OpenGrant {
  param([hashtable]$State, [string]$Client, [string]$Project, [datetime]$Now)
  $key = "$Client/$Project"
  $grant = $State.Grants[$key]
  if ($grant -and $grant.Expires -le $Now) { $State.Grants.Remove($key); $grant = $null }
  $grant
}

function Test-Elevated {
  param($Grant, [datetime]$Now)
  [bool]($Grant -and $Grant.ElevatedUntil -and $Grant.ElevatedUntil -gt $Now)
}

function New-Refusal {
  param([string]$Message)
  [ordered]@{ ok = $false; error = $Message }
}

function Get-NoGrantMessage {
  param([string]$Project)
  "no open grant for $Project; run agent claude in the project to open one"
}

# Resolves each reference with $Resolve, naming the reference (never a value) if 1Password fails.
function Resolve-References {
  param([string[]]$Refs, [scriptblock]$Resolve)
  $values = [ordered]@{}
  foreach ($ref in $Refs) {
    try { $values[$ref] = & $Resolve $ref }
    catch { throw "couldn't resolve $ref`: $($_.Exception.Message)" }
  }
  $values
}

function Get-ProjectReferences {
  param([System.Collections.IDictionary]$Entry)
  if ($Entry.Contains('env')) { foreach ($file in $Entry.env.Keys) { $Entry.env[$file] } }
  if ($Entry.Contains('az')) { $Entry.az.Values }
  if ($Entry.Contains('storyblok')) { $Entry.storyblok.token }
  if ($Entry.Contains('mcp')) {
    foreach ($server in $Entry.mcp.Values) { foreach ($value in $server.headers.Values) { (Split-HeaderReference -Value $value).Reference } }
  }
}

function Invoke-Resolve {
  param([hashtable]$State, [string]$Client, [System.Collections.IDictionary]$Request, [scriptblock]$Resolve, [datetime]$Now, [ref]$Refs)
  $project = "$($Request['project'])"
  $list = Get-BrokerList $State $Client
  if (-not $list.projects.Contains($project)) { throw "project $project isn't on $Client's list" }
  $grant = Get-OpenGrant $State $Client $project $Now
  if (-not $grant) { throw (Get-NoGrantMessage $project) }
  $elevated = Test-Elevated $grant $Now
  $entry = Get-AgentProjectList -List $list -Project $project -Elevated:$elevated
  switch ("$($Request['kind'])") {
    'env' {
      $file = "$($Request['file'])"
      $Refs.Value = @($Request['refs'])
      if (-not $entry.Contains('env') -or -not $entry.env.Contains($file)) { throw "$file isn't on the list for $project" }
      $missing = @($Refs.Value | Where-Object { $_ -notin @($entry.env[$file]) })
      if ($missing) { throw "not on the list for $project $file`: $($missing -join ', ')" }
      [ordered]@{ ok = $true; elevated = $elevated; values = Resolve-References $Refs.Value $Resolve }
    }
    { $_ -in 'az', 'storyblok' } {
      $kind = $_
      if (-not $entry.Contains($kind)) { throw "$project has no $kind on the list" }
      $values = [ordered]@{}
      foreach ($key in $entry[$kind].Keys) {
        $value = $entry[$kind][$key]
        if ($kind -eq 'storyblok' -and $key -ne 'token') { $values[$key] = $value; continue }
        $Refs.Value += $value
        $values[$key] = (Resolve-References @($value) $Resolve)[$value]
      }
      [ordered]@{ ok = $true; elevated = $elevated; values = $values }
    }
    'mcp' {
      $server = "$($Request['server'])"
      if (-not $entry.Contains('mcp') -or -not $entry.mcp.Contains($server)) { throw "$project has no MCP server $server on the list" }
      $headers = [ordered]@{}
      foreach ($name in $entry.mcp[$server].headers.Keys) {
        $split = Split-HeaderReference -Value $entry.mcp[$server].headers[$name]
        $Refs.Value += $split.Reference
        $headers[$name] = $split.Prefix + (Resolve-References @($split.Reference) $Resolve)[$split.Reference]
      }
      [ordered]@{ ok = $true; elevated = $elevated; headers = $headers }
    }
    default { throw "unknown kind $($Request['kind'])" }
  }
}

function Invoke-ControlOp {
  param([hashtable]$State, [System.Collections.IDictionary]$Request, [scriptblock]$Resolve, [datetime]$Now)
  $client = "$($Request['client'])"
  $project = "$($Request['project'])"
  switch ("$($Request['op'])") {
    'open' {
      $duration = ConvertFrom-Duration -Text "$($Request['duration'])"
      $list = Get-BrokerList $State $client
      $entry = Get-AgentProjectList -List $list -Project $project
      # Resolving one reference now brings 1Password's prompt to the developer opening the grant, not mid-task.
      $first = @(Get-ProjectReferences $entry | Where-Object { $_ }) | Select-Object -First 1
      if ($first) { Resolve-References @($first) $Resolve | Out-Null }
      $expires = $Now + $duration
      $State.Grants["$client/$project"] = @{ Client = $client; Project = $project; Expires = $expires; ElevatedUntil = $null }
      [ordered]@{ ok = $true; expires = $expires.ToString('o') }
    }
    'elevate' {
      $duration = ConvertFrom-Duration -Text "$($Request['duration'])"
      $grant = Get-OpenGrant $State $client $project $Now
      if (-not $grant) { throw (Get-NoGrantMessage $project) }
      $grant.ElevatedUntil = $Now + $duration
      [ordered]@{ ok = $true; expires = $grant.ElevatedUntil.ToString('o') }
    }
    'revoke' {
      $closed = @(foreach ($key in @($State.Grants.Keys)) {
          $grant = $State.Grants[$key]
          if ($grant.Client -eq $client -and (-not $project -or $grant.Project -eq $project)) {
            $State.Grants.Remove($key)
            $grant.Project
          }
        })
      [ordered]@{ ok = $true; closed = $closed }
    }
    'grants' {
      $open = @(foreach ($key in @($State.Grants.Keys)) {
          $grant = Get-OpenGrant $State $State.Grants[$key].Client $State.Grants[$key].Project $Now
          if ($grant) {
            [ordered]@{
              client = $grant.Client; project = $grant.Project; expires = $grant.Expires.ToString('o')
              elevatedUntil = if (Test-Elevated $grant $Now) { $grant.ElevatedUntil.ToString('o') } else { $null }
            }
          }
        })
      [ordered]@{ ok = $true; grants = $open }
    }
    'log' {
      $count = if ($Request.Contains('lines')) { [int]$Request['lines'] } else { 50 }
      $lines = @(if (Test-Path -LiteralPath $State.LogPath) { Get-Content -LiteralPath $State.LogPath })
      if ($client) { $lines = @($lines | Where-Object { $_ -like "* client=$client *" }) }
      [ordered]@{ ok = $true; lines = @($lines | Select-Object -Last $count) }
    }
    'kinds' {
      $entry = Get-AgentProjectList -List (Get-BrokerList $State $client) -Project $project
      $kinds = @(
        if ($entry.Contains('env')) { foreach ($file in $entry.env.Keys) { "env $file ($(@($entry.env[$file]).Count))" } }
        if ($entry.Contains('az')) { 'az' }
        if ($entry.Contains('storyblok')) { 'storyblok' }
        if ($entry.Contains('mcp')) { foreach ($server in $entry.mcp.Keys) { "mcp $server" } }
      )
      [ordered]@{ ok = $true; kinds = $kinds }
    }
  }
}

function Invoke-BrokerRequest {
  [OutputType([System.Collections.IDictionary])]
  param(
    [Parameter(Mandatory)][hashtable]$State, [AllowEmptyString()][string]$Client = '',
    [Parameter(Mandatory)][System.Collections.IDictionary]$Request, [Parameter(Mandatory)][scriptblock]$Resolve,
    [Parameter(Mandatory)][datetime]$Now, [switch]$Control
  )
  $op = "$($Request['op'])"
  $allowed = if ($Control) { $script:ControlOps + $script:ClientOps } else { $script:ClientOps }
  if ($op -notin $allowed) { return New-Refusal "unknown request $(ConvertTo-LogText $op)" }
  if ($Control -and $op -in $script:ClientOps) { $Client = "$($Request['client'])" }
  $logClient = if ($Control -and $op -notin $script:ClientOps) { "$($Request['client'])" } else { $Client }
  $refs = @()
  try {
    $response = if ($op -eq 'grant-status') {
      $grant = Get-OpenGrant $State $Client "$($Request['project'])" $Now
      if (-not (Get-BrokerList $State $Client).projects.Contains("$($Request['project'])")) {
        throw "project $($Request['project']) isn't on $Client's list"
      }
      [ordered]@{ ok = $true; open = [bool]$grant; elevated = (Test-Elevated $grant $Now) }
    } elseif ($op -eq 'resolve') {
      Invoke-Resolve $State $Client $Request $Resolve $Now ([ref]$refs)
    } else {
      Invoke-ControlOp $State $Request $Resolve $Now
    }
    if ($op -in 'resolve', 'open', 'elevate', 'revoke') {
      Write-BrokerLog -Path $State.LogPath -Client $logClient -Project "$($Request['project'])" -Purpose "$($Request['purpose'])" -Refs $refs -Outcome "$op allowed"
    }
    $response
  } catch {
    $message = $_.Exception.Message
    if ($op -in 'resolve', 'open', 'elevate', 'revoke') {
      Write-BrokerLog -Path $State.LogPath -Client $logClient -Project "$($Request['project'])" -Purpose "$($Request['purpose'])" -Refs $refs -Outcome "$op refused: $message"
    }
    New-Refusal $message
  }
}

Export-ModuleMember -Function New-BrokerState, Invoke-BrokerRequest, Write-BrokerLog
