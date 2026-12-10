Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# The agent distro's scripts, run through their launchers as a client user would, against a fake broker and fakes
# for claude, az and the other tools, in a temp layout.

BeforeDiscovery {
  $script:NotLinux = -not $IsLinux
}

BeforeAll {
  Set-StrictMode -Version Latest
  $ErrorActionPreference = 'Stop'

  Import-Module "$PSScriptRoot/TestHelpers.psm1" -Force
  $script:Distro = Join-Path $PSScriptRoot '../agent-host/distro'

  # Writes an executable sh script.
  function New-Fake {
    param([string]$Path, [string]$Body)
    New-Item -ItemType Directory -Force -Path (Split-Path $Path) | Out-Null
    Set-Content -LiteralPath $Path -Value "#!/bin/sh`n$Body"
    chmod 755 $Path
  }

  # A temp layout: the developer's projects (as the agent distro binds them), a client user's home, fnm's folder,
  # the config, fakes, and a fake broker answering with -Responses.
  function New-Case {
    param([hashtable]$Responses = @{})
    $root = Join-Path $TestDrive ([guid]::NewGuid())
    $case = [pscustomobject]@{
      Root = $root
      DevHome = "$root/dev"
      Home = "$root/agent"
      Project = "$root/dev/projects/client-a/repos/repo-a"
      Fnm = "$root/fnm"
      Bin = "$root/bin"
      Log = "$root/calls.log"
      Socket = "$root/broker.sock"
      Broker = $null
    }
    New-Item -ItemType Directory -Path "$($case.Project)/src", $case.Home, "$($case.Fnm)/node-versions/v22.1.0/installation/bin",
      "$($case.Fnm)/aliases/default/bin" | Out-Null
    @{
      user = 'dev'; home = $case.DevHome; distro = 'agents'; port = 2223; fnmDir = $case.Fnm; shared = @()
      clients = @(@{ name = 'client-a'; user = 'agent-client-a'; uid = 2001; gid = 2001 })
    } | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath "$root/config.json"
    # Records each call as one line per argument, after the folder it ran in.
    New-Fake "$($case.Bin)/claude" "{ echo `"--- claude in `$(pwd)`"; for a in `"`$@`"; do echo `"`$a`"; done; } >> '$($case.Log)'
if [ `"`$1 `$2`" = 'plugin list' ]; then cat '$root/plugins.json'; fi"
    Set-Content -LiteralPath "$root/plugins.json" -Value '[]'
    $case.Broker = Start-FakeBroker -Socket $case.Socket -Responses $Responses
    $case
  }

  function Remove-Case { param($Case) if ($Case.Broker) { Stop-FakeBroker $Case.Broker } }

  # Runs a launcher from the repo as the client user would, returning its exit code and output.
  function Invoke-Distro {
    param($Case, [string]$Name, [string[]]$Arguments = @(), [string]$WorkingDirectory = $Case.Project,
      [hashtable]$Environment = @{}, [string]$Stdin = '', [int]$TimeoutSeconds = 60)
    $info = [System.Diagnostics.ProcessStartInfo]::new((Join-Path $script:Distro "bin/$Name"))
    foreach ($arg in $Arguments) { $info.ArgumentList.Add($arg) }
    $info.WorkingDirectory = $WorkingDirectory
    $info.RedirectStandardOutput = $true
    $info.RedirectStandardError = $true
    $info.RedirectStandardInput = $true
    $info.Environment['HOME'] = $Case.Home
    $info.Environment['AGENT_HOST_LIB'] = (Resolve-Path $script:Distro).Path
    $info.Environment['AGENT_HOST_CONFIG'] = "$($Case.Root)/config.json"
    $info.Environment['AGENT_BROKER_SOCKET'] = $Case.Socket
    $info.Environment['PATH'] = "$($Case.Bin):$((Resolve-Path $script:Distro).Path)/bin:$env:PATH"
    foreach ($key in $Environment.Keys) { $info.Environment[$key] = $Environment[$key] }
    $process = [System.Diagnostics.Process]::Start($info)
    $process.StandardInput.Write($Stdin)
    $process.StandardInput.Close()
    $out = $process.StandardOutput.ReadToEndAsync()
    $err = $process.StandardError.ReadToEndAsync()
    if (-not $process.WaitForExit($TimeoutSeconds * 1000)) { $process.Kill($true); throw "$Name didn't finish within $TimeoutSeconds s" }
    $process.WaitForExit()
    [pscustomobject]@{ ExitCode = $process.ExitCode; Out = $out.Result.TrimEnd("`n"); Err = $err.Result }
  }

  function Get-Calls { param($Case) if (Test-Path $Case.Log) { @(Get-Content -LiteralPath $Case.Log) } else { @() } }

  $script:ApiKey = 'op://Vault/Repo A/api key'
  $script:Token = 'op://Vault/Repo A Cloudflare/token'
}

Describe 'agent-session' -Skip:$NotLinux {
  BeforeEach { $script:Case = New-Case }
  AfterEach { Remove-Case $script:Case }

  It 'sets PATH from .nvmrc and DOCKER_HOST, and starts claude in the folder with its arguments' {
    Set-Content -LiteralPath "$($Case.Project)/.nvmrc" -Value 'v22.1.0'
    New-Fake "$($Case.Bin)/session-claude" "echo `"pwd=`$(pwd)`"; echo `"PATH=`$PATH`"; echo `"DOCKER_HOST=`$DOCKER_HOST`"; for a in `"`$@`"; do echo `"arg=`$a`"; done"
    $result = Invoke-Distro $Case 'agent-session' @("$($Case.Project)/src", '--', '--resume', "it's a test") -WorkingDirectory $Case.Home `
      -Environment @{ AGENT_CLAUDE = "$($Case.Bin)/session-claude"; XDG_RUNTIME_DIR = '/run/user/2001' }
    $result.ExitCode | Should -Be 0 -Because $result.Err
    $lines = $result.Out -split "`n"
    $lines | Should -Contain "pwd=$($Case.Project)/src"
    $lines | Should -Contain 'DOCKER_HOST=unix:///run/user/2001/docker.sock'
    $lines | Where-Object { $_ -like 'arg=*' } | Should -Be 'arg=--resume', "arg=it's a test"
    $path = (($lines | Where-Object { $_ -like 'PATH=*' }) -replace '^PATH=', '') -split ':'
    $path[0..3] | Should -Be '/usr/local/bin', "$($Case.Home)/.local/share/agent-host/shims/repo-a", "$($Case.Home)/.local/bin",
      "$($Case.Fnm)/node-versions/v22.1.0/installation/bin"
  }

  It 'reads an .nvmrc with CRLF endings, surrounding spaces and no v' {
    [IO.File]::WriteAllText("$($Case.Project)/.nvmrc", " 22.1.0 `r`n")
    New-Fake "$($Case.Bin)/session-claude" 'echo "$PATH"'
    $result = Invoke-Distro $Case 'agent-session' @($Case.Project) -Environment @{ AGENT_CLAUDE = "$($Case.Bin)/session-claude" }
    ($result.Out -split ':') | Should -Contain "$($Case.Fnm)/node-versions/v22.1.0/installation/bin"
  }

  It "falls back to fnm's default without a version file" {
    New-Fake "$($Case.Bin)/session-claude" 'echo "$PATH"'
    $result = Invoke-Distro $Case 'agent-session' @($Case.Project) -Environment @{ AGENT_CLAUDE = "$($Case.Bin)/session-claude" }
    ($result.Out -split ':') | Should -Contain "$($Case.Fnm)/aliases/default/bin"
  }

  It "exits with claude's exit code" {
    New-Fake "$($Case.Bin)/session-claude" 'exit 3'
    (Invoke-Distro $Case 'agent-session' @($Case.Project) -Environment @{ AGENT_CLAUDE = "$($Case.Bin)/session-claude" }).ExitCode | Should -Be 3
  }
}

Describe 'agent-secrets' -Skip:$NotLinux {
  AfterEach { Remove-Case $script:Case }

  It 'run passes plain values and resolved references to the command' {
    $script:Case = New-Case @{ resolve = @{ ok = $true; elevated = $false; values = @{ $script:ApiKey = 'value-of-api-key' } } }
    Set-Content -LiteralPath "$($Case.Project)/.env.local" -Value 'PLAIN=hello', "SECRET=$script:ApiKey"
    $result = Invoke-Distro $Case 'agent-secrets' @('run', '--env-file', '.env.local', '--', 'sh', '-c', 'echo ${#PLAIN} ${#SECRET}')
    $result.ExitCode | Should -Be 0 -Because $result.Err
    $result.Out | Should -Be '5 16'
    $request = $Case.Broker.Requests[0]
    $request.kind | Should -Be 'env'
    $request.file | Should -Be '.env.local'
    $request.refs | Should -Be $script:ApiKey
  }

  It 'run names the env file relative to the project from a subfolder' {
    $script:Case = New-Case @{ resolve = @{ ok = $true; elevated = $false; values = @{ $script:ApiKey = 'v' } } }
    Set-Content -LiteralPath "$($Case.Project)/.env.local" -Value "SECRET=$script:ApiKey"
    $result = Invoke-Distro $Case 'agent-secrets' @('run', '--env-file', '../.env.local', '--', 'true') -WorkingDirectory "$($Case.Project)/src"
    $result.ExitCode | Should -Be 0 -Because $result.Err
    $Case.Broker.Requests[0].file | Should -Be '.env.local'
  }

  It 'run keeps -- and flags after it' {
    $script:Case = New-Case
    $result = Invoke-Distro $Case 'agent-secrets' @('run', '--', 'sh', '-c', 'printf "%s\n" "$@"', 'sh', '--flag', '--', '--env-file')
    $result.ExitCode | Should -Be 0 -Because $result.Err
    $result.Out -split "`n" | Should -Be '--flag', '--', '--env-file'
  }

  It "run refuses and doesn't start the command when the broker refuses" {
    $script:Case = New-Case @{ resolve = @{ ok = $false; error = "not on the list for repo-a .env.local: $script:ApiKey" } }
    Set-Content -LiteralPath "$($Case.Project)/.env.local" -Value "SECRET=$script:ApiKey"
    $marker = "$($Case.Root)/ran"
    $result = Invoke-Distro $Case 'agent-secrets' @('run', '--env-file', '.env.local', '--', 'touch', $marker)
    $result.ExitCode | Should -Be 1
    $result.Err | Should -BeLike "*$script:ApiKey*"
    Test-Path $marker | Should -BeFalse
  }

  It 'run fails naming agent status when the broker is gone' {
    $script:Case = New-Case
    Set-Content -LiteralPath "$($Case.Project)/.env.local" -Value "SECRET=$script:ApiKey"
    $result = Invoke-Distro $Case 'agent-secrets' @('run', '--env-file', '.env.local', '--', 'true') -Environment @{ AGENT_BROKER_SOCKET = "$($Case.Root)/none.sock" }
    $result.ExitCode | Should -Be 1
    $result.Err | Should -BeLike '*agent status*'
  }

  It "headers fails within 8 s, naming agent status, when the broker doesn't answer" {
    $script:Case = New-Case
    $silent = [System.Net.Sockets.Socket]::new([System.Net.Sockets.AddressFamily]::Unix,
      [System.Net.Sockets.SocketType]::Stream, [System.Net.Sockets.ProtocolType]::Unspecified)
    try {
      $silent.Bind([System.Net.Sockets.UnixDomainSocketEndPoint]::new("$($Case.Root)/silent.sock"))
      $silent.Listen(4)
      # PowerShell's start-up varies with the machine's load, so it's measured here and taken off: a run that only
      # prints the usage, against one that waits on the broker.
      $timer = [System.Diagnostics.Stopwatch]::StartNew()
      Invoke-Distro $Case 'agent-secrets' @() | Out-Null
      $startUp = $timer.Elapsed.TotalSeconds
      $timer.Restart()
      $result = Invoke-Distro $Case 'agent-secrets' @('headers', 'docs') -Environment @{ AGENT_BROKER_SOCKET = "$($Case.Root)/silent.sock" }
      $timer.Stop()
      $result.ExitCode | Should -Be 1
      $result.Err | Should -BeLike '*agent status*'
      # The broker gets 8 s; the rest is room for start-up varying between the two runs, while a wait well past
      # headersHelper's 10 s still fails.
      ($timer.Elapsed.TotalSeconds - $startUp) | Should -BeLessThan 12
    } finally { $silent.Dispose() }
  }

  It "headers prints the broker's headers as JSON" {
    $script:Case = New-Case @{ resolve = @{ ok = $true; elevated = $false; headers = @{ Authorization = 'Bearer abc' } } }
    $result = Invoke-Distro $Case 'agent-secrets' @('headers', 'docs')
    $result.ExitCode | Should -Be 0 -Because $result.Err
    ($result.Out | ConvertFrom-Json).Authorization | Should -Be 'Bearer abc'
    $Case.Broker.Requests[0].server | Should -Be 'docs'
  }

  It 'grant-status prints <Expected>' -ForEach @(
    @{ Open = $false; Elevated = $false; Expected = 'closed' }
    @{ Open = $true; Elevated = $false; Expected = 'open' }
    @{ Open = $true; Elevated = $true; Expected = 'elevated' }
  ) {
    $script:Case = New-Case @{ 'grant-status' = @{ ok = $true; open = $Open; elevated = $Elevated } }
    (Invoke-Distro $Case 'agent-secrets' @('grant-status')).Out | Should -Be $Expected
  }
}

Describe 'az shim' -Skip:$NotLinux {
  BeforeAll {
    $script:Principal = @{ tenant = 't-1'; clientId = 'c-1'; secret = 's-1' }
    # A fake az: signed in once a login has written a marker into AZURE_CONFIG_DIR.
    function New-FakeAz {
      param($Case)
      New-Fake "$($Case.Bin)/real-az" "echo `"az `$* in `$AZURE_CONFIG_DIR`" >> '$($Case.Log)'
case `"`$1 `$2`" in
  'account show') [ -f `"`$AZURE_CONFIG_DIR/signed-in`" ] || exit 1 ;;
  'login --service-principal') mkdir -p `"`$AZURE_CONFIG_DIR`" && touch `"`$AZURE_CONFIG_DIR/signed-in`" ;;
  *) echo `"ran: `$*`" ;;
esac"
    }
  }
  AfterEach { Remove-Case $script:Case }

  It 'signs in once, then reuses the folder' {
    $script:Case = New-Case @{
      'grant-status' = @{ ok = $true; open = $true; elevated = $false }
      resolve = @{ ok = $true; elevated = $false; values = $script:Principal }
    }
    New-FakeAz $Case
    $first = Invoke-Distro $Case 'az' @('group', 'list') -Environment @{ AGENT_REAL_AZ = "$($Case.Bin)/real-az" }
    $first.ExitCode | Should -Be 0 -Because $first.Err
    $first.Out | Should -Be 'ran: group list'
    Invoke-Distro $Case 'az' @('group', 'list') -Environment @{ AGENT_REAL_AZ = "$($Case.Bin)/real-az" } | Out-Null
    $calls = Get-Calls $Case
    @($calls | Where-Object { $_ -like 'az login*' }).Count | Should -Be 1
    $calls | Where-Object { $_ -like 'az login*' } | Should -BeLike "*--username c-1 --password s-1 --tenant t-1 --output none in $($Case.Home)/.config/agent-az/repo-a/readonly"
  }

  It 'with a closed grant removes every folder and exits 1' {
    $script:Case = New-Case @{ 'grant-status' = @{ ok = $true; open = $false; elevated = $false } }
    New-FakeAz $Case
    New-Item -ItemType Directory -Path "$($Case.Home)/.config/agent-az/repo-a/readonly", "$($Case.Home)/.config/agent-az/repo-a/elevated" | Out-Null
    $result = Invoke-Distro $Case 'az' @('group', 'list') -Environment @{ AGENT_REAL_AZ = "$($Case.Bin)/real-az" }
    $result.ExitCode | Should -Be 1
    $result.Err | Should -BeLike '*agent claude*'
    Test-Path "$($Case.Home)/.config/agent-az/repo-a" | Should -BeFalse
    Get-Calls $Case | Should -BeNullOrEmpty
  }

  It 'deletes the elevated folder once no longer elevated' {
    $script:Case = New-Case @{
      'grant-status' = @{ ok = $true; open = $true; elevated = $false }
      resolve = @{ ok = $true; elevated = $false; values = $script:Principal }
    }
    New-FakeAz $Case
    New-Item -ItemType Directory -Path "$($Case.Home)/.config/agent-az/repo-a/elevated" | Out-Null
    (Invoke-Distro $Case 'az' @('group', 'list') -Environment @{ AGENT_REAL_AZ = "$($Case.Bin)/real-az" }).ExitCode | Should -Be 0
    Test-Path "$($Case.Home)/.config/agent-az/repo-a/elevated" | Should -BeFalse
  }

  It "uses the resolve response's elevated, not grant-status's" {
    $script:Case = New-Case @{
      'grant-status' = @{ ok = $true; open = $true; elevated = $true }
      resolve = @{ ok = $true; elevated = $false; values = $script:Principal }
    }
    New-FakeAz $Case
    Invoke-Distro $Case 'az' @('group', 'list') -Environment @{ AGENT_REAL_AZ = "$($Case.Bin)/real-az" } | Out-Null
    Get-Calls $Case | Where-Object { $_ -like 'az group list*' } | Should -BeLike '*/agent-az/repo-a/readonly'
  }
}

Describe 'storyblok shim' -Skip:$NotLinux {
  AfterEach { Remove-Case $script:Case }

  It 'sets all three variables' {
    $script:Case = New-Case @{ resolve = @{ ok = $true; elevated = $false; values = @{ login = 'agent@example.com'; token = 'tok'; region = 'eu' } } }
    New-Fake "$($Case.Bin)/real-storyblok" 'echo "$STORYBLOK_LOGIN|${#STORYBLOK_TOKEN}|$STORYBLOK_REGION|$*"'
    $result = Invoke-Distro $Case 'storyblok' @('components', 'pull') -Environment @{ AGENT_REAL_STORYBLOK = "$($Case.Bin)/real-storyblok" }
    $result.ExitCode | Should -Be 0 -Because $result.Err
    $result.Out | Should -Be 'agent@example.com|3|eu|components pull'
    $Case.Broker.Requests[0].kind | Should -Be 'storyblok'
  }
}

Describe 'agent-receive-config' -Skip:$NotLinux {
  BeforeAll {
    function New-Config {
      param([hashtable]$Mcp = @{}, [hashtable]$Commands = @{})
      @{
        settings = @{ enabledPlugins = @{ 'have@m1' = $true; 'need@m2' = $true; 'off@m1' = $false } }
        claudeMd = "# The user's own instructions`n`nA rule.`n"
        marketplaces = @(@{ Name = 'm1'; Source = 'o/r1' }, @{ Name = 'm2'; Source = 'o/r2' }, @{ Name = 'm3'; Source = $null })
        mcp = $Mcp
        commands = $Commands
      } | ConvertTo-Json -Depth 10
    }
  }
  AfterEach { Remove-Case $script:Case }

  It 'writes settings and CLAUDE.md, installs only missing plugins, and re-registers mcp servers, dropping one no longer listed' {
    $script:Case = New-Case
    New-Item -ItemType Directory -Path "$($Case.Home)/.claude/plugins" | Out-Null
    '{ "m1": { "source": { "source": "github", "repo": "o/r1" } } }' | Set-Content "$($Case.Home)/.claude/plugins/known_marketplaces.json"
    '[{ "id": "have@m1", "enabled": true }]' | Set-Content "$($Case.Root)/plugins.json"
    $mcp = @{ docs = @{ type = 'http'; url = 'https://docs.example.com/mcp'; headers = @('Authorization') }; other = @{ type = 'http'; url = 'https://other.example.com/mcp' } }
    $result = Invoke-Distro $Case 'agent-receive-config' @('-ProjectPath', $Case.Project) -WorkingDirectory $Case.Home -Stdin (New-Config -Mcp $mcp)
    $result.ExitCode | Should -Be 0 -Because $result.Err

    (Get-Content -Raw "$($Case.Home)/.claude/settings.json" | ConvertFrom-Json -AsHashtable).enabledPlugins['need@m2'] | Should -BeTrue
    Get-Content -Raw "$($Case.Home)/.claude/CLAUDE.md" | Should -BeLike '*A rule.*'
    $calls = Get-Calls $Case
    ($calls -join '|') | Should -BeLike '*plugin|marketplace|add|o/r2*'
    ($calls -join '|') | Should -Not -BeLike '*add|o/r1*'
    ($calls -join '|') | Should -BeLike '*plugin|install|need@m2|-y*'
    ($calls -join '|') | Should -Not -BeLike '*install|have@m1*'
    foreach ($name in 'docs', 'other') {
      $text = $calls -join '|'
      $text | Should -BeLike "*--- claude in $($Case.Project)|mcp|remove|--scope|local|$name|*--- claude in $($Case.Project)|mcp|add-json|--scope|local|$name|*"
    }
    $calls | Where-Object { $_ -like '{*docs.example.com*' } | ConvertFrom-Json | ForEach-Object { $_.headersHelper } | Should -Be 'agent-secrets headers docs'

    Remove-Item $Case.Log
    $mcp.Remove('other')
    Invoke-Distro $Case 'agent-receive-config' @('-ProjectPath', $Case.Project) -WorkingDirectory $Case.Home -Stdin (New-Config -Mcp $mcp) | Out-Null
    $text = (Get-Calls $Case) -join '|'
    $text | Should -BeLike '*mcp|remove|--scope|local|other*'
    $text | Should -Not -BeLike '*add-json|--scope|local|other*'
    $text | Should -BeLike '*add-json|--scope|local|docs*'
  }

  It 'logs a failed install and still exits 0' {
    $script:Case = New-Case
    New-Fake "$($Case.Bin)/claude" "if [ `"`$1 `$2`" = 'plugin list' ]; then echo '[]'; exit 0; fi; echo 'network down' >&2; exit 1"
    $result = Invoke-Distro $Case 'agent-receive-config' @('-ProjectPath', $Case.Project) -WorkingDirectory $Case.Home -Stdin (New-Config)
    $result.ExitCode | Should -Be 0
    ($result.Out + $result.Err) | Should -BeLike '*failed*need@m2*'
  }

  It "replaces a project's command shims, dropping one no longer listed, and names the commands in CLAUDE.md" {
    $script:Case = New-Case
    $shims = "$($Case.Home)/.local/share/agent-host/shims/repo-a"
    Invoke-Distro $Case 'agent-receive-config' @('-ProjectPath', $Case.Project) -WorkingDirectory $Case.Home `
      -Stdin (New-Config -Commands @{ wrangler = @('.env.cloudflare'); old = @('.env.local') }) | Out-Null
    Test-Path "$shims/old" | Should -BeTrue
    $result = Invoke-Distro $Case 'agent-receive-config' @('-ProjectPath', $Case.Project) -WorkingDirectory $Case.Home `
      -Stdin (New-Config -Commands @{ wrangler = @('.env.cloudflare') })
    $result.ExitCode | Should -Be 0 -Because $result.Err
    Test-Path "$shims/old" | Should -BeFalse
    stat -c %a "$shims/wrangler" | Should -Be '755'
    $claudeMd = Get-Content -Raw "$($Case.Home)/.claude/CLAUDE.md"
    $claudeMd | Should -Match ([regex]::Escape('`wrangler`'))
    $claudeMd | Should -BeLike '*agent-secrets run --env-file .env.cloudflare*'
  }
}

Describe 'command shims' -Skip:$NotLinux {
  BeforeAll {
    # Writes the project's shims through agent-receive-config, as agent claude does.
    function Set-Shims {
      param($Case, [hashtable]$Commands)
      $config = @{ settings = @{}; claudeMd = ''; marketplaces = @(); mcp = @{}; commands = $Commands } | ConvertTo-Json -Depth 5
      $result = Invoke-Distro $Case 'agent-receive-config' @('-ProjectPath', $Case.Project) -WorkingDirectory $Case.Home -Stdin $config
      $result.ExitCode | Should -Be 0 -Because $result.Err
    }

    # Runs a shim itself, with a session's PATH (shims first, then the launchers, then $Tools), from a project subfolder.
    function Invoke-Shim {
      param($Case, [string]$Name, [string[]]$Arguments = @(), [string]$Tools = '')
      $shims = "$($Case.Home)/.local/share/agent-host/shims/repo-a"
      $info = [System.Diagnostics.ProcessStartInfo]::new("$shims/$Name")
      foreach ($arg in $Arguments) { $info.ArgumentList.Add($arg) }
      $info.WorkingDirectory = "$($Case.Project)/src"
      $info.RedirectStandardOutput = $true
      $info.RedirectStandardError = $true
      $environment = @{
        HOME = $Case.Home; AGENT_HOST_LIB = (Resolve-Path $script:Distro).Path; AGENT_HOST_CONFIG = "$($Case.Root)/config.json"
        AGENT_BROKER_SOCKET = $Case.Socket; PATH = "${shims}:$((Resolve-Path $script:Distro).Path)/bin:${Tools}:/usr/bin:/bin"
      }
      foreach ($key in $environment.Keys) { $info.Environment[$key] = $environment[$key] }
      $process = [System.Diagnostics.Process]::Start($info)
      $out = $process.StandardOutput.ReadToEndAsync()
      $err = $process.StandardError.ReadToEndAsync()
      if (-not $process.WaitForExit(60000)) { $process.Kill($true); throw "the $Name shim didn't finish within 60 s" }
      $process.WaitForExit()
      [pscustomobject]@{ ExitCode = $process.ExitCode; Out = $out.Result.TrimEnd("`n"); Err = $err.Result }
    }
  }
  BeforeEach {
    $script:Case = New-Case @{ resolve = @{ ok = $true; elevated = $false; values = @{ $script:Token = 'cf-token' } } }
    Set-Content -LiteralPath "$($Case.Project)/.env.cloudflare" -Value "CLOUDFLARE_API_TOKEN=$script:Token"
  }
  AfterEach { Remove-Case $script:Case }

  It "runs the real command once, with its env file's resolved values" {
    Set-Shims $Case @{ wrangler = @('.env.cloudflare') }
    New-Fake "$($Case.Root)/tools/wrangler" "echo `"wrangler `${#CLOUDFLARE_API_TOKEN} `$*`" >> '$($Case.Log)'"
    $result = Invoke-Shim $Case 'wrangler' @('deploy', '--env', 'prod') -Tools "$($Case.Root)/tools"
    $result.ExitCode | Should -Be 0 -Because $result.Err
    Get-Calls $Case | Should -Be 'wrangler 8 deploy --env prod'
    $Case.Broker.Requests[0].file | Should -Be '.env.cloudflare'
  }

  It "fails naming a command that isn't installed" {
    Set-Shims $Case @{ nosuchtool = @('.env.cloudflare') }
    $result = Invoke-Shim $Case 'nosuchtool'
    $result.ExitCode | Should -Be 127
    $result.Err | Should -BeLike '*nosuchtool*'
  }
}
