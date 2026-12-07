#!/usr/bin/env pwsh
# The az shim: runs the real Azure CLI signed in as the project's service principal, in a config folder per project
# and kind (readonly or elevated), and removes those folders once the grant or the elevation ends. Arguments are read
# from $args, with no param() block, so they reach az unchanged.
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# Installed, the modules are in lib/ beside the scripts; in the repo they're in ../lib.
$lib = @("$PSScriptRoot/lib", "$PSScriptRoot/../lib") | Where-Object { Test-Path "$_/AgentHost.psm1" } | Select-Object -First 1
Import-Module "$lib/AgentHost.psm1"
Import-Module "$lib/BrokerClient.psm1"

# AGENT_REAL_AZ stands in for the Azure CLI in the tests.
$realAz = if ($env:AGENT_REAL_AZ) { $env:AGENT_REAL_AZ } else { '/usr/bin/az' }

function New-PrivateFolder {
  param([string]$Path)
  foreach ($folder in @((Split-Path -Parent $Path), $Path)) {
    if (-not (Test-Path -LiteralPath $folder)) {
      New-Item -ItemType Directory -Force -Path $folder | Out-Null
      [IO.File]::SetUnixFileMode($folder, [IO.UnixFileMode]'UserRead, UserWrite, UserExecute')
    }
  }
}

try {
  $config = Read-AgentHostConfig
  $location = Get-AgentLocation -Path $PWD.Path -ProjectsRoot "$($config.home)/projects"
  $folders = "$env:HOME/.config/agent-az/$($location.Project)"

  $status = Assert-BrokerAnswer (Invoke-BrokerClient -TimeoutSeconds 8 -Request @{ op = 'grant-status'; project = $location.Project })
  if (-not $status.open) {
    Remove-Item -LiteralPath $folders -Recurse -Force -ErrorAction SilentlyContinue
    throw "the grant for $($location.Project) is closed; on the developer's side, run agent claude in the project to open one"
  }
  if (-not $status.elevated) { Remove-Item -LiteralPath "$folders/elevated" -Recurse -Force -ErrorAction SilentlyContinue }

  $response = Assert-BrokerAnswer (Invoke-BrokerClient -TimeoutSeconds 25 -Request @{
      op = 'resolve'; project = $location.Project; purpose = 'az'; kind = 'az'
    })
  # The resolve's own answer decides the folder: the elevation can end between the two requests.
  $folder = "$folders/$(if ($response.elevated) { 'elevated' } else { 'readonly' })"
  New-PrivateFolder $folder
  $env:AZURE_CONFIG_DIR = $folder

  & $realAz account show --output none *> $null
  if ($LASTEXITCODE -ne 0) {
    $principal = $response.values
    & $realAz login --service-principal --username $principal.clientId --password $principal.secret --tenant $principal.tenant --output none
    if ($LASTEXITCODE -ne 0) { throw "signing in as the project's service principal failed (az exited $LASTEXITCODE)" }
  }
} catch {
  [Console]::Error.WriteLine("az (agent): $($_.Exception.Message)")
  exit 1
}
& $realAz @args
exit $LASTEXITCODE
