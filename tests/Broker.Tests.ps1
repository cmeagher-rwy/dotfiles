Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

BeforeAll {
  Set-StrictMode -Version Latest
  $ErrorActionPreference = 'Stop'

  Get-Module Broker, AgentHost | Remove-Module -Force
  Import-Module "$PSScriptRoot/../agent-host/lib/Broker.psm1" -Force
  Import-Module "$PSScriptRoot/TestHelpers.psm1" -Force
  $script:Fixtures = Join-Path $PSScriptRoot 'fixtures/agent-host'
  $script:Start = [datetime]::new(2026, 12, 7, 9, 0, 0, [DateTimeKind]::Utc)

  # A broker state over the fixture lists, with a fake resolver that records each reference it's asked for.
  function New-Case {
    $logPath = Join-Path $TestDrive "$([guid]::NewGuid())/log"
    $calls = [System.Collections.Generic.List[string]]::new()
    [pscustomobject]@{
      State = New-BrokerState -ListDir (Join-Path $script:Fixtures 'agent-broker') -LogPath $logPath
      Calls = $calls
      Resolve = { param($Reference) $calls.Add($Reference); "value-of:$Reference" }.GetNewClosure()
      LogPath = $logPath
    }
  }

  function Invoke-Client {
    param($Case, [hashtable]$Request, [datetime]$Now = $script:Start, [string]$Client = 'client-a')
    Invoke-BrokerRequest -State $Case.State -Client $Client -Request $Request -Resolve $Case.Resolve -Now $Now
  }

  function Invoke-Control {
    param($Case, [hashtable]$Request, [datetime]$Now = $script:Start)
    Invoke-BrokerRequest -State $Case.State -Client '' -Request $Request -Resolve $Case.Resolve -Now $Now -Control
  }

  function Open-Grant {
    param($Case, [string]$Duration = '8h', [string]$Project = 'repo-a')
    $response = Invoke-Control $Case @{ op = 'open'; client = 'client-a'; project = $Project; duration = $Duration }
    $response.ok | Should -BeTrue
    $Case.Calls.Clear()
  }

  $script:EnvRequest = @{
    op = 'resolve'; project = 'repo-a'; purpose = 'dev server'; kind = 'env'; file = '.env.local'
    refs = @('op://Vault/Repo A/api key', 'op://Vault/Repo A/preview token')
  }
}

Describe 'Invoke-BrokerRequest' {
  It 'refuses resolve with no open grant, saying how to open one' {
    $case = New-Case
    $response = Invoke-Client $case $script:EnvRequest
    $response.ok | Should -BeFalse
    $response.error | Should -BeLike '*agent claude*'
    $case.Calls | Should -BeNullOrEmpty
  }

  It 'resolves env references on that file''s list' {
    $case = New-Case
    Open-Grant $case
    $response = Invoke-Client $case $script:EnvRequest
    $response.ok | Should -BeTrue
    $response.elevated | Should -BeFalse
    $response.values['op://Vault/Repo A/api key'] | Should -Be 'value-of:op://Vault/Repo A/api key'
    $response.values['op://Vault/Repo A/preview token'] | Should -Be 'value-of:op://Vault/Repo A/preview token'
  }

  It 'refuses the whole request when <Case>, naming it, without resolving anything' -ForEach @(
    @{ Case = 'one reference isn''t on the list'; File = '.env.local'; Named = 'op://Vault/Somewhere Else/key'
      Refs = @('op://Vault/Repo A/api key', 'op://Vault/Somewhere Else/key') }
    @{ Case = 'a reference is on another file''s list'; File = '.env.local'; Named = 'op://Vault/Repo A/test key'
      Refs = @('op://Vault/Repo A/test key') }
    @{ Case = 'the file isn''t on the list'; File = '.env.other'; Named = '.env.other'
      Refs = @('op://Vault/Repo A/api key') }
  ) {
    $case = New-Case
    Open-Grant $case
    $request = $script:EnvRequest.Clone()
    $request.file = $File
    $request.refs = $Refs
    $response = Invoke-Client $case $request
    $response.ok | Should -BeFalse
    $response.error | Should -BeLike "*$Named*"
    $case.Calls | Should -BeNullOrEmpty
  }

  It 'resolves az and storyblok from the list without the caller naming references' {
    $case = New-Case
    Open-Grant $case
    $az = Invoke-Client $case @{ op = 'resolve'; project = 'repo-a'; purpose = 'az'; kind = 'az' }
    $az.values.secret | Should -Be 'value-of:op://Vault/Repo A Azure reader/secret'
    $az.values.tenant | Should -Be 'value-of:op://Vault/Repo A Azure reader/tenant'
    $storyblok = Invoke-Client $case @{ op = 'resolve'; project = 'repo-a'; purpose = 'storyblok'; kind = 'storyblok' }
    $storyblok.values.token | Should -Be 'value-of:op://Vault/Repo A Storyblok/token'
    $storyblok.values.login | Should -Be 'agent@example.com'
    $storyblok.values.region | Should -Be 'eu'
  }

  It 'uses elevated entries only while elevated, and reports elevated in the response' {
    $case = New-Case
    Open-Grant $case
    $adminKey = $script:EnvRequest.Clone()
    $adminKey.refs = @('op://Vault/Repo A/admin key')
    (Invoke-Client $case $adminKey).ok | Should -BeFalse

    (Invoke-Control $case @{ op = 'elevate'; client = 'client-a'; project = 'repo-a'; duration = '30m' }).ok | Should -BeTrue
    $during = Invoke-Client $case @{ op = 'resolve'; project = 'repo-a'; purpose = 'az'; kind = 'az' } -Now $script:Start.AddMinutes(10)
    $during.elevated | Should -BeTrue
    $during.values.secret | Should -Be 'value-of:op://Vault/Repo A Azure writer/secret'
    (Invoke-Client $case $adminKey -Now $script:Start.AddMinutes(10)).ok | Should -BeTrue
    (Invoke-Client $case @{ op = 'grant-status'; project = 'repo-a' } -Now $script:Start.AddMinutes(10)).elevated | Should -BeTrue

    $after = Invoke-Client $case @{ op = 'resolve'; project = 'repo-a'; purpose = 'az'; kind = 'az' } -Now $script:Start.AddMinutes(31)
    $after.elevated | Should -BeFalse
    $after.values.secret | Should -Be 'value-of:op://Vault/Repo A Azure reader/secret'
  }

  It 'closes a grant after its duration' {
    $case = New-Case
    Open-Grant $case -Duration '2h'
    (Invoke-Client $case @{ op = 'grant-status'; project = 'repo-a' } -Now $script:Start.AddMinutes(119)).open | Should -BeTrue
    $status = Invoke-Client $case @{ op = 'grant-status'; project = 'repo-a' } -Now $script:Start.AddMinutes(121)
    $status.open | Should -BeFalse
    $status.elevated | Should -BeFalse
    (Invoke-Client $case $script:EnvRequest -Now $script:Start.AddMinutes(121)).ok | Should -BeFalse
  }

  It 'closes grants on revoke, for a project or a whole client' {
    $case = New-Case
    Open-Grant $case -Project 'repo-a'
    Open-Grant $case -Project 'repo-b'
    (Invoke-Control $case @{ op = 'revoke'; client = 'client-a'; project = 'repo-a' }).closed | Should -Be 'repo-a'
    (Invoke-Client $case @{ op = 'grant-status'; project = 'repo-b' }).open | Should -BeTrue
    (Invoke-Control $case @{ op = 'revoke'; client = 'client-a' }).closed | Should -Be 'repo-b'
    (Invoke-Control $case @{ op = 'grants' }).grants | Should -BeNullOrEmpty
  }

  It 'refuses elevate without an open grant' {
    $case = New-Case
    $response = Invoke-Control $case @{ op = 'elevate'; client = 'client-a'; project = 'repo-a'; duration = '30m' }
    $response.ok | Should -BeFalse
    $response.error | Should -BeLike '*agent claude*'
  }

  It 'open resolves a reference first, and opens nothing when 1Password refuses' {
    $case = New-Case
    $case.Resolve = { param($Reference) throw '1Password didn''t answer within 20 s' }
    $response = Invoke-Control $case @{ op = 'open'; client = 'client-a'; project = 'repo-a'; duration = '8h' }
    $response.ok | Should -BeFalse
    $response.error | Should -BeLike '*1Password didn''t answer within 20 s*'
    (Invoke-Control $case @{ op = 'grants' }).grants | Should -BeNullOrEmpty
  }

  It 'lists open grants with their expiry' {
    $case = New-Case
    Open-Grant $case -Duration '8h'
    $grant = @((Invoke-Control $case @{ op = 'grants' }).grants)
    $grant.Count | Should -Be 1
    $grant[0].client | Should -Be 'client-a'
    $grant[0].project | Should -Be 'repo-a'
    [datetime]::Parse($grant[0].expires).ToUniversalTime() | Should -Be $script:Start.AddHours(8)
  }

  It 'mcp keeps the header prefix' {
    $case = New-Case
    Open-Grant $case
    $response = Invoke-Client $case @{ op = 'resolve'; project = 'repo-a'; purpose = 'mcp'; kind = 'mcp'; server = 'docs' }
    $response.headers.Authorization | Should -Be 'Bearer value-of:op://Vault/Item/token'
  }

  It 'kinds names kinds and files, never references' {
    $case = New-Case
    $response = Invoke-Control $case @{ op = 'kinds'; client = 'client-a'; project = 'repo-a' }
    $response.kinds | Should -Be 'env .env.local (2)', 'env .env.test (1)', 'env .env.cloudflare (1)', 'az', 'storyblok', 'mcp docs'
    ($response | ConvertTo-Json -Depth 5) | Should -Not -Match 'op://'
  }

  It 'refuses control requests on a client socket' {
    $case = New-Case
    $response = Invoke-Client $case @{ op = 'open'; client = 'client-a'; project = 'repo-a'; duration = '8h' }
    $response.ok | Should -BeFalse
    $case.Calls | Should -BeNullOrEmpty
  }

  It 'refuses a project not in the client''s list' {
    $case = New-Case
    $response = Invoke-Control $case @{ op = 'open'; client = 'client-a'; project = 'repo-z'; duration = '8h' }
    $response.ok | Should -BeFalse
    $response.error | Should -BeLike '*repo-z*'
  }

  It 'logs references and outcome, never values' {
    $case = New-Case
    Open-Grant $case
    Invoke-Client $case $script:EnvRequest | Out-Null
    $bad = $script:EnvRequest.Clone()
    $bad.refs = @('op://Vault/Somewhere Else/key')
    Invoke-Client $case $bad | Out-Null
    $log = Get-Content -LiteralPath $case.LogPath
    $log | Should -Not -Match 'value-of:'
    $log -match 'op://Vault/Repo A/api key' -match 'allowed' | Should -Not -BeNullOrEmpty
    $log -match 'op://Vault/Somewhere Else/key' -match 'refused' | Should -Not -BeNullOrEmpty
    (Invoke-Control $case @{ op = 'log'; client = 'client-a'; lines = 50 }).lines | Should -Be $log
  }

  It 'strips control characters from what the caller sends' {
    $case = New-Case
    Open-Grant $case
    $request = $script:EnvRequest.Clone()
    $request.purpose = "a`e[31mb`nc"
    Invoke-Client $case $request | Out-Null
    $log = @(Get-Content -LiteralPath $case.LogPath)
    $log[-1] | Should -BeLike '*a?`[31mb?c*'
    $log[-1] | Should -Not -Match "`e"
  }
}

Describe 'Start-FakeBroker' {
  It 'answers by op and records the requests' -Skip:(-not $IsLinux) {
    $socket = Join-Path $TestDrive 'fake.sock'
    $broker = Start-FakeBroker -Socket $socket -Responses @{ 'grant-status' = @{ ok = $true; open = $true; elevated = $false } }
    try {
      (Invoke-SocketLine -Socket $socket -Line '{"op":"grant-status","project":"repo-a"}' | ConvertFrom-Json).open | Should -BeTrue
      (Invoke-SocketLine -Socket $socket -Line '{"op":"resolve"}' | ConvertFrom-Json).ok | Should -BeFalse
      $broker.Requests.op | Should -Be 'grant-status', 'resolve'
    } finally { Stop-FakeBroker $broker }
  }
}

Describe 'broker sockets' -Skip:(-not $IsLinux) {
  BeforeAll {
    $script:Root = Join-Path $TestDrive 'sockets'
    $script:Control = Join-Path $TestDrive 'control.sock'
    $bin = Join-Path $TestDrive 'bin'
    New-Item -ItemType Directory -Path (Join-Path $script:Root 'client-a'), $bin | Out-Null
    # A stale socket file from a broker stopped by a signal, which start-up replaces.
    New-Item -ItemType File -Path (Join-Path $script:Root 'client-a/broker.sock') | Out-Null
    # A fake op that answers "read --no-newline <ref>" with a made-up value, given through AGENT_BROKER_OP (as under
    # systemd op.exe isn't on PATH); and a second fake op.exe first on PATH, so the developer's real op.exe is never
    # reached and an answer from it shows the variable was ignored.
    Set-Content -LiteralPath (Join-Path $bin 'fake-op') -Value "#!/bin/sh`nprintf 'fake:%s' `"`$3`""
    Set-Content -LiteralPath (Join-Path $bin 'op.exe') -Value "#!/bin/sh`nprintf 'from-path:%s' `"`$3`""
    chmod 755 (Join-Path $bin 'fake-op') (Join-Path $bin 'op.exe')

    $info = [System.Diagnostics.ProcessStartInfo]::new('pwsh')
    foreach ($arg in '-NoProfile', '-File', "$PSScriptRoot/../agent-host/agent-broker.ps1",
      '-SocketRoot', $script:Root, '-ControlSocket', $script:Control,
      '-ListDir', (Join-Path $script:Fixtures 'agent-broker'), '-LogPath', (Join-Path $TestDrive 'log')) {
      $info.ArgumentList.Add($arg)
    }
    $info.Environment['AGENT_BROKER_OP'] = Join-Path $bin 'fake-op'
    $info.Environment['PATH'] = "${bin}:$env:PATH"
    $info.RedirectStandardOutput = $true
    $info.RedirectStandardError = $true
    $script:Broker = [System.Diagnostics.Process]::Start($info)

    $clientSocket = Join-Path $script:Root 'client-a/broker.sock'
    $deadline = [datetime]::UtcNow.AddSeconds(20)
    while ([datetime]::UtcNow -lt $deadline -and
      -not ((Test-Path $script:Control) -and "$(stat -c %F $clientSocket 2>$null)" -eq 'socket')) {
      Start-Sleep -Milliseconds 200
    }
  }

  AfterAll {
    if (-not $script:Broker.HasExited) { $script:Broker.Kill($true) }
    $script:Broker.WaitForExit(5000) | Out-Null
  }

  It 'opens a grant over the control socket and resolves over the client''s socket, replacing a stale socket file' {
    $open = Invoke-SocketLine -Socket $script:Control -Line '{"op":"open","client":"client-a","project":"repo-a","duration":"8h"}' -TimeoutSeconds 10 |
      ConvertFrom-Json
    $open.ok | Should -BeTrue
    $request = @{ op = 'resolve'; project = 'repo-a'; purpose = 'test'; kind = 'env'; file = '.env.local'; refs = @('op://Vault/Repo A/api key') }
    $response = Invoke-SocketLine -Socket (Join-Path $script:Root 'client-a/broker.sock') -Line ($request | ConvertTo-Json -Compress) -TimeoutSeconds 10 |
      ConvertFrom-Json -AsHashtable
    $response.values['op://Vault/Repo A/api key'] | Should -Be 'fake:op://Vault/Repo A/api key'
  }

  It 'makes the control socket 600 and a client socket 666' {
    stat -c %a $script:Control | Should -Be '600'
    stat -c %a (Join-Path $script:Root 'client-a/broker.sock') | Should -Be '666'
  }

  It 'serves a client folder created after start-up within 15 s' {
    New-Item -ItemType Directory -Path (Join-Path $script:Root 'client-b') | Out-Null
    $socket = Join-Path $script:Root 'client-b/broker.sock'
    $deadline = [datetime]::UtcNow.AddSeconds(15)
    while ([datetime]::UtcNow -lt $deadline -and -not (Test-Path $socket)) { Start-Sleep -Milliseconds 250 }
    $response = Invoke-SocketLine -Socket $socket -Line '{"op":"grant-status","project":"repo-a"}' | ConvertFrom-Json
    # client-b has no list in the fixtures, so the broker refuses, which shows it's serving that socket.
    $response.ok | Should -BeFalse
    $response.error | Should -BeLike '*client-b*'
  }

  It 'answers another client while a connection sends nothing' {
    $silent = [System.Net.Sockets.Socket]::new([System.Net.Sockets.AddressFamily]::Unix,
      [System.Net.Sockets.SocketType]::Stream, [System.Net.Sockets.ProtocolType]::Unspecified)
    try {
      $silent.Connect([System.Net.Sockets.UnixDomainSocketEndPoint]::new((Join-Path $script:Root 'client-a/broker.sock')))
      $timer = [System.Diagnostics.Stopwatch]::StartNew()
      $response = Invoke-SocketLine -Socket (Join-Path $script:Root 'client-a/broker.sock') -Line '{"op":"grant-status","project":"repo-a"}' -TimeoutSeconds 2 |
        ConvertFrom-Json
      $timer.Elapsed.TotalSeconds | Should -BeLessThan 2
      $response.ok | Should -BeTrue
    } finally { $silent.Dispose() }
  }
}
