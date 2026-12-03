# Agents on the host, with credentials per client: design (WSL)

**Status:** draft for the developer's review (2026-12-02); builder check done the same day, its findings weighed with the developer: the cheap ones are in the design, the rest under **Accepted risks**. Names marked *provisional* may still change. Calls that are Claude's own, not yet agreed by the developer, are marked *(Claude's call)*; decisions the developer still has to make are under **Open questions**, and holes left open on purpose under **Accepted risks**.

**Started:** 2026-12-02, after the [agent sandbox set-up](2026-11-26-agent-sandbox-setup-design.md) proved too slow on WSL and Windows. The decisions and spike results this design rests on are in the [spike record](../plans/2026-12-02-agent-credentials-spikes.md). The implementation plan will be `docs/superpowers/plans/2026-12-02-agent-host-credentials.md` (*provisional*).

## Why

Coding agents run as the developer today, so they can use everything the developer is signed in to:
- the developer's elevated `az` and Storyblok CLI sign-ins, and their MCP sign-ins;
- secrets in plain text in each project's env files (e.g. `.env.local`).

And MCP sign-ins are per machine, not per client: switching between clients' Cloudflare accounts means logging out of Cloudflare MCP and in again.

## Goals

- **The developer's sign-ins stay theirs.** The elevated `az`, Storyblok CLI and MCP sign-ins are out of the agent's reach.
- **The agent still has the tools,** using that client project's own, read-only credentials: `az`, the Storyblok CLI and MCP servers.
- **MCP sign-ins per client,** with no logging out and in when switching.
- **No secrets at rest in files the agent can read.** Env files hold `op://` references to 1Password, resolved when a command runs. The one exception is a tool that must keep a credential on disk to work (the Azure CLI's sign-in): it's signed in only under an open grant, and signed out the next time it's used after the grant has closed (see **Accepted risks**).
- **Elevated credentials can be swapped in** for a while, when the developer chooses. This is rare: the developer normally does writes themselves.
- **The workflow doesn't change.** The developer opens a herdr pane in the client's project and starts the agent there; the agent edits the developer's working tree live; herdr shows its status; the developer reviews and commits.
- **Containers work for the agent,** e.g. a local Supabase, or an Azure Service Bus emulator, without giving it a way to Windows or to another client's files.
- **Generic:** scripts and config hold no client, user or machine names (`<user>`, `<client>`), so they can be lifted out for the team later.

## Non-goals

- **The client projects that stay on Windows.** A second Windows account and a Windows broker come in a later design (decided 2026-12-02: WSL first).
- **Hiding a credential from a process that's been given it.** Once the agent's command holds a value (in its environment, or a tool's token cache), the agent can read it, e.g. by printing the environment. What this design limits is *which* credentials the agent can get (its own client's, read-only ones, from a list only the developer edits), *when* (while the developer has allowed it), and that every request is logged.
- **1Password service accounts and shared vaults per project:** the broker uses the developer's Employee vault (decided 2026-12-02).
- **opencode,** or agents other than Claude Code. The design shouldn't rule them out, but they aren't built or tested.
- **Adding anything to `install.ps1`/`update.ps1`.** The set-up needs root throughout, so it's a script the developer runs (see **Set-up and updates**).

## Anti-goals

- **A route from the agent to Windows:** interop, the Windows drives, or Docker Desktop (whose containers can mount the Windows drives).
- **A route from one client's agent to another client's files or credentials.**
- **The agent reaching the developer's Linux home,** sign-ins (`~/.azure`, `~/.claude/.credentials.json`, `~/.secrets`) or herdr's socket (which controls every pane, including the developer's shells).
- **Something the agent can edit deciding what it's allowed.** The broker's lists, the start-up scripts, the shims and the agent's base settings live where the agent can't write, and only the developer can open a grant. (Files in the shared tree that the developer's own tools later run, such as git's hooks, are under **Accepted risks**.)

## Constraints

- **Decided 2026-12-02** (spike record, **Decisions**): no sandbox VM; a separate agent distro with one Linux user per client; a broker on the `op` CLI in PowerShell 7, using the developer's Employee vault and prompting the developer; WSL first; rootless Docker per client user.
- **WSL 3.0.5.0, Debian 13 in both distros, kernel 6.18,** `util-linux` 2.41 (built with idmapping), PowerShell 7.7.
- **`wsl.exe` drops the terminal's replies,** so herdr's status works only if the agent is started over `ssh`, not through `wsl.exe` (spike record, herdr findings).
- **All WSL distros share one network,** so `localhost` is shared: a client's agent can reach any port listening there, and a container it starts takes the same port as one the developer starts (see **Accepted risks**).
- **This machine's `.wslconfig` sets `instanceIdleTimeout=-1`** (the repo's `wsl/.wslconfig`), so idle distros aren't shut down here; WSL's default is 15 s, so the design doesn't rely on it.
- **Port 2222 on loopback is the developer's Debian `sshd` for the Herdr app** (`linux/sshd_config.d/herdr-wsl.conf`).
- **The repo's conventions:** PowerShell 7 for every script (bash only for `bootstrap.sh`), `-WhatIf` through `Set-DryRun` and `Invoke-Step`, LF line endings, no hard-wrapped Markdown, 2-space indents, Pester tests.

## How it looks to the developer

Before, in a herdr pane:

```
~/projects/<client>/repos/<repo>$ claude
```

After:

```
~/projects/<client>/repos/<repo>$ agent claude
Allow the <client> agent to use these for <repo>, for 8 h?
  az              read-only service principal
  storyblok       read-only token
  env .env.local  4 references
[y/N] y
```

If 1Password has locked since it was last approved, its own prompt (naming `wslhost`) appears now, while the developer is at the keyboard, as the wrapper makes one request before starting the agent. Claude Code then starts in the same pane, in the same folder (the same absolute path), as the client's own Linux user in the agent distro. herdr shows *working*, *blocked* and *done* as before. The grant lasts 8 h, or until the developer runs `agent revoke`; a second session for the same project uses the open grant without asking again.

The developer keeps working in their own Debian, on the same files, and reviews and commits as now.

## Architecture

```
 Developer's Debian (uid 1000)                          Agent distro (interop off, no drives)
 ┌─────────────────────────────────┐                    ┌──────────────────────────────────────────┐
 │ herdr pane: agent claude ───────┼── ssh 127.0.0.1 ──▶│ sshd ─▶ agent-<client>: claude           │
 │      │ control socket (600)     │                    │          ├─ az / storyblok shims          │
 │      ▼                          │   request socket   │          ├─ agent-secrets run -- …        │
 │ agent-broker (user service) ◀───┼── per client ──────┼──────────┘                               │
 │   └─ op.exe ─▶ 1Password        │                    │          └─ rootless dockerd (own)        │
 │                                 │                    │                                          │
 │ ~/projects/<client>/ (700) ─────┼── bind ───────────▶│ /home/<user>/projects/<client>           │
 │   (files stay uid 1000)         │  /mnt/wsl/agents/  │   (id-mapped: agent-<client> ⇄ uid 1000)  │
 └─────────────────────────────────┘                    └──────────────────────────────────────────┘
```

### The agent distro

A WSL distro of its own (name *provisional*: `agents`), Debian 13, installed by the developer with `wsl.exe --install --no-launch`, so no default user (and no uid 1000 account) is created:
- **`wsl.conf`:** `[interop] enabled = false`, `appendWindowsPath = false`; `[automount] enabled = false`, `mountFsTab = false`; `[boot] systemd = true` (rootless Docker runs as a systemd user service); `[user] default = root`, reached only with `wsl.exe -d agents`, which is the developer's.
- **No account with uid 1000.** uid 1000 owns the developer's files and the staging folders, so it stays unassigned there.
- **One Linux user per client,** `agent-<client>` (*provisional*; the prefix keeps client folder names from clashing with system users or breaking Linux's username rules), uids from 2001 *(Claude's call: well clear of the developer's 1000)*, no `sudo`, no `docker` group, home mode 700, its own `~/.claude`.
- **Subordinate ids** for rootless Docker: each client user gets 65,536, from ranges that start above every real uid and don't overlap. Debian's `useradd` already allocates them this way (`SUB_UID_MIN 100000`, `SUB_UID_COUNT 65536` in `/etc/login.defs`); `agent status` checks `/etc/subuid` and `/etc/subgid`, as a range that included 1000 or another client's uid would let that client become it inside a user namespace.
- **Tools installed by the set-up script, as root:** `git`, `libatomic1`, `curl`, `jq`, PowerShell 7, the Azure CLI, Docker's rootless packages and `uidmap`, `openssh-server`; and this design's own scripts (broker client, shims, start script) under `/usr/local`, root-owned. Node comes from the developer's fnm folder, bound read-only at the same path (as the spike did), so `.nvmrc` versions match the developer's. Claude Code is installed per client user (Anthropic's installer, into `~/.local`), so each updates on its own.
- **Interop:** spike (a) showed `.exe` files don't start there, even with `C:` mounted. The `/run/WSL/*_interop` sockets still exist, open to every user, and a client user talking to them directly wasn't tested; as a precaution the start script makes `/run/WSL` mode 700.
- **Other users' processes are hidden:** the start script remounts `/proc` with `hidepid=invisible`, so one client's agent can't read another's command lines (the `az` shim passes a service principal's secret as an argument). Systemd and logind keep working under it (plan, Task 0 spike 5); rootless Docker does once each client user's daemon uses the `cgroupfs` cgroup driver (`~/.config/docker/daemon.json`), which means containers' CPU and memory limits have no effect.

Root in the agent distro reaches everything under `/mnt/wsl`, so it stays the developer's.

### What the agent distro sees of `/mnt/wsl`

`/mnt/wsl` is shared by every distro, so the agent distro sees Docker Desktop's folders there, including `backend.sock`, which every user can write to (spike record). Hiding them is left open (see **Accepted risks**). The agent distro does add its own staging and broker folders there (below), with permissions that keep each client to its own.

### Shares

Each client's folder is shared, whole, at the same absolute path as on the developer's side, so paths in Claude's sessions, error messages and config match:

1. **On the developer's side,** each shared `~/projects/<client>` is mode 700 (today they're 755). The set-up script sets it, and `agent status` checks it: through the id map another client's folder shows with its on-disk mode, so a 755 folder would be readable by every client user.
2. **In the developer's Debian, as root at start-up:** `mount --bind <home>/projects/<client> /mnt/wsl/agents/<client>` for each client listed. `/mnt/wsl/agents` is mode 700, owned by uid 1000.
3. **In the agent distro, as root at start-up:** an id-mapped bind of the staging folder at `/home/<user>/projects/<client>`, mapping `agent-<client>`'s uid to 1000 (`mount --bind -o X-mount.idmap=…`). The agent sees the files as its own, so `git` doesn't refuse them as someone else's; files it creates are the developer's on disk.
4. `/home/<user>` and `/home/<user>/projects` in the agent distro are owned by root, mode 711.

The whole tree is writable by the agent, including each repo's `.git` and ignored tool config that the developer's own tools run (see **Accepted risks**).

**Read-only shares at the developer's paths:** the fnm folder (so Node versions match the developer's), `~/.claude/hooks` and each folder in the developer's `CLAUDE_CODE_PLUGIN_DIRS` (so the merged settings' hook commands and local plugins resolve). They're staged read-only under `/mnt/wsl/agents/.shared/`, and bound at their own paths in the agent distro, with no id map. Adding a plugin folder means re-running the set-up script; `agent status` warns about one that isn't shared.

**The layout in one file:** the set-up script writes `/etc/agent-host/config.json` (root-owned) in both distros: the developer's user and home, the distro, the port, the shared paths, and each client's name, user, uid and gid. The start-up scripts and the agent distro's scripts read it, so nothing there depends on whose `~` it is.

### Starting it all

*(Claude's call, unverified: spike 2.)* One systemd system unit in the developer's Debian (*provisional*: `agent-host.service`), enabled by the set-up script, reading `/etc/agent-host/config.json`, restarting on failure:
1. creates `/mnt/wsl/agents` (700, uid 1000) and `/mnt/wsl/agent-broker/<client>/` (see **The broker**), and makes the client binds and the read-only shares under `/mnt/wsl/agents`;
2. starts the agent distro and holds it open, as the spike did: `wsl.exe -d agents -u root -- <start script>` (with `wsl.exe`'s absolute path). The start script makes `/run/WSL` mode 700, remounts `/proc` with `hidepid`, makes the shares, then runs `sshd -D` in the foreground; the held `wsl.exe` keeps the distro running even where idle distros are shut down. Debian's own `ssh.service` is masked in the agent distro, so only this one `sshd` runs.

The broker (a user unit, below) can't be ordered after a system unit, so it rescans for client folders every 10 s. The developer's Debian starts whenever they open a terminal, so the agent distro comes up with it. `agent claude` checks that `sshd` answers, and says so plainly if it doesn't.

### `agent`: the wrapper

A PowerShell 7 script (*provisional*: `agent`), run through an alias in `bash/.bash_aliases` (`pwsh -NoProfile -File "@DOTFILES@/agent-host/agent.ps1"`; sync doesn't set file modes, so a synced launcher wouldn't be executable), with subcommands:
- **`agent claude [claude args…]`:**
  1. works out the client and project from the current folder (`~/projects/<client>/repos/<repo>/…`); outside one, it stops and says so;
  2. if the project has no open grant, shows the project's list (above) and asks the developer; on yes, opens one through the broker's control socket for 8 h *(Claude's call: a working day, so a pane left open overnight doesn't keep it)*, and makes one request, so any 1Password prompt comes now;
  3. sends the developer's merged Claude config (below) in one ssh call (`agent-receive-config`, the JSON on stdin), then starts Claude in a second (`ssh -t`): `agent-session <same path> -- <args>`, a root-owned script that sets `PATH` (the shims, `~/.local/bin`, the Node version from `.nvmrc` in the shared fnm folder) and `DOCKER_HOST`, as a non-interactive ssh session has neither, then runs `claude` there. Both calls use `-a -x -o ClearAllForwardings=yes`, the client's key under `~/.ssh/agents/`, and a `known_hosts` of their own there, written by the set-up script with the agent distro's host key;
- **`agent elevate [--for 30m]`:** in a project folder, adds that project's elevated list to its grant for the time given (default 30 min, *Claude's call*: long enough for one task, short enough not to be left on).
- **`agent revoke [<client>]`:** closes the grants for the current project, or every project of a client.
- **`agent log [<client>]`:** shows the broker's log.
- **`agent status`:** the agent distro, `sshd`, the shares and their modes, subordinate ids, open grants.

**Grants** last their time, or until `agent revoke`. They don't follow sessions: a session that ends, or a pane that's killed, leaves the grant open until it runs out *(simpler than tracking sessions; agreed 2026-12-02)*.

**`sshd`:** listens on `127.0.0.1:2223` only (*provisional*), keys only, `AllowUsers agent-*`, `DisableForwarding yes`, `PermitUserEnvironment no`, and authorized keys in a root-owned file per user (`AuthorizedKeysFile /etc/ssh/agents/%u`), so the agent can't change who logs in as it. Each client user has its own key under the developer's `~/.ssh/agents/` (no passphrase: the developer's home is mode 700 and the agent can't reach it).

### The developer's Claude config, per client user

Each time `agent claude` starts, the developer's Claude config is merged and written into the client user's `~/.claude`, so the agent behaves like the developer's own Claude Code, and changes apply at the next start *(Claude's call: the sandbox kit merged once at creation; here a merge is cheap)*.
- **Where the merge runs:** on the developer's side, in the wrapper, as uid 1000. Only the result goes over the ssh session, so the agent never sees the developer's unfiltered `settings.json` (which may hold a credential in `env`).
- **What it starts from:** a fixed base each time, not the client user's current `settings.json` (which the agent can edit, and a hook planted there would otherwise be carried into later sessions).
- **What comes in:** the same allowlist as the `claude-user-config` kit: `settings.json`, `CLAUDE.md`, an agent overlay of each (*provisional*: `settings.agent.json`, `CLAUDE.agent.md`), `plugins/known_marketplaces.json`, and `hooks/`. The local plugin folders named in `CLAUDE_CODE_PLUGIN_DIRS` are bound read-only, as folders, at their own paths (folders, not single files, so edits that replace a file are still seen).
- **What stays fixed regardless:** root-owned managed settings in the agent distro (`/etc/claude-code/managed-settings.json`) hold what the agent mustn't change, such as `permissions.disableBypassPermissionsMode: "disable"`.
- **Never:** `.credentials.json`, `history.jsonl`, `sessions/`, `projects/`, `file-history/`, plugin caches, backups or telemetry. Each client user signs in to Claude with `/login` once.
- **Plugins:** marketplaces are added and plugins installed as the client user, the first time and when the merged settings name one it lacks (the kit's step 5). Claude Code updates them after that.
- **How:** the kit's merge logic is bash, and runs inside sandboxes that have no PowerShell. The wrapper gets a PowerShell version of the same rules, with tests; the kit keeps its bash, unchanged *(Claude's call: two copies of the rules, rather than adding PowerShell to every sandbox; the sandbox is no longer the main path)*.
- **herdr's `SessionStart` hook** comes along and exits quietly, as it needs `HERDR_SOCKET_PATH`, which isn't set over ssh. herdr's status still works, as Claude reports it itself.
- **MCP sign-ins** are per client by construction: each client user's OAuth tokens are in its own `~/.claude`.

### The broker

A PowerShell 7 service in the developer's Debian (*provisional*: `agent-broker`), run as a systemd user unit, as the developer. It has two kinds of socket:
- **The control socket,** in the developer's `$XDG_RUNTIME_DIR`, mode 600: only the developer's processes reach it. It's the only way to open, elevate or revoke a grant, and to read the log.
- **One request socket per client,** `/mnt/wsl/agent-broker/<client>/broker.sock`. The folder is created by `agent-host.service` as root, owned by uid 1000 with the client user's gid, mode 750; the broker (uid 1000) creates the socket in it, mode 666. The folder's mode is what restricts it, as a non-root process can't give a file a group it isn't in *(Claude's call: file permissions tell the broker which client is calling, so it needs no peer-credential lookup)*. It accepts two requests, each naming the project (the client and shims take it from the current folder):
  - **"is a grant open?"**, answered with whether a grant is open and whether it's elevated (the `az` shim asks before every call);
  - **"resolve"**, by kind: the references in an env file (`env`, which sends them), or the project's `az`, `storyblok` or one MCP server's headers (which send none, as the agent can't read the lists; the broker takes them from the list, elevated ones while elevated). The broker answers only if a grant is open for that client and project and, for `env`, every reference is on that project's list (or its elevated list, while elevated); then it resolves each with `op.exe read`.
- **Lists, per client:** `~/.config/agent-broker/<client>.json` in the developer's home (*provisional* path and shape):

  ```json
  {
    "projects": {
      "<repo>": {
        "env": { ".env.local": ["op://Employee/<item>/<field>", "…"] },
        "az": { "tenant": "op://…", "clientId": "op://…", "secret": "op://…" },
        "storyblok": { "login": "<email>", "token": "op://…", "region": "eu" },
        "mcp": { "<server>": { "type": "http", "url": "https://…", "headers": { "Authorization": "Bearer op://…" } } },
        "commands": { "wrangler": [".env.cloudflare"] },
        "elevated": { "az": { "…": "…" } }
      }
    }
  }
  ```

  For env files, the list is the set of references the file may hold; the file itself says which variable gets which. In an MCP header, the reference runs from `op://` to the end of the value, and anything before it (e.g. `Bearer `) is kept. `commands` (*provisional* name) names CLIs that take their credentials from environment variables, each with the env files (from that project's `env`) to resolve for it; see **Command shims**.
- **Log:** one line per request: time, client, project, purpose, each reference, allowed or refused, never a value; control characters and newlines in what the caller sent are stripped, so a line can't be faked. In `~/.local/state/agent-broker/log` (*provisional*).
- **1Password's own prompt** names `wslhost`, not the broker, so it can't tell the developer what asked; the wrapper's grant prompt does that.

### Env files

Each project's `.env.local` holds `op://` references instead of values, e.g.:

```
# before
STORYBLOK_PREVIEW_TOKEN=<value>
# after
STORYBLOK_PREVIEW_TOKEN=op://Employee/<client> <repo> Storyblok/preview token
```

Moving the values into 1Password items, and listing the references for the broker, is the developer's step, per project.

On the developer's side, nothing changes but the file: `op run --env-file .env.local -- <command>` resolves it, with no list (see **Accepted risks**). In the agent distro, `agent-secrets run` does the same through the broker, which refuses references not on the project's list. Starting Aspire is `op run --env-file .env.local -- aspire run` for the developer and `agent-secrets run --env-file .env.local -- aspire run` for the agent.

**`agent-secrets run [--env-file <file>…] -- <command>`** (*provisional*) reads the env file, asks the broker for its references, and runs the command with the values in its environment, as `op run` does. Next.js and Vite keep a value already in the environment over `.env.local`, so a dev server that also reads the file itself keeps the resolved values; other tools are checked per project.

### In the agent distro: the shims

On every client user's `PATH`, root-owned:
- **`az`:** a shim ahead of the real `az`. Every time it runs, it asks the broker whether the project's grant is open; if not, it deletes the project's `az` folders and stops with a plain message; if open but not elevated, it deletes the elevated folder, so elevated access ends with the elevation. Then it asks for the project's service principal, and sets `AZURE_CONFIG_DIR` to a folder per project and kind (read-only or elevated, as the broker's answer says), signs in with it (`az login --service-principal … --password`) if that folder isn't signed in, and runs the real `az`. The Azure CLI keeps service principal entries in plain text on Linux, so the read-only secret is on disk from the first `az` call under a grant until the first call after it closes.
- **`storyblok`:** a shim that sets the Storyblok CLI's token variables from the broker for that one command.
- **Command shims** *(provisional name)*: for each command in the project's `commands`, a generated shim that runs `agent-secrets run --env-file <file>… -- <command>`, so the agent runs `wrangler …` as usual and gets the project's token. A CLI that can run in CI with a token in its environment (e.g. `wrangler` with `CLOUDFLARE_API_TOKEN`, the AWS CLI with `AWS_ACCESS_KEY_ID` and friends) needs only a list entry and an env file, no code. The shims are written per project by the config step at each `agent claude` (in the client user's home, so the agent can change them; the broker's lists still decide what resolves) and come first on the session's `PATH` after the root-owned shims. `npx <command>` and `npm run` scripts find the project's `node_modules/.bin` first and bypass them, so the generated part of the client user's `CLAUDE.md` names the commands and says to use `agent-secrets run` there. Tools that keep a sign-in on disk, or need elevation to swap credentials, still get a shim of their own, as `az` does.
- **MCP servers with header credentials:** defined per client user (in its `~/.claude.json`, with `headersHelper` calling the broker's client), not in the project's committed `.mcp.json`, which the developer and teammates also use. The helper runs on each connect, with a 10 s limit, which is why the wrapper gets 1Password unlocked before Claude starts. OAuth-based servers (e.g. Cloudflare's) need no broker: the client user signs in once.

### Containers: rootless Docker per client user

Each client user runs its own Docker daemon without root (Docker's rootless mode, as a systemd user service started by itself with `loginctl enable-linger`), with its own images, containers and volumes under its home, and `DOCKER_HOST` pointing at its own socket. Nothing reaches Docker Desktop. Images are downloaded and stored once per client user, which costs disk in the agent distro. Ports its containers publish are on the shared `localhost` (see **Accepted risks**).

## Set-up and updates

A PowerShell 7 set-up script (*provisional*: `agent-host/setup.ps1`), run by the developer with `sudo`, supporting `-WhatIf`. It creates the distro, users, keys, subordinate ids, `sshd` and units, sets the client folders' modes, and installs this design's scripts into the agent distro. Run again, it adds new clients and updates the installed scripts from the repo, changing nothing else; that is how changes in the repo reach the agent distro.

## Configuration

| Setting | Where | Who edits | Why |
|---|---|---|---|
| The clients to share | `~/.config/agent-host/clients` (*provisional*), read by the set-up script, which writes `/etc/agent-host/config.json` for the rest | developer | which `~/projects/<client>` folders the agent distro gets |
| Each client's credential lists | `~/.config/agent-broker/<client>.json` | developer | what each project's agent may ask for |
| The developer's agent overlays | `~/.claude/settings.agent.json`, `~/.claude/CLAUDE.agent.md` | developer | what should differ for agents (e.g. a plugin off) |
| `sshd` port | the agent distro's `sshd` config and the wrapper | set-up script | 2223 (2222 is the developer's own `sshd` for herdr) |
| Grant length | the wrapper, overridable per call | developer | 8 h by default (above) |
| Elevation length | `agent elevate`, overridable per call | developer | 30 min by default (above) |

## Where it lives in the repo

*(Claude's call, provisional.)* A folder named for the tool, `agent-host/`, holding the wrapper, the broker, `agent-secrets`, the shims, the config-merge module, the agent distro's start script, the systemd units and the set-up script, all PowerShell 7, with Pester tests under `tests/`. The `claude-user-config` kit is unchanged.

## Spikes before the plan relies on them

Each is a small check on this machine, with the developer running the steps that need root, using test users with uids 2001 and 2002 (not 1000, which would map to itself):
1. **Shares:** in the agent distro, an id-mapped bind from `/mnt/wsl` at the developer's path. As the client user: edit a file, run `git status`, `git diff`, a lint and a test. Check the developer sees the file as theirs, and a second client user can't reach the folder with it at 700 (and could at 755, to prove the check matters).
2. **Start-up:** `agent-host.service` making the binds and holding the agent distro with `wsl.exe` from a systemd unit (root, no terminal, interop through the fallback socket); the broker as a systemd user unit calling `op.exe` (spike (b) ran from a terminal session, not a unit); after `wsl --shutdown` and a fresh terminal, everything comes back.
3. **Rootless Docker:** for one client user, `supabase start`, Aspire starting a container, and a Service Bus emulator compose file; check each uses that user's own daemon (`DOCKER_HOST`), and the containers are reachable from the developer's Windows browser.
4. **The broker's sockets:** a PowerShell listener on a request socket under `/mnt/wsl`, reached from the agent distro by the one client user allowed and refused for another; and a control socket in `$XDG_RUNTIME_DIR` that the agent distro can't reach.
5. **Hidden processes:** `/proc` with `hidepid=invisible` in the agent distro hides one client user's processes from another, and systemd, logind and rootless Docker still work.

The `agents-spike` distro and its shares are removed (`r2-undo.sh`, `pkill -f 'sshd -D'`, and the spike's ssh key) before the real distro is made, as the developer's step.

## Accepted risks

Holes the design knows about and leaves open, as the developer judges them unlikely to be used against them in practice (they rarely leave an agent unattended for long). Each says what would make it worth closing.

- **The shared network (decided 2026-12-02):** all WSL distros share one network, so a client's agent can reach anything listening on `localhost`: another client's containers, the developer's dev servers, the Aspire dashboard (which can run resource commands), and services Windows exposes to WSL. Accepted for now. **If revisited:** firewall the agent users with nftables rules matched on their uids (`meta skuid`), which would also cover their rootless containers' traffic; it affects every distro, as the network is shared, and is unverified.
- **Tool config in the working tree (decided 2026-12-02):** ignored files the developer's own tools act on stay writable by the agent, e.g. a hook in `.claude/settings.local.json`, `.vscode/tasks.json`, `.envrc`, so an agent could plant something that later runs as the developer. Accepted for now. **If revisited:** bind them read-only in the agent distro, as `.git` is.
- **Git hooks and config (decided 2026-12-02):** the agent can write each repo's `.git`, so it could add a hook or a `core.fsmonitor` command that the developer's next `git status` or commit runs as the developer, with the developer's sign-ins and Windows. **If revisited:** bind each repo's `.git` read-only in the agent distro (the agent doesn't stage or commit); `git status` then can't refresh the index, which needs checking.
- **Env file references resolved by the developer (decided 2026-12-02):** the agent can add a reference to `.env.local` (another client's secret, or an elevated one) and code that sends its value somewhere it can read; the developer's plain `op run` would resolve it. **If revisited:** the developer resolves env files through the broker too (`agent-secrets run` on the control socket), so the project's list applies to both.
- **Docker Desktop under `/mnt/wsl` (accepted 2026-12-02, spike record):** the agent distro sees Docker Desktop's folders, and `backend.sock` is writable by every user; if any endpoint can turn on Docker for the agent distro, a container could reach the Windows drives. **If revisited:** make `/mnt/wsl` a slave mount in the agent distro, bind what it needs elsewhere, and cover the rest with an empty tmpfs (unverified, including Docker Desktop starting after the agent distro).
- **Grants don't follow sessions (decided 2026-12-02):** a grant stays open for its full time after its last session ends, so an agent started later in that project gets it without a prompt. **If revisited:** sessions take holds on a grant, and the broker closes it when the last one ends (checking the wrapper's process, for killed panes).
- **`az`'s secret on disk after a grant (decided 2026-12-02):** the service principal's secret stays in the project's `az` folder after the grant closes, until `az` is next run there. **If revisited:** a root-owned helper in the agent distro, called by the broker when a grant closes, deletes the folder.

## Open questions

- **Plain-text secrets still in the tree:** until every repo's env files are converted, the agent can read them, along with `local.settings.json`, `appsettings.Development.json` and any token in a `.git/config` remote URL. `agent status` could warn about env files with values that aren't `op://` references, and remote URLs with credentials. Converting them is the developer's work, per project.
- **Aspire parameters:** Aspire's user secrets are in the developer's `~/.microsoft/usersecrets`, which the agent can't reach, so an AppHost that reads parameters from them will fail or ask for them in the agent distro. To decide per project: the parameters as `op://` references through `agent-secrets run` (Aspire reads `Parameters__<name>` from the environment; unverified).
- **Read-only credentials per project:** a service principal with Reader rights per Azure subscription, and a read-only Storyblok token, made by the developer in each service; whether Storyblok has a read-only token the CLI can use is to be checked per space.
- **The Storyblok CLI's variables:** **answered (2026-12-03, plan Task 0 Findings):** the current CLI (4.29.0) reads `STORYBLOK_LOGIN`, `STORYBLOK_TOKEN` and `STORYBLOK_REGION`, and only when all three are set, so a project's `storyblok` list holds `login`, `token` and `region`.

## Basis

| Claim | Status | How |
|---|---|---|
| A separate distro with interop off can't start `.exe` files, even with `C:` mounted | Verified | spike record, (a) round 2 continued; talking to `/run/WSL` sockets directly wasn't tested, hence the precaution |
| The agent distro runs Node tools at the developer's speed | Verified | spike record: lint and test timings |
| `op.exe` works from a background process in WSL, with one prompt that holds | Verified, from a terminal and from a systemd user unit | spike record, (b); plan, Task 0 spike 2 (one prompt per WSL start, then calls a minute apart without one); the 10-minute expiry and a second process: unverified |
| herdr shows status for Claude started over `ssh`, not through `wsl.exe` | Verified | spike record, herdr findings |
| herdr's hook exits quietly without `HERDR_SOCKET_PATH` | Verified | read `~/.claude/hooks/herdr-agent-state.sh`: `[ -n "${HERDR_SOCKET_PATH:-}" ] \|\| exit 0` |
| This machine's `.wslconfig` turns off idle shutdown; port 2222 is the developer's herdr `sshd` | Verified | `wsl/.wslconfig` (`instanceIdleTimeout=-1`), `linux/sshd_config.d/herdr-wsl.conf` (`Port 2222`) |
| The client folders under `~/projects` are 755 today | Verified | `ls -ld ~/projects/*/` |
| `mount` here supports id-mapped mounts; `X-mount.idmap` exists from util-linux 2.39; the kernel supports id-mapped ext4 (5.12) and tmpfs (6.3) | Verified | `mount --version` (2.41.5, built with `idmapping`); util-linux 2.39 release notes; `mount_setattr(2)` |
| Id-mapped binds from `/mnt/wsl` work in WSL's kernel | Verified | plan, Task 0 spike 1: `X-mount.idmap=b:1000:2001:1` (the on-disk id first, the opposite of `mount(8)`'s description) showed the developer's files as `agent1`'s, files `agent1` wrote were uid 1000 on disk, and git raised no "dubious ownership" |
| `wsl.exe` can start and hold the agent distro from a Debian systemd unit | Verified | plan, Task 0 spike 2: a system unit ran `sshd -D` in the spike distro through `wsl.exe`, and came back by itself after `wsl.exe --shutdown` |
| `wsl.conf`'s `[interop]`, `[automount]`, `[boot] systemd` and `[user] default` keys as used | Verified | Microsoft's WSL config docs |
| Rootless Docker needs `uidmap` and 65,536 subordinate ids; systemd is optional; `enable-linger` starts the daemon by itself | Verified | Docker's rootless docs and troubleshooting page; neither mentions WSL |
| Rootless Docker runs per user in a WSL distro, and the Supabase CLI and Aspire use it through `DOCKER_HOST` | Verified | plan, Task 0 spike 3: `hello-world`, a Service Bus emulator, an Aspire AppHost's container and Supabase ran on one client user's daemon with only `DOCKER_HOST` set, reachable from the Windows browser. Supabase needs `[analytics] enabled = false` in the project's `config.toml`, as the developer's own Supabase on Docker in WSL does; with `hidepid` on, the daemon needs the `cgroupfs` cgroup driver (spike 5) |
| `headersHelper` gives a remote MCP server's headers from a command's JSON output, on each connect | Verified | Claude Code's MCP docs: 10 s limit, overrides static `headers`, run without Claude's credential variables (the broker's client needs none) |
| Managed settings in `/etc/claude-code/managed-settings.json` override user settings | Verified | Claude Code's managed-settings and settings docs: nothing in the user's own settings overrides a managed key (plan, Task 0 Findings) |
| Next.js and Vite keep a value already in the environment over `.env.local` | Verified | Next.js environment-variable guide (`process.env` is checked first); Vite's env guide ("already exist … highest priority") |
| The Azure CLI keeps service principal entries in plain text on Linux, under `AZURE_CONFIG_DIR`; the secret is passed with `--password` | Verified | Microsoft's MSAL-based Azure CLI page ("plaintext files on Linux"), its configuration page, and the `az login` reference; that the entries hold the secret itself is inferred, so the design treats the folder as holding it |
| PowerShell can serve a Unix socket, reachable from another distro through `/mnt/wsl` | Verified | .NET's `UnixDomainSocketEndPoint` docs, a local test, and plan, Task 0 spike 4: a `pwsh` listener in Debian answered `agent1` in the agent distro, and the folder's mode refused `agent2` |
