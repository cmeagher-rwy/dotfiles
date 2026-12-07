Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# The agent distro's side of the broker's client socket: one JSON request line, one JSON response line.

# The client's socket, from the user name (agent-<client>); AGENT_BROKER_SOCKET points at another, for the tests.
function Get-BrokerSocket {
  [OutputType([string])]
  param()
  if ($env:AGENT_BROKER_SOCKET) { return $env:AGENT_BROKER_SOCKET }
  $client = [Environment]::UserName -replace '^agent-', ''
  "/mnt/wsl/agent-broker/$client/broker.sock"
}

function Invoke-BrokerClient {
  [OutputType([System.Collections.IDictionary])]
  param(
    [Parameter(Mandatory)][hashtable]$Request, [Parameter(Mandatory)][int]$TimeoutSeconds,
    [string]$Socket = (Get-BrokerSocket)
  )
  $failure = "the broker isn't answering at $Socket; on the developer's side, run agent status"
  $client = [System.Net.Sockets.Socket]::new([System.Net.Sockets.AddressFamily]::Unix,
    [System.Net.Sockets.SocketType]::Stream, [System.Net.Sockets.ProtocolType]::Unspecified)
  try {
    $client.SendTimeout = $TimeoutSeconds * 1000
    $client.ReceiveTimeout = $TimeoutSeconds * 1000
    try {
      if (-not $client.ConnectAsync([System.Net.Sockets.UnixDomainSocketEndPoint]::new($Socket)).Wait($TimeoutSeconds * 1000)) { throw $failure }
      $stream = [System.Net.Sockets.NetworkStream]::new($client, $false)
      $writer = [IO.StreamWriter]::new($stream)
      $writer.Write(($Request | ConvertTo-Json -Compress -Depth 10) + "`n")
      $writer.Flush()
      $line = [IO.StreamReader]::new($stream).ReadLine()
    } catch {
      throw $failure
    }
    if ($null -eq $line) { throw $failure }
    $line | ConvertFrom-Json -AsHashtable
  } finally {
    $client.Dispose()
  }
}

# The response, or a throw with the broker's own reason when it refused.
function Assert-BrokerAnswer {
  [OutputType([System.Collections.IDictionary])]
  param([Parameter(Mandatory)][System.Collections.IDictionary]$Response)
  if (-not $Response['ok']) { throw "the broker refused: $($Response['error'])" }
  $Response
}

Export-ModuleMember -Function Get-BrokerSocket, Invoke-BrokerClient, Assert-BrokerAnswer
