# Agent sandbox set-up Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task, together with workflow:changing-a-live-system for the `sbx` steps. Steps use checkbox (`- [ ]`) syntax for tracking. Some steps are the developer's: give one instruction, wait for "done", then check.

**Goal:** A standard, repeatable way to start Claude Code in a Docker Sandboxes (`sbx`) sandbox that behaves like the developer's own set-up (their `~/.claude`, permission mode `auto`, herdr status), with tools from composable kits and a short recipe per project, piloted on `~/projects/brk/repos/breckon`.

**Architecture:** A new `sbx/` folder in the dotfiles holds generic kits (`kind: mixin`, kit spec v3) and example recipes (`sbxenv.yaml`). The `claude-user-config` kit merges a user's config from read-only mounts into the sandbox at creation; `herdr-status` adds hooks that write OSC 7501 codes; stack kits (`node`, `chrome`, `aspire`, `storyblok`) add tools, network rules and an MCP server. A user-level defaults file plus a per-project recipe, both outside any sandbox-writable folder, put them together.

**Tech Stack:** `sbx` 0.54.1 (kits and `sbx env` are experimental), Docker's `sbx/claude` kit, Claude Code, `jq`, bash (inside the sandbox only), Pester 6 (the repo's tests), 1Password CLI references (`op://`), herdr.

**Spec:** `docs/superpowers/specs/2026-11-26-agent-sandbox-setup-design.md` (approved 2026-11-26). Background: the trial's Result and Addenda in `docs/superpowers/plans/2026-11-25-credentials-trial.md`.

## Global Constraints

- **Generic kits:** no usernames, home paths, machine names, vault names or project names in anything under `sbx/kits/` or `sbx/recipes/`; personal values come from the recipe (`${{ env.args.NAME }}`, mounts, kit arguments). Recipe examples use placeholders such as `<user>`.
- **Names are provisional:** `sbx/`, `claude-user-config`, `herdr-status`, `/opt/host-claude`, `settings.sandbox.json`, `CLAUDE.sandbox.md`, `allowBypass`. Rename everywhere at once if the developer changes one.
- **Never into the sandbox:** `.credentials.json`, `history.jsonl`, `sessions/`, `projects/`, `file-history/`, `plugins/cache/`, `plugins/marketplaces/`, `backups/`, telemetry, or `~/.claude` as a whole. Every host config mount is read-only.
- **Recipes live outside the project folder and outside the dotfiles.**
- **Secrets:** Claude never asks for, sees, prints or writes down a token, and doesn't read `.env.local`, `~/.secrets` or `~/.claude/.credentials.json`. Claude may show a variable's first 7 characters inside a sandbox to confirm a stand-in (`sbx-cs-` for a custom secret, `proxy-m` for a kit-declared credential). `curl` output goes through `jq` so it can't echo a token.
- **The developer's steps:** 1Password items, dashboard tokens, anything needing admin rights, `sbx` settings changes, and running the agent interactively. Writes through an API (e.g. Storyblok) are described and approved one by one, just before they run.
- **Claude's local commands:** read-only checks, and `sbx` commands that create, change or remove sandboxes, secrets and rules (local, undone by `sbx rm`), each recorded under **Changes on this machine**. Network approval requests are dismissed and reported, never allowed, unless the developer says so.
- **Git:** no staging, commits or branch changes. Changes stay in the working tree for the developer to review.
- **File style:** LF; 2-space YAML, JSON and shell; bash scripts start `#!/usr/bin/env bash` and `set -euo pipefail`; Markdown not hard-wrapped. Kit scripts run inside the sandbox (Debian), so bash is right there; nothing new runs on the host.
- **Tested version:** record `sbx version` and the `sbx/claude` kit digest in the Result.

## Review Focus

1. **A user with less config than the developer:** no `CLAUDE.md`, no `extraKnownMarketplaces`, no `CLAUDE_CODE_PLUGIN_DIRS`, no overlay. The kit must still create a working sandbox and log what it skipped (Task 1 tests).
2. **A user setting that's `null` or an empty object** (e.g. `"hooks": {}`) must not wipe `sbx`'s own value or hooks (Task 1 tests).
3. **Re-running the merge** (a second install, or a sandbox recreated over a kept home) must not duplicate hooks or `CLAUDE.md` sections (Task 1 tests).
4. **A plugin install failing** (offline marketplace, renamed plugin) must not fail the sandbox's creation, and must show in the log (Task 1 Step 6).
5. **The two hook-merging kits in either order** (`claude-user-config` before or after `herdr-status`) end with both sets of hooks (Task 2 Step 5).

---

### Task 0: Take stock

**Files:** none.

- [x] **Step 1: Claude runs read-only checks** and records them under **Already present**: `sbx.exe version`; `sbx.exe ls`; `sbx.exe secret ls`; `sbx.exe settings get` for `kit.allowLocalKits`, `kit.allowedSources`, `skills.defaultMode`, `env.rememberHostCommands`; whether `C:\Users\<user>\.sbxenv.yaml` exists; `ls ~/.claude/skills ~/.claude/hooks`; `node --version` and `aspire --version` on WSL (for comparison). Expected: no sandboxes, only the global `anthropic` secret, local kits allowed.

### Task 1: `claude-user-config` kit

**Files:**
- Create: `sbx/README.md` (what `sbx/` is, the per-machine set-up from the trial's Result, the defaults file, recipes, refreshing a sandbox, skills via `sbx skills import`)
- Create: `sbx/kits/claude-user-config/claude-user-config.yaml`, `claude-user-config.dockerfile`, `README.md`
- Create: `sbx/kits/claude-user-config/merge-claude-config.sh`, `list-claude-marketplaces.sh`, `install-claude-plugins.sh`
- Test: `tests/SbxKits.Tests.ps1`, with fixtures under `tests/fixtures/sbx/claude-user-config/`

**Interfaces:**
- Produces: staging folder `/opt/host-claude/` with optional `settings.json`, `settings.sandbox.json`, `CLAUDE.md`, `CLAUDE.sandbox.md`, `plugins/known_marketplaces.json` (the recipe mounts them read-only).
- Produces: scripts installed at `/usr/local/lib/claude-user-config/`:
  - `merge-claude-config.sh <src-dir> <dst-dir> <allow-bypass:true|false>`: writes `<dst-dir>/settings.json` (also setting `env.CLAUDE_CODE_PLUGIN_PREFER_HTTPS` to `"1"` unless set) and `<dst-dir>/CLAUDE.md`; prints one line per item merged, set or skipped.
  - `list-claude-marketplaces.sh <settings.json> [<known_marketplaces.json>]`: prints `<name> <owner/repo>` per marketplace needed by `extraKnownMarketplaces` or an enabled plugin's `@<marketplace>`; a marketplace with no known source prints `<name> -`.
  - `install-claude-plugins.sh <settings.json> [<known_marketplaces.json>]`: adds the listed marketplaces (skipping `-`) and installs every enabled plugin; never exits non-zero.
- Produces: kit argument `allowBypass` (`"false"` default). Hook merge rule (used again in Task 2): per event, `sbx`'s list then the user's then the overlay's, de-duplicated by `command`.

- [x] **Step 1: Write the failing Pester tests** in `tests/SbxKits.Tests.ps1` (`Describe 'claude-user-config merge'`), each running `bash merge-claude-config.sh` on temp copies of fixtures (skip the `Describe` when `bash` or `jq` is missing):
  - `user settings win over sbx's`: `sbx` fixture has `defaultMode: bypassPermissions`, user has `auto` → result `auto`.
  - `sbx hooks are kept and user hooks added`: result's `Stop` has `/usr/local/bin/sbx-claude-hook claude`; `SessionStart` has the user's command.
  - `bypass is disabled by default`: `permissions.disableBypassPermissionsMode` is `"disable"`; with `allow-bypass` `true` the key is absent.
  - `the overlay is merged last`: `settings.sandbox.json` setting `enabledPlugins["context7@anthropic-plugin-directory"] = false` wins.
  - `null and empty user values don't wipe sbx's` (Review Focus 2): user `"hooks": {}` and `"statusLine": null` → `sbx`'s hooks and status line kept.
  - `CLAUDE.md is sbx's then the user's then the overlay`: each appears once, in that order, under the heading `# The user's own instructions`.
  - `Claude Code clones plugins over HTTPS, keeping the user's env`: `env.CLAUDE_CODE_PLUGIN_PREFER_HTTPS` is `"1"` and the user's `CLAUDE_CODE_PLUGIN_DIRS` stays (added in Step 6).
  - `re-running is idempotent` (Review Focus 3): running twice gives the same files byte for byte.
  - `missing inputs are skipped` (Review Focus 1): an empty `<src-dir>` leaves `sbx`'s files unchanged except the bypass key, and prints `skipped` lines.
  - `Describe 'claude-user-config plugin install'` (added): with a fake `claude` first on `PATH` and a temp `HOME`, the script adds the marketplaces and installs only enabled plugins, with `CLAUDE_CODE_PLUGIN_PREFER_HTTPS=1`; one plugin failing is logged as `failed …` and the script still exits 0; git's two `insteadOf` entries are set.
  - `Describe 'claude-user-config marketplaces'`: the developer's settings fixture plus a `known_marketplaces.json` fixture lists `claude-plugins-official anthropics/claude-plugins-official`, `storyblok storyblok/agent-plugin`, `claude-themes …`, `cloudflare …`, and `anthropic-plugin-directory -`.
- [x] **Step 2: Run the tests:** `pwsh -c 'Invoke-Pester tests/SbxKits.Tests.ps1'`. Expected: FAIL (scripts missing).
- [x] **Step 3: Implement the three scripts.** Idempotence for `CLAUDE.md`: rebuild it from `sbx`'s part each time, by keeping `sbx`'s original as `<dst-dir>/.CLAUDE.sbx.md` on the first run. Null-safety: drop `null` values from the user's and overlay's objects before `*`. HTTPS for GitHub: `CLAUDE_CODE_PLUGIN_PREFER_HTTPS=1` in the merged settings' `env` (unless the user sets it) and exported by `install-claude-plugins.sh`, as Claude Code probes `ssh -T git@github.com` itself before an `owner/repo` clone, which git's rewrite doesn't stop (found in Step 6); plus git's `url."https://github.com/".insteadOf` for `git@github.com:` and `ssh://git@github.com/` in `install-claude-plugins.sh`, before any clone, for sources given as SSH URLs. Find `claude` with `command -v claude`, falling back to `/home/agent/.local/bin/claude`.
- [x] **Step 4: Run the tests.** Expected: PASS.
- [x] **Step 5: Write the kit descriptor and Dockerfile.** Dockerfile: `FROM scratch`, `COPY --chmod=0755` the scripts to `/usr/local/lib/claude-user-config/` (the `FROM scratch` overlay pattern is from Docker's `claude-mixin` example). Descriptor: `kind: mixin`, argument `allowBypass` (enum `"true"`, `"false"`), one `lifecycle@1` install hook as `user: agent` that runs the merge then the plugin install, appending everything to `/tmp/claude-user-config.log`, ending `exit 0`. The README lists the mounts a recipe supplies, the argument, and the log path.
- [x] **Step 6: Claude creates a test sandbox** `claude-user-config-check` on an empty folder in the scratchpad, with the kit and the developer's mounts (as in the spike: settings, `CLAUDE.md`, `plugins/known_marketplaces.json` at `/opt/host-claude/…`; `~/.claude/hooks` and the local-plugins folder at their host paths), and checks with `sbx exec`: merged settings (`defaultMode auto`, bypass disabled, `sbx`'s hooks kept), `CLAUDE.md` order, `claude plugin list` shows 4 marketplace and 9 local plugins, the log has no `failed` line except expected ones, and `sbx policy approval ls` has no port-22 requests. Then a deliberate failure: re-create with a fixture overlay enabling `nonexistent@claude-plugins-official`; creation still succeeds and the log shows the failure (Review Focus 4). Remove the sandbox afterwards.
  - **Found (2026-11-27):** `sbx` 0.54.1, Claude Code 2.1.332 in the `claude` kit. The kit builds and validates (`sbx kit validate`); creation takes about 60s, 40s of it the plugin installs. Merged settings: `defaultMode` `auto`, `disableBypassPermissionsMode` `disable`, `sbx`'s four hooks kept, the user's `SessionStart` hook added. `claude plugin list` shows the 4 marketplace plugins (user scope) and the 9 local plugins loaded. The log had no `failed` line. Both files were byte-identical after `sbx stop` and a restart. The overlay enabling `nonexistent@claude-plugins-official` gave `failed plugin nonexistent@claude-plugins-official: … not found in marketplace` in the log, and the sandbox was still created.
  - **Port 22, fixed:** the first sandbox still queued two port-22 approvals to GitHub (4 attempts at creation, 1 more on a later `claude plugin list`). A fake `ssh` on `PATH` showed Claude Code itself runs `ssh -T -o BatchMode=yes -o ConnectTimeout=2 -o StrictHostKeyChecking=yes git@github.com` before an `owner/repo` clone, which git's `insteadOf` can't stop. Claude Code's documented `CLAUDE_CODE_PLUGIN_PREFER_HTTPS=1` skips the probe (code.claude.com env-vars and plugin troubleshooting pages; confirmed with the fake `ssh`), so the kit now sets it (Step 3). Recreated: no port-22 attempts, no approvals. The two earlier requests went when that sandbox was removed; none was allowed.
  - **`CLAUDE.md` timing:** at install time `sbx` hasn't written `CLAUDE.md` yet (the kit's saved `.CLAUDE.sbx.md` is empty). `sbx` writes its guidance afterwards, between its `<!-- sbx:guidance start/end -->` markers at the top, and keeps the kit's text below them, as `agent-context@2` requires ("preserve existing user instructions outside its managed sections"). The order is still `sbx`'s, then the user's heading. The tests' fixture, where `sbx`'s file already exists, covers a re-run.
- [x] **Step 7: The developer runs** `sbx.exe run --name claude-user-config-check` (recreate it for this step if removed) and confirms: auto mode (the model is set later, by the defaults file in Task 4), no `SessionStart` hook error (the hooks mount is at the host path), plugins and local skills present. Then Claude removes it.
  - **Found (2026-11-27):** auto mode, and bypass mode can't be selected (accepted by the developer); the model is Sonnet (Task 4's defaults file sets it); no `SessionStart` hook error; plugins and local skills listed and under `/`. Sandbox removed.

### Task 2: `herdr-status` kit

**Files:**
- Create: `sbx/kits/herdr-status/herdr-status.yaml`, `herdr-status.dockerfile`, `herdr-status.sh`, `merge-herdr-hooks.sh`, `README.md`
- Test: `tests/SbxKits.Tests.ps1` (`Describe 'herdr-status hooks'`)

**Interfaces:**
- Consumes: Task 1's hook merge rule.
- Produces: `/usr/local/lib/herdr-status/herdr-status.sh <state> [<kind>]`, writing `ESC ]7501;state=<state>:app=claude-code[:kind=<kind>] BEL` to the pty of the nearest parent process that has one (Claude), only when the record differs from the last one sent to that pty, and always exiting 0; `merge-herdr-hooks.sh <settings.json>`. (Changed 2026-11-27 from writing to `/dev/tty`, after Steps 1 and 2.)

- [x] **Step 1: Go/no-go spike.** In a throwaway `claude` sandbox run from a herdr pane by the developer, Claude adds (via `sbx exec`, to the sandbox's own settings) a `UserPromptSubmit` hook `printf '\033]7501;state=working\007' > /dev/tty` and a `Stop` hook for `idle`. The developer sends a prompt and reports whether herdr's tab shows the agent working, then idle. **If not:** stop this task, record the result, add "herdr status for sandboxed agents" to the dotfiles `TODO.md` as deferred, and go to Task 3 (decided 2026-11-26: no host-side wrapper).
  - **Found (2026-11-27): go, but not through `/dev/tty`.** Claude Code starts hooks with no controlling terminal, so `> /dev/tty` failed (`cannot create /dev/tty: No such device or address`), and because the hook exited non-zero, Claude Code blocked the prompt. Claude itself is on a pty inside the sandbox (`/dev/pts/0`, owned by `agent`), so a hook script that walks up its parent processes to the first one whose stdin is a pty (Claude, the hook's parent) and writes there works: the developer saw the tab show working, then idle, with no hook error, and herdr's notification on finishing. The one difference from Claude outside a sandbox: herdr's agents list showed the plain terminal icon, not Claude's. The kit's script must always exit 0, so a failure can't block a prompt.
- [x] **Step 2: Find the `app` field and the `kind` for `blocked`:** read herdr's docs and the herdr skill in `claude/.claude/local-plugins/herdr/`; if neither says, try `state=working;app=claude-code` from the spike sandbox and read `hc get` (as in the trial). Record what's found; if unknown, send `state` only.
  - **Found (2026-11-27):**
    - Claude Code 2.1.332 sends OSC 7501 itself, as `ESC ]7501;state=<state>:app=claude-code[:kind=<kind>][:msg=<what it's doing>] BEL` (fields joined by `:`), and `state=clear` on exit; it only does so after the terminal answers its `OSC 7501 ; ?` question at startup. herdr answers it in plain WSL (`]7501;?:states=idle,working,done,blocked,error:kinds=permission,question,auth`), but the answer never reaches a program inside the sandbox (`sbx exec -it` in a herdr terminal: no reply in 10 seconds), so Claude Code in a sandbox stays silent. Claude Code has no setting to skip the question. Output does reach herdr.
    - `app=claude-code` sent from inside the sandbox makes `hc ls` list the terminal's agent as `claude-code` instead of `sbx.exe` (`hc get`: `"status":{"app":"claude-code","state":"working"}`).
    - Claude Code outside a sandbox reports `done` when a turn ends (`hc get` on a native terminal: `{"app":"claude-code","state":"done"}`), not `idle`. `kind` is one of `permission`, `question`, `auth`, sent only with `blocked`.
    - The herdr skill and herdr's docs don't describe the format; it's from Claude Code's own code and herdr-core's built-in help.
- [x] **Step 3: Write the failing tests:**
  - `merge-herdr-hooks.sh` on an `sbx` settings fixture adds, each calling `/usr/local/lib/herdr-status/herdr-status.sh`: `SessionStart` → `idle`; `UserPromptSubmit` → `working`; `PermissionRequest` → `blocked permission`; `PreToolUse` (matcher `AskUserQuestion`) → `blocked question`; `Elicitation` → `blocked question`; `PostToolUse` and `ElicitationResult` → `working`; `Stop` → `done`; `StopFailure` → `error`; `SessionEnd` → `clear`. It keeps `sbx`'s hooks, and running it twice adds nothing.
  - Merged with `claude-user-config`'s merge in either order, both sets of hooks are there (Review Focus 5, without a sandbox).
  - `herdr-status.sh`, run under a pty (`script`), writes the record; doesn't write the same record twice in a row; writes again when it changes; and with no pty, exits 0 and logs it.
  - Run them; expected FAIL.
  - Mapping decided 2026-11-27 (supersedes `Stop` → `idle` and the `Notification` → `blocked` rows): it matches what Claude Code reports outside a sandbox, `SessionStart` lists the terminal as Claude from launch, the three `blocked` events fire as the prompt appears (`Notification` waits about six seconds), and `PostToolUse` and `ElicitationResult` return it to `working` once answered.
- [x] **Step 4: Implement** the two scripts, Dockerfile (`FROM scratch` + `COPY --chmod=0755`) and descriptor (install hook as `agent`). Run the tests; expected PASS.
- [x] **Step 5: Order check (Review Focus 5):** Claude creates two sandboxes with both kits, `--kit` in each order, and checks both hook sets are in each `settings.json`. Remove both.
  - **Found (2026-11-27):** both sandboxes ended with every hook: `sbx`'s, the user's (herdr's own `SessionStart` hook) and all ten status hooks, and no failures in either log. But `sbx` ran `claude-user-config` first in both, whichever order `--kit` named them in, so the reverse order can't be checked in a real sandbox. The Pester test covers both orders.
- [x] **Step 6: The developer** starts a sandbox with both kits from a herdr pane, and confirms herdr lists it with Claude's icon from launch, and the tab shows working, done and blocked, then working again once a prompt is answered (trigger a permission prompt in auto mode, e.g. ask for a command auto mode asks about, and a question with `AskUserQuestion`). Claude removes it.
  - **Found (2026-11-27):** the developer confirmed Claude's icon from launch; working then done; blocked for an `AskUserQuestion` question, then working once answered; and blocked for a permission prompt, then working and done once approved; with no hook errors. In auto mode the first permission test asked for nothing (the agent saw there was nothing to do), so it was run in default mode, creating a file. The sandbox's log showed no failures, and `clear` was the last record sent on exit.
  - **Found (2026-11-27):** removing the sandbox cleared one pending network request, never allowed: `http-intake.logs.us5.datadoghq.com:443`, Claude Code's operational telemetry (its code posts `tengu_…` events there). **Decision (developer, 2026-11-27):** allow it in the `claude-user-config` kit (`network-policy@1`, runtime), rather than set `DISABLE_TELEMETRY=1`, which also turns off feature-flag fetching (synced skills and plugins, the advisor tool, MCP tasks, Code Mode and more, per Claude Code's env-vars docs). Checked with `sbx policy check network --sandbox`: allowed in a sandbox with the kit, by the kit's rule; still denied globally. Claude Code's code names a second Datadog host, `browser-intake-us5-datadoghq.com`, not seen requested; the developer chose to allow it too, as Claude Code's network docs say it uses two Datadog intake hosts (the names come from its code).

### Task 3: Stack kits for the pilot

**Files:**
- Create: `sbx/kits/node/`, `sbx/kits/chrome/`, `sbx/kits/aspire/`, `sbx/kits/storyblok/`, `sbx/kits/context7/` (added 2026-11-27), each with `<kit>.yaml`, a Dockerfile if it installs anything, and `README.md` (what it adds, arguments, network hosts, what the recipe supplies)

**Interfaces:**
- Produces: `node` argument `version` (pattern `^[0-9]+\.[0-9]+\.[0-9]+$`, no default: a project must choose); `storyblok` argument `apiHost`, the Management API host for the space's region (`mapi.storyblok.com` default; one of EU `mapi.storyblok.com`, US `api-us.storyblok.com`, CA `api-ca.storyblok.com`, AP `api-ap.storyblok.com`, CN `app.storyblokchina.cn`; changed 2026-11-27 from a `region` argument, which a kit can't map to a host); `storyblok` reads `STORYBLOK_TOKEN` (the recipe supplies it as a placeholder).

- [x] **Step 1: `node`.** Node.js's official Linux x64 tarball for `version`, in a build stage, copied into the overlay (`/usr/local`). Check in a test sandbox: `node --version` prints `v<version>` as `agent`, and `npm ping` works; add network rules for any host `sbx policy log` shows blocked.
  - **Found (2026-11-27):** `node --version` prints `v22.23.4` as `agent`; `npm ping` and Node's `fetch` reach `registry.npmjs.org` with no new rule (`sbx policy log`: nothing blocked). The tarball's files carry uid 1001, so the build extracts with `--no-same-owner`. `sbx` sets `NODE_USE_ENV_PROXY=1`, so Node 22 prints an "EnvHttpProxyAgent is experimental" warning per process; left as is (the README says so), as Node's `fetch` needs the proxy. `sbx kit validate` needs `--kit-arg version=…` for a kit with a required argument.
- [x] **Step 2: `chrome`.** Google Chrome stable from Google's Debian repository, installed as root by an install hook (its dependencies need `apt`; the trial installed `az` the same way). Check: `google-chrome --version`; `~/.cache` and the workspace owned by `agent` afterwards (the trial's root-owned `~/.azure` mistake). Then, with the Task 1 kit too, check `chrome-devtools-mcp` connects (`claude mcp list` from `sbx exec`).
  - **Found (2026-11-27):**
    - Chrome 158 installs from Google's repository (the sandbox is Debian 13; Google's repository isn't tied to a release) in about a minute; nothing in `/home/agent` is root-owned afterwards (the hook runs with `HOME=/root`). `dl.google.com` is allowed by `sbx`'s default rule (`default-cloud-infrastructure`) as well as the kit's.
    - **Fixed:** every HTTPS page failed with `ERR_CERT_AUTHORITY_INVALID`. `sbx`'s proxy re-signs HTTPS with its CA (`/usr/local/share/ca-certificates/proxy-ca.crt`, "Docker Sandboxes Proxy CA"), and Chrome on Linux doesn't read the system store. The install now writes Chrome's `CACertificates` managed policy from the CAs in that folder.
    - `chrome-devtools-mcp` connects (`claude mcp list`, with `claude-user-config` and `node`), and opens a page in Chrome when driven over MCP directly.
    - Chrome's background traffic queued approval requests each time it started: `accounts.google.com`, `clients2.google.com`, `edgedl.me.gvt1.com`, `connectivitycheck.gstatic.com` (the last only from a bare `google-chrome`, not through Puppeteer). The `ComponentUpdatesEnabled: false` policy stops `edgedl.me.gvt1.com`; `BrowserSignin: 0` didn't stop `accounts.google.com`. **Decision (developer, 2026-11-27):** deny `accounts.google.com` and `clients2.google.com` in the kit (runtime), so they fail without an approval request; the cost is that a sandbox with the kit can't reach them. Checked: denied by the kit's rule, no approval requests. All the requests during testing were dismissed, none allowed.
    - `claude mcp list` also tried `mcp.context7.com` (the developer's `context7` plugin, an HTTP MCP server with no key), which no rule allows. The developer wants it fixed rather than turned off (below).
- [x] **Step 3: `aspire`.** Install the Aspire CLI by its documented Linux method (check aspire.dev's docs for the current one and the version matching the pilot's `aspire.config.json`, `13.6.4`); network rules from `sbx policy log`. Check: `aspire --version` as `agent`.
  - **Found (2026-11-27):**
    - Aspire's install script (`https://aspire.dev/install.sh --version <v> --install-path <dir> --skip-path`) runs in a build stage and checks the download's SHA-512 sum. The release puts files beside the CLI, so it goes in `/usr/local/lib/aspire` (root-owned) with a link in `/usr/local/bin`. `aspire --version` prints `13.6.4+c893527…` as `agent`.
    - **Fixed:** the CLI crashed without ICU, which the sandbox lacks; an install hook (as root) installs the newest `libicu` package (`libicu76`). The script's `.aspire-install.json` marker made the CLI use the folder above its binary as its home and fail to write logs there; the build drops it, so the CLI uses `~/.aspire`.
    - **Decisions (developer, 2026-11-27):** (1) the kit turns the CLI's telemetry off (`ENV ASPIRE_CLI_TELEMETRY_OPTOUT=true`), as it goes to Application Insights and probes `169.254.169.254`; rejected: allowing the Application Insights host. (2) The kit allows NuGet's certificate revocation hosts (`s.symcb.com`, `s.symcd.com`, `ts-ocsp.ws.symantec.com`, `ts-crl.ws.symantec.com`, and `www.microsoft.com` bounded to `GET`/`HEAD` on `/pkiops/**`, `/pki/**`); rejected: `NUGET_CERT_REVOCATION_MODE=offline`, which Microsoft advises against. (3) The kit allows Microsoft's public `dotnet9` feed on `pkgs.dev.azure.com`, bounded to `GET`/`HEAD` on the `dnceng` public project's paths (by name and by ID, `9ee6d478-…`, which the feed's index uses), with `network-policy@2`; rejected: the whole host (it also serves private feeds), or waiting for the pilot.
    - With the kit, a request to another path on `pkgs.dev.azure.com` (such as a private feed) is refused with `403`, not queued for approval. It doesn't affect the pilot, whose `npm i` stays on the host.
    - Checked with `node` and `claude-user-config`: `aspire new aspire-ts-empty` creates a TypeScript AppHost, and `aspire run` starts it and its dashboard; `sbx policy log` shows nothing blocked and there were no approval requests. `aspire new` took the newest template (SDK 17.0.0), so the CLI warned it differs from 13.6.4; the README says to match `version` to the project's `aspire.config.json`. The dev certificate is only partly trusted on Linux (`PartiallyFailedToTrustTheCertificate`).
- [x] **Step 4: `storyblok`.** Network rules for the region's Management API host and `mcp.storyblok.com`, and an install hook (as `agent`) that registers a user-scope MCP server `storyblok-token` (`--transport http`, `https://mcp.storyblok.com/mcp`, header `Authorization: Bearer ${STORYBLOK_TOKEN}`). **Unverified:** whether Claude Code expands `${VAR}` in user-scope (`~/.claude.json`) headers as it does in `.mcp.json`; check its MCP docs. If not, the hook writes the placeholder's value (not secret) from the hook's `env`.
  - **Found (2026-11-27):**
    - **Verified:** Claude Code expands `${VAR}` in a user-scope server's headers. Its MCP docs say so for local- and user-scope entries in `~/.claude.json`, except for names it treats as credentials (Claude Code's and cloud providers' own, `NPM_TOKEN`, `HTTPS_PROXY` and similar), which read as empty. Checked in a sandbox with a local probe server and a dummy value: set, the server received `Bearer sbx-cs-`; unset, it received the literal `${STORY…` text and `claude mcp list` warned `Missing environment variables`. So the hook stores the header with the variable's name, and no fallback is needed.
    - **Deviation:** the argument is `apiHost` (an `enum` of the five regional hosts, default `mapi.storyblok.com`), not `region`. A kit argument can only be substituted into a rule as text (`${{ kit.args.<name> }}`), and the regional hosts don't share a pattern, so a `region` value can't become its host.
    - The hook runs `claude mcp add --scope user` (removing the server first, so a second run works). `sbx policy check` allows `mapi.storyblok.com` and `mcp.storyblok.com` and denies `api-us.storyblok.com`. Nothing else was blocked except `mcp.context7.com` (Step 4b), whose approval request was dismissed.
    - **Changed in Task 4 Step 1 (2026-11-28):** the kit also declares the token as `credential@1` (service `storyblok`), so `sbx`'s proxy sets the header; the MCP header stays, so Claude Code doesn't fall back to OAuth.
    - Storyblok's MCP server answers the handshake (`initialize`) with `200` without a valid token, so `claude mcp list` shows `storyblok-token` connected either way; only a tool call shows the token works (Task 7 Step 2's check).
- [x] **Step 4b: `context7`** (added 2026-11-27, after Step 4). The developer's `context7` plugin is an HTTP MCP server (`https://mcp.context7.com/mcp`) that answers `401` without credentials; it takes OAuth (`clerk.context7.com`) or an API key in a header (`Context7-API-Key` or `Authorization: Bearer`). **Decision (developer, 2026-11-27): option 1**, the Storyblok pattern: an API key the developer creates, held as an `sbx` secret so only a placeholder enters the VM; the kit allows `mcp.context7.com`, registers a user-scope MCP server sending the key, and turns the plugin's own (unauthenticated) server off in the sandbox. Rejected: OAuth in each sandbox (a real token in the VM, a sign-in per sandbox, and the OAuth callback may not reach the sandbox); a machine-wide `sbx` rule or a rule in `claude-user-config` (outside the dotfiles, or ties a generic kit to one plugin). Built on whatever Step 4 settles about `${VAR}` in headers. The developer creates the key and stores it (1Password, `sbx` secret).
  - **Found (2026-11-27):**
    - The plugin is only its MCP server (`https://mcp.context7.com/mcp?client=claude-code-plugin`, no skills or commands), and nothing in the developer's settings names its tools.
    - **How the plugin's server is turned off:** the kit registers its user-scope `context7` server at the plugin's exact URL. Claude Code's MCP docs ("Scope hierarchy and precedence") match plugin servers by endpoint and rank user scope above plugins, so it connects only the kit's. Checked with `claude-user-config` (plugin installed and enabled): `claude mcp list` shows `context7` and no `plugin:context7:context7`. No settings change or overlay needed. The tools' names change to `mcp__context7__…`. If the plugin's URL changes, both load and the plugin's fails to connect (the README says so).
    - Header `Authorization: Bearer ${CONTEXT7_API_KEY}` (Context7's documented form), stored with the variable's name, as for `storyblok`; with an `Authorization` header set, Claude Code doesn't fall back to OAuth. Context7 answers the handshake `401` with no header and `200` with any `Bearer` value, so "Connected" doesn't show the key works; a tool call does.
    - No approval requests and nothing blocked.
    - **Changed in Task 4 Step 1 (2026-11-28):** the kit also declares the key as `credential@1` (service `context7`), so `sbx`'s proxy sets the header.
- [x] **Step 5: Claude removes every test sandbox** from this task and checks `sbx ls` and `sbx policy ls --wide` show none of them.
  - **Found (2026-11-27):** `sbx ls`: no sandboxes; `sbx policy ls --wide`: no rule names a test sandbox. No approval requests pending.

### Task 4: Recipes and the pilot's recipe

**Files:**
- Create: `sbx/recipes/README.md` (how to make a project's recipe: where it lives, the defaults file, secrets and their bindings, git file mode on WSL folders, ports, refreshing, a write session)
- Create: `sbx/recipes/user-defaults.sbxenv.yaml` (example for `C:\Users\<user>\.sbxenv.yaml`: the `claude-user-config`, `herdr-status` and `context7` kits, their read-only mounts, the Context7 secret, the `claude` kit's `model` argument; `context7` added 2026-11-27, as the developer's plugin is enabled everywhere)
- Create: `sbx/recipes/nextjs-storyblok.sbxenv.yaml` (example project recipe)
- Create, outside the repo: the developer's `C:\Users\<user>\.sbxenv.yaml` and `breckon`'s recipe (location below)

**Interfaces:**
- Consumes: every kit's arguments and mount contract (Tasks 1 to 3).

- [x] **Step 1: Check how files combine** (verified from `sbx env run --help`, 0.54.1: with no PATH, `~/.sbxenv.yaml` supplies defaults, and the current folder's `sbxenv.yaml` applies over it; explicit PATHs skip the defaults; lists such as `kits` and `additionalWorkspaces` concatenate). Unverified: whether kit `source` paths in the Windows-home defaults file can be absolute `\\wsl.localhost\…` paths. Claude tests it with `sbx env plan` before writing the examples; if not, the defaults file lives beside the recipes and is passed explicitly (`sbx.exe env run <defaults> .`).
  - **Found (2026-11-28):**
    - **Verified:** an absolute `\\wsl.localhost\…` kit `source` works in an env file (`sbx env plan` lists the kit), so the fallback isn't needed. The defaults file's own merge is checked in Step 4, when it exists. Docker's env-file docs add: `~/.sbxenv.yaml` can't set `name`, and its `workspace` may only be `${{ env.projectDir }}` (or below it), so the defaults file sets no workspace; the recipe sets it.
    - **Found, changes the design:** an env file's `secrets` entry takes only a service name and a source (`value`, `ref` or `command`, plus `refresh`); `sbx env plan` rejects a `hosts` field. The hosts, the variable and the header format come from a kit's `credential@1` capability (service, `apiKey.name`, `proxyManaged`, `inject` rules per host), and the env file's `bindings` approves the hosts for that service (saved in `sbx`'s global `credentials.yaml`). Checked with a throwaway kit and a dummy value against `postman-echo.com`: without a binding, nothing was injected (`sbx` says so); with one, the proxy set `Authorization: Bearer <value>` whatever the client sent (nothing, or `Bearer`/bare with the variable), and the variable in the sandbox held only `proxy-managed`. So the trial's chosen `sbx-cs-…` placeholders can't be written in a recipe.
    - **Decision (developer, 2026-11-28):** the `storyblok` and `context7` kits declare their credentials (`credential@1`: services `storyblok` and `context7`, variables `STORYBLOK_TOKEN` and `CONTEXT7_API_KEY`, `proxyManaged`; the Management API gets the bare token, the MCP servers `Bearer <token>`), and a recipe supplies `secrets.<service>` (`ref`, `refresh: 1h`) and `bindings.<service>.apiKey.domains`. Supersedes the plan's chosen placeholders in `env`. Rejected: the trial's custom secrets, run by a `postCreate` host command (approval on every run, a restart, steps split between recipe and CLI). Retested with dummy values from an env file: both variables hold `proxy-managed`, both servers register, no approval requests; the real tokens are checked in Task 7.
- [x] **Step 2: Write the two examples and the README.**
  - **Found (2026-11-28), each checked by creating a scratch sandbox from an env file and removing it:**
    - The `claude` kit's arguments go in a `kits` entry with `source: docker.io/sbx/claude`: they merge into the agent's own kit (`model: opus` reached `~/.claude/settings.json`). A bare `source: claude` is refused as not a kit reference.
    - `additionalWorkspaces` takes single files as well as folders (`target` plus `readOnly: true`). For a path that doesn't exist, `sbx env plan` offers to create it (`+`), so the defaults list only files that exist.
    - **Fixed:** the trial's git file-mode entries (`GIT_CONFIG_COUNT=2`, slot 1) broke git in a sandbox made from an env file (`missing config key GIT_CONFIG_KEY_0`). `sbx` merges its own entry (`include.path=/home/agent/.gitconfig_ignore_scope`) into an env file's git config, putting it at slot 0 and moving the file's entries up. With `GIT_CONFIG_COUNT=1` and `core.fileMode=false` in slot 0, the sandbox ends with `sbx`'s include at 0 and ours at 1, and a repo's own `core.fileMode=true` reads as `false`.
- [x] **Step 3: The developer creates** the 1Password API Credential `BRK storyblok pat readonly` in `Employee` (planned as `breckon storyblok read`; named by the developer): a Storyblok personal access token, read-only, limited to breckon's space, with the features the MCP server needs for reading, expiring in a month. Also a Context7 API key (from Context7's dashboard), stored as a 1Password API Credential the developer names (in `Employee`, *provisional*). Claude doesn't see either.
  - **Done (2026-11-29):** the developer named the items `[BRK] storyblok pat readonly` and `context7 api`, both in `Employee`.
  - **Found:** 1Password's secret reference syntax allows only letters, digits, `-`, `_`, `.` and spaces; any other part must be given by its ID ([docs](https://www.1password.dev/cli/secret-reference-syntax)). `[BRK]` has brackets, so `op://Employee/[BRK] storyblok pat readonly/credential` is expected to fail. `sbx env plan` doesn't resolve references, so it doesn't show this. **Resolved (developer, 2026-11-29):** the developer renamed it `BRK storyblok pat readonly`.
- [x] **Step 4: Claude writes the developer's defaults file and `breckon`'s recipe.** The defaults file holds the user-level kits, the Context7 secret (its 1Password reference, `refresh: 1h`) and its binding (`mcp.context7.com`). Recipe location: `~/projects/brk/sbx/breckon/sbxenv.yaml` (outside the project folder and every mount; *provisional*). Contents: name `breckon-ro`, workspace the project, kits `node` (`22.23.4`), `chrome`, `aspire` (`13.6.4`), `storyblok` (`apiHost` left at its default, `mapi.storyblok.com`), the Storyblok secret (`ref: op://Employee/BRK storyblok pat readonly/credential`, `refresh: 1h`) and its binding (`mapi.storyblok.com`, `mcp.storyblok.com`), the git file-mode `env` entries (`GIT_CONFIG_COUNT=1`, `GIT_CONFIG_KEY_0=core.fileMode`, `GIT_CONFIG_VALUE_0=false`; changed 2026-11-28 from the trial's slot-1 form, see Step 2), and port `3000`. Check with `sbx env plan` (no apply).
  - **Done (2026-11-29):** both files written from the examples, with the developer's item names (`op://Employee/context7 api/credential`, `op://Employee/BRK storyblok pat readonly/credential`). `sbx env plan`, run from the recipe's folder with no path, lists both files and merges them: the four user kits then the four project kits, the six mounts (each "needs your approval", asked once at apply), the git entries, both secrets and bindings, and port 3000. Nothing applied. The references themselves are first resolved when the sandbox is created (Task 7).
- [x] **Step 5: Claude records** the defaults file and the recipe under **Changes on this machine**.

### Task 5: Review the developer's `~/.claude` for sandbox use

**Files:**
- Create (only if the review needs them): `claude/.claude/settings.sandbox.json`, `claude/.claude/CLAUDE.sandbox.md`, and their entries in `dotfiles.json`
- Modify (only as the developer decides): `claude/.claude/settings.json`, `claude/.claude/CLAUDE.md`

- [x] **Step 1: Claude writes a table** (in this plan, under **Config review**) of every top-level setting in `~/.claude/settings.json` and every section of `~/.claude/CLAUDE.md`, each marked fine everywhere, to rework, or host-only, with the spike's evidence and a suggested change. Known rows: `chrome-devtools-mcp` (fixed by the `chrome` kit, from Task 3), `context7` (fixed by the `context7` kit, from Task 3, once the recipe supplies `CONTEXT7_API_KEY`), the `storyblok` plugin's OAuth server (turn off in sandboxes), the host-specific `CLAUDE.md` rules.
- [x] **Step 2: The developer decides each row.** Claude makes the agreed changes, runs `pwsh ./sync.ps1 -NoPull` if `dotfiles.json` changed, and checks the new files reach `~/.claude`.
  - **Done (2026-11-29):** the developer decided the three rework rows (see **Config review**); every other row needs no change. Claude added `claude/.claude/CLAUDE.sandbox.md` (both decided rules), its `dotfiles.json` entry and a `.gitignore` allowlist line, ran `pwsh ./sync.ps1 -NoPull -NoPrompt` (1 written; it reported the developer's unsynced edits to the live `CLAUDE.md` and left them alone), checked the file reached `~/.claude` unchanged, and added its read-only mount to the example and the developer's defaults file. No `settings.sandbox.json`: nothing needs it yet.

### Task 6: The trial's unverified details

**Files:**
- Modify: this plan (**Unverified details**), and the trial plan's Result where an answer corrects it

- [x] **Step 1:** `sbx rm` and a value cached by `--refresh`: search `sbx`'s docs and release notes; record the answer or "not verifiable from outside".
  - **Found (2026-11-29): not verifiable from outside.** Neither the docs nor the release notes (through 0.54.1) say whether a cached value is dropped on `sbx secret rm`, `sbx rm`, `sbx env rm` or a daemon restart. What is stated: resolved service secrets are cached for 55 minutes by default (`--refresh`/`refresh` changes it; `on-demand` resolves on every use), and `sbx env rm` removes every credential at the sandbox's scope; the trial saw `sbx rm` remove a scoped secret. For a sandbox-scoped secret it's moot: once the sandbox is gone nothing can send a request that uses the value. **Corrected:** the recipes README said that without `refresh` `sbx` asks 1Password on every request, which is true of custom secrets (the trial) but not of service secrets; the README and both kit READMEs now give the 55-minute default, and the recipes keep `refresh: 1h`.
- [ ] **Step 2:** 1Password's approval lifetimes: read 1Password's docs on CLI app integration; then the developer notes the times of prompts over a day's sandbox use, and Claude compares.
  - **Docs (2026-11-29):** the 1Password CLI's app integration authorizes per terminal session (on Windows, per sub-shell), expiring after 10 minutes of inactivity, at 12 hours, or when 1Password locks ([CLI](https://www.1password.dev/cli/app-integration-security)); the SDK's authorizes per process, expiring after 10 minutes of inactivity or when 1Password locks ([SDK](https://www.1password.dev/sdks/desktop-app-integrations)). `sbx` picks its backend (`sdk` or `cli`) automatically. **Expected:** with `refresh: 1h`, each refresh comes more than 10 minutes after the last vault access, so about one prompt per hour of use (fewer if 1Password locks first and is unlocked for something else). Both secrets refresh on their own timers, so there may be two. The developer's timings come from the pilot (Task 7).
- [x] **Step 3:** The Storyblok CLI and an environment variable for its token: its docs; if one exists, note in the `storyblok` kit's README how a sandbox would use it (the proxy sets headers only, so a CLI that sends its token in a header works).
  - **Found (2026-11-29):** the docs mention only `storyblok login --token <token> --region <region>`, which stores the token in `~/.storyblok/credentials.json` ([docs](https://www.storyblok.com/docs/tooling/cli/login)). But the CLI's code (4.24.0, `breckon`'s dev dependency, used by `schema:validate`, `schema:diff` and `schema:push`) takes its login from `STORYBLOK_LOGIN`, `STORYBLOK_TOKEN` and `STORYBLOK_REGION` when all three are set, ahead of that file, and sends a personal access token as the bare `Authorization` header (through `@storyblok/management-api-client`), the format the kit's proxy sets on `apiHost`. Its code also names `api.storyblok.com` and `app.storyblok.com`, which the kit doesn't allow. The `storyblok` kit's README now says this; untested in a sandbox.
  - **Decision (developer, 2026-11-29):** sandboxes support the CLI. The `storyblok` kit's credential variable is renamed `STORYBLOK_TOKEN` (was `STORYBLOK_PERSONAL_ACCESS_TOKEN`), the name the CLI reads, so one stand-in serves the MCP server and the CLI; the recipe sets `STORYBLOK_REGION` (`eu`) and `STORYBLOK_LOGIN` (`sandbox`) in `env`. Rejected: a second, literal stand-in in the recipe; deferring. Checked in a scratch sandbox `cli-var-check` with a dummy value: `STORYBLOK_TOKEN` starts `proxy-m`, the old name is unset, `storyblok-token` is registered with `Bearer ${STORYBLOK_TOKEN}`, and the Management API answers `401` to the dummy value through the proxy. Task 7 runs `npm run schema:diff`.
- [x] **Step 4:** The trial's `context7` server: check whether it's one of the developer's claude.ai connectors (the developer looks in claude.ai's connector settings).
  - **Found (developer, 2026-11-29):** yes, Context7 is a plugin added by the developer's organisation in claude.ai, so a sandbox signed in to that account gets it through claude.ai's MCP proxy, besides the `context7` kit's server. Task 7 notes which Context7 servers the sandbox lists, and whether one needs turning off.
- [x] **Step 5:** `http-intake.logs.us5.datadoghq.com`: Claude Code's docs on telemetry and the variables that turn it off; the developer decides allow, block (as now) or turn off, and the decision goes in the config kit README or the overlay.
  - **Done in Task 2 Step 6 (2026-11-27):** the developer chose to allow it (and `browser-intake-us5-datadoghq.com`) in the `claude-user-config` kit, rather than set `DISABLE_TELEMETRY=1`; the kit's README records why.

### Task 7: Pilot on `breckon`

**Files:** none in the repo (the pilot's results go in this plan's **Result**).

- [ ] **Step 1: The developer** opens a herdr pane in `breckon`'s recipe folder and runs `sbx.exe env run`, approving the plan once.
- [ ] **Step 2: The developer checks, and tells Claude:** auto mode, Opus, plugins and skills, herdr status, and that the agent can run `npm run lint`, `npm run type-check`, `npm test`, `npm run test:a11y`, start Aspire per `breckon`'s `AGENTS.md`, list stories through the `storyblok-token` MCP server, and run `npm run schema:diff` (the Storyblok CLI, read-only; added 2026-11-29); and which Context7 servers `/mcp` lists (the kit's, and the organisation's through claude.ai). `npm i` stays on the host (needs the feed token); `node_modules` from the host is used as is.
- [ ] **Step 3: Claude checks from outside:** `sbx policy approval ls` (report and dismiss, unless the developer allows a host), and the first 7 characters of `STORYBLOK_TOKEN` and `CONTEXT7_API_KEY` inside (`proxy-m`).
- [ ] **Step 4: Record what failed or was slow,** and fix within the kits where it's theirs; anything else becomes a deferred item.

### Task 8: Result and review

**Files:**
- Modify: this plan (**Result**), `docs/superpowers/plans/2026-11-25-credentials-trial.md` (Addenda: mark items 1, 2, 3 and 6 as done here, with a link), the spec's **Status**, `README.md` and `AGENTS.md` (a line each on `sbx/`)

- [ ] **Step 1: Write the Result:** what works, the tested `sbx` version and kit digest, the per-project steps, what's deferred.
- [ ] **Step 2: List everything deferred** during the plan, for the developer to decide on.
- [ ] **Step 3: Fresh review:** a subagent that hasn't seen the conversation reviews `sbx/`, the tests and this plan, briefed with the Global Constraints. Claude checks each finding and reports those that hold.
- [ ] **Step 4: Ask the developer** which test sandboxes, rules and items to keep; Claude removes the local ones they agree to.

## Already present

Checked 2026-11-27 (Task 0), from a WSL shell:

- **`sbx.exe` isn't on WSL's `PATH`** in this session, so it's called by its full path, `/mnt/c/Users/<user>/AppData/Local/DockerSandboxes/bin/sbx.exe`, as in the trial. The steps below write `sbx.exe` for short.
- `sbx version`: v0.54.1 (`3df896d5784200e8dfe6dca28ebd7102fe064169`).
- `sbx ls`: no sandboxes.
- `sbx secret ls`: only the global `anthropic` service secret (OAuth configured).
- `sbx settings get`: `kit.allowLocalKits` `true`; `kit.allowedSources` `["docker.io/","dhi.io/"]`; `skills.defaultMode` `readonly`; `env.rememberHostCommands` `false`.
- `C:\Users\<user>\.sbxenv.yaml`: doesn't exist.
- `~/.claude/skills`: only `synced`. `~/.claude/hooks`: only `herdr-agent-state.sh`.
- On WSL, for comparison: `node` v26.13.1; `aspire` 13.6.5 (the pilot's `aspire.config.json` names SDK `13.6.4`).

## Changes on this machine

| Change | By | Undo |
|---|---|---|
| Sandbox `sbx-capture` (plain `claude`, empty scratch folder), to copy `sbx`'s generated `settings.json` for the test fixtures (2026-11-27) | Claude | removed the same day |
| Sandbox `claude-user-config-check` (Task 1 Steps 6 and 7), created four times | Claude | removed 2026-11-27 |
| Sandbox `herdr-spike` (plain `claude`, empty scratch folder), with status hooks added to its own `settings.json` (Task 2 Steps 1 and 2) | Claude | removed 2026-11-27 |
| Four short herdr terminals (`osc-ctl`, `osc-sbx`, `osc-sbx2`, `osc-app`) for the OSC 7501 probe (Task 2 Step 2) | Claude | closed and removed 2026-11-27 |
| Sandboxes `herdr-order-a` and `herdr-order-b` (both kits, `--kit` in each order; Task 2 Step 5) | Claude | removed 2026-11-27 |
| Sandbox `herdr-status-check` (both kits; Task 2 Step 6) | Claude | removed 2026-11-27 |
| Sandbox `claude-user-config-check` again, twice, to check the kit's network rule (`sbx policy check network --sandbox`) | Claude | removed 2026-11-27 |
| Sandbox `node-check` (`node` kit, Task 3 Step 1), created twice | Claude | removed 2026-11-27 |
| Sandbox `chrome-check` (Task 3 Step 2), created three times; the second with `claude-user-config`, `node` and `chrome`, and two Chrome policy files added by hand to try them. Network approval requests from Chrome's background traffic and from `claude mcp list` (context7) were all dismissed, none allowed | Claude | removed 2026-11-27 |
| Sandbox `aspire-check` (`node` and `aspire`, Task 3 Step 3), created seven times; a test AppHost in its `/tmp`. Network approval requests (Aspire's telemetry, `169.254.169.254`, NuGet's search and revocation hosts, `pkgs.dev.azure.com`) all dismissed, none allowed | Claude | removed 2026-11-27 |
| Sandbox `storyblok-check` (`claude-user-config`, `node` and `storyblok`, Task 3 Step 4), with a temporary `expand-probe` MCP server and a local probe server on `127.0.0.1:8765` (dummy value, no token). The approval request for `mcp.context7.com` was dismissed | Claude | removed 2026-11-27 |
| Sandbox `context7-check` (`claude-user-config` and `context7`, Task 3 Step 4b); a dummy key value only | Claude | removed 2026-11-27 |
| Sandbox `probe-env` from a scratch env file with a throwaway kit (`probe-cred`), a sandbox-scoped secret with a dummy value, and a binding for `probe-cred` on `postman-echo.com` in `sbx`'s `credentials.yaml` (Task 4 Step 1) | Claude | removed 2026-11-28 with `sbx env rm --prune-bindings` (sandbox, secret and binding) |
| Sandbox `cred-check` from a scratch env file with the `storyblok` and `context7` kits, sandbox-scoped secrets with dummy values, and bindings for `storyblok` and `context7` in `sbx`'s `credentials.yaml` (Task 4 Step 1 retest) | Claude | removed 2026-11-28 with `sbx env rm --prune-bindings` |
| Sandboxes `model-spike` (the `claude` kit's `model` argument and a read-only mount of the host's `settings.json`) and `git-env-spike` (created three times, for the git file-mode entries), from scratch env files (Task 4 Step 2) | Claude | removed 2026-11-28 (`sbx env rm`) |
| `C:\Users\chrism\.sbxenv.yaml` (the developer's defaults) and `~/projects/brk/sbx/breckon/sbxenv.yaml` (breckon's recipe, and its new folders `sbx/breckon/`), written from the examples (Task 4 Step 4) | Claude | in place; undo by deleting them |
| `~/.claude/CLAUDE.sandbox.md`, written by `pwsh ./sync.ps1 -NoPull -NoPrompt`; its mount added to `C:\Users\chrism\.sbxenv.yaml` (Task 5 Step 2) | Claude | in place; undo by deleting the file and the mount |
| Sandbox `cli-var-check` (the renamed `storyblok` kit, dummy secrets and their bindings), from a scratch env file (Task 6 Step 3) | Claude | removed 2026-11-29 (`sbx env rm --prune-bindings`) |

## Config review

(Task 5 Step 1, 2026-11-29.) Verdicts: **fine** (works the same in a sandbox), **rework** (works, but something should change), **host-only** (shouldn't apply in a sandbox). Evidence is from Task 1 Steps 6 and 7 and Task 2 Step 6 unless noted; "Task 7" means it's confirmed in the pilot.

**`~/.claude/settings.json`**

| Setting | In a sandbox | Verdict | Suggested change |
|---|---|---|---|
| `respectGitignore: false` | Applies as on the host | fine | none |
| `env.CLAUDE_CODE_PLUGIN_DIRS` | Names the local-plugins folder by host path; the recipe mounts it there, read-only, and the 9 local plugins loaded | fine | none |
| `permissions.defaultMode: auto` | Honoured; bypass mode can't be selected (the kit turns it off) | fine | none |
| `permissions.deny` | Names host files (`~/.secrets`, SSH keys, `.credentials.json`, …); none exist in the sandbox, where `~` is `/home/agent`. Kept as defence in depth | fine | none |
| `statusLine` | Replaces `sbx`'s; needs `jq` and `git`, both in the sandbox | fine | none; Task 7 |
| `hooks.SessionStart` (herdr's own hook; machine-local, not in the repo) | Runs through the hooks mount, and exits at once unless `HERDR_ENV=1`; no hook errors seen | fine | none |
| `enabledPlugins`: `superpowers`, `dracula` | Installed at creation | fine | none |
| `enabledPlugins`: `chrome-devtools-mcp` | Fixed by the `chrome` kit (Task 3) | fine | none |
| `enabledPlugins`: `context7` | Fixed by the `context7` kit: its user-scope server, same URL, replaces the plugin's (Task 3 Step 4b) | fine | none; key checked in Task 7 |
| `extraKnownMarketplaces` (`storyblok`, `claude-themes`, `cloudflare`) | Added at creation | fine | none |
| `feedbackDrafts`, `awaySummaryEnabled`, `askUserQuestionTimeout`, `pluginConfigs`, `theme` | Apply as on the host (`theme` needs `dracula`, installed) | fine | none |

**Project settings (`breckon`'s `.claude/settings.json`)**

| Setting | In a sandbox | Verdict | Suggested change |
|---|---|---|---|
| `enabledPlugins`: `storyblok@storyblok` | Its MCP server is `https://mcp.storyblok.com/mcp` (the plugin's `.mcp.json`, 0.1.1), the same URL as the `storyblok` kit's `storyblok-token`, so Claude Code's same-endpoint rule should drop the plugin's OAuth server in favour of the user-scope one, as for `context7`. Unverified for a plugin enabled in project settings | fine (expected) | **Decided (developer, 2026-11-29):** no overlay; Task 7 confirms there's one Storyblok server and no OAuth prompt. If not, turn the plugin off in `settings.sandbox.json` |

**`~/.claude/CLAUDE.md`**

| Section | In a sandbox | Verdict | Suggested change |
|---|---|---|---|
| Defaults I can override: Git, processes | Apply unchanged | fine | none |
| Steps I run myself: admin rights and `sudo` | Inside a sandbox, `sudo` changes only the throwaway VM, which recreating it undoes; the rule makes the agent hand such steps to the developer anyway | rework | **Decided (developer, 2026-11-29):** allowed, in `CLAUDE.sandbox.md`; anything reaching the host or a live system stays the developer's |
| Steps I run myself: cloud accounts, dashboards, destructive steps | Apply unchanged; tokens are read-only and proxied anyway | fine | none |
| Steps I run myself: a command longer than one line | The scratch folder is inside the sandbox: the developer can run a script there with `!` in the session, but not from the host | rework (minor) | **Decided (developer, 2026-11-29):** in `CLAUDE.sandbox.md`: a step for the host (1Password, `sbx`, a dashboard) is described in words, or its script goes in the workspace for the developer to run on the host, and is deleted afterwards |
| Databases, Dependencies | Apply unchanged | fine | none |
| Scope and follow-ups; Decisions and names; Writing code; Verifying; Communicating | Apply unchanged (checking in the real app relies on the `chrome` kit and published ports) | fine | none |
| Secrets and subagents | Apply unchanged; in a sandbox, credential variables hold stand-ins anyway | fine | none |
| (missing) where the agent is | Nothing tells the agent it's in a sandbox, beyond `sbx`'s own guidance at the top of `CLAUDE.md` (network policy, approvals) | fine | none needed; `sbx`'s guidance covers it |

## Unverified details

(Task 6, 2026-11-29; details under each step.)

| # | Question | Answer |
|---|---|---|
| 1 | Does `sbx rm` drop a value cached by `--refresh`? | Not verifiable from outside; moot for sandbox-scoped secrets. Service secrets cache for 55 minutes by default |
| 2 | How long do 1Password's approvals last? | Docs: 10 minutes of inactivity (CLI: also 12 hours; per terminal session, or per process for the SDK), or until 1Password locks. Expected about one prompt per hour of use; the developer's timings come from Task 7 |
| 3 | Does the Storyblok CLI take its token from a variable? | Yes, in its code though not its docs: `STORYBLOK_LOGIN`, `STORYBLOK_TOKEN` and `STORYBLOK_REGION`, all three. The kit's variable is now `STORYBLOK_TOKEN` |
| 4 | Where did the trial's `context7` server come from? | A Context7 plugin added by the developer's organisation in claude.ai |
| 5 | What were the Datadog requests? | Claude Code's operational telemetry; allowed by the config kit (Task 2) |

## Result

(Task 8.)

## Addenda

Work raised during the plan and deferred, with the decision on each.

- **Document how the `herdr-status` hooks work** (raised 2026-11-27, Task 2; deferred by the developer): a write-up to fix them from if Claude Code, herdr or `sbx` changes. It should cover:
  - the OSC 7501 record format and where it came from (Claude Code's own code and herdr-core's built-in help, as neither documents it);
  - why Claude Code's own herdr support stays off in a sandbox (the unanswered `OSC 7501 ; ?` question);
  - why the hook writes to Claude's pty through its parent processes, rather than `/dev/tty` (unavailable to hooks) or the `terminalSequence` hook output (its allowlist rejects OSC 7501);
  - the assumptions each step rests on, what breaks if one changes, and how to check (the kit's log, `hc get <terminal>`, the probe used in Step 2).
- **Report to Docker: `sbx` drops terminal replies** (raised 2026-11-27, Task 2; deferred by the developer; reporting it is the developer's step). A summary to report:
  - **What happens:** a program inside a sandbox, attached with `sbx run` or `sbx exec -it`, gets no reply when it queries the terminal. Output escape codes reach the host terminal, but the terminal's answer never comes back into the sandbox.
  - **Repro (`sbx` 0.54.1, Windows, called from WSL, in herdr):** inside `sbx exec -it <sandbox> bash`, run `printf '\033]7501;?\007'; read -r -s -t 10 -d $'\a' r; printf '%q\n' "$r"`. Outside a sandbox, in the same terminal, it prints `$'\E]7501;?:states=idle,working,done,blocked,error:kinds=permission,question,auth'`. Inside, it prints `''` after 10 seconds, and nothing arrives late.
  - **Effect:** programs that detect terminal features by asking switch them off. Claude Code asks `OSC 7501 ; ?` at startup to decide whether to report its status to the terminal, so herdr can't show the status of a sandboxed Claude Code. Its other queries (XTVERSION, `CSI ? u`, DECRPM) are likely affected too (not tested).
  - **Asked for:** forward the host terminal's replies to the sandboxed program's input, as SSH and tmux do.
  - **Once fixed:** Claude Code reports its own status, and the `herdr-status` kit can be retired.
- **Report to Anthropic: allow OSC 7501 in a hook's `terminalSequence`** (raised 2026-11-27, Task 2; deferred by the developer; reporting it is the developer's step). A summary to report:
  - **What happens:** a hook's `terminalSequence` output only accepts OSC 0/1/2/9/99/777 and BEL, and ignores the whole field otherwise. OSC 7501, the program-status code Claude Code itself sends to terminals such as herdr, is rejected.
  - **Why it matters:** where Claude Code doesn't send OSC 7501 itself (a terminal that can't answer its `OSC 7501 ; ?` question, such as one attached through Docker Sandboxes), a hook can't send it either. Hooks have no `/dev/tty`, so the only way left is to find Claude's pty through `/proc` and write to it outside Claude Code's output path.
  - **Asked for:** allow `OSC 7501` (status records only) in `terminalSequence`.
  - **Once allowed:** the `herdr-status` script returns its record as `terminalSequence` and drops the `/proc` walk.
- **Run `sbx` inside WSL** (raised 2026-11-29, Task 4; deferred by the developer, who wants to try it whatever Task 7 finds about speed, and prefers not to cross between WSL and Windows where it can be avoided). Installing and joining groups are the developer's steps.
  - **Docker's docs:** on Linux, only Ubuntu 24.04 or later is supported (with KVM, and the user in the `kvm` group); Debian isn't listed, and WSL isn't covered as a host ([install](https://docs.docker.com/ai/sandboxes/install/)). The developer is fine moving to Ubuntu 24.04 or another distro if needed.
  - **Seen on this machine (2026-11-29):** the Debian 13 distro exposes `/dev/kvm` (group `kvm`); the developer's user isn't in that group.
  - **What changes:** a Linux install has its own sandboxes, secrets (a keyring, or a file under `~/.config` where WSL has no Secret Service) and bindings (`~/.config/sbx/credentials.yaml`), and its own `sbx login`; it shares nothing with the Windows install. The defaults file moves to the WSL home, where dotfiles sync could manage it; kit and mount paths become plain Linux paths; the workspace no longer crosses into Windows.
  - **To find out:** whether it runs (each sandbox's VM nested inside WSL's), how Linux `sbx` resolves `op://` references from WSL (the 1Password desktop app is on Windows), and how the recipes and README change for a second host.

## Basis

New claims beyond the spec's spike findings:

| Claim | Status | How |
|---|---|---|
| With no PATH, `sbx env run` merges `~/.sbxenv.yaml` under the current folder's `sbxenv.yaml`; explicit PATHs skip it; lists concatenate; kit arguments merge by source | Verified | `sbx env run --help`, 0.54.1 |
| `sbx env` `entrypoint`/`cmd` overrides "apply on each env run" | Contradicted for the built-in `claude` agent | the spike's process was `claude --dangerously-skip-permissions`; the plan uses `disableBypassPermissionsMode` instead |
| A mixin can ship files with a `FROM scratch` Dockerfile | Verified (by example) | Docker's `claude-mixin` example in `docker/sandbox-kit-spec` |
| Mixin install hooks run after the `claude` kit's | Verified | spike's create output (2026-11-26) |
| `sbx` writes `CLAUDE.md`'s guidance after install hooks, keeping text outside its markers | Verified | Task 1 Step 6 (empty `.CLAUDE.sbx.md`, final order); `agent-context@2` spec |
| Claude Code probes `ssh -T git@github.com` before an `owner/repo` plugin clone; `CLAUDE_CODE_PLUGIN_PREFER_HTTPS=1` skips it | Verified | code.claude.com docs (env vars, plugin troubleshooting); fake `ssh` in Task 1 Step 6 |
| Claude Code expands `${VAR}` in user-scope MCP headers | Verified | Claude Code's MCP docs ("Environment variable expansion"; credential names read as empty); a probe in a sandbox (Task 3 Step 4) |
| A hook can reach the terminal through `/dev/tty` | Contradicted | Task 2 Step 1: `cannot create /dev/tty`; Claude Code's hooks docs say `/dev/tty` is unavailable to hooks |
| A hook can write to Claude's pty, found through its parent processes, and herdr reads it | Verified | Task 2 Step 1, from a herdr pane |
| A hook's `terminalSequence` output can't carry OSC 7501 | Verified | code.claude.com hooks reference (allowlist: OSC 0/1/2/9/99/777, BEL) |
| Claude Code sends OSC 7501 itself only after the terminal answers `OSC 7501 ; ?`; the answer doesn't get through `sbx` | Verified | Claude Code 2.1.332's code; probe through `sbx exec -it` in herdr (Task 2 Step 2) |
| OSC 7501 records are `key=value` fields joined by `:`, with `app=claude-code` giving herdr's Claude icon | Verified | Claude Code's code; `hc get`, and the developer saw the icon (Task 2 Step 2) |
| `PermissionRequest`, `Elicitation`, `ElicitationResult`, `SessionEnd`, and `Notification`'s six-second delay | Verified | code.claude.com hooks reference |
| Kit `source` can be an absolute `\\wsl.localhost\…` path in the Windows-home defaults file | Unverified | Task 4 Step 1, with `sbx env plan` |
| The pilot's Playwright config uses `channel: 'chrome'`, and its visual baselines are all `*-darwin.png` | Verified | read `playwright.config.ts`; 36 `*-darwin.png` under `e2e/` |
| The `storyblok` plugin's MCP server uses OAuth (no header) | Verified | its `.mcp.json` in the plugin cache: `type: http`, URL only |
| `breckon`'s AppHost needs no .NET, and Aspire SDK `13.6.4` | Verified | `aspire.config.json` (`typescript/nodejs`); `breckon`'s `AGENTS.md` |
