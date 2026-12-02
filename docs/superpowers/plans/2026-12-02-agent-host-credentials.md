# Agents on the host, with credentials per client (WSL): Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** The developer starts Claude Code from a herdr pane with `agent claude`, and it runs as that client's own Linux user in a separate WSL distro, editing the developer's working tree live, with only that project's read-only credentials, resolved from the developer's 1Password by a broker the developer grants.

**Architecture:** A new `agent-host/` folder holds PowerShell 7 modules and scripts: the wrapper `agent` (developer's side), the broker `agent-broker` (a systemd user service in the developer's Debian, calling `op.exe`), the agent distro's scripts (`agent-session`, `agent-secrets`, the `az`/`storyblok` shims, `agent-receive-config`), a PowerShell port of the Claude config merge, the start-up scripts for both distros, systemd units, and a set-up script the developer runs with `sudo`. Logic lives in modules with Pester tests; the scripts are thin.

**Tech Stack:** PowerShell 7.7 (.NET `UnixDomainSocketEndPoint`, `Start-ThreadJob`), Pester 6, WSL 3.0.5.0 with Debian 13 distros, systemd, OpenSSH, util-linux 2.41 id-mapped mounts, Docker rootless, the 1Password CLI (`op.exe` 2.42.0), Claude Code, fnm's Node installs, herdr.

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

- [ ] **Step 1: Claude lists read-only checks for approval,** then runs them and records the results under **Already present**: `wsl.exe -l -v`; `ls -ld ~/projects/*/`; `grep SUB_ /etc/login.defs`; `getent passwd 2001 2002; getent group 2001 2002`; `systemctl --version | head -1`; `systemctl --user is-system-running`; `echo "$XDG_RUNTIME_DIR"`; `ss -ltn` for 2223; `command -v pwsh op.exe az wsl.exe` and `readlink -f "$(command -v wsl.exe)"` (the absolute path for the unit); `op.exe read --help`; `ls ~/.local/share/fnm/{aliases,node-versions}`; the developer's `CLAUDE_CODE_PLUGIN_DIRS` (from `~/.claude/settings.json`'s `env`, that key only, through `jq`); and, from current docs: the Storyblok CLI's variables; Claude Code's managed settings path on Linux and whether it overrides user settings; `claude mcp add-json`'s `--scope local` with `headersHelper`, and whether it refuses an existing name.
- [ ] **Step 2: Spike 1, shares.** Claude prepares `spike-shares.sh` (bash: a one-off for this machine). Developer runs it with `sudo`. In Debian: `/mnt/wsl/agents` mode 700 uid 1000, a bind of one client folder at `/mnt/wsl/agents/<client>`, the client folder set to 700. In `agents-spike` as root: users `agent1` and `agent2`; `/home/<user>` and `/home/<user>/projects` root 711; an id-mapped bind mapping 2001 to 1000 (`mount --bind -o X-mount.idmap=u:1000:2001:1 -o X-mount.idmap=g:1000:2001:1` or util-linux's current syntax) at `/home/<user>/projects/<client>`. Developer then, as `agent1` over ssh: edit a file, `git status`, `git diff`, the repo's lint and test (Node from the fnm folder, bound read-only at its path). Record: the edited file's owner in Debian (expected uid 1000), git's view (no "dubious ownership"), timings against the spike record's. As `agent2`: `ls` the folder (expected: refused), then again with the client folder at 755 (expected: listed, which shows the 700 matters). Undo in the script's comments: unmount, restore the folder's mode.
- [ ] **Step 3: Spike 2, start-up.** Claude prepares a throwaway system unit and a user unit. Developer installs them with `sudo`: the system unit makes Step 2's Debian bind and runs `<absolute wsl.exe> -d agents-spike -u root -- /usr/sbin/sshd -D -e` (the background `sshd` is stopped first); the user unit runs a 3-line `pwsh` loop calling `op.exe vault list` once a minute, three times, logging exit codes. Record: whether `wsl.exe` works from the system unit; whether `op.exe` works from the user unit, and how many 1Password prompts appear; whether a user unit can be enabled from root with `systemctl --user -M <user>@ enable`; and, after the developer's `wsl.exe --shutdown` and a fresh terminal, whether both come back with no action. Undo: disable and remove both units.
- [ ] **Step 4: Spike 3, rootless Docker.** Claude prepares `spike-rootless.sh`; developer runs it as root in `agents-spike`: install `uidmap`, `dbus-user-session`, `slirp4netns`, Docker's packages and `docker-ce-rootless-extras` (Docker's apt repo for Debian 13), confirm `agent1`'s range in `/etc/subuid` doesn't include 1000 or 2002, `loginctl enable-linger agent1`; then, as `agent1`, `dockerd-rootless-setuptool.sh install`. As `agent1`, with `DOCKER_HOST=unix://$XDG_RUNTIME_DIR/docker.sock`: `docker run --rm hello-world`; `supabase start` in a client repo that uses it (CLI through `npx`); an Aspire AppHost that starts a container; a Service Bus emulator compose file. Record: each runs on `agent1`'s daemon (listed by `docker ps` as `agent1`, not by `docker ps` in Debian), a published port answers from the developer's Windows browser, and what Supabase or Aspire need if they ignore `DOCKER_HOST` (`DOCKER_SOCKET`, a `docker context`). Undo: `supabase stop`, `dockerd-rootless-setuptool.sh uninstall`, `apt purge` the packages.
- [ ] **Step 5: Spike 4 and 5, sockets and processes.** Claude writes `spike-socket.ps1` (a listener that `chmod 666`s its socket and answers each line with `ok`) and a client. The developer runs the root part (`/mnt/wsl/agent-broker/spike` owned 1000:2001, mode 750) and, in `agents-spike` as root, `mount -o remount,hidepid=invisible /proc`; Claude starts the listener in Debian (local, undone by stopping it). Developer checks: `agent1` connects and gets `ok`; `agent2` gets permission denied; a listener on `$XDG_RUNTIME_DIR/spike.sock` (600) isn't reachable from `agents-spike`; with a `sleep 300 --marker` running as `agent1`, `ps -eo user,args` as `agent2` doesn't list it; `systemctl status`, `loginctl` and `agent1`'s rootless Docker still work after the remount. Undo: stop the listener, remove the folder, `mount -o remount,hidepid=off /proc`.
- [ ] **Step 6: Developer removes the spike distro** (`r2-undo.sh`, the background `sshd` if still running, the Step 2 bind, `rm ~/.ssh/agents-spike ~/.ssh/agents-spike.pub`); Claude checks `wsl.exe -l -v`, `findmnt /mnt/wsl/agents` and the key's absence, and records it. The client folder stays 700 (Task 6 sets every client's).
- [ ] **Step 7: Developer reviews the findings and commits.**

### Task 1: `AgentHost` module: layout, clients, projects, lists and env files

**Files:**
- Create: `agent-host/lib/AgentHost.psm1`
- Create: fixtures shared by Tasks 1 to 6 under `tests/fixtures/agent-host/`: `config.json` (an `/etc/agent-host/config.json` with two clients), `agent-broker/client-a.json`, `env/*.env`, `claude/{settings.json,settings.agent.json,CLAUDE.md,CLAUDE.agent.md,plugins/known_marketplaces.json}`. `client-a.json` has two projects: `repo-a` with `env` (`.env.local` and `.env.test` lists), `az`, `storyblok`, an `mcp` server `docs` (`"type": "http"`, a URL, `"Authorization": "Bearer op://Vault/Item/token"`) and an `elevated` with `az` and an extra `.env.local` reference; `repo-b` with only `env`. The env fixtures cover Review Focus 2: `export` prefix, single and double quotes, a comment line, a trailing comment, `=` in a value, CRLF, a plain value, a reference not on the list. The Claude fixtures copy the shape of `tests/fixtures/sbx/claude-user-config/`, plus a credential-looking `env` entry, a Windows-only hook and a marketplace given as a `git@` URL.
- Modify: `tests/SbxKits.Tests.ps1` (the `generic kits and recipes` test's file list also takes `agent-host/` and `tests/fixtures/agent-host/`, allowing `op://Vault/` references) — or move that test to `tests/Generic.Tests.ps1` if it reads better there; behaviour unchanged for `sbx/`.
- Test: `tests/AgentHost.Tests.ps1`

**Interfaces:**
- Produces:
  - `Read-AgentHostConfig [-Path /etc/agent-host/config.json]` → the config object; throws naming the path if missing.
  - `Get-AgentLocation -Path <string> -ProjectsRoot <string>` → `[pscustomobject]@{ Client; Project; ProjectPath; ClientPath }`; resolves symlinks first; throws `run agent from inside a repo under <root>/<client>/repos/` otherwise.
  - `Get-AgentUserName -Client <string>` → `agent-<client>`; throws if not a valid Linux user name (`^[a-z_][a-z0-9_-]{0,31}$`).
  - `Read-AgentClientList -Path <string>` → the parsed list; throws naming the file and key on an unknown key, or a value that isn't an `op://` reference where one is expected (MCP header values may have a prefix).
  - `Get-AgentProjectList -List <object> -Project <string> [-Elevated]` → the project's entry; with `-Elevated`, each `env` file's list is the union of both, and `az`, `storyblok` and each `mcp` server are replaced by the elevated entry where it has one. Throws if the project isn't listed.
  - `Read-EnvFile -Path <string>` → ordered entries `@{ Name; Value; Reference }` (`Reference` set when the value, unquoted, starts with `op://`).
  - `Split-HeaderReference -Value <string>` → `@{ Prefix; Reference }` (reference from `op://` to the end; `$null` if none).
  - `ConvertFrom-Duration -Text <string>` → `[timespan]` for `<n>m` and `<n>h`; throws otherwise.

- [ ] **Step 1: Write the failing tests** (`Describe` per function), against temp folders and the fixtures:
  - `finds client and project from a deep subfolder` → `Client 'client-a'`, `Project 'repo-a'`; `follows a symlink into the projects root`; `refuses the client folder itself, and a folder outside the root` with the message above.
  - `refuses a client name that isn't a valid user name` (`Client.Name`, `1client`).
  - `reads each env form` (Review Focus 2): one assertion per fixture line; CRLF gives no `` `r `` in values.
  - `rejects a list with an unknown key`, naming it.
  - `elevated joins env lists and replaces az`.
  - `splits "Bearer op://Vault/Item/token"` → `Prefix 'Bearer '`, `Reference 'op://Vault/Item/token'`.
  - `reads 30m and 8h, and refuses 30`.
  - The generic-names test passes over the new folders.
- [ ] **Step 2: Run** `pwsh -c 'Invoke-Pester tests/AgentHost.Tests.ps1'`. Expected: FAIL (module missing).
- [ ] **Step 3: Implement** in `agent-host/lib/AgentHost.psm1`, matching `lib/Common.psm1`'s shape (header, `[OutputType]`, `Export-ModuleMember`).
- [ ] **Step 4: Run the tests.** Expected: PASS. Then the whole suite, `pwsh -c 'Invoke-Pester tests'`: PASS.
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

  - `Invoke-BrokerRequest -State <hashtable> -Client <string> -Request <object> -Resolve <scriptblock> -Now <datetime> [-Control]` → the response; `-Client` is set by the socket for client requests and taken from the request with `-Control`. `-Resolve` takes a reference and returns its value (the real one: `op.exe read --no-newline <ref>`, or as Task 0 Step 1 found).
  - `Write-BrokerLog -Path -Client -Project -Purpose -Refs -Outcome`: one line; control characters and newlines in caller text replaced with `?`.

- [ ] **Step 1: Write the failing tests** with a fake `-Resolve` returning `value-of:<ref>` and recording calls:
  - `refuses resolve with no open grant`, message containing `agent claude`.
  - `resolves env references on that file's list, and refuses the whole request if one isn't`, naming it, with no `-Resolve` call; `a reference on another file's list is refused`.
  - `resolves az and storyblok from the list without the caller naming references`.
  - `uses elevated entries only while elevated, and reports elevated in the response`; after `-Now` passes 30 min, `elevated` is false and `az` returns the read-only principal.
  - `closes a grant after its duration, and on revoke`; `elevate without a grant is refused`.
  - `mcp keeps the header prefix` → `Authorization = 'Bearer value-of:op://Vault/Item/token'`.
  - `kinds names kinds and files, never references`.
  - `logs references and outcome, never values` (the log has no `value-of:`); `strips control characters from purpose` (`"a`e[31mb`nc"` → one line, no escape).
  - `a project not in the client's list is refused`.
  - `Describe 'broker sockets'` (skipped off Linux): starts `agent-broker.ps1` with `-SocketRoot`, `-ControlSocket`, `-ListDir`, `-LogPath` in a temp folder and a fake `op.exe` first on `PATH`; then: opens a grant over the control socket and resolves over `<root>/client-a/broker.sock`; `a client folder created after start-up is served within 15 s`; `a connection that sends nothing doesn't delay another` (a second client's `grant-status` answers within 2 s while the first is open); the control socket is mode 600.
- [ ] **Step 2: Run** `pwsh -c 'Invoke-Pester tests/Broker.Tests.ps1'`. Expected: FAIL.
- [ ] **Step 3: Implement** `Broker.psm1`, then `agent-broker.ps1 [-SocketRoot /mnt/wsl/agent-broker] [-ControlSocket $env:XDG_RUNTIME_DIR/agent-broker.sock] [-ListDir ~/.config/agent-broker] [-LogPath ~/.local/state/agent-broker/log]`. A listener per client folder under `-SocketRoot` (stale socket removed, new socket `chmod 666`), rescanned every 10 s so folders made after start-up are served; the control listener at mode 600; each connection on its own thread (`Start-ThreadJob`), with a 30 s read timeout; shared grant state behind a lock; `op.exe` with a 20 s timeout, reported as `1Password didn't answer within 20 s`. Grants are in memory, so a restart closes them; its start-up log line says so.
- [ ] **Step 4: Run the tests.** Expected: PASS; whole suite PASS.
- [ ] **Step 5: Write `agent-broker.service`** (`ExecStart=pwsh -NoProfile -File @DOTFILES@/agent-host/agent-broker.ps1`, `Restart=on-failure`, `WantedBy=default.target`) and its `dotfiles.json` entry. Check: `pwsh ./sync.ps1 -NoPull -WhatIf` lists the new entry and nothing else.
- [ ] **Step 6: Developer reviews and commits.**

### Task 3: `ClaudeAgentConfig` module: the developer's config for a client user

**Files:**
- Create: `agent-host/lib/ClaudeAgentConfig.psm1`
- Test: `tests/ClaudeAgentConfig.Tests.ps1`

**Interfaces:**
- Produces:
  - `New-ClaudeAgentConfig -ClaudeDir <string> -BaseSettings <hashtable>` → `@{ Settings = <hashtable>; ClaudeMd = <string>; Marketplaces = <object[]>; Log = <string[]> }`. `-BaseSettings` is the fixed base (`permissions.disableBypassPermissionsMode = 'disable'`). The wrapper prints each `Log` line with `Write-Skip`.
  - `Get-ClaudeMarketplaces -Settings <hashtable> -KnownMarketplaces <object>` → `@{ Name; Source }` per marketplace named in `extraKnownMarketplaces` or after the `@` of an enabled plugin; `Source` `$null` when neither gives one (left to Claude Code).
- Rules (from `sbx/kits/claude-user-config/README.md` steps 1 to 4 and its scripts): base, then `settings.json`, then `settings.agent.json`, each over the one before; hook lists joined per event, de-duplicated by matcher and command; Windows-only hooks dropped; from the user's file only, `env` entries matching `TOKEN|KEY|SECRET|PASSWORD|CREDENTIAL` and `apiKeyHelper`, `awsAuthRefresh`, `awsCredentialExport`, `otelHeadersHelper` dropped; `null` means not set; a `bypassPermissions` `defaultMode` dropped; `env.CLAUDE_CODE_PLUGIN_PREFER_HTTPS = "1"` unless set, as client users have no GitHub SSH key. `CLAUDE.md` is the user's then the overlay's, under `# The user's own instructions`. Each drop is logged by name only.

- [ ] **Step 1: Write the failing tests,** porting the `claude-user-config merge` and `marketplaces` cases from `tests/SbxKits.Tests.ps1` (the base stands in for `sbx`'s settings; the git `insteadOf` and `.CLAUDE.sbx.md` cases don't apply), plus: `never returns a dropped credential's value anywhere in the result or log`; `starts from the base, not a previous result` (two calls with different overlays: only the second's hooks).
- [ ] **Step 2: Run.** Expected: FAIL.
- [ ] **Step 3: Implement.** The kit's bash stays as it is.
- [ ] **Step 4: Run.** Expected: PASS; whole suite PASS (the kit's tests unchanged).
- [ ] **Step 5: Developer reviews and commits.**

### Task 4: The agent distro's scripts

**Files:**
- Create: `agent-host/lib/BrokerClient.psm1`; `agent-host/distro/agent-session.ps1`, `agent-secrets.ps1`, `az.ps1`, `storyblok.ps1`, `agent-receive-config.ps1`; and for each a launcher without the extension (`agent-host/distro/bin/agent-session` etc., mode 755, `#!/bin/sh` + `exec pwsh -NoProfile -File /usr/local/lib/agent-host/<name>.ps1 "$@"`: `sh` only as the launcher, as `pwsh -File` needs the `.ps1` name)
- Test: `tests/AgentDistro.Tests.ps1`

**Interfaces:**
- Consumes: Task 1's `Read-AgentHostConfig`, `Get-AgentLocation`, `Read-EnvFile`; Task 2's client-socket protocol; Task 2's `Start-FakeBroker` (tests).
- Produces (installed by Task 6 at `/usr/local/lib/agent-host/` with `lib/AgentHost.psm1` and `lib/BrokerClient.psm1` beside them, and the launchers in `/usr/local/bin`; the `az` and `storyblok` launchers are named `az` and `storyblok` and come first on `PATH`):
  - `Invoke-BrokerClient -Request <hashtable> -TimeoutSeconds <int> [-Socket <string>]` → response; the socket defaults to `/mnt/wsl/agent-broker/<client>/broker.sock` (client from the user name), overridable with `AGENT_BROKER_SOCKET`. Throws `the broker isn't answering at <socket>; on the developer's side, run agent status` on connect failure or timeout.
  - `agent-session <path> [-- <claude args>]`: sets `PATH` to `/usr/local/bin`, `~/.local/bin`, the Node version's `bin` (from `.nvmrc` or `.node-version`, searched upward from `<path>`: `<fnmDir>/node-versions/v<x>/installation/bin`, else `<fnmDir>/aliases/default/bin`), then the system's; `DOCKER_HOST=unix://$XDG_RUNTIME_DIR/docker.sock` (`XDG_RUNTIME_DIR=/run/user/<uid>` if unset); then `cd <path>` and `exec claude <args>` (`AGENT_CLAUDE` overrides `claude` for tests). Anything Task 0 found Supabase or Aspire need is set here too.
  - `agent-secrets run [--env-file <file>]… -- <command> [args]`: one `resolve` per file (`file` relative to the project); runs the command with plain values and resolved values in its environment, and exits with its code; on refusal prints the broker's error to stderr and exits 1 without running it. Default `--env-file` when none given: none.
  - `agent-secrets headers <server>`: prints the headers JSON (for `headersHelper`), 8 s timeout.
  - `agent-secrets grant-status`: prints `open`, `elevated` or `closed`.
  - `az` shim: `grant-status` each call. `closed` → deletes `~/.config/agent-az/<project>/` and exits 1 saying the grant is closed. Not `elevated` → deletes `~/.config/agent-az/<project>/elevated`. Then `resolve kind:az`, picks the folder from the **response's** `elevated` (`readonly` or `elevated`), sets `AZURE_CONFIG_DIR` to it, signs in if `az account show` fails there (`az login --service-principal --username <clientId> --password <secret> --tenant <tenant> --output none`; the agent distro's `/proc` hides it from other users), and runs the real `az` (`/usr/bin/az`, overridable with `AGENT_REAL_AZ`) with the arguments.
  - `storyblok` shim: `resolve kind:storyblok`, sets the variables Task 0 found, runs the real CLI (`AGENT_REAL_STORYBLOK`, default `npx storyblok`).
  - `agent-receive-config -Project <repo>`: reads one JSON object from stdin (`settings`, `claudeMd`, `marketplaces`, `mcp`); writes `~/.claude/settings.json` and `~/.claude/CLAUDE.md`; adds missing marketplaces (`claude plugin marketplace add`) and installs enabled plugins not yet installed (`claude plugin install`), logging failures and exiting 0; for the project folder, removes each MCP server it registered last time (names kept in `~/.config/agent-host/mcp-servers.json`) and registers the current ones with `headersHelper` `agent-secrets headers <name>` (with `claude mcp add-json --scope local`, or as Task 0 found).

- [ ] **Step 1: Write the failing tests,** each with `HOME` a temp folder, `AGENT_BROKER_SOCKET` at a `Start-FakeBroker`, and fakes for `claude`, `npx`, `AGENT_REAL_AZ` that record arguments; scripts run through their extensionless launchers (Task 6 installs them at fixed paths, so the tests point the launchers at the repo copies with a test-only `AGENT_HOST_LIB`):
  - `session sets PATH from .nvmrc, DOCKER_HOST, and starts claude in the folder with its arguments` (an argument with a space and a `'`).
  - `session falls back to fnm's default`.
  - `run passes plain values and resolved references to the command` (the command prints the two variables' lengths, never values); `run keeps -- and flags after it` (`-- pwsh -c … --flag`).
  - `run refuses and doesn't start the command when the broker refuses` (Review Focus 2).
  - `fails within 8 s when the broker doesn't answer`, message naming `agent status` (Review Focus 3).
  - `headers prints the broker's headers as JSON`.
  - `az signs in once, then reuses the folder`; `az with a closed grant removes every folder and exits 1`; `az deletes the elevated folder once no longer elevated`; `az uses the response's elevated, not grant-status's` (fake broker answers `grant-status` elevated, `resolve` not) (Review Focus 4).
  - `receive-config writes settings and CLAUDE.md, installs only missing plugins, and re-registers mcp servers on a second run, dropping one no longer listed`.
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
  - `agent claude [--grant <duration>] [<claude args>…]` (`--grant` only as the first argument): `Get-AgentLocation` (projects root `<home>/projects`); checks `sshd` answers on the config's port (else says so and to run `agent status`); `grants` → if none open for the project, prints `kinds`, asks `[y/N]`, then `open` with `--grant` or `8h`; builds `New-ClaudeAgentConfig` from `~/.claude` (base: `disableBypassPermissionsMode`), printing its `Log`, plus the list's `mcp` entries (type, URL and header names only); runs `ssh -a -x -o ClearAllForwardings=yes -o BatchMode=yes -o StrictHostKeyChecking=yes -o UserKnownHostsFile=~/.ssh/agents/known_hosts -p <port> -i ~/.ssh/agents/<client> agent-<client>@127.0.0.1 agent-receive-config -Project <repo>` with the JSON on stdin; then `ssh -t` (same options, no `BatchMode`) running `agent-session <path> -- <args>` (quoted with `ConvertTo-ShellArgument`). Exits with Claude's code.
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
  - `setup.ps1 [-WhatIf]`, run with `sudo`, idempotent. The developer is `SUDO_USER` and their home comes from `getent passwd`; it refuses to run without `SUDO_USER`. Input: `<home>/.config/agent-host/clients` (one client folder name per line; it stops and says what to write if missing). In Debian: each client folder `chmod 700`; `/etc/agent-host/config.json` written (uids and gids from the agent distro, `shared` from the fnm folder, `<home>/.claude/hooks` and `CLAUDE_CODE_PLUGIN_DIRS`); `agent-host.service` installed and enabled; the broker's user unit enabled (`systemctl --user -M <user>@ enable --now agent-broker`, or as Task 0 found); ssh keys `<home>/.ssh/agents/<client>` owned by the developer; the agent distro's host key added to `<home>/.ssh/agents/known_hosts` for `[127.0.0.1]:<port>`. In the agent distro, through `<wsl.exe> -d agents -u root`: created with `wsl.exe --install Debian --name agents --no-launch` if missing; `wsl.conf`; packages (Task 0's list plus `pwsh`, `azure-cli`, `openssh-server`); `ssh.service` masked; `sshd_config` drop-in, checked with `sshd -t`; the same `config.json`; per client: user `agent-<client>` with the next free uid and gid from 2001, `loginctl enable-linger`, rootless Docker set up, Claude Code installed as that user, its public key in `/etc/ssh/agents/agent-<client>` (root 644); `/usr/local/lib/agent-host/` (scripts and the two modules) and `/usr/local/bin` launchers, root-owned, 755; `managed-settings.json` at the managed settings path. Files reach the agent distro through a temporary `/mnt/wsl/agent-host-install/` (root 700), removed at the end.
  - `sshd_config` drop-in: `Port 2223`, `ListenAddress 127.0.0.1`, `PasswordAuthentication no`, `KbdInteractiveAuthentication no`, `PermitRootLogin no`, `AllowUsers agent-*`, `DisableForwarding yes`, `PermitUserEnvironment no`, `AuthorizedKeysFile /etc/ssh/agents/%u`.
  - `agent-host.service`: `Type=simple`, `Restart=on-failure`, `RestartSec=10`; `ExecStartPre=pwsh -NoProfile -File /usr/local/lib/agent-host/agent-host-start.ps1` (copied there by setup), which reads the config and creates `/mnt/wsl/agents` (700, 1000), `/mnt/wsl/agent-broker/<client>` (750, 1000:<gid>), the client binds, and read-only binds of each `shared` path at `/mnt/wsl/agents/.shared/<n>`; `ExecStart=<absolute wsl.exe> -d agents -u root -- pwsh -NoProfile -File /usr/local/lib/agent-host/agent-distro-start.ps1`; `ExecStopPost` removes the binds.
  - `agent-distro-start.ps1`: reads the config; `/run/WSL` 700; `mount -o remount,hidepid=invisible /proc`; `/home/<user>` and `/home/<user>/projects` root 711; per client the id-mapped bind; each `shared` path bound read-only at its own path, creating missing parent folders root 711; then `exec /usr/sbin/sshd -D -e`.
  - `Get-AgentSetupSteps -Config <object> -Existing <object>` (in `AgentSetup.psm1`) → the ordered steps, so the plan is testable without a distro.

- [ ] **Step 1: Write the failing tests:** `Get-AgentSetupSteps` on a fresh machine gives every step; with one client set up and a second listed, only the second client's steps plus the script copy; uids and gids skip ones in use; `setup.ps1 -WhatIf` runs nothing (fakes for `wsl.exe`, `systemctl`, `useradd`, `ssh-keygen` record no calls); `setup.ps1` without `SUDO_USER` refuses; `the sshd drop-in has each required line` (reads the file); `agent-host-start.ps1 -WhatIf` on the fixture config lists every folder, mode and bind above.
- [ ] **Step 2: Run.** Expected: FAIL.
- [ ] **Step 3: Implement** the module, scripts, unit, config files and `README.md` (what it is; the developer's one-time set-up: the clients file, lists, 1Password items, read-only service principals and tokens, `setup.ps1`, `/login` per client user; daily use; adding a client or a plugin folder (re-run `setup.ps1`); undo; the accepted risks, linking the spec).
- [ ] **Step 4: Run.** Expected: PASS; whole suite PASS.
- [ ] **Step 5: Claude prepares the developer's first run:** the clients file for one client, then `sudo pwsh ./agent-host/setup.ps1 -WhatIf`, then without `-WhatIf`. Developer runs both. Claude records each change under **Changes on this machine**, with the README's undo (stop and disable both units, `wsl.exe --unregister agents`, remove `/etc/agent-host/`, `~/.ssh/agents/` and `~/.config/systemd/user/agent-broker.service`'s enablement, restore folder modes).
- [ ] **Step 6: Developer runs** `agent status`, and in the agent distro as root `sshd -T | grep -E 'port|listenaddress|allowusers|disableforwarding|authorizedkeysfile|permituserenvironment'`; Claude checks both outputs against the drop-in. Developer runs `wsl.exe --shutdown`, opens a terminal, runs `agent status` again: everything back with no action.
- [ ] **Step 7: Developer reviews and commits.**

### Task 7: Pilot on one client project

**Files:** this plan's **Result**; the developer's `~/.config/agent-broker/<client>.json` (not in the repo).

- [ ] **Step 1: Developer's set-up for one project:** 1Password items for the env file's secrets, a read-only service principal and Storyblok token; the project's `.env.local` converted to references (a backup kept outside the repo until the pilot passes); the client's list file. Claude prepares a template list from `Read-AgentClientList`'s schema, with placeholders only.
- [ ] **Step 2: Developer runs `agent claude`** in a herdr pane in the project, answers the grant prompt and 1Password's, `/login`s once. Checks, each recorded: herdr shows *working*, *blocked*, *done*; Claude's settings are the developer's (`/permissions` shows `auto`; local plugins and hooks load, with no hook errors); `node --version` matches `.nvmrc`; `az account show` is the read-only principal and an `az` write is refused by Azure; after `agent elevate` an elevated call works, and 30 min later (or after `agent revoke` and a new grant) the elevated folder is gone; `storyblok` lists something read-only; `agent-secrets run --env-file .env.local -- npm run dev` serves the site; `supabase start` (or the project's container) on the client user's daemon; an MCP OAuth sign-in (e.g. Cloudflare) as this client, with the developer's own unaffected.
- [ ] **Step 3: Cross-client checks (Review Focus 5),** developer's, from a script Claude prepares: with a second client set up (any folder), as its user: `ls` the first client's folder, connect to its socket, read its `~/.claude` and `~/.config/agent-az`, and `ps -eo user,args` while the first client's agent runs: all refused or empty of the first client. `agent revoke`, then `az account show` as the first client: refused and its `az` folder gone.
- [ ] **Step 4: The developer's side:** `op run --env-file .env.local -- npm run dev` in Debian still works; Docker Desktop in Debian still works; the developer's `az` and Claude sign-ins are unchanged.
- [ ] **Step 5: Claude writes the Result** (tested versions, what works, what doesn't, what the developer should know) and lists everything raised and deferred along the way.
- [ ] **Step 6: Final review:** a subagent that hasn't seen the conversation reviews the branch against the spec, briefed with the Global Constraints. Claude checks each finding and reports the ones that hold.
- [ ] **Step 7: Developer reviews and commits.**

## Already present

To fill in at Task 0 Step 1. From the spike record: WSL 3.0.5.0; Debian 13 (default) and `docker-desktop`; `op.exe` 2.42.0; PowerShell 7.7; util-linux 2.41.5 with idmapping; `instanceIdleTimeout=-1`; port 2222 is the developer's herdr `sshd`; client folders under `~/projects` are 755; fnm keeps Node under `~/.local/share/fnm/node-versions/v<x>/installation` with `aliases/default`, and a shell's `node` is a per-shell link under `/run/user/1000/fnm_multishells/`; the `agents-spike` distro (its `agent` is uid 1000), its background `sshd` and `~/.ssh/agents-spike` are still on the machine.

## Changes on this machine

| Change | By | Undo |
|---|---|---|

## Findings

## Result

## Addenda

## Basis

New claims beyond the spec's Basis.

| Claim | Status | How |
|---|---|---|
| `sync.ps1` fills in `@DOTFILES@` in any managed file, but doesn't set file modes | Verified | `AGENTS.md`; `lib/Sync.psm1` and `lib/Manifest.psm1` have no `chmod` or mode handling, so the launcher is an alias and the broker unit (not executable) is synced |
| fnm's `node` on a shell's `PATH` is a per-shell link under the developer's runtime folder | Verified | `command -v node` → `/run/user/1000/fnm_multishells/…/bin/node`; `~/.local/share/fnm` has `aliases/default` and `node-versions/v<x>/installation` |
| A non-root process can't give a file a group it isn't in | Verified | `chown(2)`: an unprivileged owner may change the group only to one it's a member of |
| `sudo` on Debian sets `HOME` to root's | Unverified | setup derives the home from `SUDO_USER` either way |
| `hidepid=invisible` on the agent distro's `/proc` hides other users' processes without breaking systemd, logind or rootless Docker in WSL | Unverified | Task 0 Step 5; fallback above |
| A user unit can be enabled from root with `systemctl --user -M <user>@` | Unverified | Task 0 Step 3 (systemd 248 or later); if not, setup prints the one command for the developer to run as themselves |
| `pwsh -File <script>` leaves `--` and later `--flags` in `$args` | Unverified | Task 4's `run keeps -- and flags after it` test |
| `claude mcp add-json --scope local` registers a server for the current folder with `headersHelper`, and refuses an existing name | Unverified | Task 0 Step 1; if `headersHelper` isn't accepted there, `receive-config` writes the entry into `~/.claude.json` under the project's path |
| Managed settings override user settings, and their Linux path | Unverified | Task 0 Step 1; if not, the merge's base is the only guard |
| The Storyblok CLI's variable names | Unverified | Task 0 Step 1 |
| `op.exe read --no-newline` prints one reference's value | Unverified | Task 0 Step 1; if the flag differs, the broker trims one trailing newline |
| `Start-ThreadJob` ships with PowerShell 7.7 | Unverified | Task 2's socket tests; if missing, connections are handled with .NET tasks (`AcceptAsync` with a handler per connection) |
