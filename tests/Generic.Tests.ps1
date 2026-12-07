Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# Files meant to be lifted into other projects name no user, machine or vault: they use placeholders such as <user>.

BeforeAll {
  Set-StrictMode -Version Latest
  $ErrorActionPreference = 'Stop'

  # Values from this machine and its user, so the test itself names no one. Returns "file:line: match" per hit.
  function Find-PersonalName {
    param([System.IO.FileInfo[]]$Files, [string]$AllowedVault)
    $personal = @([Environment]::UserName, [Environment]::MachineName) + @("$(git config user.name 2>$null)" -split '\s+') |
      Where-Object { $_ -and $_.Length -ge 3 -and $_ -notin 'agent', 'user', 'root' }
    $vault = if ($AllowedVault) { "(?!$([regex]::Escape($AllowedVault))/)" } else { '' }
    $patterns = @(
      '/home/(?!agent\b|<user>)[A-Za-z0-9._-]+'
      '[A-Za-z]:\\Users\\(?!<user>)[A-Za-z0-9._-]+'
      "op://$vault[^\s`"'``<]+"
    ) + @($personal | ForEach-Object { '\b' + [regex]::Escape($_) + '\b' })
    foreach ($file in $Files) {
      $lines = @(Get-Content $file.FullName)
      for ($i = 0; $i -lt $lines.Count; $i++) {
        foreach ($pattern in $patterns) {
          if ($lines[$i] -match $pattern) { "$($file.Name):$($i + 1): $($Matches[0])" }
        }
      }
    }
  }
}

Describe 'generic kits and recipes' {
  It 'name no user, machine or vault' {
    $root = Join-Path $PSScriptRoot '../sbx'
    $files = @(Get-ChildItem -Recurse -File (Join-Path $root 'kits'), (Join-Path $root 'recipes')) + @(Get-Item (Join-Path $root 'README.md'))
    Find-PersonalName $files | Should -BeNullOrEmpty
  }
}

Describe 'generic agent host' {
  # The fixtures' made-up references all use the vault name Vault.
  It 'names no user, machine or vault but the fixtures'' Vault' {
    $files = @(Get-ChildItem -Recurse -File -ErrorAction Stop (Join-Path $PSScriptRoot '../agent-host'), (Join-Path $PSScriptRoot 'fixtures/agent-host'))
    Find-PersonalName $files -AllowedVault 'Vault' | Should -BeNullOrEmpty
  }
}
