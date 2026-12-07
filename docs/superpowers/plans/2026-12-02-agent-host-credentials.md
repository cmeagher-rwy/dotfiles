# Agents on the host, with credentials per client (WSL): Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** The developer starts Claude Code from a herdr pane with `agent claude`, and it runs as that client's own Linux user in a separate WSL distro, editing the developer's working tree live, with only that project's read-only credentials, resolved from the developer's 1Password by a broker the developer grants.

**Architecture:** A new `agent-host/` folder holds PowerShell 7 modules and scripts: the wrapper `agent` (developer's side), the broker `agent-broker` (a systemd user service in the developer's Debian, calling `op.exe`), the agent distro's scripts (`agent-session`, `agent-secrets`, the `az`/`storyblok` shims, `agent-receive-config`), a PowerShell port of the Claude config merge, the start-up scripts for both distros, systemd units, and a set-up script the developer runs with `sudo`. Logic lives in modules with Pester tests; the scripts are thin.

**Tech Stack:** PowerShell 7.7 (.NET `UnixDomainSocketEndPoint`, a runspace pool), Pester 6, WSL 3.0.5.0 with Debian 13 distros, systemd, OpenSSH, util-linux 2.41 id-mapped mounts, Docker rootless, the 1Password CLI (`op.exe` 2.42.0), Claude Code, fnm's Node installs, herdr.

**Spec:** `docs/superpowers/specs/2026-12-02-agent-host-credentials-design.md`. Background and the spikes so far: `docs/superpowers/plans/2026-12-02-agent-credentials-spikes.md`.

## Global Constraints

- **Generic:** nothing under `agent-host/` or `tests/fixtures/agent-host/` names a client, project, user, machine or vault; they're passed in or read from the developer's config. Docs use `<user>`, `<client>`, `<repo>`. Made-up references in fixtures use `op://Vault/…`. Task 1 extends the repo's generic-names test to these folders.
- **Names are provisional:** `agent-host/`, `agent` (subcommands `claude`, `elevate`, `revoke`, `log`, `status`), `agent-broker`, `agent-secrets`, `agent-session`, `agent-receive-config`, the distro `agents`, users `agent-<client>`, `agent-host.service`, `/etc/agent-host/config.json`, `settings.agent.json`, `CLAUDE.agent.md`, `~/.config/agent-host/clients`, `~/.config/agent-broker/<client>.json`, `~/.local/state/agent-broker/log`, `~/.config/agent-az/`, port `2223`. Rename everywhere at once if the developer changes one.
- **Values from the spec:** client uids and gids from 2001; subordinate ids from `useradd`'s defaults (`100000`, `65536` each); grant 8 h; elevation 30 min; durations written `30m`, `8h`; `sshd` on `127.0.0.1:2223`; client folders mode 700; `/mnt/wsl/agents` 700 uid 1000; broker folder 750 uid 1000 with the client's gid, socket 666; control socket `$XDG_RUNTIME_DIR/agent-broker.sock`, 600; `/run/WSL` 700 and `/proc` with `hidepid=invisible` in the agent distro; MCP `headersHelper` answers within 10 s (the client gives up at 8 s).
- **`/etc/agent-host/config.json`** (root-owned, 644, written by `setup.ps1` in both distros) is the one place the scripts learn the machine's layout: `{ "user", "home", "distro", "port", "fnmDir", "shared": ["<absolute path>", …], "clients": [{ "name", "user", "uid", "gid" }] }`. `shared` is the fnm folder, `~/.claude/hooks` and each folder in the developer's `CLAUDE_CODE_PLUGIN_DIRS`, all read-only in the agent distro.
- **Never to the agent distro:** the developer's unfiltered `settings.json`, `.credentials.json`, `history.jsonl`, `sessions/`, `projects/`, `file-history/`, plugin caches, backups, telemetry, or `~/.claude` as a whole; the broker's lists; the control socket.
- **Secrets:** Claude never asks for, sees, prints or writes down a token, and doesn't read `.env.local`, `~/.secrets`, `~/.claude/.credentials.json`, `~/.ssh/*` or `*-key.pem`. The broker's log and every error message name references, never values. Tests use fake resolvers and made-up references only, with `HOME` set to a temp folder.
- **The developer's steps:** anything with `sudo` or root (in either distro), anything run as a client user (it needs the keys under `~/.ssh/agents/`), creating or removing the distro, `wsl.exe --shutdown`, 1Password items, service principals and tokens in Azure and Storyblok, `/login` as each client user, and running the agent interactively. Claude prepares each as a script in the scratchpad, checked to parse (`pwsh -NoProfile -Command "[System.Management.Automation.Language.Parser]::ParseFile(…)"`, or `bash -n` for a one-off spike script), and gives one line to run it.
- **Claude's local commands:** read-only checks from a list the developer approves, and running the tests. Every change on this machine is recorded under **Changes on this machine** with its undo.
- **Git:** no staging, commits or branch changes; the developer commits. Each task's last step is "Developer reviews and commits". Files that must be executable (`agent-host/distro/*` launchers) are committed with mode 755 (`chmod +x` in the working tree; the developer's `git add` keeps it).
- **Repo conventions:** PowerShell 7 only (`Set-StrictMode -Version Latest`, `$ErrorActionPreference = 'Stop'`), `-WhatIf` through `Set-DryRun`/`Invoke-Step` from `lib/Common.psm1`, 2-space indent, LF, Markdown not hard-wrapped, comments say why in the present tense. Tests that would run `sudo`, `ssh`, `wsl.exe`, `op.exe`, `az`, `claude`, `npx` or `systemctl` put fakes first on `PATH`, or use the script's override variable where it calls a fixed path.
- **Scripts that take GNU-style arguments** (`agent`, `agent-secrets`, `agent-session`) have no `param()` block and parse `$args` themselves, so `--` and `--flags` after it reach the command unchanged.

## Review Focus

1. **Where `agent claude` is run from:** the client folder itself, a subfolder deep in a repo, a path through a symlink, a folder outside `~/projects`, a client name that isn't a valid Linux user name. Expected: the right client and project, or a plain refusal that says why (Task 1 tests).
2. **Env files as people write them:** `export ` prefixes, quoted values, comments, `=` inside a value, CRLF endings, a plain value next to references. Expected: plain values pass through, references are resolved, and one reference not on that file's list refuses the whole run, naming the reference (Task 1, 2 and 4 tests).
3. **The broker unreachable, slow, or 1Password refusing:** `agent-secrets`, the shims and the MCP helper fail within their timeout with a plain message naming what to do; one stalled connection doesn't delay another client (Task 2 and 4 tests).
4. **A grant or elevation that ends mid-session:** the next `az` call deletes the elevated folder when no longer elevated, and every `az` folder when the grant is closed; `resolve` says there's no open grant and how to open one (Task 2 and 4 tests).
5. **One client reaching another:** a second client user can't open the first's folder, socket, `~/.claude` or `~/.config/agent-az`, or see its processes (Task 0 and Task 7 checks, as they need real users).

---

### Task 0: Take stock and run the spikes

The design's spikes, in the existing `agents-spike` distro, with two new users standing in for client users: `agent1` (uid and gid 2001) and `agent2` (2002), so the id map and the group checks are real (its existing `agent` is uid 1000, which would map to itself). Each result goes under **Findings**. Every step run as a client user, or as root, is the developer's, from a script Claude prepares.

**If a spike fails:** spike 1 or 4 failing stops the plan, to revisit the spec with the developer. Spike 2's fallbacks are planned: if `wsl.exe` fails from a system unit, `agent-host.service` keeps the Debian-side steps and the wrapper starts and holds the distro in the background on first use (as the spike did), which changes Task 5 (`agent claude` starts it) and Task 6 (the unit has no `ExecStart` for the distro); if `op.exe` prompts on every call from a user unit, the broker is started by the wrapper in the background instead (as spike (b) did), which changes Task 2 Step 5 and Task 6. Spike 3's fallback is in the spec (rootless Podman, or an explicit setting for Supabase or Aspire). Spike 5's fallback: if `hidepid` breaks systemd or logind in WSL, the `az` shim signs in with a certificate file instead of `--password` (to work out with the developer: it needs a certificate per service principal).

**Files:** this plan only.

- [x] **Step 1: Claude lists read-only checks for approval,** then runs them and records the results under **Already present**: `wsl.exe -l -v`; `ls -ld ~/projects/*/`; `grep SUB_ /etc/login.defs`; `getent passwd 2001 2002; getent group 2001 2002`; `systemctl --version | head -1`; `systemctl --user is-system-running`; `echo "$XDG_RUNTIME_DIR"`; `ss -ltn` for 2223; `command -v pwsh op.exe az wsl.exe` and `readlink -f "$(command -v wsl.exe)"` (the absolute path for the unit); `op.exe read --help`; `ls ~/.local/share/fnm/{aliases,node-versions}`; the developer's `CLAUDE_CODE_PLUGIN_DIRS` (from `~/.claude/settings.json`'s `env`, that key only, through `jq`); and, from current docs: the Storyblok CLI's variables; Claude Code's managed settings path on Linux and whether it overrides user settings; `claude mcp add-json`'s `--scope local` with `headersHelper`, and whether it refuses an existing name.
- [x] **Step 2: Spike 1, shares.** Claude prepares `spike-shares.sh` (bash: a one-off for this machine). Developer runs it as themselves; it calls `sudo` for the Debian mounts, and `wsl.exe -u root` for the spike distro. In Debian: `/mnt/wsl/agents` mode 700 uid 1000, a bind of one client folder at `/mnt/wsl/agents/<client>`, the client folder set to 700. In `agents-spike` as root: users `agent1` and `agent2`; `/home/<user>` and `/home/<user>/projects` root 711; an id-mapped bind showing on-disk uid and gid 1000 as 2001 (`mount --bind -o X-mount.idmap=b:1000:2001:1`: the on-disk id first; `mount(8)` describes the opposite order, which here shows the developer's files as 65534) at `/home/<user>/projects/<client>`. Developer then, as `agent1` over ssh: edit a file, `git status`, `git diff`, the repo's lint and test (Node from the fnm folder, bound read-only at its path). Record: the edited file's owner in Debian (expected uid 1000), git's view (no "dubious ownership"), timings against the spike record's. As `agent2`: `ls` the folder (expected: refused), then again with the client folder at 755 (expected: listed, which shows the 700 matters). Undo in the script's comments: unmount, restore the folder's mode.
- [x] **Step 3: Spike 2, start-up.** Claude prepares a throwaway system unit and a user unit. Developer installs them with `sudo`: the system unit makes Step 2's Debian bind and runs `<absolute wsl.exe> -d agents-spike -u root -- /usr/sbin/sshd -D -e` (the background `sshd` is stopped first); the user unit runs a 3-line `pwsh` loop calling `op.exe vault list` once a minute, three times, logging exit codes. Record: whether `wsl.exe` works from the system unit; whether `op.exe` works from the user unit, and how many 1Password prompts appear; whether a user unit can be enabled from root with `systemctl --user -M <user>@ enable`; and, after the developer's `wsl.exe --shutdown` and a fresh terminal, whether both come back with no action. Undo: disable and remove both units.
- [x] **Step 4: Spike 3, rootless Docker.** Claude prepares `spike-rootless-root.sh` and `spike-rootless-agent1.sh`; developer runs the first (as root in `agents-spike` through `wsl.exe`): install `uidmap`, `dbus-user-session`, `slirp4netns`, Docker's packages and `docker-ce-rootless-extras` (Docker's apt repo for Debian 13), confirm `agent1`'s range in `/etc/subuid` doesn't include 1000 or 2002, `loginctl enable-linger agent1`; then the second, as `agent1` over ssh: `dockerd-rootless-setuptool.sh install`. As `agent1`, with `DOCKER_HOST=unix://$XDG_RUNTIME_DIR/docker.sock`: `docker run --rm hello-world`; `supabase start` in a client repo that uses it (CLI through `npx`); an Aspire AppHost that starts a container; a Service Bus emulator compose file. Record: each runs on `agent1`'s daemon (listed by `docker ps` as `agent1`, not by `docker ps` in Debian), a published port answers from the developer's Windows browser, and what Supabase or Aspire need if they ignore `DOCKER_HOST` (`DOCKER_SOCKET`, a `docker context`). Undo: `supabase stop`, `dockerd-rootless-setuptool.sh uninstall`, `apt purge` the packages.
- [x] **Step 5: Spike 4 and 5, sockets and processes.** Claude writes `spike-socket.ps1` (a listener that `chmod 666`s its socket and answers each line with `ok`) and a client. The developer runs the root part (`/mnt/wsl/agent-broker/spike` owned 1000:2001, mode 750) and, in `agents-spike` as root, `mount -o remount,hidepid=invisible /proc`; Claude starts the listener in Debian (local, undone by stopping it). Developer checks: `agent1` connects and gets `ok`; `agent2` gets permission denied; a listener on `$XDG_RUNTIME_DIR/spike.sock` (600) isn't reachable from `agents-spike`; with a marker (`sleep 301`) running as `agent1`, `ps -eo user,args` as `agent2` doesn't list it; `systemctl status`, `loginctl` and `agent1`'s rootless Docker still work after the remount. Undo: stop the listener, remove the folder, `mount -o remount,hidepid=off /proc`. The client is `nc -U` from `netcat-openbsd`, installed by the root part.
- [x] **Step 6: Developer removes the spike distro** (`r2-undo.sh`, the background `sshd` if still running, the Step 2 bind, `rm ~/.ssh/agents-spike ~/.ssh/agents-spike.pub`); Claude checks `wsl.exe -l -v`, `findmnt /mnt/wsl/agents` and the key's absence, and records it. The client folder stays 700 (Task 6 sets every client's).
- [x] **Step 7: Developer reviews the findings and commits.**

### Task 1: `AgentHost` module: layout, clients, projects, lists and env files

**Files:**
- Create: `agent-host/lib/AgentHost.psm1`
- Create: fixtures shared by Tasks 1 to 6 under `tests/fixtures/agent-host/`: `config.json` (an `/etc/agent-host/config.json` with two clients), `agent-broker/client-a.json`, `env/*.env`, `claude/{settings.json,settings.agent.json,CLAUDE.md,CLAUDE.agent.md,plugins/known_marketplaces.json}`. `client-a.json` has two projects: `repo-a` with `env` (`.env.local` and `.env.test` lists), `az`, `storyblok` (`login` a plain email, `token` a reference, `region` a plain region code such as `eu`: the Storyblok CLI needs all three), an `mcp` server `docs` (`"type": "http"`, a URL, `"Authorization": "Bearer op://Vault/Item/token"`), an `env` list for `.env.cloudflare` with `commands` `{ "wrangler": [".env.cloudflare"] }`, and an `elevated` with `az` and an extra `.env.local` reference; `repo-b` with only `env`. The env fixtures cover Review Focus 2: `export` prefix, single and double quotes, a comment line, a trailing comment, `=` in a value, CRLF, a plain value, a reference not on the list. The Claude fixtures copy the shape of `tests/fixtures/sbx/claude-user-config/`, plus a credential-looking `env` entry, a Windows-only hook and a marketplace given as a `git@` URL.
- Modify: `tests/SbxKits.Tests.ps1` (its `generic kits and recipes` test moves to a new `tests/Generic.Tests.ps1`, unchanged for `sbx/`, beside a second test over `agent-host/` and `tests/fixtures/agent-host/` that allows `op://Vault/` references).
- Test: `tests/AgentHost.Tests.ps1`

**Interfaces:**
- Produces:
  - `Read-AgentHostConfig [-Path /etc/agent-host/config.json]` → the config object; throws naming the path if missing.
  - `Get-AgentLocation -Path <string> -ProjectsRoot <string>` → `[pscustomobject]@{ Client; Project; ProjectPath; ClientPath }`; resolves symlinks first; throws `run agent from inside a repo under <root>/<client>/repos/` otherwise.
  - `Get-AgentUserName -Client <string>` → `agent-<client>`; throws if not a valid Linux user name (`^[a-z_][a-z0-9_-]{0,31}$`).
  - `Read-AgentClientList -Path <string>` → the parsed list; throws naming the file and key on an unknown key, or a value that isn't an `op://` reference where one is expected (MCP header values may have a prefix; `storyblok.login` and `storyblok.region` are plain values); throws if `storyblok` lacks any of `login`, `token`, `region`; throws on a `commands` name that isn't a plain command name (`^[A-Za-z0-9._-]+$`) or is one of the distro's own (`az`, `storyblok`, `claude`, `agent-*`), or that names an env file not in that project's `env` (or its elevated `env`).
  - `Get-AgentProjectList -List <object> -Project <string> [-Elevated]` → the project's entry; with `-Elevated`, each `env` file's list is the union of both, and `az`, `storyblok`, each `mcp` server and each `commands` entry are replaced by the elevated entry where it has one. Throws if the project isn't listed.
  - `Read-EnvFile -Path <string>` → ordered entries `@{ Name; Value; Reference }` (`Reference` set when the value, unquoted, starts with `op://`); throws `<path>:<line>: expected NAME=value` on any other non-comment line.
  - `Split-HeaderReference -Value <string>` → `@{ Prefix; Reference }` (reference from `op://` to the end), or `$null` when the value holds no reference.
  - `ConvertFrom-Duration -Text <string>` → `[timespan]` for `<n>m` and `<n>h`; throws otherwise.

- [x] **Step 1: Write the failing tests** (`Describe` per function), against temp folders and the fixtures:
  - `finds client and project from a deep subfolder` → `Client 'client-a'`, `Project 'repo-a'`; `follows a symlink into the projects root`; `refuses the client folder itself, and a folder outside the root` with the message above.
  - `refuses a client name that isn't a valid user name` (`Client.Name`, `1client`).
  - `reads each env form` (Review Focus 2): one assertion per fixture line; CRLF gives no `` `r `` in values.
  - `rejects a list with an unknown key`, naming it.
  - `reads storyblok's plain login and region beside its token reference, and rejects a storyblok entry missing one of the three`.
  - `elevated joins env lists and replaces az`.
  - `reads commands, and rejects one named az, one with a path in its name, and one naming an env file the project doesn't list`.
  - `splits "Bearer op://Vault/Item/token"` → `Prefix 'Bearer '`, `Reference 'op://Vault/Item/token'`.
  - `reads 30m and 8h, and refuses 30`.
  - The generic-names test passes over the new folders.
- [x] **Step 2: Run** `pwsh -c 'Invoke-Pester tests/AgentHost.Tests.ps1'`. Expected: FAIL (module missing).
- [x] **Step 3: Implement** in `agent-host/lib/AgentHost.psm1`, matching `lib/Common.psm1`'s shape (header, `[OutputType]`, `Export-ModuleMember`).
- [x] **Step 4: Run the tests.** Expected: PASS. Then the whole suite, `pwsh -c 'Invoke-Pester tests'`: PASS.
- [ ] **Step 5: Developer reviews and commits.**

### Task 2: The broker

**Files:**
- Create: `agent-host/lib/Broker.psm1` (grants, request handling, log), `agent-host/agent-broker.ps1` (sockets), `agent-host/systemd/.config/systemd/user/agent-broker.service`
- Modify: `dotfiles.json` (that unit → `~/.config/systemd/user/agent-broker.service`, so sync fills in `@DOTFILES@`)
- Modify: `tests/TestHelpers.psm1` (`Start-FakeBroker -Socket <path> -Responses <hashtable>`: a listener answering by `op`, recording requests; used by Tasks 4 and 5)
- Test: `tests/Broker.Tests.ps1`

**Interfaces:**
- Consumes: Task 1's `Read-AgentClientList`, `Get-AgentProjectList`, `Split-HeaderReference`.
- Produces: one JSON object per line, each way; every refusal is `{"ok":false,"error":"<plain text, no values>"}`.

  | Socket | Request | Success response |
  |---|---|---|
  | client | `{"op":"grant-status","project"}` | `{"ok":true,"open":bool,"elevated":bool}` |
  | client | `{"op":"resolve","project","purpose","kind":"env","file":"<path relative to the project>","refs":[…]}` | `{"ok":true,"elevated":bool,"values":{"<ref>":"<value>"}}` |
  | client | `{"op":"resolve","project","purpose","kind":"az"}` | `{"ok":true,"elevated":bool,"values":{"tenant","clientId","secret"}}` |
  | client | `{"op":"resolve","project","purpose","kind":"storyblok"}` | `{"ok":true,"elevated":bool,"values":{<the list's keys>}}` |
  | client | `{"op":"resolve","project","purpose","kind":"mcp","server"}` | `{"ok":true,"elevated":bool,"headers":{…}}` |
  | control | `{"op":"open","client","project","duration":"8h"}` | `{"ok":true,"expires":"<ISO 8601>"}` (resolves the project's first reference first, so a 1Password prompt comes now) |
  | control | `{"op":"elevate","client","project","duration":"30m"}` | `{"ok":true,"expires"}`; refused if no grant is open |
  | control | `{"op":"revoke","client","project"?}` | `{"ok":true,"closed":["<project>",…]}` |
  | control | `{"op":"grants"}` | `{"ok":true,"grants":[{"client","project","expires","elevatedUntil"}]}` |
  | control | `{"op":"log","client"?,"lines":50}` | `{"ok":true,"lines":["…"]}` |
  | control | `{"op":"kinds","client","project"}` | `{"ok":true,"kinds":["env .env.local (4)","az","storyblok","mcp docs"]}` (for the wrapper's prompt; names, never references) |

  - `Invoke-BrokerRequest -State <hashtable> -Client <string> -Request <object> -Resolve <scriptblock> -Now <datetime> [-Control]` → the response; `-Client` is set by the socket for client requests and taken from the request with `-Control`. `-Resolve` takes a reference and returns its value (the real one: `op.exe read --no-newline <ref>`).
  - `Write-BrokerLog -Path -Client -Project -Purpose -Refs -Outcome`: one line; control characters and newlines in caller text replaced with `?`.

- [x] **Step 1: Write the failing tests** with a fake `-Resolve` returning `value-of:<ref>` and recording calls:
  - `refuses resolve with no open grant`, message containing `agent claude`.
  - `resolves env references on that file's list, and refuses the whole request if one isn't`, naming it, with no `-Resolve` call; `a reference on another file's list is refused`.
  - `resolves az and storyblok from the list without the caller naming references`.
  - `uses elevated entries only while elevated, and reports elevated in the response`; after `-Now` passes 30 min, `elevated` is false and `az` returns the read-only principal.
  - `closes a grant after its duration, and on revoke`; `elevate without a grant is refused`.
  - `mcp keeps the header prefix` → `Authorization = 'Bearer value-of:op://Vault/Item/token'`.
  - `kinds names kinds and files, never references`.
  - `logs references and outcome, never values` (the log has no `value-of:`); `strips control characters from purpose` (`"a`e[31mb`nc"` → one line, no escape).
  - `a project not in the client's list is refused`.
  - `Describe 'broker sockets'` (skipped off Linux): starts `agent-broker.ps1` with `-SocketRoot`, `-ControlSocket`, `-ListDir`, `-LogPath` in a temp folder, a fake op in `AGENT_BROKER_OP` and a second fake `op.exe` first on `PATH` (so the developer's real `op.exe` is never reached); then: opens a grant over the control socket and resolves over `<root>/client-a/broker.sock`; `a client folder created after start-up is served within 15 s`; `a connection that sends nothing doesn't delay another` (a second client's `grant-status` answers within 2 s while the first is open); the control socket is mode 600; `a stale socket file left by a stopped broker is replaced at start-up` (a listener stopped by a signal leaves its socket file behind).
- [x] **Step 2: Run** `pwsh -c 'Invoke-Pester tests/Broker.Tests.ps1'`. Expected: FAIL.
- [x] **Step 3: Implement** `Broker.psm1`, then `agent-broker.ps1 [-SocketRoot /mnt/wsl/agent-broker] [-ControlSocket $env:XDG_RUNTIME_DIR/agent-broker.sock] [-ListDir ~/.config/agent-broker] [-LogPath ~/.local/state/agent-broker/log]`. A listener per client folder under `-SocketRoot` (stale socket removed, new socket `chmod 666`), rescanned every 10 s so folders made after start-up are served; the control listener at mode 600; each listener and each connection on its own runspace from a runspace pool (not `Start-ThreadJob`, whose jobs didn't start while the runspace starting them was blocked in a .NET call such as `Accept()`), with a 30 s read timeout; shared grant state behind a lock; `op.exe` (from `AGENT_BROKER_OP`, else `op.exe` on `PATH`) with a 20 s timeout, reported as `1Password didn't answer within 20 s`. Grants are in memory, so a restart closes them; its start-up log line says so.
- [x] **Step 4: Run the tests.** Expected: PASS; whole suite PASS.
- [x] **Step 5: Write `agent-broker.service`** (`ExecStart=/usr/bin/pwsh -NoProfile -File @DOTFILES@/agent-host/agent-broker.ps1`, `Restart=on-failure`, `RestartSec=10`, `WantedBy=default.target`) and its `dotfiles.json` entry. Check: `pwsh ./sync.ps1 -NoPull -WhatIf` lists the new entry and nothing else.
- [ ] **Step 6: Developer reviews and commits.**

### Task 3: `ClaudeAgentConfig` module: the developer's config for a client user

**Files:**
- Create: `agent-host/lib/ClaudeAgentConfig.psm1`
- Test: `tests/ClaudeAgentConfig.Tests.ps1`

**Interfaces:**
- Produces:
  - `New-ClaudeAgentConfig -ClaudeDir <string> -BaseSettings <hashtable>` → `@{ Settings = <hashtable>; ClaudeMd = <string>; Marketplaces = <object[]>; Log = <string[]> }`. `-BaseSettings` is the fixed base (`permissions.disableBypassPermissionsMode = 'disable'`). The wrapper prints each `Log` line with `Write-Skip`.
  - `Get-ClaudeMarketplaces -Settings <hashtable> -KnownMarketplaces <object>` → `@{ Name; Source }` per marketplace named in `extraKnownMarketplaces` or after the `@` of an enabled plugin; `Source` `$null` when neither gives one (left to Claude Code).
- Rules (from `sbx/kits/claude-user-config/README.md` steps 1 to 4 and its scripts): base, then `settings.json`, then `settings.agent.json`, each over the one before; hook lists joined per event, de-duplicated by matcher and command; Windows-only hooks dropped; from the user's file only, `env` entries matching `TOKEN|KEY|SECRET|PASSWORD|CREDENTIAL` and `apiKeyHelper`, `awsAuthRefresh`, `awsCredentialExport`, `otelHeadersHelper` dropped; `null` means not set; a `bypassPermissions` `defaultMode` dropped; `env.CLAUDE_CODE_PLUGIN_PREFER_HTTPS = "1"` unless set, as client users have no GitHub SSH key. For the same reason, `Get-ClaudeMarketplaces` gives a `git` source on GitHub's SSH URL (`git@github.com:` or `ssh://git@github.com/`) as its `https://github.com/` URL, in place of the kit's git `insteadOf` setting. `CLAUDE.md` is the user's then the overlay's, under `# The user's own instructions`. Each drop is logged by name only.

- [x] **Step 1: Write the failing tests,** porting the `claude-user-config merge` and `marketplaces` cases from `tests/SbxKits.Tests.ps1` (the base stands in for `sbx`'s settings; the git `insteadOf` and `.CLAUDE.sbx.md` cases don't apply), plus: `never returns a dropped credential's value anywhere in the result or log`; `starts from the base, not a previous result` (two calls with different overlays: only the second's hooks).
- [x] **Step 2: Run.** Expected: FAIL.
- [x] **Step 3: Implement.** The kit's bash stays as it is.
- [x] **Step 4: Run.** Expected: PASS; whole suite PASS (the kit's tests unchanged).
- [ ] **Step 5: Developer reviews and commits.**

### Task 4: The agent distro's scripts

**Files:**
- Create: `agent-host/lib/BrokerClient.psm1`; `agent-host/distro/agent-session.ps1`, `agent-secrets.ps1`, `az.ps1`, `storyblok.ps1`, `agent-receive-config.ps1`; and for each a launcher without the extension (`agent-host/distro/bin/agent-session` etc., mode 755, `#!/bin/sh` + `exec pwsh -NoProfile -File /usr/local/lib/agent-host/<name>.ps1 "$@"`: `sh` only as the launcher, as `pwsh -File` needs the `.ps1` name)
- Test: `tests/AgentDistro.Tests.ps1`

**Interfaces:**
- Consumes: Task 1's `Read-AgentHostConfig`, `Get-AgentLocation`, `Read-EnvFile`; Task 2's client-socket protocol; Task 2's `Start-FakeBroker` (tests).
- Produces (installed by Task 6 at `/usr/local/lib/agent-host/` with `lib/AgentHost.psm1` and `lib/BrokerClient.psm1` beside them, and the launchers in `/usr/local/bin`; the `az` and `storyblok` launchers are named `az` and `storyblok` and come first on `PATH`):
  - `Invoke-BrokerClient -Request <hashtable> -TimeoutSeconds <int> [-Socket <string>]` → response; the socket defaults to `/mnt/wsl/agent-broker/<client>/broker.sock` (client from the user name), overridable with `AGENT_BROKER_SOCKET`. Throws `the broker isn't answering at <socket>; on the developer's side, run agent status` on connect failure or timeout.
  - `agent-session <path> [-- <claude args>]`: sets `PATH` to `/usr/local/bin`, the project's command shims (`~/.local/share/agent-host/shims/<project>`), `~/.local/bin`, the Node version's `bin` (from `.nvmrc` or `.node-version`, searched upward from `<path>`: `<fnmDir>/node-versions/v<x>/installation/bin`, with `\r` and surrounding whitespace stripped from the file's version, as `.nvmrc` files can have CRLF endings; else `<fnmDir>/aliases/default/bin`), then the system's; `DOCKER_HOST=unix://$XDG_RUNTIME_DIR/docker.sock` (`XDG_RUNTIME_DIR=/run/user/<uid>` if unset); then `cd <path>` and `exec claude <args>` (`AGENT_CLAUDE` overrides `claude` for tests). Supabase and Aspire need nothing more (Task 0 spike 3).
  - `agent-secrets run [--env-file <file>]… -- <command> [args]`: one `resolve` per file (`file` relative to the project); runs the command with plain values and resolved values in its environment, and with every `~/.local/share/agent-host/shims/*` folder removed from its `PATH` (so a command shim finds the real command, and a missing one fails naming it), and exits with its code; on refusal prints the broker's error to stderr and exits 1 without running it. Default `--env-file` when none given: none.
  - `agent-secrets headers <server>`: prints the headers JSON (for `headersHelper`), 8 s timeout.
  - `agent-secrets grant-status`: prints `open`, `elevated` or `closed`.
  - `az` shim: `grant-status` each call. `closed` → deletes `~/.config/agent-az/<project>/` and exits 1 saying the grant is closed. Not `elevated` → deletes `~/.config/agent-az/<project>/elevated`. Then `resolve kind:az`, picks the folder from the **response's** `elevated` (`readonly` or `elevated`), sets `AZURE_CONFIG_DIR` to it, signs in if `az account show` fails there (`az login --service-principal --username <clientId> --password <secret> --tenant <tenant> --output none`; the agent distro's `/proc` hides it from other users), and runs the real `az` (`/usr/bin/az`, overridable with `AGENT_REAL_AZ`) with the arguments.
  - `storyblok` shim: `resolve kind:storyblok`, sets `STORYBLOK_LOGIN`, `STORYBLOK_TOKEN` and `STORYBLOK_REGION` (the CLI uses them only when all three are set), runs the real CLI (`AGENT_REAL_STORYBLOK`, default `npx storyblok`).
  - `agent-receive-config -Project <repo>`: reads one JSON object from stdin (`settings`, `claudeMd`, `marketplaces`, `mcp`, `commands`); writes `~/.claude/settings.json` and `~/.claude/CLAUDE.md` (with a generated section, when the project has `commands`, naming them and saying that `npx` and `npm run` bypass the shims, so to use `agent-secrets run --env-file <file> -- …` there); replaces the project's command shims in `~/.local/share/agent-host/shims/<project>/` (each `#!/bin/sh` + `exec agent-secrets run --env-file <file>… -- <command> "$@"`, mode 755), removing any no longer listed; adds missing marketplaces (`claude plugin marketplace add`) and installs enabled plugins not yet installed (`claude plugin install <name>@<marketplace> -y`, as without a terminal the install is refused without `-y`), logging failures and exiting 0; for the project folder, removes each MCP server it registered last time (names kept in `~/.config/agent-host/mcp-servers.json`) and registers the current ones with `headersHelper` `agent-secrets headers <name>` (`claude mcp add-json --scope local`), removing any server of the same name first (`claude mcp remove --scope local <name>`, ignoring a missing one), as whether `add-json` refuses an existing name is undocumented.

- [ ] **Step 1: Write the failing tests,** each with `HOME` a temp folder, `AGENT_BROKER_SOCKET` at a `Start-FakeBroker`, and fakes for `claude`, `npx`, `AGENT_REAL_AZ` that record arguments; scripts run through their extensionless launchers (Task 6 installs them at fixed paths, so the tests point the launchers at the repo copies with a test-only `AGENT_HOST_LIB`):
  - `session sets PATH from .nvmrc, DOCKER_HOST, and starts claude in the folder with its arguments` (an argument with a space and a `'`).
  - `session falls back to fnm's default`.
  - `session reads an .nvmrc with CRLF endings and surrounding spaces`.
  - `a command shim runs the real command with its env file's resolved values` (a fake `wrangler` later on `PATH` prints the variable's length, and isn't reached through the shim twice); `a command shim for a command that isn't installed fails naming it`.
  - `run passes plain values and resolved references to the command` (the command prints the two variables' lengths, never values); `run keeps -- and flags after it` (`-- pwsh -c … --flag`).
  - `run refuses and doesn't start the command when the broker refuses` (Review Focus 2).
  - `fails within 8 s when the broker doesn't answer`, message naming `agent status` (Review Focus 3).
  - `headers prints the broker's headers as JSON`.
  - `az signs in once, then reuses the folder`; `az with a closed grant removes every folder and exits 1`; `az deletes the elevated folder once no longer elevated`; `az uses the response's elevated, not grant-status's` (fake broker answers `grant-status` elevated, `resolve` not) (Review Focus 4).
  - `receive-config writes settings and CLAUDE.md, installs only missing plugins, and re-registers mcp servers on a second run, dropping one no longer listed` (the fake `claude` records `plugin install … -y` and a `mcp remove` before each `mcp add-json`); `storyblok sets all three variables`; `receive-config replaces a project's command shims, dropping one no longer listed, and names the commands in CLAUDE.md`.
- [ ] **Step 2: Run** `pwsh -c 'Invoke-Pester tests/AgentDistro.Tests.ps1'`. Expected: FAIL.
- [ ] **Step 3: Implement.** `chmod 755` the launchers.
- [ ] **Step 4: Run.** Expected: PASS; whole suite PASS.
- [ ] **Step 5: Developer reviews and commits.**

### Task 5: The wrapper, `agent`

**Files:**
- Create: `agent-host/agent.ps1`
- Modify: `bash/.bash_aliases` (`alias agent='pwsh -NoProfile -File "@DOTFILES@/agent-host/agent.ps1"'`)
- Test: `tests/Agent.Tests.ps1`

**Interfaces:**
- Consumes: Tasks 1 to 3; the control-socket protocol; `Start-FakeBroker`.
- Produces:
  - `agent claude [--grant <duration>] [<claude args>…]` (`--grant` only as the first argument): `Get-AgentLocation` (projects root `<home>/projects`); checks `sshd` answers on the config's port (else says so and to run `agent status`); `grants` → if none open for the project, prints `kinds`, asks `[y/N]`, then `open` with `--grant` or `8h`; builds `New-ClaudeAgentConfig` from `~/.claude` (base: `disableBypassPermissionsMode`), printing its `Log`, plus the list's `mcp` entries (type, URL and header names only) and its `commands` (names and env file paths); runs `ssh -a -x -o ClearAllForwardings=yes -o BatchMode=yes -o StrictHostKeyChecking=yes -o UserKnownHostsFile=~/.ssh/agents/known_hosts -p <port> -i ~/.ssh/agents/<client> agent-<client>@127.0.0.1 agent-receive-config -Project <repo>` with the JSON on stdin; then `ssh -t` (same options, no `BatchMode`) running `agent-session <path> -- <args>` (quoted with `ConvertTo-ShellArgument`). Exits with Claude's code.
  - `agent elevate [--for <duration>]` (default `30m`), in a project folder.
  - `agent revoke [<client>]`: the current project's grant, or every grant of `<client>`.
  - `agent log [<client>] [--lines <n>]`.
  - `agent status`: the agent distro running; `sshd` answering; per client: folder mode 700, bind at `/mnt/wsl/agents/<client>`, broker socket present; `/etc/subuid` and `/etc/subgid` ranges (read in the agent distro over ssh as the first client, as they're world-readable) don't overlap each other or any client uid or 1000; every folder the developer's `CLAUDE_CODE_PLUGIN_DIRS` names is in the config's `shared`; open grants. `Write-Ok`/`Write-Warn` lines; exit 1 if any warning.

- [ ] **Step 1: Write the failing tests** with fake `ssh` (records arguments and stdin) and a fake control socket:
  - `asks before opening a grant, and doesn't when one is open`; `answering no starts nothing`; `--grant 2h opens a 2h grant`.
  - `sends the merged config on stdin, never the developer's settings file` (stdin has no `TOKEN`-named entry from the fixture).
  - `starts agent-session with the same absolute path and quoted arguments`.
  - `stops before ssh when sshd doesn't answer`.
  - `refuses outside a repo` (Review Focus 1).
  - `status flags a client folder that isn't 700, overlapping subordinate ids, and a plugin folder not shared`.
- [ ] **Step 2: Run.** Expected: FAIL.
- [ ] **Step 3: Implement**, and add the alias.
- [ ] **Step 4: Run.** Expected: PASS; whole suite PASS.
- [ ] **Step 5: Developer reviews and commits.**

### Task 6: Set-up, start-up and the agent distro

**Files:**
- Create: `agent-host/setup.ps1`, `agent-host/lib/AgentSetup.psm1`, `agent-host/agent-host-start.ps1` (Debian side, root), `agent-host/distro/agent-distro-start.ps1`, `agent-host/distro/wsl.conf`, `agent-host/distro/sshd_config`, `agent-host/distro/managed-settings.json`, `agent-host/systemd/agent-host.service`, `agent-host/README.md`
- Modify: `AGENTS.md` (one line under **Working on This Repo** pointing at `agent-host/README.md`)
- Test: `tests/AgentSetup.Tests.ps1`

**Interfaces:**
- Consumes: Task 1's `Get-AgentUserName`, `Read-AgentHostConfig`; Task 4's files; Task 0's findings (id-map syntax, the absolute `wsl.exe` path, enabling a user unit from root, rootless Docker's packages, managed settings path).
- Produces:
  - `setup.ps1 [-WhatIf]`, run with `sudo`, idempotent. The developer is `SUDO_USER` and their home comes from `getent passwd`; it refuses to run without `SUDO_USER`. Input: `<home>/.config/agent-host/clients` (one client folder name per line; it stops and says what to write if missing). In Debian: each client folder `chmod 700`; `/etc/agent-host/config.json` written (uids and gids from the agent distro, `shared` from the fnm folder, `<home>/.claude/hooks` and `CLAUDE_CODE_PLUGIN_DIRS`); `agent-host.service` installed and enabled; the broker's user unit given `op.exe`'s absolute path (a drop-in `<home>/.config/systemd/user/agent-broker.service.d/op.conf` with `Environment=AGENT_BROKER_OP=<path>`, the path from `command -v op.exe` as the developer, since a user unit's `PATH` has no Windows folders) and enabled (`systemctl --user -M <user>@ daemon-reload`, then `… enable --now agent-broker`); ssh keys `<home>/.ssh/agents/<client>` owned by the developer; the agent distro's host key added to `<home>/.ssh/agents/known_hosts` for `[127.0.0.1]:<port>`. In the agent distro, through `<wsl.exe> -d agents -u root`: created with `wsl.exe --install Debian --name agents --no-launch` if missing; `wsl.conf`; `[boot] systemd = true` in `wsl.conf`; packages from Docker's apt repo (`docker-ce`, `docker-ce-cli`, `containerd.io`, `docker-ce-rootless-extras`, `docker-buildx-plugin`, `docker-compose-plugin`, with the rootful `docker.service`, `docker.socket` and `containerd.service` disabled) and Debian's (`uidmap`, `dbus-user-session`, `slirp4netns`, `fuse-overlayfs`, `iptables`, `libicu76` for the Aspire CLI, `pwsh`, `azure-cli`, `openssh-server`); `ssh.service` and `ssh.socket` masked, so only the unit's `sshd` takes the port; `sshd_config` drop-in, checked with `sshd -t`; the same `config.json`; per client: user `agent-<client>` with the next free uid and gid from 2001, `loginctl enable-linger`, `~/.config/docker/daemon.json` with `{ "exec-opts": ["native.cgroupdriver=cgroupfs"] }` (the systemd cgroup driver fails under `hidepid`; with `cgroupfs`, containers' CPU and memory limits have no effect), rootless Docker set up (`dockerd-rootless-setuptool.sh install`), Claude Code installed as that user, its public key in `/etc/ssh/agents/agent-<client>` (root 644); `/usr/local/lib/agent-host/` (scripts and the two modules) and `/usr/local/bin` launchers, root-owned, 755; `managed-settings.json` at the managed settings path. Files reach the agent distro through a temporary `/mnt/wsl/agent-host-install/` (root 700), removed at the end.
  - `sshd_config` drop-in: `Port 2223`, `ListenAddress 127.0.0.1`, `PasswordAuthentication no`, `KbdInteractiveAuthentication no`, `PermitRootLogin no`, `AllowUsers agent-*`, `DisableForwarding yes`, `PermitUserEnvironment no`, `AuthorizedKeysFile /etc/ssh/agents/%u`.
  - `agent-host.service`: `Type=simple`, `Restart=on-failure`, `RestartSec=10`; `ExecStartPre=pwsh -NoProfile -File /usr/local/lib/agent-host/agent-host-start.ps1` (copied there by setup), which reads the config and creates `/mnt/wsl/agents` (700, 1000), `/mnt/wsl/agent-broker/<client>` (750, 1000:<gid>), the client binds, and read-only binds of each `shared` path at `/mnt/wsl/agents/.shared/<n>`; `ExecStart=<absolute wsl.exe> -d agents -u root -- pwsh -NoProfile -File /usr/local/lib/agent-host/agent-distro-start.ps1`; `ExecStopPost` stops `sshd` in the agent distro (`<absolute wsl.exe> -d agents -u root -- pkill -f 'sshd -D'`), as stopping the Debian-side `wsl.exe` leaves it holding the port, then removes the binds.
  - `agent-distro-start.ps1`: reads the config; `/run/WSL` 700; `mount -o remount,hidepid=invisible /proc`; `/home/<user>` and `/home/<user>/projects` root 711; per client the id-mapped bind (`mount --bind -o X-mount.idmap=b:1000:<uid>:1`: the on-disk id first, the opposite of `mount(8)`'s description; uid and gid are equal); each `shared` path bound read-only at its own path, creating missing parent folders root 711; then `mkdir -p /run/sshd` (WSL doesn't create it) and `exec /usr/sbin/sshd -D -e`.
  - `Get-AgentSetupSteps -Config <object> -Existing <object>` (in `AgentSetup.psm1`) → the ordered steps, so the plan is testable without a distro.

- [ ] **Step 1: Write the failing tests:** `Get-AgentSetupSteps` on a fresh machine gives every step; with one client set up and a second listed, only the second client's steps plus the script copy; uids and gids skip ones in use; `setup.ps1 -WhatIf` runs nothing (fakes for `wsl.exe`, `systemctl`, `useradd`, `ssh-keygen` record no calls); `setup.ps1` without `SUDO_USER` refuses; `the sshd drop-in has each required line` (reads the file); `agent-host-start.ps1 -WhatIf` on the fixture config lists every folder, mode and bind above; `agent-distro-start.ps1 -WhatIf` gives each client's id map as `b:1000:<uid>:1`.
- [ ] **Step 2: Run.** Expected: FAIL.
- [ ] **Step 3: Implement** the module, scripts, unit, config files and `README.md` (what it is; the developer's one-time set-up: the clients file, lists, 1Password items, read-only service principals and tokens, `setup.ps1`, `/login` per client user; daily use; adding a client or a plugin folder (re-run `setup.ps1`); accepting a project's trust dialog on the first `agent claude` there, as the MCP servers' `headersHelper` doesn't run until it's accepted; a project that runs Supabase needs `[analytics] enabled = false` in its `config.toml`, as on the developer's side; undo; the accepted risks, linking the spec).
- [ ] **Step 4: Run.** Expected: PASS; whole suite PASS.
- [ ] **Step 5: Claude prepares the developer's first run:** the clients file for one client, then `sudo pwsh ./agent-host/setup.ps1 -WhatIf`, then without `-WhatIf`. Developer runs both. Claude records each change under **Changes on this machine**, with the README's undo (stop and disable both units, `wsl.exe --unregister agents`, remove `/etc/agent-host/`, `~/.ssh/agents/` and `~/.config/systemd/user/agent-broker.service`'s enablement, restore folder modes).
- [ ] **Step 6: Developer runs** `agent status`, and in the agent distro as root `sshd -T | grep -E 'port|listenaddress|allowusers|disableforwarding|authorizedkeysfile|permituserenvironment'`; Claude checks both outputs against the drop-in. Developer runs `wsl.exe --shutdown`, opens a terminal, runs `agent status` again: everything back with no action.
- [ ] **Step 7: Developer reviews and commits.**

### Task 7: Pilot on one client project

**Files:** this plan's **Result**; the developer's `~/.config/agent-broker/<client>.json` (not in the repo).

- [ ] **Step 1: Developer's set-up for one project:** 1Password items for the env file's secrets, a read-only service principal and Storyblok token; the project's `.env.local` converted to references (a backup kept outside the repo until the pilot passes); the client's list file. Claude prepares a template list from `Read-AgentClientList`'s schema, with placeholders only.
- [ ] **Step 2: Developer runs `agent claude`** in a herdr pane in the project, answers the grant prompt and 1Password's, `/login`s once, and accepts the project's trust dialog (the MCP server's `headersHelper` runs only after it). Checks, each recorded: herdr shows *working*, *blocked*, *done*; Claude's settings are the developer's (`/permissions` shows `auto`; local plugins and hooks load, with no hook errors); `node --version` matches `.nvmrc`; `az account show` is the read-only principal and an `az` write is refused by Azure; after `agent elevate` an elevated call works, and 30 min later (or after `agent revoke` and a new grant) the elevated folder is gone; `storyblok` lists something read-only; `agent-secrets run --env-file .env.local -- npm run dev` serves the site; `supabase start` (or the project's container) on the client user's daemon; an MCP OAuth sign-in (e.g. Cloudflare) as this client, with the developer's own unaffected.
- [ ] **Step 3: Cross-client checks (Review Focus 5),** developer's, from a script Claude prepares: with a second client set up (any folder), as its user: `ls` the first client's folder, connect to its socket, read its `~/.claude` and `~/.config/agent-az`, and `ps -eo user,args` while the first client's agent runs: all refused or empty of the first client. `agent revoke`, then `az account show` as the first client: refused and its `az` folder gone.
- [ ] **Step 4: The developer's side:** `op run --env-file .env.local -- npm run dev` in Debian still works; Docker Desktop in Debian still works; the developer's `az` and Claude sign-ins are unchanged.
- [ ] **Step 5: Claude writes the Result** (tested versions, what works, what doesn't, what the developer should know) and lists everything raised and deferred along the way.
- [ ] **Step 6: Final review:** a subagent that hasn't seen the conversation reviews the branch against the spec, briefed with the Global Constraints. Claude checks each finding and reports the ones that hold.
- [ ] **Step 7: Developer reviews and commits.**

## Already present

**Checked at Task 0 Step 1 (2026-12-03):**

- Distros: `Debian` (default), `docker-desktop` and `agents-spike`, all WSL 2 and running.
- Client folders under `~/projects` are 755 (`tmp` 775); `brk` holds `repos/breckon` (`.nvmrc` `v22.23.4`) and `repos/property-search`.
- `/etc/login.defs`: `SUB_UID_MIN`/`SUB_GID_MIN` 100000, `SUB_UID_MAX`/`SUB_GID_MAX` 600100000, `SUB_UID_COUNT`/`SUB_GID_COUNT` 65536.
- No user or group 2001 or 2002 in Debian.
- systemd 257 (257.13-1~deb13u1); the user manager is `running`; `XDG_RUNTIME_DIR=/run/user/1000`.
- Loopback: 2222 (the developer's herdr `sshd`) and 2223 (the spike's `sshd`, `wsl.exe -d agents-spike -u root -- /usr/sbin/sshd -D`, still running) are listening.
- `pwsh` at `/usr/bin/pwsh` (7.7.0, `Start-ThreadJob` from `Microsoft.PowerShell.ThreadJob` 2.2.0); `op.exe` from WinGet's links folder; `wsl.exe` at `/mnt/c/WINDOWS/system32/wsl.exe` (that is also its `readlink -f`, the absolute path for the unit); the `az` on the developer's `PATH` is the Windows CLI (`/mnt/c/Program Files/Microsoft SDKs/Azure/CLI2/wbin/az`).
- `op.exe read` has `-n, --no-newline`.
- fnm: `aliases/default`; `node-versions` v22.15.1, v22.23.4, v24.18.0, v26.13.0, v26.13.1.
- The developer's `CLAUDE_CODE_PLUGIN_DIRS` is one folder: `<home>/.dotfiles/claude/.claude/local-plugins`.
- `/mnt/wsl/agents` is 775, uid 1000, with the old spike's binds: `breckon` (read-write) and `node` (fnm's v26.13.1, read-only).
- Claude Code 2.1.335 in Debian; `claude mcp add-json [--scope local|user|project] <name> <json>` (default scope `local`; `-` reads the JSON from stdin).

From the spike record: WSL 3.0.5.0; Debian 13 (default) and `docker-desktop`; `op.exe` 2.42.0; PowerShell 7.7; util-linux 2.41.5 with idmapping; `instanceIdleTimeout=-1`; port 2222 is the developer's herdr `sshd`; client folders under `~/projects` are 755; fnm keeps Node under `~/.local/share/fnm/node-versions/v<x>/installation` with `aliases/default`, and a shell's `node` is a per-shell link under `/run/user/1000/fnm_multishells/`; the `agents-spike` distro (its `agent` is uid 1000), its background `sshd` and `~/.ssh/agents-spike` are still on the machine.

## Changes on this machine

| Change | By | Undo |
|---|---|---|
| `~/projects/brk` 755 → 700 (`spike-shares.sh`, 2026-12-03) | developer | `chmod 755 ~/projects/brk` (Task 6 sets 700 for good) |
| `/mnt/wsl/agents` 775 → 700; binds `~/projects/brk` → `/mnt/wsl/agents/brk` and `~/.local/share/fnm` → `/mnt/wsl/agents/.shared/fnm` (read-only) (`spike-shares.sh`, 2026-12-03) | developer | **Removed (2026-12-03, Step 6, developer):** `sudo umount /mnt/wsl/agents/brk /mnt/wsl/agents/.shared/fnm`; the folder goes at Step 6 |
| In `agents-spike`: users `agent1` (2001) and `agent2` (2002) with the spike key; `AllowUsers agent agent1 agent2`; `/home/<user>`, `…/projects`, `…/.local`, `…/.local/share` root 711; `brk` bound at `/home/<user>/projects/brk`, first with `X-mount.idmap=b:2001:1000:1` (files showed as 65534), then remounted with `b:1000:2001:1` (`spike-shares-fix.sh`); fnm read-only at its own path (`spike-shares.sh`, 2026-12-03) | developer | **Removed (2026-12-03, Step 6, developer):** goes with the distro (Step 6) |
| In `agents-spike`: systemd on, `ssh.service`/`ssh.socket` masked, Docker 29.10.1 and its rootless extras installed (rootful daemon disabled), `libicu76`, lingering for `agent1` (`spike-rootless-root.sh`, `spike-libicu.sh`, 2026-12-03) | developer | **Removed (2026-12-03, Step 6, developer):** goes with the distro (Step 6) |
| As `agent1` in `agents-spike`: rootless `docker.service` (user), the Aspire CLI in `~/.aspire`, `~/sb-spike`, `~/aspire-spike`, `~/supabase-spike`, and the images they pulled (`spike-rootless-agent1.sh`, 2026-12-03) | developer | **Removed (2026-12-03, Step 6, developer):** `spike-rootless-agent1.sh stop`; the rest goes with the distro (Step 6) |
| The developer's own Supabase (property-search, Docker Desktop) stopped for the spike, 2026-12-03 | developer | **Restarted** by the developer after the spike, 2026-12-03 |
| `npm i` in `~/projects/brk/repos/breckon` (Node v22.23.4) at the developer's request, 2026-12-03: added 6 packages, changed 11, to match `develop`'s lockfile | Claude | none needed: it brings `node_modules` in line with the branch; the next `npm i` on another branch changes it again |
| `~/.local/state/agent-spike/` (700): the spike scripts, their logs and `known_hosts`, and the earlier session's `r2-undo.sh`, copied from the scratchpad, which is on a tmpfs `/tmp` and goes with `wsl.exe --shutdown` (2026-12-03) | Claude | **Removed (2026-12-03, Step 6, developer):** `rm -rf ~/.local/state/agent-spike` (Step 6) |
| `agent-spike-host.service` in `/etc/systemd/system/`, enabled and running (`spike-startup.sh`, 2026-12-03) | developer | **Removed (2026-12-03, Step 6, developer):** `spike-startup-undo.sh` |
| `agent-spike-op.service` in `~/.config/systemd/user/`, enabled (`spike-startup.sh`, 2026-12-03) | developer | **Removed (2026-12-03, Claude, with the developer's approval):** disabled, its file deleted, `daemon-reload`; `systemctl --user status` finds no such unit |
| The earlier spike's background `sshd` stopped: its `wsl.exe` in Debian (`spike-startup.sh`), then the `sshd` in `agents-spike` (`pkill`, 2026-12-03) | developer | none needed: the unit runs `sshd` now |
| The spike's host key in `known_hosts` beside the spike scripts (`spike-shares-check.sh`) | developer | **Removed (2026-12-03, Step 6, developer):** goes with `~/.local/state/agent-spike/` |
| `/mnt/wsl/agent-broker` (root, 755) and `/mnt/wsl/agent-broker/spike` (1000:2001, 750) in Debian (`spike-socket-root.sh`, 2026-12-03) | developer | **Removed (2026-12-03, Step 6, developer):** `sudo rm -r /mnt/wsl/agent-broker` (a `wsl.exe --shutdown` also clears `/mnt/wsl`) |
| In `agents-spike`: `netcat-openbsd`; `/proc` remounted `hidepid=invisible` (`spike-socket-root.sh`, 2026-12-03) | developer | **Removed (2026-12-03, Step 6, developer):** goes with the distro; a distro restart resets `/proc` |
| Two `spike-socket.ps1` listeners in Debian, on `/mnt/wsl/agent-broker/spike/spike.sock` and `/run/user/1000/spike.sock` (2026-12-03) | Claude | **Stopped** after the checks, and their socket files removed (2026-12-03) |
| As `agent1` in `agents-spike`: `~/.config/docker/daemon.json` with `native.cgroupdriver=cgroupfs` (`spike-hidepid-cgroupfs.sh`, 2026-12-03) | developer | **Removed (2026-12-03, Step 6, developer):** `spike-hidepid-cgroupfs.sh undo`, or goes with the distro |
| Task 0 Step 6 (`spike-remove.sh`, 2026-12-03): `agent-spike-host.service` disabled and deleted; `agents-spike` unregistered; the Debian binds unmounted and `/mnt/wsl/agents` and `/mnt/wsl/agent-broker` removed; `~/.ssh/agents-spike` and `.pub` deleted; `~/.local/state/agent-spike` deleted. Checked by Claude: `wsl.exe -l -v` lists Debian and docker-desktop only, neither folder exists, the unit isn't found, both key files are gone, `~/projects/brk` is 700 | developer | can't be undone; Task 6 builds the agent distro afresh |

## Findings

- **Docs, Task 0 Step 1 (2026-12-03):**
  - **Storyblok CLI** (`storyblok` 4.29.0 on npm, read in its `dist/index.mjs`): `getEnvCredentials()` reads `STORYBLOK_LOGIN`, `STORYBLOK_TOKEN` and `STORYBLOK_REGION` (or the `TRAVIS_` ones), and uses them only when **all three** are set; otherwise it uses `~/.storyblok/credentials.json` from `storyblok login --token --region`. So a project's `storyblok` list needs `login` (the account's email), `token` and `region`, and the shim sets all three. The older v3 CLI reads the same three.
  - **Managed settings** (code.claude.com `managed-settings`, `settings`, `settings-reference`): `/etc/claude-code/managed-settings.json` on Linux and WSL, plus a `managed-settings.d/` drop-in folder; "nothing in your own settings files or `--settings` overrides a managed key"; `permissions.disableBypassPermissionsMode: "disable"` is the documented form.
  - **`headersHelper`** (code.claude.com `mcp`): a string key on the server entry beside `type`, `url`, `headers`; the command prints a JSON object of string headers; 10 s limit, not configurable; run on each connection and again after a 401/403; for a local-scope server it runs only after the project's trust dialog is accepted (until then, static headers only), from the project folder. `claude mcp add-json <name> '<server json>' --scope local` accepts it and stores it in `~/.claude.json` under `projects["<path>"].mcpServers`. `claude mcp remove <name> --scope local` removes one. Not documented for `add-json`: refusing an existing name (documented for `mcp add`), so `receive-config` removes before adding.
  - **Plugins** (code.claude.com `plugins/cli-reference`): `claude plugin marketplace add <source>`; `claude plugin install <name>@<marketplace> -y` (without a terminal, `-y` is required or the install is refused); `claude plugin list --json` lists installs (`id`, `version`, `scope`, `enabled`, `installPath`).
  - **`CLAUDE_CODE_PLUGIN_PREFER_HTTPS=1`** (code.claude.com `env-vars`): clones GitHub `owner/repo` sources over HTTPS, for plugin installs and marketplace adds.
- **Spike 1, shares (2026-12-03):** passes, with the id map the other way round from `mount(8)`'s description.
  - **Id map order:** `X-mount.idmap=b:2001:1000:1` (id-mount first, as `mount(8)` describes) made a working id-mapped mount (`findmnt` shows `idmapped`, from a `/mnt/wsl` bind too) in which the developer's files showed as 65534, so `agent1` was refused. `b:1000:2001:1` shows on-disk 1000 as 2001, and a file `agent1` creates is 1000:1000 on disk. Task 6 uses `b:1000:<client uid>:1`.
  - **As `agent1`:** `breckon` shows as 2001:2001; it wrote a file (uid 1000 in Debian); `git status` and `git diff` ran with no "dubious ownership"; `node` v22.23.4 from the shared fnm folder (read-only at the developer's path, under root-711 parents) ran; lint 65 s and test 19 s. Both exited 1, all from three packages `develop`'s `package.json` lists but `node_modules` lacks (`pngjs`, `pixelmatch`, `@logtape/file`; the developer's tree had changed branch since its last install), not from the agent distro: 1,235 tests passed, 2 test files failed to load. The earlier spike's 39–48 s and 11 s were on another branch and Node v26, so they aren't a baseline. **Same tree in the developer's Debian** (after the developer asked for `npm i`, which added the 3 packages), Node v22.23.4, twice: lint 59 s and 64 s (0 errors, 5 warnings), test 25 s and 22 s (177 files, 1,241 tests, all passed). So the agent distro and its id-mapped mount run at the developer's speed.
  - **As `agent2`:** the client folder at 700 was refused; at 755 it was listed; set back to 700.
  - **`.nvmrc` can have CRLF endings** (breckon's does): the spike's first try built `v22.23.4\r` into the path. `agent-session` trims whitespace and `\r` from `.nvmrc` and `.node-version` (a Task 4 test).
- **Spike 2, start-up (2026-12-03):**
  - **`wsl.exe` from a system unit works:** `agent-spike-host.service` (`ExecStart=/mnt/c/WINDOWS/system32/wsl.exe -d agents-spike -u root -- /bin/sh -c 'mkdir -p /run/sshd && exec /usr/sbin/sshd -D -e'`) reached the spike distro, and `sshd`'s output reached the unit's journal. Its `ExecStartPre` made `/mnt/wsl/agents` (700, uid 1000) and the `brk` bind. The agent distro has no systemd and `/run` starts empty, so `/run/sshd` must be made before `sshd -D` (Task 6's `agent-distro-start.ps1`).
  - **Killing the Debian-side `wsl.exe` doesn't stop what it started in the other distro:** the earlier spike's `sshd` kept port 2223 after its `wsl.exe` was killed, and the unit restart-looped on "Address already in use" until the developer killed that `sshd` inside `agents-spike`. With `Restart=on-failure` and `RestartSec=10` the unit took the port at the next try. So `ExecStopPost` (Task 6) must also stop `sshd` inside the agent distro, or a restarted unit can't bind.
  - **`op.exe` from a user unit works:** three calls a minute apart (18:24–18:26) each exited 0 and listed 22 vaults, with `WSL_INTEROP` unset; one 1Password prompt naming `wslhost`, approved, and none for the later calls.
  - **Enabling a user unit from root works:** `sudo systemctl --user -M <user>@ daemon-reload` then `… enable agent-spike-op.service` printed ok (systemd 257), so `setup.ps1` can enable the broker's unit itself.
  - **After `wsl.exe --shutdown` (from Windows) and a fresh terminal, both came back with no action:** Debian up at 18:40:35; the system unit started at 18:40:38, remade `/mnt/wsl/agents` (700) and the `brk` bind, started `agents-spike` through `wsl.exe`, and its `sshd` listened at 18:40:39; the user unit started at the developer's login (18:40:39) and its three `op.exe` calls succeeded (18:40:58, 18:42:01, 18:43:04) after one 1Password prompt, which the developer approved. So the broker meets one prompt after each WSL start, and its first request waits for it. Binds made inside the agent distro (the id-mapped client folder, fnm) are gone after a restart, which is why `agent-distro-start.ps1` makes them each time.
- **Spike 3, rootless Docker (2026-12-03):** passes; Supabase needs analytics off (below).
  - **Root part:** systemd turned on in the spike distro (`[boot] systemd = true`), with Debian's `ssh.service` and `ssh.socket` masked (links to `/dev/null`) so only the unit's `sshd` takes 2223; after `wsl.exe --terminate` and restarting the unit, `systemctl is-system-running` said `degraded`, only because `getty@tty1` fails (as in any WSL distro). Docker 29.10.1 from Docker's apt repo for trixie (`docker-ce`, `-cli`, `containerd.io`, `docker-ce-rootless-extras`, buildx, compose) plus `uidmap`, `dbus-user-session`, `slirp4netns`, `fuse-overlayfs`, `iptables`; the rootful `docker.service`, `docker.socket` and `containerd.service` disabled. `loginctl enable-linger agent1` gave `Linger=yes`. `useradd` gave subordinate ids agent1 165536–231071 and agent2 231072–296607, clear of 1000, 2001, 2002 and of each other.
  - **`agent1`'s daemon:** `dockerd-rootless-setuptool.sh install` over ssh set up an active, enabled user `docker.service` (`rootless`, `cgroupns`, `overlayfs`); `hello-world` ran with `DOCKER_HOST=unix:///run/user/2001/docker.sock`.
  - **Service Bus emulator** (Microsoft's compose sample with `azure-sql-edge`, one queue): both containers ran on `agent1`'s daemon; `localhost:5300/health` answered 200; removed with `docker compose down -v`.
  - **Aspire:** the CLI (installed per user from `aspire.dev/install.sh`, 17.0.0) is a .NET program and aborts without ICU, so the agent distro needs `libicu76` (Task 6's package list). With it, a TypeScript AppHost (a copy of breckon's `aspire-apphost` set-up with one `addContainer('spike-web', 'nginx:alpine')`) started its container on `agent1`'s daemon, which answered on `localhost:18080` with 200, and stopping `aspire run` removed it. Aspire used `DOCKER_HOST` with nothing else set.
  - **Supabase (property-search, CLI 1.226.4):** first refused by port 54322, held by the developer's own Supabase in Docker Desktop (the shared network: one Supabase per machine at a time, whoever's it is). With that stopped, its containers started on `agent1`'s daemon and the database took connections, then property-search's migrations failed at `public.location` with `type "geometry" does not exist` (PostGIS) and Supabase removed what it had started; that's the project's migration SQL, not Docker.
    - **Without the migrations** (property-search's `config.toml` copied to `agent1`'s home): every container started except `supabase_vector`, whose `docker_logs` source got "Connection refused" from the Docker socket Supabase gives it; its health check failed and `supabase start` stopped everything. **With `[analytics] enabled = false`** added to the copy: all eleven services ran on `agent1`'s daemon (none in Docker Desktop), the API answered 200 on 54321, and Studio on 54323 loaded in the developer's Windows browser. So Supabase on rootless Docker needs analytics (vector, logflare) off; the switch is in each project's committed `config.toml`, and it can't be set from the environment instead: with the copy unchanged and `SUPABASE_ANALYTICS_ENABLED=false` exported, CLI 1.226.4 still started `supabase_vector`, which failed the same way. The developer's own Supabase (Docker Desktop in Debian) needs the same line, so it belongs in the project's `config.toml` and the agent set-up needs nothing for it (the developer, 2026-12-03).
- **Spike 4, sockets (2026-12-03):** passes. `/mnt/wsl/agent-broker/spike` owned 1000:2001 at mode 750 (made with `sudo install -d` in Debian; `agents-spike` sees the same owner and mode), with a `pwsh` listener in Debian (`UnixDomainSocketEndPoint`, socket `chmod 666`, one line in, `ok` out). From `agents-spike` with `nc -U` (`netcat-openbsd`): `agent1` got `ok`, so a Unix socket works across distros through `/mnt/wsl`; `agent2` got `Permission denied` from the folder; `/run/user/1000/spike.sock` (a second listener in the developer's runtime folder) doesn't exist in `agents-spike`. A listener stopped by a signal leaves its socket file behind, so the broker removes a stale one before binding.
- **Spike 5, processes (2026-12-03):** passes: hiding works, and rootless Docker works under it once it uses the `cgroupfs` cgroup driver.
  - **`mount -o remount,hidepid=invisible /proc`** as root in `agents-spike`: with `sleep 301` running as `agent1`, `agent1` and root listed it and `agent2` didn't (`agent2` saw 4 processes in all). systemd stayed `degraded` only for `getty@tty1`, as before the remount; `loginctl` listed users and sessions; `agent1`'s user `docker.service` stayed active.
  - **`docker run` fails as `agent1` with `hidepid` on:** `runc create failed: unable to apply cgroup configuration: unable to start unit "docker-<id>.scope" … Permission denied`. With `hidepid=off` the same `hello-world` ran; back on, it fails again. Rootless Docker uses the systemd cgroup driver, which asks `agent1`'s systemd user manager to put the container's process in a scope by pid; that process runs as one of `agent1`'s subordinate ids, which `hidepid` hides from `agent1` (the reading of the cause is unverified).
  - **With the `cgroupfs` driver it works:** `agent1`'s `~/.config/docker/daemon.json` set to `{ "exec-opts": ["native.cgroupdriver=cgroupfs"] }` and the user `docker.service` restarted; `docker info` then reported the cgroup driver as `none` (cgroup v2), and `hello-world` ran with `hidepid=invisible` on. A driver of `none` means the daemon applies no cgroup limits, so a container's CPU and memory limits (e.g. compose's `mem_limit`) have no effect for agents; Supabase, Aspire and the Service Bus emulator weren't rerun under it. So the agent distro keeps `hidepid` and each agent's rootless daemon uses `cgroupfs` (Task 6), with Task 7's pilot running the client project's containers under it.

## Result

## Addenda

- **The broker has no per-client connection limit** (Task 2, 2026-12-07): each connection holds a runspace from a pool of 128 for up to 30 s while it waits for a line, so a client's agent opening many silent connections could stall every client's requests for about 30 s. Accepted for now by the developer; revisit if it's hit.
- **`Read-EnvFile` reads one-line values only** (Task 1, 2026-12-07): no multi-line quoted values, and double quotes are literal (`\n` stays two characters). A file using either is refused, naming the file and line. Deferred by the developer until a project needs it.
- **property-search's migrations fail on a fresh database** with `type "geometry" does not exist` at `public.location` (PostGIS's types aren't there when the table is created). The project's own SQL, not the agent set-up; deferred by the developer (2026-12-03), who expects an easy fix in that project.
- **Supabase's analytics, answered (2026-12-03):** Supabase on Docker in WSL needs `[analytics] enabled = false` for the developer as well as for agents, so it's the project's `config.toml` setting and nothing in the agent set-up; Task 6's README says so.

## Basis

New claims beyond the spec's Basis.

| Claim | Status | How |
|---|---|---|
| `sync.ps1` fills in `@DOTFILES@` in any managed file, but doesn't set file modes | Verified | `AGENTS.md`; `lib/Sync.psm1` and `lib/Manifest.psm1` have no `chmod` or mode handling, so the launcher is an alias and the broker unit (not executable) is synced |
| fnm's `node` on a shell's `PATH` is a per-shell link under the developer's runtime folder | Verified | `command -v node` → `/run/user/1000/fnm_multishells/…/bin/node`; `~/.local/share/fnm` has `aliases/default` and `node-versions/v<x>/installation` |
| A non-root process can't give a file a group it isn't in | Verified | `chown(2)`: an unprivileged owner may change the group only to one it's a member of |
| `sudo` on Debian sets `HOME` to root's | Unverified | setup derives the home from `SUDO_USER` either way |
| `hidepid=invisible` on the agent distro's `/proc` hides other users' processes without breaking systemd, logind or rootless Docker in WSL | Verified, with a change | Task 0 Step 5: hiding, systemd and logind work; rootless Docker's systemd cgroup driver fails under it, and the `cgroupfs` driver works (Findings) |
| A user unit can be enabled from root with `systemctl --user -M <user>@` | Verified | Task 0 Step 3: `daemon-reload` and `enable` through it worked (systemd 257) |
| `pwsh -File <script>` leaves `--` and later `--flags` in `$args` | Unverified | Task 4's `run keeps -- and flags after it` test |
| `claude mcp add-json --scope local` registers a server for the current folder with `headersHelper` | Verified | Claude Code's MCP docs (Findings); refusing an existing name is documented only for `mcp add`, so `receive-config` removes a name before adding it |
| Managed settings override user settings, and their Linux path | Verified | `/etc/claude-code/managed-settings.json`; Claude Code's managed-settings and settings docs (Findings) |
| The Storyblok CLI's variable names | Verified | `STORYBLOK_LOGIN`, `STORYBLOK_TOKEN`, `STORYBLOK_REGION`, all three required: `storyblok` 4.29.0's `getEnvCredentials()` (Findings) |
| `op.exe read --no-newline` prints one reference's value | Verified | `op.exe read --help` (2.42.0): `-n, --no-newline` |
| `Start-ThreadJob` ships with PowerShell 7.7 | Verified, not used | `Get-Command Start-ThreadJob` in pwsh 7.7.0: `Microsoft.PowerShell.ThreadJob` 2.2.0. Task 2 found its jobs didn't start while the runspace starting them was blocked in a .NET call (a listener's `Accept()`, a test's socket read), so the broker and the fake broker use a runspace pool (`[powershell]::Create()` with `BeginInvoke()`), which the socket tests exercise |
