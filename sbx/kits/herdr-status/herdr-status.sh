#!/usr/bin/env bash
set -euo pipefail

# Sends Claude Code's status to its terminal as an OSC 7501 record, the code herdr reads an agent's status from.
# Usage: herdr-status.sh <idle|working|done|blocked|error|clear> [<kind>]
# Run as a Claude Code hook. Hooks have no /dev/tty, and a hook's terminalSequence output doesn't allow OSC 7501, so
# it writes to the pty of its nearest parent process that has one: Claude itself. A record is written only when it
# differs from the last one sent to that pty, except idle, which a new session sends at its start: a session that ended
# without a SessionEnd hook leaves idle as the last record, and the new one must still reach its terminal. It always
# exits 0, as a failing hook can block the user's prompt.

trap 'exit 0' EXIT

log="${TMPDIR:-/tmp}/herdr-status.log"
state_dir="${TMPDIR:-/tmp}/herdr-status"
state=${1:-}
kind=${2:-}

# The hook's input isn't used, but is read so Claude Code's write to it never fails.
if [[ ! -t 0 ]]; then cat > /dev/null || true; fi

note() { echo "$(date -u +%FT%TZ) $*" >> "$log" 2>/dev/null || true; }

case "$state" in
  idle | working | done | blocked | error) record="state=$state:app=claude-code" ;;
  clear) record="state=clear" ;;
  *) note "skipped unknown state '$state'"; exit 0 ;;
esac
if [[ "$state" == blocked && -n "$kind" ]]; then record+=":kind=$kind"; fi

# Prints a process's parent ID, from /proc/<pid>/stat (its fourth field, after the command name in brackets).
parent_of() {
  local stat
  stat=$(< "/proc/$1/stat") || return 1
  stat=${stat##*) }
  read -r _ ppid _ <<< "$stat"
  echo "$ppid"
}

tty=''
pid=$(parent_of $$) || pid=0
while [[ "$pid" -gt 1 ]]; do
  target=$(readlink "/proc/$pid/fd/0" 2>/dev/null) || target=''
  if [[ "$target" == /dev/pts/* ]]; then tty=$target; break; fi
  pid=$(parent_of "$pid") || pid=0
done
if [[ -z "$tty" ]]; then note "no terminal found for $state"; exit 0; fi

state_file="$state_dir/${tty//\//_}"
if [[ "$state" != idle && -f "$state_file" && "$(< "$state_file")" == "$record" ]]; then exit 0; fi

if ! printf '\033]7501;%s\007' "$record" > "$tty" 2>/dev/null; then note "could not write $state to $tty"; exit 0; fi
if ! { mkdir -p "$state_dir" && echo "$record" > "$state_file"; } 2>/dev/null; then note "could not save the last status to $state_dir"; fi
exit 0
