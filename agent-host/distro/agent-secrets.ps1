#!/usr/bin/env pwsh
# agent-secrets run [--env-file <file>]… -- <command> [args]: runs a command with an env file's values, its
# references resolved by the broker. agent-secrets headers <server>: prints an MCP server's headers as JSON, for
# headersHelper. agent-secrets grant-status: prints open, elevated or closed. Arguments are read from $args, with no
# param() block, so --flags after -- reach the command unchanged.
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# Installed, the modules are in lib/ beside the scripts; in the repo they're in ../lib.
$lib = @("$PSScriptRoot/lib", "$PSScriptRoot/../lib") | Where-Object { Test-Path "$_/AgentHost.psm1" } | Select-Object -First 1
Import-Module "$lib/AgentHost.psm1"
Import-Module "$lib/BrokerClient.psm1"

$usage = 'usage: agent-secrets run [--env-file <file>]… -- <command> [args] | headers <server> | grant-status'
# A resolve can wait on 1Password, which the broker gives 20 s.
$resolveTimeout = 25
# headersHelper has 10 s in all, so the broker gets 8.
$headersTimeout = 8

function Get-Project {
  $config = Read-AgentHostConfig
  Get-AgentLocation -Path $PWD.Path -ProjectsRoot "$($config.home)/projects"
}

try {
  switch ("$($args[0])") {
    'run' {
      $files = [System.Collections.Generic.List[string]]::new()
      $i = 1
      while ($i -lt $args.Count -and $args[$i] -ne '--') {
        if ($args[$i] -eq '--env-file' -and $i + 1 -lt $args.Count) { $files.Add($args[$i + 1]); $i += 2 }
        else { [Console]::Error.WriteLine($usage); exit 2 }
      }
      $command = @($args | Select-Object -Skip ($i + 1))
      if ($i -ge $args.Count -or $command.Count -eq 0) { [Console]::Error.WriteLine($usage); exit 2 }

      $values = [ordered]@{}
      if ($files.Count -gt 0) {
        $location = Get-Project
        foreach ($file in $files) {
          $full = Resolve-RealPath ([IO.Path]::GetFullPath($file, $PWD.Path))
          $relative = [IO.Path]::GetRelativePath($location.ProjectPath, $full)
          if ($relative.StartsWith('..')) { throw "$file isn't in the project $($location.Project)" }
          $entries = @(Read-EnvFile -Path $full)
          $refs = @($entries | Where-Object Reference | ForEach-Object Reference | Select-Object -Unique)
          $resolved = if ($refs.Count -gt 0) {
            (Assert-BrokerAnswer (Invoke-BrokerClient -TimeoutSeconds $resolveTimeout -Request @{
                  op = 'resolve'; project = $location.Project; purpose = "run $($command[0])"; kind = 'env'; file = $relative; refs = $refs
                })).values
          } else { @{} }
          foreach ($entry in $entries) { $values[$entry.Name] = if ($entry.Reference) { $resolved[$entry.Reference] } else { $entry.Value } }
        }
      }
      foreach ($name in $values.Keys) { [Environment]::SetEnvironmentVariable($name, $values[$name]) }
      # Without the shim folders, a command shim that runs agent-secrets finds the real command, not itself.
      $shims = "$env:HOME/.local/share/agent-host/shims/"
      $env:PATH = @($env:PATH -split ':' | Where-Object { -not "$_/".StartsWith($shims) }) -join ':'
      $found = Get-Command -Name $command[0] -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
      if (-not $found) { [Console]::Error.WriteLine("agent-secrets: $($command[0]): command not found"); exit 127 }
      $rest = @($command | Select-Object -Skip 1)
      & $found.Source @rest
      exit $LASTEXITCODE
    }
    'headers' {
      if ($args.Count -ne 2) { [Console]::Error.WriteLine($usage); exit 2 }
      $location = Get-Project
      $response = Assert-BrokerAnswer (Invoke-BrokerClient -TimeoutSeconds $headersTimeout -Request @{
          op = 'resolve'; project = $location.Project; purpose = "mcp $($args[1])"; kind = 'mcp'; server = $args[1]
        })
      $response.headers | ConvertTo-Json -Compress
    }
    'grant-status' {
      $location = Get-Project
      $response = Assert-BrokerAnswer (Invoke-BrokerClient -TimeoutSeconds $headersTimeout -Request @{ op = 'grant-status'; project = $location.Project })
      if (-not $response.open) { 'closed' } elseif ($response.elevated) { 'elevated' } else { 'open' }
    }
    default { [Console]::Error.WriteLine($usage); exit 2 }
  }
} catch {
  [Console]::Error.WriteLine("agent-secrets: $($_.Exception.Message)")
  exit 1
}
