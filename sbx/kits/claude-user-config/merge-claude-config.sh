#!/usr/bin/env bash
set -euo pipefail

# Merges a user's Claude Code config, staged read-only in <src-dir>, over the one sbx wrote in <dst-dir>.
# Usage: merge-claude-config.sh <src-dir> <dst-dir> <allow-bypass:true|false>
# Also turns bypass-permissions mode off (unless allowed) and makes Claude Code clone plugins over HTTPS.
# Prints one line per item merged, set or skipped. Every input in <src-dir> is optional.

if [[ $# -ne 3 || ( "$3" != true && "$3" != false ) ]]; then
  echo "usage: merge-claude-config.sh <src-dir> <dst-dir> <allow-bypass:true|false>" >&2
  exit 2
fi
src=$1
dst=$2
allow_bypass=$3

# Prints the JSON file's contents, or {} when it's missing.
read_json() {
  if [[ -f "$1" ]]; then cat "$1"; else echo '{}'; fi
}

# A hook from a Windows host's settings that can't run in the sandbox's Linux: its command starts with powershell or
# cmd, or names a Windows drive path (C:\ or C:/). pwsh is left alone, as PowerShell also runs on Linux.
# Settings in the user's own file that may hold a credential, which would sit in the sandbox in plain text: env entries
# whose name suggests one, and the helpers Claude Code runs to fetch one. The overlay can set them for the sandbox.
credential_settings='def credential_name: test("TOKEN|KEY|SECRET|PASSWORD|CREDENTIAL"; "i");
  def credential_helpers: ["apiKeyHelper", "awsAuthRefresh", "awsCredentialExport", "otelHeadersHelper"];'

windows_only_hook='def windows_only: (.command // "") | test("^\\s*(powershell|cmd)(\\.exe)?(\\s|$)"; "i") or test("(^|[\\s\"'"'"'=])[A-Za-z]:[\\\\/]");'

# settings.json: sbx's, then the user's, then the sandbox overlay. Hook lists are concatenated per event, keeping
# the first of any hook whose matcher and command repeat, so sbx's own hooks stay and a re-run adds nothing. The
# user's and the overlay's hooks that only run on Windows are left out, and so are the user's credential settings. With
# bypass mode off, a bypassPermissions default (sbx's own) is dropped, so the user's default, or Claude Code's, applies.
merge_settings() {
  jq -n \
    --argjson sbx "$(read_json "$dst/settings.json")" \
    --argjson user "$(read_json "$src/settings.json")" \
    --argjson overlay "$(read_json "$src/settings.sandbox.json")" \
    --arg allow_bypass "$allow_bypass" "$windows_only_hook$credential_settings"'
    # A null in the user'"'"'s files means "not set", so it must not replace sbx'"'"'s value.
    def drop_nulls: if type == "object" then with_entries(select(.value != null) | .value |= drop_nulls) else . end;
    def without_repeats:
      reduce .[] as $group ({seen: [], groups: []};
        ($group.matcher // "") as $m
        | .seen as $seen
        | [($group.hooks // [])[] | select(([$m, .command] | IN($seen[])) | not)] as $new
        | if ($new | length) == 0 then .
          else .groups += [$group + {hooks: $new}] | .seen += [$new[] | [$m, .command]]
          end)
      | .groups;
    def without_windows_hooks: if .hooks then .hooks |= map_values(map(if .hooks then .hooks |= map(select(windows_only | not)) else . end)) else . end;
    def without_credentials:
      (if .env then .env |= with_entries(select(.key | credential_name | not)) else . end)
      | delpaths([credential_helpers[] | [.]]);
    ($user | drop_nulls | without_windows_hooks | without_credentials) as $u
    | ($overlay | drop_nulls | without_windows_hooks) as $o
    | (reduce ([$sbx, $u, $o][] | (.hooks // {}) | to_entries[]) as $e ({}; .[$e.key] += $e.value)
       | map_values(without_repeats) | with_entries(select(.value | length > 0))) as $hooks
    | ($sbx * $u * $o)
    | if ($hooks | length) > 0 then .hooks = $hooks else . end
    | if $allow_bypass == "true" then . else .permissions.disableBypassPermissionsMode = "disable" end
    | (.permissions.defaultMode == "bypassPermissions" and $allow_bypass != "true") as $drop_mode
    | if $drop_mode then del(.permissions.defaultMode) else . end
    # A sandbox has no SSH key for GitHub, so skip Claude Code'"'"'s SSH probe, which waits on a network approval.
    | if .env.CLAUDE_CODE_PLUGIN_PREFER_HTTPS == null then .env.CLAUDE_CODE_PLUGIN_PREFER_HTTPS = "1" else . end
    | {settings: ., notes: (if $drop_mode then ["dropped defaultMode bypassPermissions, as bypass mode is off"] else [] end)}
  ' > "$dst/settings.json.merge"
  jq '.settings' "$dst/settings.json.merge" > "$dst/settings.json.tmp"
  mv "$dst/settings.json.tmp" "$dst/settings.json"

  for name in settings.json settings.sandbox.json; do
    if [[ -f "$src/$name" ]]; then echo "merged $name"; else echo "skipped $name: not found"; fi
  done
  for name in settings.json settings.sandbox.json; do
    read_json "$src/$name" | jq -r "$windows_only_hook"'
      (.hooks // {}) | to_entries[] | .key as $event | (.value // [])[] | (.hooks // [])[]
      | select(windows_only) | "left out \($event) hook (runs only on Windows): \(.command)"'
  done
  read_json "$src/settings.json" | jq -r "$credential_settings"'
    ((.env // {}) | keys_unsorted[] | select(credential_name) | "env.\(.)"), (credential_helpers[] as $h | select(has($h)) | $h)
    | "left out \(.) (may hold a credential)"'
  if [[ "$allow_bypass" == true ]]; then echo "left bypass mode as configured"; else echo "disabled bypass mode"; fi
  jq -r '.notes[]' "$dst/settings.json.merge"
  rm -f "$dst/settings.json.merge"
  echo "set Claude Code to clone plugins over HTTPS"
}

# CLAUDE.md: sbx's guidance, then the user's own instructions and the overlay under one heading. sbx's original is
# kept beside it on the first run, so a re-run rebuilds the same file rather than appending again.
merge_claude_md() {
  local original="$dst/.CLAUDE.sbx.md" parts=()
  if [[ ! -f "$original" ]]; then
    if [[ -f "$dst/CLAUDE.md" ]]; then cp "$dst/CLAUDE.md" "$original"; else : > "$original"; fi
  fi
  for name in CLAUDE.md CLAUDE.sandbox.md; do
    if [[ -f "$src/$name" ]]; then parts+=("$src/$name"); else echo "skipped $name: not found"; fi
  done

  {
    cat "$original"
    if [[ ${#parts[@]} -gt 0 ]]; then
      printf '\n# The user'"'"'s own instructions\n'
      for part in "${parts[@]}"; do
        printf '\n'
        cat "$part"
      done
    fi
  } > "$dst/CLAUDE.md.tmp"
  mv "$dst/CLAUDE.md.tmp" "$dst/CLAUDE.md"
  for part in "${parts[@]}"; do echo "merged $(basename "$part")"; done
}

merge_settings
merge_claude_md
