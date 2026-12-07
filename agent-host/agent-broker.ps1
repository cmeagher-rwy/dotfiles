#!/usr/bin/env pwsh
# The broker's service: a request socket per client folder under -SocketRoot (the folder's mode decides who reaches
# it) and a control socket only the developer reaches. Each request is one JSON line answered with one JSON line;
# Broker.psm1 decides the answers and 1Password (op.exe) supplies the values.
param(
  [string]$SocketRoot = '/mnt/wsl/agent-broker',
  [string]$ControlSocket = "$env:XDG_RUNTIME_DIR/agent-broker.sock",
  [string]$ListDir = "$env:HOME/.config/agent-broker",
  [string]$LogPath = "$env:HOME/.local/state/agent-broker/log"
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$modulePath = Join-Path $PSScriptRoot 'lib/Broker.psm1'
Import-Module $modulePath
$state = New-BrokerState -ListDir $ListDir -LogPath $LogPath
# One request at a time touches the grants; a connection that's slow to send holds no lock while it reads.
$lock = [object]::new()

# Each listener and each connection runs on a runspace from this pool. Start-ThreadJob doesn't fit: its jobs didn't
# start while the runspace starting them was blocked in a .NET call, which is where a listener waits for the next
# connection.
$pool = [runspacefactory]::CreateRunspacePool(1, 128)
$pool.Open()

# Handles one connection. Runspaces from the pool start empty, so it imports the module and builds its own resolver.
$handler = {
  param($conn, [string]$client, [bool]$control, [hashtable]$state, [object]$lock, [string]$modulePath)
  Set-StrictMode -Version Latest
  $ErrorActionPreference = 'Stop'
  try {
    Import-Module $modulePath
    $conn.ReceiveTimeout = 30000
    $stream = [System.Net.Sockets.NetworkStream]::new($conn, $false)
    $line = [IO.StreamReader]::new($stream).ReadLine()
    if ($null -eq $line) { return }
    $resolve = {
      param($Reference)
      # Under systemd op.exe isn't on PATH (it's in a Windows folder), so set-up gives its path in AGENT_BROKER_OP.
      $op = if ($env:AGENT_BROKER_OP) { $env:AGENT_BROKER_OP } else { 'op.exe' }
      $info = [System.Diagnostics.ProcessStartInfo]::new($op)
      foreach ($arg in 'read', '--no-newline', $Reference) { $info.ArgumentList.Add($arg) }
      $info.RedirectStandardOutput = $true
      $info.RedirectStandardError = $true
      $process = [System.Diagnostics.Process]::Start($info)
      $out = $process.StandardOutput.ReadToEndAsync()
      $err = $process.StandardError.ReadToEndAsync()
      if (-not $process.WaitForExit(20000)) {
        $process.Kill($true)
        throw "1Password didn't answer within 20 s"
      }
      if ($process.ExitCode -ne 0) {
        $reason = ($err.Result -split "`n" | Where-Object { $_.Trim() } | Select-Object -First 1)
        throw "op.exe exited $($process.ExitCode)$(if ($reason) { ": $reason" })"
      }
      $out.Result
    }
    $response = try {
      $request = $line | ConvertFrom-Json -AsHashtable
      if ($request -isnot [System.Collections.IDictionary]) { throw 'not an object' }
      [System.Threading.Monitor]::Enter($lock)
      try {
        Invoke-BrokerRequest -State $state -Client $client -Request $request -Resolve $resolve -Now ([datetime]::UtcNow) -Control:$control
      } finally { [System.Threading.Monitor]::Exit($lock) }
    } catch {
      [ordered]@{ ok = $false; error = 'the request should be one JSON object on one line' }
    }
    $writer = [IO.StreamWriter]::new($stream)
    $writer.Write(($response | ConvertTo-Json -Compress -Depth 10) + "`n")
    $writer.Flush()
  } finally {
    $conn.Dispose()
  }
}

# Listens on one socket and hands each connection to a runspace of its own, disposing finished ones as it goes.
$listen = {
  param([string]$path, [string]$mode, [string]$client, [bool]$control, [hashtable]$state, [object]$lock,
    [string]$modulePath, [string]$handler, $pool)
  Set-StrictMode -Version Latest
  $ErrorActionPreference = 'Stop'
  # A broker stopped by a signal leaves its socket file behind, and bind fails on an existing file.
  if (Test-Path -LiteralPath $path) { Remove-Item -LiteralPath $path -Force }
  $listener = [System.Net.Sockets.Socket]::new([System.Net.Sockets.AddressFamily]::Unix,
    [System.Net.Sockets.SocketType]::Stream, [System.Net.Sockets.ProtocolType]::Unspecified)
  $listener.Bind([System.Net.Sockets.UnixDomainSocketEndPoint]::new($path))
  [IO.File]::SetUnixFileMode($path, [IO.UnixFileMode]([Convert]::ToInt32($mode, 8)))
  $listener.Listen(16)
  $running = [System.Collections.Generic.List[object]]::new()
  while ($true) {
    $conn = $listener.Accept()
    $ps = [powershell]::Create()
    $ps.RunspacePool = $pool
    $ps.AddScript($handler).AddArgument($conn).AddArgument($client).AddArgument($control).AddArgument($state).AddArgument($lock).AddArgument($modulePath) | Out-Null
    $running.Add([pscustomobject]@{ PowerShell = $ps; Handle = $ps.BeginInvoke() })
    foreach ($done in @($running | Where-Object { $_.Handle.IsCompleted })) {
      $done.PowerShell.Dispose()
      $running.Remove($done) | Out-Null
    }
  }
}

function Start-Listener {
  param([string]$Path, [string]$Mode, [string]$Client, [bool]$Control)
  $ps = [powershell]::Create()
  $ps.RunspacePool = $pool
  $ps.AddScript($listen.ToString()) | Out-Null
  foreach ($arg in $Path, $Mode, $Client, $Control, $state, $lock, $modulePath, $handler.ToString(), $pool) { $ps.AddArgument($arg) | Out-Null }
  Write-Host "agent-broker: listening on $Path"
  [pscustomobject]@{ PowerShell = $ps; Handle = $ps.BeginInvoke() }
}

Write-Host 'agent-broker: started; grants are kept in memory, so any open before this start are closed'
$listeners = @{}
$listeners[$ControlSocket] = Start-Listener -Path $ControlSocket -Mode '600' -Client '' -Control $true
while ($true) {
  # Client folders made after start-up are picked up here, so adding a client needs no restart.
  foreach ($folder in @(Get-ChildItem -LiteralPath $SocketRoot -Directory -ErrorAction SilentlyContinue)) {
    $path = Join-Path $folder.FullName 'broker.sock'
    if (-not $listeners.ContainsKey($path)) { $listeners[$path] = Start-Listener -Path $path -Mode '666' -Client $folder.Name -Control $false }
  }
  # A listener ends only by failing (e.g. it couldn't bind); report why, and the next pass starts it again.
  foreach ($path in @($listeners.Keys)) {
    $worker = $listeners[$path]
    if ($worker.Handle.IsCompleted) {
      foreach ($problem in $worker.PowerShell.Streams.Error) { Write-Warning "agent-broker: listener on $path stopped: $problem" }
      $worker.PowerShell.Dispose()
      $listeners.Remove($path)
      if ($path -eq $ControlSocket) { $listeners[$path] = Start-Listener -Path $path -Mode '600' -Client '' -Control $true }
    }
  }
  Start-Sleep -Seconds 10
}
