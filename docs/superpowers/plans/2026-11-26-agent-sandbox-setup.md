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
- **Secrets:** Claude never asks for, sees, prints or writes down a token, and doesn't read `.env.local`, `~/.secrets` or `~/.claude/.credentials.json`. Claude may show a variable's first 7 characters inside a sandbox to confirm a placeholder (`sbx-cs-`). `curl` output goes through `jq` so it can't echo a token.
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
- Produces: `/usr/local/lib/herdr-status/herdr-status.sh <state>`, writing `ESC ]7501;state=<state>[;…] BEL` to `/dev/tty`, silently doing nothing if `/dev/tty` can't be opened; `merge-herdr-hooks.sh <settings.json>`.

- [ ] **Step 1: Go/no-go spike.** In a throwaway `claude` sandbox run from a herdr pane by the developer, Claude adds (via `sbx exec`, to the sandbox's own settings) a `UserPromptSubmit` hook `printf '\033]7501;state=working\007' > /dev/tty` and a `Stop` hook for `idle`. The developer sends a prompt and reports whether herdr's tab shows the agent working, then idle. **If not:** stop this task, record the result, add "herdr status for sandboxed agents" to the dotfiles `TODO.md` as deferred, and go to Task 3 (decided 2026-11-26: no host-side wrapper).
- [ ] **Step 2: Find the `app` field and the `kind` for `blocked`:** read herdr's docs and the herdr skill in `claude/.claude/local-plugins/herdr/`; if neither says, try `state=working;app=claude-code` from the spike sandbox and read `hc get` (as in the trial). Record what's found; if unknown, send `state` only.
- [ ] **Step 3: Write the failing tests:** `merge-herdr-hooks.sh` on an `sbx` settings fixture adds `UserPromptSubmit` → `working`, `Stop` → `idle`, `Notification` (matcher `permission_prompt|idle_prompt|elicitation_dialog`) → `blocked`, `StopFailure` → `error`, each calling `/usr/local/lib/herdr-status/herdr-status.sh`; keeps `sbx`'s hooks; running it twice adds nothing. Run them; expected FAIL.
- [ ] **Step 4: Implement** the two scripts, Dockerfile (`FROM scratch` + `COPY --chmod=0755`) and descriptor (install hook as `agent`). Run the tests; expected PASS.
- [ ] **Step 5: Order check (Review Focus 5):** Claude creates two sandboxes with both kits, `--kit` in each order, and checks both hook sets are in each `settings.json`. Remove both.
- [ ] **Step 6: The developer** starts a sandbox with both kits from a herdr pane, and confirms the tab shows working, idle and blocked (trigger a permission prompt in auto mode, e.g. ask for a command auto mode asks about). Claude removes it.

### Task 3: Stack kits for the pilot

**Files:**
- Create: `sbx/kits/node/`, `sbx/kits/chrome/`, `sbx/kits/aspire/`, `sbx/kits/storyblok/`, each with `<kit>.yaml`, a Dockerfile if it installs anything, and `README.md` (what it adds, arguments, network hosts, what the recipe supplies)

**Interfaces:**
- Produces: `node` argument `version` (pattern `^[0-9]+\.[0-9]+\.[0-9]+$`, no default: a project must choose); `storyblok` argument `region` (`eu` default; maps to the Management API host from the trial: EU `mapi.storyblok.com`, US `api-us.storyblok.com`, CA `api-ca.storyblok.com`, AP `api-ap.storyblok.com`); `storyblok` reads `STORYBLOK_PERSONAL_ACCESS_TOKEN` (the recipe supplies it as a placeholder).

- [ ] **Step 1: `node`.** Node.js's official Linux x64 tarball for `version`, in a build stage, copied into the overlay (`/usr/local`). Check in a test sandbox: `node --version` prints `v<version>` as `agent`, and `npm ping` works; add network rules for any host `sbx policy log` shows blocked.
- [ ] **Step 2: `chrome`.** Google Chrome stable from Google's Debian repository, installed as root by an install hook (its dependencies need `apt`; the trial installed `az` the same way). Check: `google-chrome --version`; `~/.cache` and the workspace owned by `agent` afterwards (the trial's root-owned `~/.azure` mistake). Then, with the Task 1 kit too, check `chrome-devtools-mcp` connects (`claude mcp list` from `sbx exec`).
- [ ] **Step 3: `aspire`.** Install the Aspire CLI by its documented Linux method (check aspire.dev's docs for the current one and the version matching the pilot's `aspire.config.json`, `13.6.4`); network rules from `sbx policy log`. Check: `aspire --version` as `agent`.
- [ ] **Step 4: `storyblok`.** Network rules for the region's Management API host and `mcp.storyblok.com`, and an install hook (as `agent`) that registers a user-scope MCP server `storyblok-token` (`--transport http`, `https://mcp.storyblok.com/mcp`, header `Authorization: Bearer ${STORYBLOK_PERSONAL_ACCESS_TOKEN}`). **Unverified:** whether Claude Code expands `${VAR}` in user-scope (`~/.claude.json`) headers as it does in `.mcp.json`; check its MCP docs. If not, the hook writes the placeholder's value (not secret) from the hook's `env`.
- [ ] **Step 5: Claude removes every test sandbox** from this task and checks `sbx ls` and `sbx policy ls --wide` show none of them.

### Task 4: Recipes and the pilot's recipe

**Files:**
- Create: `sbx/recipes/README.md` (how to make a project's recipe: where it lives, the defaults file, secrets with chosen placeholders, git file mode on WSL folders, ports, refreshing, a write session)
- Create: `sbx/recipes/user-defaults.sbxenv.yaml` (example for `C:\Users\<user>\.sbxenv.yaml`: the `claude-user-config` and `herdr-status` kits, their read-only mounts, the `claude` kit's `model` argument)
- Create: `sbx/recipes/nextjs-storyblok.sbxenv.yaml` (example project recipe)
- Create, outside the repo: the developer's `C:\Users\<user>\.sbxenv.yaml` and `breckon`'s recipe (location below)

**Interfaces:**
- Consumes: every kit's arguments and mount contract (Tasks 1 to 3).

- [ ] **Step 1: Check how files combine** (verified from `sbx env run --help`, 0.54.1: with no PATH, `~/.sbxenv.yaml` supplies defaults, and the current folder's `sbxenv.yaml` applies over it; explicit PATHs skip the defaults; lists such as `kits` and `additionalWorkspaces` concatenate). Unverified: whether kit `source` paths in the Windows-home defaults file can be absolute `\\wsl.localhost\…` paths. Claude tests it with `sbx env plan` before writing the examples; if not, the defaults file lives beside the recipes and is passed explicitly (`sbx.exe env run <defaults> .`).
- [ ] **Step 2: Write the two examples and the README.**
- [ ] **Step 3: The developer creates** the 1Password API Credential `breckon storyblok read` in `Employee`: a Storyblok personal access token, read-only, limited to breckon's space, with the features the MCP server needs for reading, expiring in a month. Claude doesn't see it.
- [ ] **Step 4: Claude writes the developer's defaults file and `breckon`'s recipe.** Recipe location: `~/projects/brk/sbx/breckon/sbxenv.yaml` (outside the project folder and every mount; *provisional*). Contents: name `breckon-ro`, workspace the project, kits `node` (`22.23.4`), `chrome`, `aspire`, `storyblok` (`eu`), the Storyblok secret (`ref: op://Employee/breckon storyblok read/credential`, `refresh: 1h`, hosts `mapi.storyblok.com` and `mcp.storyblok.com`, a chosen `sbx-cs-…` placeholder in `env`), the git file-mode `env` entries from the trial's Result, and port `3000`. Check with `sbx env plan` (no apply).
- [ ] **Step 5: Claude records** the defaults file and the recipe under **Changes on this machine**.

### Task 5: Review the developer's `~/.claude` for sandbox use

**Files:**
- Create (only if the review needs them): `claude/.claude/settings.sandbox.json`, `claude/.claude/CLAUDE.sandbox.md`, and their entries in `dotfiles.json`
- Modify (only as the developer decides): `claude/.claude/settings.json`, `claude/.claude/CLAUDE.md`

- [ ] **Step 1: Claude writes a table** (in this plan, under **Config review**) of every top-level setting in `~/.claude/settings.json` and every section of `~/.claude/CLAUDE.md`, each marked fine everywhere, to rework, or host-only, with the spike's evidence and a suggested change. Known rows: `chrome-devtools-mcp` (fixed by the `chrome` kit, from Task 3), `context7` (sign-in and `mcp.context7.com`), the `storyblok` plugin's OAuth server (turn off in sandboxes), the host-specific `CLAUDE.md` rules.
- [ ] **Step 2: The developer decides each row.** Claude makes the agreed changes, runs `pwsh ./sync.ps1 -NoPull` if `dotfiles.json` changed, and checks the new files reach `~/.claude`.

### Task 6: The trial's unverified details

**Files:**
- Modify: this plan (**Unverified details**), and the trial plan's Result where an answer corrects it

- [ ] **Step 1:** `sbx rm` and a value cached by `--refresh`: search `sbx`'s docs and release notes; record the answer or "not verifiable from outside".
- [ ] **Step 2:** 1Password's approval lifetimes: read 1Password's docs on CLI app integration; then the developer notes the times of prompts over a day's sandbox use, and Claude compares.
- [ ] **Step 3:** The Storyblok CLI and an environment variable for its token: its docs; if one exists, note in the `storyblok` kit's README how a sandbox would use it (header-only placeholders still apply).
- [ ] **Step 4:** The trial's `context7` server: check whether it's one of the developer's claude.ai connectors (the developer looks in claude.ai's connector settings).
- [ ] **Step 5:** `http-intake.logs.us5.datadoghq.com`: Claude Code's docs on telemetry and the variables that turn it off; the developer decides allow, block (as now) or turn off, and the decision goes in the config kit README or the overlay.

### Task 7: Pilot on `breckon`

**Files:** none in the repo (the pilot's results go in this plan's **Result**).

- [ ] **Step 1: The developer** opens a herdr pane in `breckon`'s recipe folder and runs `sbx.exe env run`, approving the plan once.
- [ ] **Step 2: The developer checks, and tells Claude:** auto mode, Opus, plugins and skills, herdr status, and that the agent can run `npm run lint`, `npm run type-check`, `npm test`, `npm run test:a11y`, start Aspire per `breckon`'s `AGENTS.md`, and list stories through the `storyblok-token` MCP server. `npm i` stays on the host (needs the feed token); `node_modules` from the host is used as is.
- [ ] **Step 3: Claude checks from outside:** `sbx policy approval ls` (report and dismiss, unless the developer allows a host), and the Storyblok placeholder's first 7 characters inside.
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

## Config review

(Task 5.)

## Unverified details

(Task 6.)

## Result

(Task 8.)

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
| Claude Code expands `${VAR}` in user-scope MCP headers | Unverified | Task 3 Step 4 checks the docs; fallback writes the placeholder |
| A hook can reach the terminal through `/dev/tty` | Unverified | Task 2 Step 1, go/no-go |
| Kit `source` can be an absolute `\\wsl.localhost\…` path in the Windows-home defaults file | Unverified | Task 4 Step 1, with `sbx env plan` |
| The pilot's Playwright config uses `channel: 'chrome'`, and its visual baselines are all `*-darwin.png` | Verified | read `playwright.config.ts`; 36 `*-darwin.png` under `e2e/` |
| The `storyblok` plugin's MCP server uses OAuth (no header) | Verified | its `.mcp.json` in the plugin cache: `type: http`, URL only |
| `breckon`'s AppHost needs no .NET, and Aspire SDK `13.6.4` | Verified | `aspire.config.json` (`typescript/nodejs`); `breckon`'s `AGENTS.md` |
