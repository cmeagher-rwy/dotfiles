# herdr-status

A `sbx` mixin kit that makes herdr show a sandboxed Claude Code's status (working, done, blocked and so on) and list it with Claude's icon, as it does for Claude Code running outside a sandbox.

## Why it's needed

Claude Code reports its own status to terminals that support it, with the OSC 7501 escape code. It only starts doing so once the terminal answers its `OSC 7501 ; ?` question at startup. `sbx` passes a sandboxed program's output through to your terminal, but not the terminal's answers back in, so Claude Code in a sandbox never hears back and stays silent. This kit sends the same records from Claude Code hooks instead. If `sbx` starts passing answers back in, Claude Code reports its own status and this kit can go.

## What it does

At creation, it adds these hooks to the sandbox's `~/.claude/settings.json`, keeping the hooks already there (a hook already present isn't added twice, so it works whichever kit merges first):

| Claude Code event | Status sent |
|---|---|
| `SessionStart` | `idle` |
| `UserPromptSubmit` | `working` |
| `PermissionRequest` | `blocked`, kind `permission` |
| `PreToolUse` on `AskUserQuestion`, `Elicitation` | `blocked`, kind `question` |
| `PostToolUse`, `ElicitationResult` | `working` |
| `Stop` | `done` |
| `StopFailure` | `error` |
| `SessionEnd` | `clear` |

Each hook runs `herdr-status.sh`, which writes a record such as `ESC ]7501;state=blocked:app=claude-code:kind=permission BEL` to Claude's terminal. `app=claude-code` is what gives Claude's icon. The states and fields match what Claude Code sends itself outside a sandbox.

Hooks have no `/dev/tty`, and a hook's `terminalSequence` output only allows a few escape codes, not OSC 7501. So the script finds the terminal by walking up from its own process to the nearest parent whose input is a pty (Claude), and writes there. It writes only when the record differs from the last one sent to that pty, so `PostToolUse`, which runs after every tool call, costs almost nothing. `idle`, sent at a session's start, is always written: a session that ended without `SessionEnd` (e.g. killed) leaves `idle` as the last record, and the next session on that pty must still show its status. It always exits 0, so a failure can't block a prompt.

In a terminal that doesn't read OSC 7501, the records are ignored.

## What the recipe supplies

Nothing: no mounts and no arguments.

## Log

`/tmp/herdr-status.log` in the sandbox has the install-time merge, and any record the script couldn't send (no terminal found, a failed write, an unknown state). Check it with `sbx exec <sandbox> cat /tmp/herdr-status.log`. To see what herdr received, run `hc get <terminal>` on the host and read its `status`.

## Scripts

Installed at `/usr/local/lib/herdr-status/`:

- `herdr-status.sh <idle|working|done|blocked|error|clear> [<kind>]`: sends one record; `<kind>` is used with `blocked` (`permission`, `question` or `auth`).
- `merge-herdr-hooks.sh <settings.json>`: adds the hooks above.
