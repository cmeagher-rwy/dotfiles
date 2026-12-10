Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

BeforeAll {
  Set-StrictMode -Version Latest
  $ErrorActionPreference = 'Stop'

  Import-Module "$PSScriptRoot/../agent-host/lib/AgentHost.psm1" -Force
  $script:Fixtures = Join-Path $PSScriptRoot 'fixtures/agent-host'

  # The fixture list as a hashtable to change, and a function writing a changed copy to a temp file.
  function Get-ListFixture {
    Get-Content -Raw (Join-Path $script:Fixtures 'agent-broker/client-a.json') | ConvertFrom-Json -AsHashtable
  }
  function Write-ListCase {
    param([hashtable]$List)
    $path = Join-Path $TestDrive "$([guid]::NewGuid()).json"
    $List | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $path
    $path
  }
}

Describe 'Read-AgentHostConfig' {
  It 'reads the layout' {
    $config = Read-AgentHostConfig -Path (Join-Path $script:Fixtures 'config.json')
    $config.port | Should -Be 2223
    $config.clients.name | Should -Be 'client-a', 'client-b'
  }

  It 'names the path when the config is missing' {
    $missing = Join-Path $TestDrive 'none/config.json'
    { Read-AgentHostConfig -Path $missing } | Should -Throw "*$missing*"
  }
}

Describe 'Get-AgentLocation' {
  BeforeAll {
    $script:Root = Join-Path $TestDrive 'projects'
    $script:Deep = Join-Path $script:Root 'client-a/repos/repo-a/src/deep'
    New-Item -ItemType Directory -Path $script:Deep | Out-Null
    $script:Refusal = "run agent from inside a repo under $script:Root/<client>/repos/"
  }

  It 'finds client and project from a deep subfolder' {
    $location = Get-AgentLocation -Path $script:Deep -ProjectsRoot $script:Root
    $location.Client | Should -Be 'client-a'
    $location.Project | Should -Be 'repo-a'
    $location.ProjectPath | Should -Be "$script:Root/client-a/repos/repo-a"
    $location.ClientPath | Should -Be "$script:Root/client-a"
  }

  It 'follows a symlink into the projects root, with <Case> target' -ForEach @(
    @{ Case = 'an absolute'; Name = 'absolute'; Target = { Join-Path $script:Root 'client-a/repos/repo-a/src' } }
    @{ Case = 'a relative'; Name = 'relative'; Target = { 'projects/client-a/repos/repo-a/src' } }
  ) {
    $link = Join-Path $TestDrive $Name
    ln -s (& $Target) $link
    $location = Get-AgentLocation -Path (Join-Path $link 'deep') -ProjectsRoot $script:Root
    $location.Client | Should -Be 'client-a'
    $location.ProjectPath | Should -Be "$script:Root/client-a/repos/repo-a"
  }

  It 'refuses <Case>' -ForEach @(
    @{ Case = 'the client folder itself'; Relative = 'projects/client-a' }
    @{ Case = 'the repos folder'; Relative = 'projects/client-a/repos' }
    @{ Case = 'a folder outside the root'; Relative = 'elsewhere' }
  ) {
    $path = Join-Path $TestDrive $Relative
    New-Item -ItemType Directory -Force -Path $path | Out-Null
    { Get-AgentLocation -Path $path -ProjectsRoot $script:Root } | Should -Throw $script:Refusal
  }
}

Describe 'Get-AgentUserName' {
  It 'prefixes the client name' {
    Get-AgentUserName -Client 'client-a' | Should -Be 'agent-client-a'
  }

  It 'refuses <Client>, which makes no valid user name' -ForEach @(
    @{ Client = 'Client.Name' }
    @{ Client = '1client' }
    @{ Client = 'a-client-name-long-enough-to-pass-32' }
  ) {
    { Get-AgentUserName -Client $Client } | Should -Throw "*$Client*"
  }
}

Describe 'Read-AgentClientList' {
  It 'reads the fixture list' {
    $list = Read-AgentClientList -Path (Join-Path $script:Fixtures 'agent-broker/client-a.json')
    $list.projects['repo-a'].mcp.docs.url | Should -Be 'https://docs.example.com/mcp'
    $list.projects['repo-a'].commands.wrangler | Should -Be '.env.cloudflare'
  }

  It "reads storyblok's plain login and region beside its token reference" {
    $list = Read-AgentClientList -Path (Join-Path $script:Fixtures 'agent-broker/client-a.json')
    $list.projects['repo-a'].storyblok.login | Should -Be 'agent@example.com'
    $list.projects['repo-a'].storyblok.region | Should -Be 'eu'
  }

  It 'rejects an unknown key <Key>, naming it' -ForEach @(
    @{ Key = 'extra'; Change = { param($l) $l.extra = 1 } }
    @{ Key = 'projects.repo-a.secrets'; Change = { param($l) $l.projects['repo-a'].secrets = @{} } }
    @{ Key = 'projects.repo-a.mcp.docs.auth'; Change = { param($l) $l.projects['repo-a'].mcp.docs.auth = 'x' } }
    @{ Key = 'projects.repo-a.elevated.elevated'; Change = { param($l) $l.projects['repo-a'].elevated.elevated = @{} } }
  ) {
    $list = Get-ListFixture
    & $Change $list
    $path = Write-ListCase $list
    { Read-AgentClientList -Path $path } | Should -Throw "*$path*$Key*"
  }

  It 'rejects a plain value where a reference belongs: <Key>' -ForEach @(
    @{ Key = 'projects.repo-a.env..env.local'; Change = { param($l) $l.projects['repo-a'].env['.env.local'] = @('plain') } }
    @{ Key = 'projects.repo-a.az.secret'; Change = { param($l) $l.projects['repo-a'].az.secret = 'plain' } }
    @{ Key = 'projects.repo-a.storyblok.token'; Change = { param($l) $l.projects['repo-a'].storyblok.token = 'plain' } }
    @{ Key = 'projects.repo-a.mcp.docs.headers.Authorization'; Change = { param($l) $l.projects['repo-a'].mcp.docs.headers.Authorization = 'Bearer plain' } }
  ) {
    $list = Get-ListFixture
    & $Change $list
    $path = Write-ListCase $list
    { Read-AgentClientList -Path $path } | Should -Throw "*$Key*"
  }

  It 'rejects a list with no projects, naming the file' {
    $path = Write-ListCase @{}
    { Read-AgentClientList -Path $path } | Should -Throw "*$path*projects*"
  }

  It 'rejects a storyblok entry missing <Missing>' -ForEach @(
    @{ Missing = 'login' }, @{ Missing = 'token' }, @{ Missing = 'region' }
  ) {
    $list = Get-ListFixture
    $list.projects['repo-a'].storyblok.Remove($Missing)
    $path = Write-ListCase $list
    { Read-AgentClientList -Path $path } | Should -Throw "*storyblok*$Missing*"
  }

  It 'rejects a command <Case>' -ForEach @(
    @{ Case = 'named az'; Name = 'az'; Files = @('.env.cloudflare') }
    @{ Case = 'named like the distro''s own scripts'; Name = 'agent-secrets'; Files = @('.env.cloudflare') }
    @{ Case = 'with a path in its name'; Name = '../wrangler'; Files = @('.env.cloudflare') }
    @{ Case = 'naming an env file the project doesn''t list'; Name = 'wrangler'; Files = @('.env.other') }
  ) {
    $list = Get-ListFixture
    $list.projects['repo-a'].commands = @{ $Name = $Files }
    $path = Write-ListCase $list
    { Read-AgentClientList -Path $path } | Should -Throw "*commands*"
  }
}

Describe 'Get-AgentProjectList' {
  BeforeAll {
    $script:List = Read-AgentClientList -Path (Join-Path $script:Fixtures 'agent-broker/client-a.json')
  }

  It 'gives the project''s own entries, without the elevated ones' {
    $entry = Get-AgentProjectList -List $script:List -Project 'repo-a'
    $entry.env['.env.local'] | Should -Be 'op://Vault/Repo A/api key', 'op://Vault/Repo A/preview token'
    $entry.az.secret | Should -Be 'op://Vault/Repo A Azure reader/secret'
    $entry.Contains('elevated') | Should -BeFalse
  }

  It 'elevated joins env lists and replaces az' {
    $entry = Get-AgentProjectList -List $script:List -Project 'repo-a' -Elevated
    $entry.env['.env.local'] | Should -Be 'op://Vault/Repo A/api key', 'op://Vault/Repo A/preview token', 'op://Vault/Repo A/admin key'
    $entry.env['.env.test'] | Should -Be 'op://Vault/Repo A/test key'
    $entry.az.secret | Should -Be 'op://Vault/Repo A Azure writer/secret'
    $entry.storyblok.token | Should -Be 'op://Vault/Repo A Storyblok/token'
  }

  It 'an elevated call leaves the list as it was for the next call' {
    Get-AgentProjectList -List $script:List -Project 'repo-a' -Elevated | Out-Null
    $entry = Get-AgentProjectList -List $script:List -Project 'repo-a'
    $entry.env['.env.local'] | Should -Be 'op://Vault/Repo A/api key', 'op://Vault/Repo A/preview token'
    $entry.az.secret | Should -Be 'op://Vault/Repo A Azure reader/secret'
  }

  It 'elevated leaves a project with no elevated entries as it is' {
    $entry = Get-AgentProjectList -List $script:List -Project 'repo-b' -Elevated
    $entry.env['.env.local'] | Should -Be 'op://Vault/Repo B/api key'
  }

  It 'refuses a project not on the list, naming it' {
    { Get-AgentProjectList -List $script:List -Project 'repo-z' } | Should -Throw '*repo-z*'
  }
}

Describe 'Read-EnvFile' {
  BeforeAll {
    $script:Forms = Read-EnvFile -Path (Join-Path $script:Fixtures 'env/forms.env')
  }

  It 'reads <Name> as <Value>' -ForEach @(
    @{ Name = 'PLAIN'; Value = 'plain value'; Reference = $null }
    @{ Name = 'EXPORTED'; Value = 'op://Vault/Repo A/api key'; Reference = 'op://Vault/Repo A/api key' }
    @{ Name = 'SINGLE'; Value = 'single # not a comment'; Reference = $null }
    @{ Name = 'DOUBLE'; Value = 'op://Vault/Repo A/preview token'; Reference = 'op://Vault/Repo A/preview token' }
    @{ Name = 'TRAILING'; Value = 'value'; Reference = $null }
    @{ Name = 'EQUALS'; Value = 'a=b=c'; Reference = $null }
    @{ Name = 'UNLISTED'; Value = 'op://Vault/Somewhere Else/key'; Reference = 'op://Vault/Somewhere Else/key' }
  ) {
    $entry = $script:Forms | Where-Object Name -EQ $Name
    $entry.Value | Should -BeExactly $Value
    $entry.Reference | Should -Be $Reference
  }

  It 'skips comments and blank lines, keeping the file''s order' {
    $script:Forms.Name | Should -Be 'PLAIN', 'EXPORTED', 'SINGLE', 'DOUBLE', 'TRAILING', 'EQUALS', 'UNLISTED'
  }

  It 'reads CRLF endings without a carriage return in values' {
    $entries = Read-EnvFile -Path (Join-Path $script:Fixtures 'env/crlf.env')
    $entries.Value | Should -BeExactly 'one', 'op://Vault/Repo A/api key'
    $entries[1].Reference | Should -BeExactly 'op://Vault/Repo A/api key'
  }

  It 'refuses a line that isn''t NAME=value, naming the file and line' {
    $path = Join-Path $TestDrive 'bad.env'
    Set-Content -LiteralPath $path -Value 'GOOD=1', 'not an assignment'
    { Read-EnvFile -Path $path } | Should -Throw "*${path}:2*"
  }
}

Describe 'Split-HeaderReference' {
  It 'splits "<Value>"' -ForEach @(
    @{ Value = 'Bearer op://Vault/Item/token'; Prefix = 'Bearer '; Reference = 'op://Vault/Item/token' }
    @{ Value = 'op://Vault/Item/token'; Prefix = ''; Reference = 'op://Vault/Item/token' }
  ) {
    $split = Split-HeaderReference -Value $Value
    $split.Prefix | Should -BeExactly $Prefix
    $split.Reference | Should -BeExactly $Reference
  }

  It 'gives nothing for a value with no reference' {
    Split-HeaderReference -Value 'Bearer plain' | Should -BeNullOrEmpty
  }
}

Describe 'ConvertFrom-Duration' {
  It 'reads <Text>' -ForEach @(
    @{ Text = '30m'; Expected = [timespan]::FromMinutes(30) }
    @{ Text = '8h'; Expected = [timespan]::FromHours(8) }
  ) {
    ConvertFrom-Duration -Text $Text | Should -Be $Expected
  }

  It 'refuses <Text>' -ForEach @(@{ Text = '30' }, @{ Text = '0m' }, @{ Text = '1d' }) {
    { ConvertFrom-Duration -Text $Text } | Should -Throw "*$Text*"
  }
}

Describe 'Get-ClaudePluginDirs' {
  It "takes the value given, else settings.json's env, split on : with ~ as the home" {
    $homePath = Join-Path $TestDrive 'plugin-dirs'
    New-Item -ItemType Directory -Force -Path "$homePath/.claude" | Out-Null
    '{ "env": { "CLAUDE_CODE_PLUGIN_DIRS": "~/a:/opt/b" } }' | Set-Content "$homePath/.claude/settings.json"
    Get-ClaudePluginDirs -HomePath $homePath | Should -Be "$homePath/a", '/opt/b'
    Get-ClaudePluginDirs -HomePath $homePath -Value '/given' | Should -Be '/given'
    Remove-Item "$homePath/.claude/settings.json"
    @(Get-ClaudePluginDirs -HomePath $homePath).Count | Should -Be 0
  }
}
