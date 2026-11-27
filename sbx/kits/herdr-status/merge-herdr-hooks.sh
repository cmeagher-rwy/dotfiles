#!/usr/bin/env bash
set -euo pipefail

# Adds hooks that send Claude Code's status to herdr to a Claude Code settings.json, keeping the hooks already there.
# Usage: merge-herdr-hooks.sh <settings.json>
# The states match what Claude Code reports itself outside a sandbox. A hook already present (same matcher and
# command) isn't added again, so a re-run changes nothing. Prints one line saying what it did.

if [[ $# -ne 1 ]]; then
  echo "usage: merge-herdr-hooks.sh <settings.json>" >&2
  exit 2
fi
settings=$1
status=/usr/local/lib/herdr-status/herdr-status.sh

if [[ -f "$settings" ]]; then current=$(cat "$settings"); else current='{}'; fi

jq --arg status "$status" '
  # 5 seconds: the script only walks /proc and writes a few bytes, and these hooks run before Claude carries on.
  def hook($args): {hooks: [{type: "command", command: "\($status) \($args)", timeout: 5}]};
  def without_repeats:
    reduce .[] as $group ({seen: [], groups: []};
      ($group.matcher // "") as $m
      | .seen as $seen
      | [($group.hooks // [])[] | select(([$m, .command] | IN($seen[])) | not)] as $new
      | if ($new | length) == 0 then .
        else .groups += [$group + {hooks: $new}] | .seen += [$new[] | [$m, .command]]
        end)
    | .groups;
  {
    SessionStart: [hook("idle")],
    UserPromptSubmit: [hook("working")],
    PermissionRequest: [hook("blocked permission")],
    PreToolUse: [{matcher: "AskUserQuestion"} + hook("blocked question")],
    Elicitation: [hook("blocked question")],
    PostToolUse: [hook("working")],
    ElicitationResult: [hook("working")],
    Stop: [hook("done")],
    StopFailure: [hook("error")],
    SessionEnd: [hook("clear")]
  } as $ours
  | .hooks = reduce ($ours | to_entries[]) as $e (.hooks // {}; .[$e.key] = ((.[$e.key] // []) + $e.value | without_repeats))
' <<< "$current" > "$settings.tmp"
mv "$settings.tmp" "$settings"
echo "added herdr status hooks to $settings"
