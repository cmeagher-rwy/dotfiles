#!/usr/bin/env bash
set -euo pipefail

# Lists the plugin marketplaces a Claude Code settings file needs, one "<name> <source>" line each.
# Usage: list-claude-marketplaces.sh <settings.json> [<known_marketplaces.json>]
# A marketplace is needed when extraKnownMarketplaces declares it or an enabled plugin names it after its "@".
# Its source comes from extraKnownMarketplaces, then known_marketplaces.json: a GitHub owner/repo, or a git URL.
# A marketplace with neither prints "-" as its source.

if [[ $# -lt 1 || $# -gt 2 ]]; then
  echo "usage: list-claude-marketplaces.sh <settings.json> [<known_marketplaces.json>]" >&2
  exit 2
fi
settings=$1
known=${2:-}

known_json='{}'
if [[ -n "$known" && -f "$known" ]]; then known_json=$(cat "$known"); fi

jq -r --argjson known "$known_json" '
  def source_of($entry):
    ($entry.source // {}) as $s
    | if $s.source == "github" and $s.repo then $s.repo
      elif $s.source == "git" and $s.url then $s.url
      else empty end;
  (.extraKnownMarketplaces // {}) as $extra
  | [($extra | keys_unsorted[]),
     ((.enabledPlugins // {}) | to_entries[] | select(.value == true) | .key | select(contains("@")) | split("@")[-1])]
  | reduce .[] as $name ([]; if index([$name]) then . else . + [$name] end)
  | .[]
  | . as $name
  | ([source_of($extra[$name] // {}), source_of($known[$name] // {})] | first // "-") as $source
  | "\($name) \($source)"
' "$settings"
