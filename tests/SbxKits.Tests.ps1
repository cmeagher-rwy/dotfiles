Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# The sbx kits' scripts run inside a sandbox's Debian; these tests run them with the host's bash and jq.

BeforeDiscovery {
  $script:NoBashOrJq = -not ((Get-Command bash -ErrorAction SilentlyContinue) -and (Get-Command jq -ErrorAction SilentlyContinue))
}

BeforeAll {
  Set-StrictMode -Version Latest
  $ErrorActionPreference = 'Stop'

  $script:KitDir = Join-Path $PSScriptRoot '../sbx/kits/claude-user-config'
  $script:Fixtures = Join-Path $PSScriptRoot 'fixtures/sbx/claude-user-config'

  # Runs a kit script with bash and returns its output lines; throws on a non-zero exit.
  function Invoke-KitScript {
    param([string]$Name, [string[]]$Arguments, [string[]]$Environment = @())
    $output = & env @Environment bash (Join-Path $script:KitDir $Name) @Arguments 2>&1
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
    Invoke-Merge $case | Out-Null
    $settings = Read-Settings $case
    Get-HookCommand $settings 'Stop' | Should -Be @('/usr/local/bin/sbx-claude-hook claude')
    $settings.statusLine.command | Should -Be '/usr/local/bin/sbx-claude-hook claude-status'
    $settings.permissions.defaultMode | Should -Be 'bypassPermissions'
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
