#!/usr/bin/env pwsh
# The storyblok shim: runs the Storyblok CLI with the project's login, token and region in its environment, which
# the CLI uses only when all three are set. Arguments are read from $args, with no param() block, so they reach the
# CLI unchanged.
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# Installed, the modules are in lib/ beside the scripts; in the repo they're in ../lib.
$lib = @("$PSScriptRoot/lib", "$PSScriptRoot/../lib") | Where-Object { Test-Path "$_/AgentHost.psm1" } | Select-Object -First 1
Import-Module "$lib/AgentHost.psm1"
Import-Module "$lib/BrokerClient.psm1"

try {
  $config = Read-AgentHostConfig
  $location = Get-AgentLocation -Path $PWD.Path -ProjectsRoot "$($config.home)/projects"
  $response = Assert-BrokerAnswer (Invoke-BrokerClient -TimeoutSeconds 25 -Request @{
      op = 'resolve'; project = $location.Project; purpose = 'storyblok'; kind = 'storyblok'
    })
} catch {
  [Console]::Error.WriteLine("storyblok (agent): $($_.Exception.Message)")
  exit 1
}
$env:STORYBLOK_LOGIN = $response.values.login
$env:STORYBLOK_TOKEN = $response.values.token
$env:STORYBLOK_REGION = $response.values.region
# AGENT_REAL_STORYBLOK stands in for the CLI in the tests; a project's own copy comes first through npx.
$real = @($(if ($env:AGENT_REAL_STORYBLOK) { $env:AGENT_REAL_STORYBLOK } else { 'npx storyblok' }) -split ' ')
$prefix = @($real | Select-Object -Skip 1)
& $real[0] @prefix @args
exit $LASTEXITCODE
