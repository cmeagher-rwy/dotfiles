#!/usr/bin/env bash
set -euo pipefail

# Adds the plugin marketplaces a Claude Code settings file needs, then installs each plugin it enables.
# Usage: install-claude-plugins.sh <settings.json> [<known_marketplaces.json>]
# Prints one line per marketplace or plugin: "added", "installed", "skipped" or "failed". A failure never stops the
# rest and never makes the script fail, so a sandbox is still created when a marketplace is offline.

if [[ $# -lt 1 || $# -gt 2 ]]; then
  echo "failed: usage: install-claude-plugins.sh <settings.json> [<known_marketplaces.json>]"
  exit 0
fi
settings=$1
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)

# A sandbox has no SSH key for GitHub, and its network policy holds port 22 for approval, so clone over HTTPS:
# Claude Code skips its `ssh -T git@github.com` probe for owner/repo sources, and git rewrites SSH URLs.
export CLAUDE_CODE_PLUGIN_PREFER_HTTPS=1
# Unset first, so a re-run leaves exactly one entry per prefix.
git config --global --unset-all url."https://github.com/".insteadOf || true
if git config --global --add url."https://github.com/".insteadOf git@github.com: &&
  git config --global --add url."https://github.com/".insteadOf ssh://git@github.com/; then
  echo "set git to clone GitHub over HTTPS"
else
  echo "failed: setting git to clone GitHub over HTTPS"
fi

claude=$(command -v claude || echo /home/agent/.local/bin/claude)
if [[ ! -x "$claude" ]]; then
  echo "failed: claude not found"
  exit 0
fi

if ! marketplaces=$(bash "$here/list-claude-marketplaces.sh" "$@" 2>&1); then
  echo "failed: reading marketplaces from $settings: $marketplaces"
  exit 0
fi

while read -r name source; do
  [[ -z "$name" ]] && continue
  if [[ "$source" == "-" ]]; then
    echo "skipped marketplace $name: no source known (left to Claude Code)"
  elif output=$("$claude" plugin marketplace add "$source" 2>&1); then
    echo "added marketplace $name ($source)"
  else
    echo "failed marketplace $name ($source): $(tail -n 1 <<< "$output")"
  fi
done <<< "$marketplaces"

if ! plugins=$(jq -r '(.enabledPlugins // {}) | to_entries[] | select(.value == true) | .key' "$settings" 2>&1); then
  echo "failed: reading enabled plugins from $settings: $plugins"
  exit 0
fi
while read -r plugin; do
  [[ -z "$plugin" ]] && continue
  if output=$("$claude" plugin install "$plugin" 2>&1); then
    echo "installed plugin $plugin"
  else
    echo "failed plugin $plugin: $(tail -n 1 <<< "$output")"
  fi
done <<< "$plugins"

exit 0
