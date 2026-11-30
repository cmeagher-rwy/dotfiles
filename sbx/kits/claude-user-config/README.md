# claude-user-config

A `sbx` mixin kit that brings your own Claude Code config into a `claude` sandbox when it's created, so the agent inside behaves like the one on your machine: your settings (including your permission mode), your `CLAUDE.md`, your plugins and their marketplaces.

It runs once, at creation, after the `claude` kit has written the sandbox's own `~/.claude/settings.json` and `CLAUDE.md`. A sandbox takes a snapshot of your config that day: to pick up later changes, recreate the sandbox.

## What it does

1. **Merges `settings.json`:** `sbx`'s, then yours, then your sandbox overlay (`settings.sandbox.json`), each over the one before. Hook lists are joined per event instead of replaced, so `sbx`'s own hooks keep working; a hook already present (same matcher and command) isn't added twice. Hooks that only run on Windows are left out, with a line in the log for each: a command that starts with `powershell` or `cmd` (with or without `.exe`), or names a Windows drive path (`C:\` or `C:/`). This lets a Windows host's own `settings.json` be used; `pwsh` is kept, as PowerShell also runs on Linux. A `null` in your files counts as "not set" and doesn't remove `sbx`'s value. Settings in your `settings.json` that may hold a credential are left out, each logged by name (never its value): `env` entries whose name contains `TOKEN`, `KEY`, `SECRET`, `PASSWORD` or `CREDENTIAL`, and the helpers Claude Code runs to fetch one (`apiKeyHelper`, `awsAuthRefresh`, `awsCredentialExport`, `otelHeadersHelper`). In a sandbox they'd sit in plain text, outside the proxy; give the sandbox a credential as an `sbx` secret instead, or set the entry in your overlay if it's safe there.
2. **Turns bypass-permissions mode off** (`permissions.disableBypassPermissionsMode: "disable"`), unless `allowBypass` is `"true"`. The `claude` kit always starts `claude --dangerously-skip-permissions`; with bypass mode off, that flag is ignored and Claude Code starts in your `defaultMode` (or its own default, which asks before acting, if you don't set one). `sbx`'s own settings set `defaultMode` to `bypassPermissions`, so the kit drops a `bypassPermissions` default too, and logs it. With `allowBypass: "true"` the kit leaves the key alone, so a value you set yourself still applies.
3. **Builds `CLAUDE.md`:** `sbx`'s guidance, then a `# The user's own instructions` heading, your `CLAUDE.md`, and your `CLAUDE.sandbox.md`. At creation `sbx` writes its guidance after the kit runs, between its `<!-- sbx:guidance -->` markers at the top, and keeps the kit's text below. Whatever `CLAUDE.md` held before the kit's first run is kept as `~/.claude/.CLAUDE.sbx.md`, so running the merge again gives the same file.
4. **Clones GitHub over HTTPS:** the sandbox has no SSH key, and its network policy holds port 22 for approval, so the kit sets `CLAUDE_CODE_PLUGIN_PREFER_HTTPS=1` in the merged settings' `env` (unless you set it), which stops Claude Code probing `ssh -T git@github.com` before each GitHub `owner/repo` clone, at creation and on later plugin updates. It also sets git's `url."https://github.com/".insteadOf` for `git@github.com:` and `ssh://git@github.com/`, for sources given as SSH URLs.
5. **Adds marketplaces and installs plugins:** every marketplace named in `extraKnownMarketplaces` or after the `@` of an enabled plugin, taking its source from `extraKnownMarketplaces` or `known_marketplaces.json`, then every plugin the merged settings enable. A marketplace with no source in either (such as `anthropic-plugin-directory`) is left to Claude Code. A failure is logged and the sandbox is still created.

Nothing else from `~/.claude` comes in: never credentials, history, sessions, projects, file history, plugin caches or backups.

## What the recipe supplies

Read-only mounts. Every one is optional: leave out the entry for a file you don't have (`sbx` would create an empty folder at a missing host path), and the kit logs that it skipped it.

| Host path | Sandbox path | Why |
|---|---|---|
| `~/.claude/settings.json` | `/opt/host-claude/settings.json` | your settings |
| `~/.claude/CLAUDE.md` | `/opt/host-claude/CLAUDE.md` | your instructions |
| `~/.claude/settings.sandbox.json` | `/opt/host-claude/settings.sandbox.json` | what should differ inside a sandbox, e.g. a plugin turned off |
| `~/.claude/CLAUDE.sandbox.md` | `/opt/host-claude/CLAUDE.sandbox.md` | instructions only for inside a sandbox |
| `~/.claude/plugins/known_marketplaces.json` | `/opt/host-claude/plugins/known_marketplaces.json` | where each marketplace comes from (its host paths are ignored) |
| `~/.claude/hooks/` | the same absolute path as on the host | so hook commands that name an absolute path resolve |
| any folder your settings name by absolute path, e.g. `CLAUDE_CODE_PLUGIN_DIRS`'s | the same absolute path as on the host | so local plugins load unchanged |

In an `sbxenv.yaml`, each is an `additionalWorkspaces` entry with `readOnly: true`. Use paths on the host that runs `sbx`: Linux paths for `sbx` in WSL or Linux, Windows paths for `sbx.exe`.

Skills in `~/.claude/skills` aren't copied: inside a sandbox that folder is `sbx`'s shared skills store, linked in read-only. Add your own skills to the store on the host with `sbx skills import`.

## Hosts it allows

| Host | Why |
|---|---|
| `http-intake.logs.us5.datadoghq.com`, `browser-intake-us5-datadoghq.com` | Claude Code's operational telemetry (the two Datadog intake hosts its network docs mention), which it sends outside a sandbox too. Denied, it queues an approval request in every sandbox. Turning telemetry off instead (`DISABLE_TELEMETRY=1`) also turns off Claude Code's feature-flag fetching, and with it synced skills and plugins, among others. |

## Arguments

| Name | Values | Default | Meaning |
|---|---|---|---|
| `allowBypass` | `"true"`, `"false"` | `"false"` | `"true"` leaves bypass-permissions mode available |

## Log

`/tmp/claude-user-config.log` in the sandbox lists each item merged, skipped, added, installed or failed. Check it with `sbx exec <sandbox> cat /tmp/claude-user-config.log`.

## Scripts

Installed at `/usr/local/lib/claude-user-config/`, and usable on their own:

- `merge-claude-config.sh <src-dir> <dst-dir> <true|false>`: steps 1 to 3, and step 4's `env` setting.
- `list-claude-marketplaces.sh <settings.json> [<known_marketplaces.json>]`: prints `<name> <source>` per marketplace needed, `-` when its source is unknown.
- `install-claude-plugins.sh <settings.json> [<known_marketplaces.json>]`: step 4's git setting, and step 5; always exits 0.
