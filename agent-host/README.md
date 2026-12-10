# agent-host

Runs Claude Code for a client's projects as that client's own Linux user, in a WSL distro of its own (`agents`), with credentials handed out per project, per request, by a broker in your Debian that reads them from 1Password. The agent sees the project at the same path as you do, works on your files, and gets only the secrets the project's list allows, while a grant you opened is open.

The design, its reasons and its accepted risks are in [the spec](../docs/superpowers/specs/2026-12-02-agent-host-credentials-design.md).

## What runs where

- **Your Debian:** `agent` (the wrapper you run), the broker (`agent-broker.service`, a systemd user unit that calls `op.exe`), and `agent-host.service` (a system unit that shares the client folders under `/mnt/wsl` and starts the agent distro).
- **The `agents` distro:** no interop and no Windows drives; one user per client, `agent-<client>`, with its own `~/.claude` and its own rootless Docker; `sshd` on `127.0.0.1:2223` for those users only; the scripts the agent uses (`agent-session`, `agent-secrets`, and the `az` and `storyblok` shims) under `/usr/local`.

## One-time set-up

1. **List the client folders to share,** one per line, in `~/.config/agent-host/clients`. Each is a folder under `~/projects` (e.g. `<client>` for `~/projects/<client>/repos/<repo>`), and becomes the user `agent-<client>`, so it must be lower-case letters, digits, `-` and `_`.
2. **Write each client's list** in `~/.config/agent-broker/<client>.json`: per project, the `op://` references each env file may hold, and optionally `az`, `storyblok`, `mcp` servers with header credentials, and `commands` that need an env file's values. The shape is in the spec's **The broker** section.
3. **Move each project's secrets into 1Password** and replace the values in its env files with `op://` references. On your side, `op run --env-file .env.local -- <command>` still works.
4. **Give agents their own credentials** where they can be limited: a read-only service principal for `az` (and a separate one for `elevated`), a read-only Storyblok token, and so on, each in a 1Password item the list refers to.
5. **Apply the dotfiles** so the broker's unit is in place: `pwsh ./sync.ps1`.
6. **Run the set-up,** from the repo, as yourself: `sudo pwsh ./agent-host/setup.ps1 -OpPath "$(command -v op.exe)"`. Add `-WhatIf` first to see what it would do; it only reads (it does start the `agents` distro, if it's stopped, to look inside). The first run creates the distro and installs its packages, which takes a while. Its output includes messages that look like failures but aren't: dozens of `SyntaxWarning: invalid escape sequence` lines while Debian's azure-cli package installs (Python warning about its docstrings), `Running in rootless-mode without cgroups` from each client user's Docker (the cgroup driver it runs with; containers' CPU and memory limits have no effect), and Claude Code's installer saying `~/.local/bin` isn't on `PATH` (agent sessions put it there). A real failure stops the set-up with a message saying why.
7. **Check it:** `agent status`.
8. **Sign each client user in to Claude:** the first `agent claude` in one of a client's projects starts Claude as that user; run `/login` there once.

Keep Docker Desktop's WSL integration off for the `agents` distro (Docker Desktop's settings, **Resources**, **WSL integration**): agents use their own rootless Docker, and Docker Desktop's containers can reach the Windows drives.

## Daily use

From inside a repo under `~/projects/<client>/repos/`:

- `agent claude [--grant <duration>] [<claude args>…]` starts Claude as the client user, in the same folder. With no grant open for the project, it shows what a grant would let the agent's tools get and asks first; a grant lasts 8 h unless you give `--grant 2h` or similar.
- `agent elevate [--for 30m]` adds the project's `elevated` entries to its grant for a while.
- `agent revoke [<client>]` closes the project's grant, or every grant of a client.
- `agent log [<client>] [--lines <n>]` shows the broker's log: what was asked for and whether it was given, never a value.
- `agent status` checks the distro, `sshd`, the shares, the subordinate ids and the plugin folders, and lists open grants.

The first `agent claude` in a project asks Claude Code's usual trust question. Accept it: the project's MCP servers get their credentials through a `headersHelper`, which Claude Code runs only once the project is trusted.

In the agent's session, `agent-secrets run --env-file .env.local -- <command>` runs a command with the env file's values, as `op run` does for you. Commands listed in a project's `commands` (e.g. `wrangler`) get theirs without it, except through `npx` or `npm run`, which the generated part of the client user's `CLAUDE.md` explains.

A project that runs Supabase needs `[analytics] enabled = false` in its `supabase/config.toml`, for agents as for you: Supabase's log collector can't reach the Docker socket under Docker in WSL.

## Changes

- **A new client, or a new folder in `CLAUDE_CODE_PLUGIN_DIRS`:** add it (to the clients file, or to your settings), then run the set-up again. It adds only what's missing.
- **A change to these scripts in the repo, or to `op.exe`'s path:** run the set-up again; each run copies the scripts, the unit, the broker's `op.exe` path and the agent distro's host key into place. The broker runs from the repo, so `systemctl --user restart agent-broker` picks up its changes.
- Each set-up run restarts `agent-host.service`, which ends running agent sessions.
- Each run, `-WhatIf` included, lists the client folders with their users and uids, and the folders shared read-only with every client user.
- A shared folder that doesn't exist (e.g. no `~/.claude/hooks`) is left out, and the set-up says so; create it and run the set-up again to share it.

## Undo

1. `sudo systemctl disable --now agent-host.service` and `sudo rm /etc/systemd/system/agent-host.service`, then `sudo systemctl daemon-reload`.
2. `systemctl --user disable --now agent-broker.service` and `rm -r ~/.config/systemd/user/agent-broker.service.d`.
3. `wsl.exe --unregister agents`. This deletes the distro and everything in it (client users' homes, their Claude sign-ins, Docker images) and can't be undone.
4. `sudo rm -r /etc/agent-host /usr/local/lib/agent-host` and `rm -r ~/.ssh/agents`.
5. Set the client folders back if you want them readable by others: `chmod 755 ~/projects/<client>`.

`/mnt/wsl/agents` and `/mnt/wsl/agent-broker` go with the next `wsl.exe --shutdown`.

## Accepted risks

The spec's **Accepted risks** section lists them; the main ones: the agent can write anywhere in the client's folder, including `.git` and tool config your own tools run; values in env files that haven't been converted to references are readable by the agent; ports its containers publish are on the shared `localhost`; and containers' CPU and memory limits have no effect in the agent distro (its rootless Docker uses the `cgroupfs` driver, as the `systemd` one fails while other users' processes are hidden).
