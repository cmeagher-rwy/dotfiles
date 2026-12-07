Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

BeforeAll {
  Set-StrictMode -Version Latest
  $ErrorActionPreference = 'Stop'

  Import-Module "$PSScriptRoot/../agent-host/lib/ClaudeAgentConfig.psm1" -Force
  $script:Fixtures = Join-Path $PSScriptRoot 'fixtures/agent-host/claude'
  $script:Base = @{ permissions = @{ disableBypassPermissionsMode = 'disable' } }

  # A copy of the fixture ~/.claude to change; -Empty gives a folder with nothing in it.
  function New-ClaudeDir {
    param([switch]$Empty)
    $dir = Join-Path $TestDrive ([guid]::NewGuid())
    New-Item -ItemType Directory -Path $dir | Out-Null
    if (-not $Empty) { Copy-Item (Join-Path $script:Fixtures '*') $dir -Recurse }
    $dir
  }

  function Read-Json { param([string]$Path) Get-Content -Raw -LiteralPath $Path | ConvertFrom-Json -AsHashtable }
  function Write-Json { param($Value, [string]$Path) $Value | ConvertTo-Json -Depth 20 | Set-Content -LiteralPath $Path }

  function Get-HookCommand {
    param($Settings, [string]$EventName)
    @($Settings.hooks[$EventName] | ForEach-Object { $_.hooks } | ForEach-Object { $_.command })
  }

  # A base standing in for the agent distro's fixed settings, with a hook of its own to keep.
  function Get-BaseWithHook {
    @{
      permissions = @{ disableBypassPermissionsMode = 'disable' }
      hooks = @{ Stop = @(@{ hooks = @(@{ type = 'command'; command = '/usr/local/bin/base-hook' }) }) }
    }
  }
}

Describe 'New-ClaudeAgentConfig' {
  It "the user's settings win over the base, and the overlay is merged last" {
    $result = New-ClaudeAgentConfig -ClaudeDir (New-ClaudeDir) -BaseSettings $script:Base
    $result.Settings.permissions.defaultMode | Should -Be 'auto'
    $result.Settings.enabledPlugins['context7@anthropic-plugin-directory'] | Should -BeFalse
    $result.Settings.enabledPlugins['superpowers@claude-plugins-official'] | Should -BeTrue
  }

  It "keeps the base's hooks, adds the user's, and adds a repeated hook once" {
    $dir = New-ClaudeDir
    $settings = Read-Json (Join-Path $dir 'settings.json')
    $settings.hooks.Stop = @(@{ hooks = @(@{ type = 'command'; command = '/usr/local/bin/base-hook' }) })
    Write-Json $settings (Join-Path $dir 'settings.json')
    $result = New-ClaudeAgentConfig -ClaudeDir $dir -BaseSettings (Get-BaseWithHook)
    Get-HookCommand $result.Settings 'Stop' | Should -Be '/usr/local/bin/base-hook'
    Get-HookCommand $result.Settings 'SessionStart' | Should -Contain "bash '/home/<user>/.claude/hooks/herdr-agent-state.sh' session"
  }

  It 'leaves out hooks that only run on Windows, logging each' {
    $dir = New-ClaudeDir
    $settings = Read-Json (Join-Path $dir 'settings.json')
    $settings.hooks.SessionStart += @(
      @{ hooks = @(
          @{ type = 'command'; command = 'CMD.EXE /c echo hi' },
          @{ type = 'command'; command = 'node D:/tools/hook.js' },
          @{ type = 'command'; command = 'pwsh -File /home/<user>/.claude/hooks/state.ps1' }
        ) }
    )
    Write-Json $settings (Join-Path $dir 'settings.json')
    $result = New-ClaudeAgentConfig -ClaudeDir $dir -BaseSettings $script:Base
    $commands = Get-HookCommand $result.Settings 'SessionStart'
    $commands | Should -Contain 'pwsh -File /home/<user>/.claude/hooks/state.ps1'
    $commands | Where-Object { $_ -match 'powershell|CMD\.EXE|D:/' } | Should -BeNullOrEmpty
    # The fixture's own powershell hook and the two added here.
    @($result.Log | Where-Object { $_ -match '^left out SessionStart hook \(runs only on Windows\)' }).Count | Should -Be 3
  }

  It 'keeps bypass mode off, and drops a bypassPermissions default with a log line' {
    $dir = New-ClaudeDir
    $settings = Read-Json (Join-Path $dir 'settings.json')
    $settings.permissions.defaultMode = 'bypassPermissions'
    Write-Json $settings (Join-Path $dir 'settings.json')
    $result = New-ClaudeAgentConfig -ClaudeDir $dir -BaseSettings $script:Base
    $result.Settings.permissions.disableBypassPermissionsMode | Should -Be 'disable'
    $result.Settings.permissions.Contains('defaultMode') | Should -BeFalse
    $result.Log | Should -Contain 'dropped defaultMode bypassPermissions, as bypass mode is off'
  }

  It "makes Claude Code clone plugins over HTTPS, keeping the user's env and an HTTPS setting of their own" {
    $result = New-ClaudeAgentConfig -ClaudeDir (New-ClaudeDir) -BaseSettings $script:Base
    $result.Settings.env.CLAUDE_CODE_PLUGIN_PREFER_HTTPS | Should -Be '1'
    $result.Settings.env.CLAUDE_CODE_PLUGIN_DIRS | Should -Be '/home/<user>/dotfiles/claude/.claude/local-plugins'

    $dir = New-ClaudeDir
    $settings = Read-Json (Join-Path $dir 'settings.json')
    $settings.env.CLAUDE_CODE_PLUGIN_PREFER_HTTPS = '0'
    Write-Json $settings (Join-Path $dir 'settings.json')
    (New-ClaudeAgentConfig -ClaudeDir $dir -BaseSettings $script:Base).Settings.env.CLAUDE_CODE_PLUGIN_PREFER_HTTPS | Should -Be '0'
  }

  It "doesn't let null or empty user values wipe the base's" {
    $dir = New-ClaudeDir -Empty
    Set-Content -LiteralPath (Join-Path $dir 'settings.json') -Value '{ "hooks": {}, "statusLine": null, "permissions": { "disableBypassPermissionsMode": null } }'
    $base = Get-BaseWithHook
    $base.statusLine = @{ type = 'command'; command = '/usr/local/bin/base-status' }
    $result = New-ClaudeAgentConfig -ClaudeDir $dir -BaseSettings $base
    Get-HookCommand $result.Settings 'Stop' | Should -Be '/usr/local/bin/base-hook'
    $result.Settings.statusLine.command | Should -Be '/usr/local/bin/base-status'
    $result.Settings.permissions.disableBypassPermissionsMode | Should -Be 'disable'
  }

  It "leaves out the user's credentials, logging each by name, never returns a value, and lets the overlay add one back" {
    $dir = New-ClaudeDir
    $settings = Read-Json (Join-Path $dir 'settings.json')
    $settings.env.GITHUB_TOKEN = 'secret-1'
    $settings.env.MY_API_KEY = 'secret-2'
    $settings.env.DB_PASSWORD = 'secret-3'
    $settings.apiKeyHelper = '/usr/local/bin/get-key secret-4'
    Write-Json $settings (Join-Path $dir 'settings.json')
    $overlay = Read-Json (Join-Path $dir 'settings.agent.json')
    $overlay.env = @{ MY_API_KEY = 'stand-in' }
    Write-Json $overlay (Join-Path $dir 'settings.agent.json')

    $result = New-ClaudeAgentConfig -ClaudeDir $dir -BaseSettings $script:Base
    'GITHUB_TOKEN', 'DB_PASSWORD', 'EXAMPLE_API_TOKEN' | ForEach-Object { $result.Settings.env.Contains($_) | Should -BeFalse -Because $_ }
    $result.Settings.env.MY_API_KEY | Should -Be 'stand-in'
    $result.Settings.Contains('apiKeyHelper') | Should -BeFalse
    $result.Log | Should -Contain 'left out env.GITHUB_TOKEN (may hold a credential)'
    $result.Log | Should -Contain 'left out apiKeyHelper (may hold a credential)'
    ($result | ConvertTo-Json -Depth 20) | Should -Not -Match 'secret-|not-a-real-token'
  }

  It "builds CLAUDE.md from the user's then the overlay's, under one heading" {
    $result = New-ClaudeAgentConfig -ClaudeDir (New-ClaudeDir) -BaseSettings $script:Base
    $parts = "# The user's own instructions", "The user's own rule", "The user's agent-only rule"
    $positions = $parts | ForEach-Object { $result.ClaudeMd.IndexOf($_) }
    $positions | Should -Not -Contain -1
    $positions | Should -Be ($positions | Sort-Object)
  }

  It 'skips missing inputs, giving the base with the HTTPS setting and no CLAUDE.md' {
    $result = New-ClaudeAgentConfig -ClaudeDir (New-ClaudeDir -Empty) -BaseSettings $script:Base
    $result.Settings.permissions.disableBypassPermissionsMode | Should -Be 'disable'
    @($result.Settings.Keys) | Should -Be 'permissions', 'env'
    $result.ClaudeMd | Should -BeExactly ''
    $result.Log | Should -Contain 'skipped settings.json: not found'
    $result.Log | Should -Contain 'skipped CLAUDE.agent.md: not found'
  }

  It 'starts from the base, not a previous result' {
    $dir = New-ClaudeDir
    $overlay = @{ hooks = @{ Stop = @(@{ hooks = @(@{ type = 'command'; command = '/first' }) }) } }
    Write-Json $overlay (Join-Path $dir 'settings.agent.json')
    New-ClaudeAgentConfig -ClaudeDir $dir -BaseSettings $script:Base | Out-Null
    $overlay.hooks.Stop[0].hooks[0].command = '/second'
    Write-Json $overlay (Join-Path $dir 'settings.agent.json')
    $result = New-ClaudeAgentConfig -ClaudeDir $dir -BaseSettings $script:Base
    Get-HookCommand $result.Settings 'Stop' | Should -Be '/second'
    $script:Base.Contains('hooks') | Should -BeFalse
  }

  It 'lists the marketplaces the merged settings need' {
    $result = New-ClaudeAgentConfig -ClaudeDir (New-ClaudeDir) -BaseSettings $script:Base
    @($result.Marketplaces.Name) | Should -Contain 'cloudflare'
    @($result.Marketplaces.Name) | Should -Contain 'internal'
  }
}

Describe 'Get-ClaudeMarketplaces' {
  It 'lists every marketplace the settings need, with its source, cloning GitHub SSH URLs over HTTPS' {
    $settings = Read-Json (Join-Path $script:Fixtures 'settings.json')
    $known = Read-Json (Join-Path $script:Fixtures 'plugins/known_marketplaces.json')
    $marketplaces = Get-ClaudeMarketplaces -Settings $settings -KnownMarketplaces $known
    $marketplaces | ForEach-Object { "$($_.Name) $(if ($null -eq $_.Source) { '-' } else { $_.Source })" } | Sort-Object | Should -Be @(
      'anthropic-plugin-directory -'
      'claude-plugins-official anthropics/claude-plugins-official'
      'claude-themes matcra587/claude-themes'
      'cloudflare cloudflare/skills'
      'internal https://github.com/example-org/claude-plugins.git'
      'storyblok storyblok/agent-plugin'
    )
  }

  It 'leaves out a marketplace only a disabled plugin names' {
    $settings = @{ enabledPlugins = @{ 'retired@gone' = $false; 'kept@here' = $true } }
    @((Get-ClaudeMarketplaces -Settings $settings -KnownMarketplaces @{}).Name) | Should -Be 'here'
  }
}
