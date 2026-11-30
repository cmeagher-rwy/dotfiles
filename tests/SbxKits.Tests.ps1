Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# The sbx kits' scripts run inside a sandbox's Debian; these tests run them with the host's bash and jq.

BeforeDiscovery {
  $script:NoBashOrJq = -not ((Get-Command bash -ErrorAction SilentlyContinue) -and (Get-Command jq -ErrorAction SilentlyContinue))
  # util-linux's script gives the status script a pty of its own, so it never writes to the terminal running the tests.
  $script:NoPty = $script:NoBashOrJq -or -not (Get-Command script -ErrorAction SilentlyContinue) -or -not "$(script --version 2>$null)".Contains('util-linux')
}

BeforeAll {
  Set-StrictMode -Version Latest
  $ErrorActionPreference = 'Stop'

  $script:KitsDir = Join-Path $PSScriptRoot '../sbx/kits'
  $script:Fixtures = Join-Path $PSScriptRoot 'fixtures/sbx/claude-user-config'

  # Runs a kit script with bash and returns its output lines; throws on a non-zero exit.
  function Invoke-KitScript {
    param([string]$Name, [string[]]$Arguments, [string[]]$Environment = @(), [string]$Kit = 'claude-user-config')
    $output = & env @Environment bash (Join-Path $script:KitsDir $Kit $Name) @Arguments 2>&1
    if ($LASTEXITCODE -ne 0) { throw "$Name exited $LASTEXITCODE`: $($output -join "`n")" }
    $output | ForEach-Object { "$_" }
  }

  # A sandbox's ~/.claude as sbx writes it, and the host's config as a recipe mounts it.
  function New-MergeCase {
    param([switch]$EmptySource)
    $root = Join-Path $TestDrive ([guid]::NewGuid())
    $dst = Join-Path $root 'dst'
    $src = Join-Path $root 'src'
    New-Item -ItemType Directory -Path $dst, $src | Out-Null
    Copy-Item (Join-Path $script:Fixtures 'sbx/*') $dst
    if (-not $EmptySource) { Copy-Item (Join-Path $script:Fixtures 'host/*') $src -Recurse }
    [pscustomobject]@{ Src = $src; Dst = $dst }
  }

  function Invoke-Merge {
    param($Case, [string]$AllowBypass = 'false')
    Invoke-KitScript 'merge-claude-config.sh' @($Case.Src, $Case.Dst, $AllowBypass)
  }

  function Read-Settings { param($Case) Get-Content -Raw (Join-Path $Case.Dst 'settings.json') | ConvertFrom-Json -AsHashtable }

  function Get-HookCommand {
    param($Settings, [string]$EventName)
    @($Settings.hooks[$EventName] | ForEach-Object { $_.hooks } | ForEach-Object { $_.command })
  }
}

Describe 'claude-user-config merge' -Skip:$NoBashOrJq {
  It "user settings win over sbx's" {
    $case = New-MergeCase
    Invoke-Merge $case | Out-Null
    (Read-Settings $case).permissions.defaultMode | Should -Be 'auto'
  }

  It "sbx hooks are kept and user hooks added" {
    $case = New-MergeCase
    Invoke-Merge $case | Out-Null
    $settings = Read-Settings $case
    Get-HookCommand $settings 'Stop' | Should -Contain '/usr/local/bin/sbx-claude-hook claude'
    Get-HookCommand $settings 'SessionStart' | Should -Contain "bash '/home/user/.claude/hooks/herdr-agent-state.sh' session"
  }

  It 'hooks that only run on Windows are left out, and each is logged' {
    $case = New-MergeCase
    $settings = Get-Content -Raw (Join-Path $case.Src 'settings.json') | ConvertFrom-Json -AsHashtable
    $settings.hooks.SessionStart += @(
      @{ hooks = @(
        @{ type = 'command'; command = 'powershell -NoProfile -File "C:\Users\user\.claude\hooks\state.ps1" session' },
        @{ type = 'command'; command = 'CMD.EXE /c echo hi' },
        @{ type = 'command'; command = 'node D:/tools/hook.js' },
        @{ type = 'command'; command = 'pwsh -File /home/user/.claude/hooks/state.ps1' }
      ) }
    )
    $settings | ConvertTo-Json -Depth 20 | Set-Content (Join-Path $case.Src 'settings.json')

    $output = Invoke-Merge $case
    $commands = Get-HookCommand (Read-Settings $case) 'SessionStart'
    $commands | Should -Contain "bash '/home/user/.claude/hooks/herdr-agent-state.sh' session"
    $commands | Should -Contain 'pwsh -File /home/user/.claude/hooks/state.ps1'
    $commands | Where-Object { $_ -match 'powershell|CMD\.EXE|D:/' } | Should -BeNullOrEmpty
    @($output | Where-Object { $_ -match '^left out SessionStart hook' }).Count | Should -Be 3
  }

  It 'bypass is disabled by default, and left alone when allowed' {
    $case = New-MergeCase
    Invoke-Merge $case | Out-Null
    (Read-Settings $case).permissions.disableBypassPermissionsMode | Should -Be 'disable'

    $allowed = New-MergeCase
    Invoke-Merge $allowed -AllowBypass 'true' | Out-Null
    (Read-Settings $allowed).permissions.ContainsKey('disableBypassPermissionsMode') | Should -BeFalse
  }

  It 'Claude Code clones plugins over HTTPS, keeping the user''s env' {
    $case = New-MergeCase
    Invoke-Merge $case | Out-Null
    $env = (Read-Settings $case).env
    $env.CLAUDE_CODE_PLUGIN_PREFER_HTTPS | Should -Be '1'
    $env.CLAUDE_CODE_PLUGIN_DIRS | Should -Be '/home/user/dotfiles/claude/.claude/local-plugins'
  }

  It 'the overlay is merged last' {
    $case = New-MergeCase
    Invoke-Merge $case | Out-Null
    $settings = Read-Settings $case
    $settings.enabledPlugins['context7@anthropic-plugin-directory'] | Should -BeFalse
    $settings.enabledPlugins['superpowers@claude-plugins-official'] | Should -BeTrue
  }

  It "null and empty user values don't wipe sbx's" {
    $case = New-MergeCase
    Remove-Item (Join-Path $case.Src 'settings.sandbox.json')
    Set-Content -Path (Join-Path $case.Src 'settings.json') -Value '{ "hooks": {}, "statusLine": null, "permissions": { "defaultMode": null } }'
    Invoke-Merge $case -AllowBypass 'true' | Out-Null
    $settings = Read-Settings $case
    Get-HookCommand $settings 'Stop' | Should -Be @('/usr/local/bin/sbx-claude-hook claude')
    $settings.statusLine.command | Should -Be '/usr/local/bin/sbx-claude-hook claude-status'
    $settings.permissions.defaultMode | Should -Be 'bypassPermissions'
  }

  It "with bypass off, a bypassPermissions default is dropped, so Claude Code's own default applies" {
    # sbx's settings start in bypassPermissions; a user with no defaultMode of their own would otherwise keep it.
    $case = New-MergeCase
    Remove-Item (Join-Path $case.Src 'settings.sandbox.json')
    Set-Content -Path (Join-Path $case.Src 'settings.json') -Value '{}'
    $output = Invoke-Merge $case
    (Read-Settings $case).permissions.ContainsKey('defaultMode') | Should -BeFalse
    $output | Should -Contain 'dropped defaultMode bypassPermissions, as bypass mode is off'
  }

  It "credentials in the user's settings are left out and logged by name, and the overlay can add them back" {
    $case = New-MergeCase
    $settings = Get-Content -Raw (Join-Path $case.Src 'settings.json') | ConvertFrom-Json -AsHashtable
    $settings.env.GITHUB_TOKEN = 'secret-1'
    $settings.env.MY_API_KEY = 'secret-2'
    $settings.env.DB_PASSWORD = 'secret-3'
    $settings.apiKeyHelper = '/usr/local/bin/get-key'
    $settings | ConvertTo-Json -Depth 20 | Set-Content (Join-Path $case.Src 'settings.json')
    $overlay = Get-Content -Raw (Join-Path $case.Src 'settings.sandbox.json') | ConvertFrom-Json -AsHashtable
    $overlay.env = @{ MY_API_KEY = 'stand-in' }
    $overlay | ConvertTo-Json -Depth 20 | Set-Content (Join-Path $case.Src 'settings.sandbox.json')

    $output = Invoke-Merge $case
    $merged = Read-Settings $case
    $merged.env.ContainsKey('GITHUB_TOKEN') | Should -BeFalse
    $merged.env.ContainsKey('DB_PASSWORD') | Should -BeFalse
    $merged.env.MY_API_KEY | Should -Be 'stand-in'
    $merged.ContainsKey('apiKeyHelper') | Should -BeFalse
    $merged.env.CLAUDE_CODE_PLUGIN_DIRS | Should -Be '/home/user/dotfiles/claude/.claude/local-plugins'
    $output | Should -Contain 'left out env.GITHUB_TOKEN (may hold a credential)'
    $output | Should -Contain 'left out apiKeyHelper (may hold a credential)'
    ($output -join "`n") | Should -Not -Match 'secret-'
  }

  It "CLAUDE.md is sbx's then the user's then the overlay" {
    $case = New-MergeCase
    Invoke-Merge $case | Out-Null
    $text = Get-Content -Raw (Join-Path $case.Dst 'CLAUDE.md')
    $parts = '<!-- sbx:guidance end -->', "# The user's own instructions", "The user's own rule", "The user's sandbox-only rule"
    $positions = $parts | ForEach-Object { $text.IndexOf($_) }
    $positions | Should -Not -Contain -1
    $positions | Should -Be ($positions | Sort-Object)
    foreach ($part in $parts) { ([regex]::Matches($text, [regex]::Escape($part))).Count | Should -Be 1 -Because $part }
  }

  It 're-running is idempotent' {
    $case = New-MergeCase
    Invoke-Merge $case | Out-Null
    $first = 'settings.json', 'CLAUDE.md' | ForEach-Object { Get-Content -Raw (Join-Path $case.Dst $_) }
    Invoke-Merge $case | Out-Null
    $second = 'settings.json', 'CLAUDE.md' | ForEach-Object { Get-Content -Raw (Join-Path $case.Dst $_) }
    $second | Should -Be $first
  }

  It 'missing inputs are skipped' {
    $case = New-MergeCase -EmptySource
    $output = Invoke-Merge $case
    $output | Where-Object { $_ -match '^skipped ' } | Should -Not -BeNullOrEmpty

    $settings = Read-Settings $case
    $settings.permissions.Remove('disableBypassPermissionsMode')
    $settings.Remove('env')
    $expected = Get-Content -Raw (Join-Path $script:Fixtures 'sbx/settings.json') | ConvertFrom-Json -AsHashtable
    # sbx's bypassPermissions default goes with bypass mode.
    $expected.permissions.Remove('defaultMode')
    ($settings | ConvertTo-Json -Depth 20) | Should -Be ($expected | ConvertTo-Json -Depth 20)
    Get-Content -Raw (Join-Path $case.Dst 'CLAUDE.md') | Should -Be (Get-Content -Raw (Join-Path $script:Fixtures 'sbx/CLAUDE.md'))
  }
}

Describe 'claude-user-config marketplaces' -Skip:$NoBashOrJq {
  It 'lists every marketplace the settings need, with its source' {
    $output = Invoke-KitScript 'list-claude-marketplaces.sh' @(
      (Join-Path $script:Fixtures 'host/settings.json'),
      (Join-Path $script:Fixtures 'host/plugins/known_marketplaces.json')
    )
    $output | Sort-Object | Should -Be @(
      'anthropic-plugin-directory -'
      'claude-plugins-official anthropics/claude-plugins-official'
      'claude-themes matcra587/claude-themes'
      'cloudflare cloudflare/skills'
      'storyblok storyblok/agent-plugin'
    )
  }
}

Describe 'claude-user-config plugin install' -Skip:$NoBashOrJq {
  # A fake claude that records its arguments and fails for one plugin, so the real one is never called.
  It 'adds marketplaces over HTTPS, installs enabled plugins, and logs a failure without failing' {
    $root = Join-Path $TestDrive ([guid]::NewGuid())
    $bin = Join-Path $root 'bin'
    $fakeHome = Join-Path $root 'home'
    New-Item -ItemType Directory -Path $bin, $fakeHome | Out-Null
    $calls = Join-Path $root 'calls.log'
    $fake = Join-Path $bin 'claude'
    Set-Content -Path $fake -Value @"
#!/usr/bin/env bash
echo "`$* (prefer https: `${CLAUDE_CODE_PLUGIN_PREFER_HTTPS:-unset})" >> '$calls'
[[ "`$*" == *dracula@claude-themes* ]] && exit 1
exit 0
"@
    & chmod +x $fake

    $output = Invoke-KitScript 'install-claude-plugins.sh' @(
      (Join-Path $script:Fixtures 'host/settings.json'),
      (Join-Path $script:Fixtures 'host/plugins/known_marketplaces.json')
    ) -Environment @("PATH=$bin`:$env:PATH", "HOME=$fakeHome", 'GIT_CONFIG_NOSYSTEM=1')

    $recorded = Get-Content $calls
    $recorded | Should -Contain 'plugin marketplace add anthropics/claude-plugins-official (prefer https: 1)'
    $recorded | Should -Contain 'plugin install superpowers@claude-plugins-official (prefer https: 1)'
    $recorded | Where-Object { $_ -match 'retired@storyblok' } | Should -BeNullOrEmpty
    $recorded | Where-Object { $_ -match 'anthropic-plugin-directory' -and $_ -match 'marketplace add' } | Should -BeNullOrEmpty
    $output | Where-Object { $_ -match '^failed .*dracula@claude-themes' } | Should -Not -BeNullOrEmpty
    & git config --file (Join-Path $fakeHome '.gitconfig') --get-all 'url.https://github.com/.insteadOf' | Should -Be @('git@github.com:', 'ssh://git@github.com/')
  }
}

Describe 'herdr-status hooks' -Skip:$NoBashOrJq {
  BeforeAll {
    $script:StatusScript = '/usr/local/lib/herdr-status/herdr-status.sh'

    function Invoke-HerdrMerge { param($Case) Invoke-KitScript 'merge-herdr-hooks.sh' @((Join-Path $Case.Dst 'settings.json')) -Kit 'herdr-status' }
  }

  It "adds a status hook for each event, keeping sbx's" {
    $case = New-MergeCase
    Invoke-HerdrMerge $case | Out-Null
    $settings = Read-Settings $case

    $expected = @(
      @{ Event = 'SessionStart'; Matcher = $null; Arguments = 'idle' }
      @{ Event = 'UserPromptSubmit'; Matcher = $null; Arguments = 'working' }
      @{ Event = 'PermissionRequest'; Matcher = $null; Arguments = 'blocked permission' }
      @{ Event = 'PreToolUse'; Matcher = 'AskUserQuestion'; Arguments = 'blocked question' }
      @{ Event = 'Elicitation'; Matcher = $null; Arguments = 'blocked question' }
      @{ Event = 'PostToolUse'; Matcher = $null; Arguments = 'working' }
      @{ Event = 'ElicitationResult'; Matcher = $null; Arguments = 'working' }
      @{ Event = 'Stop'; Matcher = $null; Arguments = 'done' }
      @{ Event = 'StopFailure'; Matcher = $null; Arguments = 'error' }
      @{ Event = 'SessionEnd'; Matcher = $null; Arguments = 'clear' }
    )
    foreach ($e in $expected) {
      $groups = @($settings.hooks[$e.Event] | Where-Object { $_.hooks.command -contains "$script:StatusScript $($e.Arguments)" })
      $groups.Count | Should -Be 1 -Because "$($e.Event) sends $($e.Arguments)"
      $(if ($groups[0].ContainsKey('matcher')) { $groups[0].matcher }) | Should -Be $e.Matcher -Because "$($e.Event)'s matcher"
    }
    Get-HookCommand $settings 'Stop' | Should -Contain '/usr/local/bin/sbx-claude-hook claude'
  }

  It 're-running adds nothing' {
    $case = New-MergeCase
    Invoke-HerdrMerge $case | Out-Null
    $first = Get-Content -Raw (Join-Path $case.Dst 'settings.json')
    Invoke-HerdrMerge $case | Out-Null
    Get-Content -Raw (Join-Path $case.Dst 'settings.json') | Should -Be $first
  }

  It "both kits' hooks are kept, whichever merges first" {
    foreach ($herdrFirst in $true, $false) {
      $case = New-MergeCase
      if ($herdrFirst) { Invoke-HerdrMerge $case | Out-Null; Invoke-Merge $case | Out-Null }
      else { Invoke-Merge $case | Out-Null; Invoke-HerdrMerge $case | Out-Null }
      $settings = Read-Settings $case
      $because = if ($herdrFirst) { 'herdr-status merged first' } else { 'claude-user-config merged first' }
      Get-HookCommand $settings 'Stop' | Should -Contain '/usr/local/bin/sbx-claude-hook claude' -Because $because
      Get-HookCommand $settings 'Stop' | Should -Contain "$script:StatusScript done" -Because $because
      Get-HookCommand $settings 'SessionStart' | Should -Contain "bash '/home/user/.claude/hooks/herdr-agent-state.sh' session" -Because $because
      Get-HookCommand $settings 'SessionStart' | Should -Contain "$script:StatusScript idle" -Because $because
    }
  }
}

Describe 'herdr-status script' -Skip:$NoPty {
  BeforeAll {
    # Runs each command line under a pty of its own and returns the OSC 7501 records written to that pty, in order.
    function Invoke-UnderPty {
      param([string[]]$Commands, [string]$TempDir)
      $root = Join-Path $TestDrive ([guid]::NewGuid())
      New-Item -ItemType Directory -Path $root | Out-Null
      $typescript = Join-Path $root 'typescript'
      $status = Join-Path $script:KitsDir 'herdr-status/herdr-status.sh'
      $lines = $Commands | ForEach-Object { "bash '$status' $_ </dev/null; echo `"exit `$?`"" }
      & env "TMPDIR=$TempDir" script --quiet --return --command ($lines -join '; ') $typescript | Out-Null
      $text = Get-Content -Raw $typescript
      [pscustomobject]@{
        Records = @([regex]::Matches($text, "\x1b\]7501;([^\x07]*)\x07") | ForEach-Object { $_.Groups[1].Value })
        Exits = @([regex]::Matches($text, 'exit (\d+)') | ForEach-Object { $_.Groups[1].Value })
      }
    }
  }

  It "writes Claude's status to its terminal, only when it changes" {
    $temp = Join-Path $TestDrive ([guid]::NewGuid())
    New-Item -ItemType Directory -Path $temp | Out-Null
    $result = Invoke-UnderPty -TempDir $temp -Commands 'idle', 'working', 'working', 'blocked permission', 'working', 'done', 'clear', 'idle'
    $result.Records | Should -Be @(
      'state=idle:app=claude-code'
      'state=working:app=claude-code'
      'state=blocked:app=claude-code:kind=permission'
      'state=working:app=claude-code'
      'state=done:app=claude-code'
      'state=clear'
      'state=idle:app=claude-code'
    )
    $result.Exits | Should -Be @('0', '0', '0', '0', '0', '0', '0', '0')
  }

  It 'always sends idle, as a new session can start on a pty that last showed it' {
    $temp = Join-Path $TestDrive ([guid]::NewGuid())
    New-Item -ItemType Directory -Path $temp | Out-Null
    $result = Invoke-UnderPty -TempDir $temp -Commands 'idle', 'idle'
    $result.Records | Should -Be @('state=idle:app=claude-code', 'state=idle:app=claude-code')
  }

  It 'exits 0 when something fails, and logs it' {
    # A file where the state folder should be, and a state it doesn't know.
    $temp = Join-Path $TestDrive ([guid]::NewGuid())
    New-Item -ItemType Directory -Path $temp | Out-Null
    New-Item -ItemType File -Path (Join-Path $temp 'herdr-status') | Out-Null
    $result = Invoke-UnderPty -TempDir $temp -Commands 'working', 'sleeping'
    $result.Records | Should -Be @('state=working:app=claude-code')
    $result.Exits | Should -Be @('0', '0')
    $log = Get-Content (Join-Path $temp 'herdr-status.log')
    $log | Where-Object { $_ -match 'sleeping' } | Should -Not -BeNullOrEmpty
    $log | Where-Object { $_ -match 'could not save' } | Should -Not -BeNullOrEmpty
  }
}

Describe 'chrome CA policy' -Skip:$NoBashOrJq {
  BeforeAll {
    # A fake google-chrome (only its presence is checked) and a fake openssl that fails for a file named bad.crt.
    function New-PolicyCase {
      $root = Join-Path $TestDrive ([guid]::NewGuid())
      $bin = Join-Path $root 'bin'
      $store = Join-Path $root 'store'
      New-Item -ItemType Directory -Path $bin, $store | Out-Null
      Set-Content -Path (Join-Path $bin 'google-chrome') -Value "#!/usr/bin/env bash`nexit 0"
      Set-Content -Path (Join-Path $bin 'openssl') -Value @'
#!/usr/bin/env bash
in=''
while [[ $# -gt 0 ]]; do [[ "$1" == -in ]] && in=$2; shift; done
[[ "$in" == */bad.crt ]] && exit 1
printf 'der:%s' "$(basename "$in")"
'@
      & chmod +x (Join-Path $bin 'google-chrome') (Join-Path $bin 'openssl')
      [pscustomobject]@{ Bin = $bin; Store = $store; Policy = (Join-Path $root 'policies/managed/local-ca-certificates.json') }
    }

    function Invoke-Policy {
      param($Case)
      $script = Join-Path $script:KitsDir 'chrome/trust-system-cas.sh'
      $output = & env "PATH=$($Case.Bin):$env:PATH" bash $script $Case.Store $Case.Policy 2>&1
      [pscustomobject]@{ Exit = $LASTEXITCODE; Output = @($output | ForEach-Object { "$_" }) }
    }
  }

  It 'lists every CA in the store, and keeps the last good policy when one fails' {
    $case = New-PolicyCase
    Set-Content (Join-Path $case.Store 'proxy-ca.crt') 'x'
    (Invoke-Policy $case).Exit | Should -Be 0
    $good = Get-Content -Raw $case.Policy
    (ConvertFrom-Json $good).CACertificates.Count | Should -Be 1

    Set-Content (Join-Path $case.Store 'bad.crt') 'x'
    (Invoke-Policy $case).Exit | Should -Not -Be 0
    Get-Content -Raw $case.Policy | Should -Be $good
    Get-ChildItem (Split-Path $case.Policy) | Should -HaveCount 1
  }
}

Describe 'generic kits and recipes' {
  # Values from this machine and its user, so the test itself names no one.
  It 'name no user, machine or vault' {
    $root = Join-Path $PSScriptRoot '../sbx'
    $files = @(Get-ChildItem -Recurse -File (Join-Path $root 'kits'), (Join-Path $root 'recipes')) + @(Get-Item (Join-Path $root 'README.md'))
    $personal = @([Environment]::UserName, [Environment]::MachineName) + @("$(git config user.name 2>$null)" -split '\s+') |
      Where-Object { $_ -and $_.Length -ge 3 -and $_ -notin 'agent', 'user', 'root' }
    $patterns = @(
      '/home/(?!agent\b|<user>)[A-Za-z0-9._-]+'
      '[A-Za-z]:\\Users\\(?!<user>)[A-Za-z0-9._-]+'
      'op://[^\s"''`<]+'
    ) + @($personal | ForEach-Object { '\b' + [regex]::Escape($_) + '\b' })
    $hits = foreach ($file in $files) {
      $lines = Get-Content $file.FullName
      for ($i = 0; $i -lt $lines.Count; $i++) {
        foreach ($pattern in $patterns) {
          if ($lines[$i] -match $pattern) { "$($file.Name):$($i + 1): $($Matches[0])" }
        }
      }
    }
    $hits | Should -BeNullOrEmpty
  }
}
