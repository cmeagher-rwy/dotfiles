# Agent sandbox set-up: design

**Status:** built and piloted (2026-11-30); see the plan's **Result**. Works in the WSL `sbx` and the Windows `sbx`, but too slow for daily development on either as it stands. Approved 2026-11-26 (builder check done the same day). Names marked *provisional* may still change.

**Started:** 2026-11-26, as follow-up work from the [credentials trial](../plans/2026-11-25-credentials-trial.md) (its Addenda items: the permission mode and the user's Claude config in the sandbox, the herdr status hook, a kit with tools baked in, and the details it left unverified). The trial's **Result** and **Addenda** (including "Leads for the follow-up work") are background for everything here. The implementation plan will be `docs/superpowers/plans/2026-11-26-agent-sandbox-setup.md` (*provisional*).

## Why

The trial showed that Docker Sandboxes (`sbx`) with 1Password gives an agent project-scoped credentials and keeps it away from the developer's own logins. But the agent inside isn't the developer's usual Claude Code:
- it starts with permission prompts off (`--dangerously-skip-permissions`, `defaultMode: bypassPermissions`), which the developer disagrees with even in a sandbox, and wants `auto`;
- none of the developer's `~/.claude` set-up is there (settings, `CLAUDE.md`, plugins, skills);
- herdr, the developer's agent session manager, doesn't see the agent's status;
- tools such as `az` were installed by hand in each sandbox.

The developer wants one standard, repeatable way to start a coding agent in a sandbox that behaves like their normal environment, so the sandbox becomes the default place agents run.

## Goals

- **The developer's whole `~/.claude` set-up comes in,** so the environment is consistent with the host: settings (permission mode `auto`), `CLAUDE.md`, local and marketplace plugins, skills and hooks. Where something in that set-up doesn't work in a sandbox, it's reviewed with the developer and either changed to work in and out of a sandbox, or given a sandbox-specific variant.
- **Tools come from kits,** one per technology, composed per project.
- **Each project has a short recipe** (an `sbxenv.yaml`) listing its kits, credentials and mounts. A new project starts by copying the recipe of a similar one.
- **herdr shows a sandboxed agent's status.**
- **The trial's unverified details are checked** and recorded.
- **Generic:** the kits work from anyone's `~/.claude` and machine, with nothing personal built in, so they can be lifted out of the dotfiles into their own repo for the team later.

## Non-goals

- Keeping `.env.local`'s secrets out of the sandbox. Deferred 2026-11-26 (recorded in the dotfiles `TODO.md` and the pilot project's `TODO.md`): the pilot runs knowing an agent can read them.
- Kits for stacks the pilot doesn't use (`dotnet`, `azure`, `cloudflare`): built when a real project needs one. The trial's Result already holds the Azure recipe.
- opencode, and the team's shared 1Password vaults and service accounts (still deferred in the trial's Addenda).
- Publishing kits to a registry, or a repo of their own (later, when lifted out).
- Adding anything to `install.ps1`/`update.ps1`.
- Changing `sbx`'s or Claude Code's own code, or relying on `sbx` internals (e.g. replacing its `claude` binary with a shim).

## Anti-goals

- **Credentials, sessions or history from the host's `~/.claude` reaching the sandbox.** `~/.claude` holds `.credentials.json` (real Claude tokens on WSL), `history.jsonl`, `sessions/`, `projects/` and more. It is never mounted whole: only an allowlist, each item read-only.
- **The sandbox writing to the host's config.** Every host config mount is read-only.
- **Something the agent can edit running on the host.** The recipe (which can run host commands) lives outside any folder the sandbox can write.
- **A personal detail in a kit:** usernames, home paths, machine names, vault names or project names. They're passed in from the recipe.

## Constraints

- **`sbx` 0.54.1, on both hosts (decided 2026-11-29).** Projects in WSL run in `sbx` installed inside WSL Debian (`docker-sbx`, the Ubuntu 24.04 package; plan Task 7a): recipes, defaults (`~/.sbxenv.yaml`), kit paths, mounts and secrets are all on the WSL side, with 1Password reached through the Windows `op.exe`. `sbx.exe` on Windows stays for projects on the Windows disk (plan Task 7b). Rejected: `sbx.exe` with a workspace on the WSL disk, which it reaches only as `\\wsl.localhost\Debian\…`, where symlinks in `node_modules/.bin` don't resolve and Node tools are very slow. Inside WSL the sandbox's VM is nested in WSL's, and memory-heavy tools (ESLint, Vitest) run about 3× slower than in WSL itself (plan Task 7a Step 5). Kits (`sbx kit`) and environment files (`sbx env`) are **experimental**, so their syntax may change; the plan records the version tested.
- **`kit.allowedSources`** is `["docker.io/","dhi.io/"]` and `kit.allowLocalKits` is `true` on this machine: local kit folders and Docker Hub kits work without changing settings.
- **The trial's guardrails carry over:** Claude never sees a token; dashboard changes, 1Password items and anything needing admin rights are the developer's; `sbx` commands that create, change or remove sandboxes, secrets and rules are local and undoable, and are recorded in the plan's **Changes on this machine**.
- **The repo's conventions:** LF line endings, no hard-wrapped Markdown, 2-space YAML/JSON, `#!/usr/bin/env bash` with `set -euo pipefail` for bash scripts. Hook scripts inside a kit run in the sandbox's Debian, so `sh`/`bash` is right there. Anything that runs on the host and others will use must be PowerShell 7 (the team uses Windows, macOS and Linux/WSL); the design avoids host-side scripts.
- **The developer's live settings differ from the repo's** by one machine-local entry: herdr's `SessionStart` hook (`bash '/home/<user>/.claude/hooks/herdr-agent-state.sh' session`), which herdr installs.

## What the spike established (2026-11-26)

A throwaway kit and two sandboxes on an empty folder, removed afterwards. Tested on `sbx` 0.54.1, Claude Code in Docker's `sbx/claude` kit.

- **Read-only mounts work** for single files and folders, from WSL paths. Set them as extra workspace arguments (`sbx create … claude . '<host path>:<sandbox path>:ro'`) or as `additionalWorkspaces` entries with `readOnly: true` in an `sbxenv.yaml`. Writes fail (`Read-only file system`). A kit's own `host-mount@1` capability **can't** be read-only and takes no host path, so it isn't used.
- **A mixin's install hooks run after the `claude` kit's,** at creation, as the user given (`user: agent` worked). So a mixin can merge over the `settings.json` and `CLAUDE.md` that `sbx` writes. Install hooks run once, at creation; a new sandbox picks up the host config as it is that day.
- **The merge that worked:** the user's settings over `sbx`'s (`jq -s '.[0] * .[1]'`), with each hook event's list concatenated so `sbx`'s own hooks (`/usr/local/bin/sbx-claude-hook`) are kept; the user's `CLAUDE.md` appended after `sbx`'s guidance. The user's `statusLine` replaces `sbx`'s (which only forwards status to Docker's desktop app, and draws nothing).
- **Local plugins load** when their folder is mounted read-only at the **same absolute path** as on the host, so the user's `CLAUDE_CODE_PLUGIN_DIRS` works unchanged. All 9 of the developer's local plugins loaded, and their skills appear under `/`.
- **Marketplace plugins install at creation** with `claude plugin marketplace add <owner/repo>` and `claude plugin install <plugin>@<marketplace>`, over HTTPS to GitHub (on the balanced policy). The sandbox's Claude Code didn't know the official marketplace, so `superpowers` and `chrome-devtools-mcp` failed until `claude plugin marketplace add anthropics/claude-plugins-official`. Each clone tried GitHub over SSH (port 22) first, which queued network approvals (dismissed) before falling back to HTTPS. Creation took about 30s longer.
- **The permission mode:** `sbx`'s `claude` image has `ENTRYPOINT ["claude", "--dangerously-skip-permissions"]`. Arguments after `--` (e.g. `--permission-mode auto`) are appended and don't win. An `sbxenv.yaml` `entrypoint: ["claude"]` is ignored for the built-in agent (the process was still `claude --dangerously-skip-permissions`). **What works:** `permissions.disableBypassPermissionsMode: "disable"` in `~/.claude/settings.json` turns the flag off silently, and Claude starts in the settings' `defaultMode` (`auto`). Shift+Tab cycles modes as normal.
- **The model:** the sandbox defaulted to Sonnet, where the host defaults to Opus. `~/.claude/.credentials.json` in the sandbox has `subscriptionType: null` (proxy-managed stand-ins), which probably hides the plan from Claude Code (unverified). `"model": "opus"` in settings fixed it.
- **`~/.claude/skills` is `sbx`'s shared skills store,** linked in read-only (`--skills readonly`, the default), so a kit can't copy into it. The developer's own `~/.claude/skills` holds only `synced` (skills synced from their account).
- **Host-only hooks come through broken:** herdr's `SessionStart` hook names `/home/<user>/.claude/hooks/…`, which doesn't exist inside, so Claude showed `SessionStart:startup hook failed`.
- **MCP servers from plugins:** `chrome-devtools-mcp` fails (no Chrome in the sandbox); `context7` asks for sign-in (its host, `mcp.context7.com`, isn't allowed, and its sign-in would be per sandbox).
- **`sbx env run`** shows the plan and asks for approval when it applies host-side changes (the read-only mounts), unless `--force` is given or `env.rememberHostCommands` is set.

## Approaches considered

**A. A config kit that copies from the host's live `~/.claude` at creation (chosen).** The recipe mounts an allowlist of the host's config read-only into a staging folder; the kit's install hook merges and copies it into place, and installs plugins. *For:* always current, generic (works from anyone's `~/.claude`), nothing personal in the kit. *Against:* plugin installs add about 30s to creation; relies on experimental kit features.

**B. Bake the config into the kit's image at build time** (copy it into the kit folder, `COPY` in the Dockerfile). *Against:* a personal copy in the kit folder that goes stale, which defeats lifting the kits out; `sbx` regenerates `settings.json` at creation anyway, so a creation-time merge is still needed.

**C. Save a configured sandbox as a template** (`sbx template save`). *Against:* the docs say `settings.json` and `.claude.json` aren't kept in templates, and a template is an opaque snapshot rather than reviewable files. Ruled out.

The developer chose **A** on 2026-11-26, after a spike that proved its three unknowns (read-only mounts, the creation-time merge, the permission mode).

## Design

### Layout (all *provisional*)

A new top-level `sbx/` folder in the dotfiles, named for the tool like the repo's other tool folders. Everything in it is written for any reader, so `sbx/` can later move to its own repo unchanged, except `sbx/.sbxenv.yaml`: the developer's own WSL defaults, synced to `~/.sbxenv.yaml` through `dotfiles.json` (decided 2026-11-29 with the WSL `sbx`; supersedes "nothing is synced into `$HOME`"). As sync applies uncommitted edits, the dotfiles repo isn't to be worked on from a sandbox.

```
sbx/
  README.md                         what the kits are, how to use them, the per-machine set-up
  kits/
    claude-user-config/             the user's Claude Code config (below)
    herdr-status/                   herdr status from inside a sandbox (below)
    node/                           Node.js at a chosen version
    aspire/                         the Aspire CLI
    chrome/                         Google Chrome, for Playwright's `channel: 'chrome'` and chrome-devtools-mcp
    storyblok/                      Storyblok network rules and a header-token MCP server
    mkcert-ca/                      the host's mkcert root in the sandbox's trust store
    context7/                       Context7's MCP server with a proxy-injected key
    npm-feed/                       a private npm feed with a proxy-injected token
  recipes/
    README.md                       how to make a project's recipe
    user-defaults.sbxenv.yaml       an example user defaults file
    nextjs-storyblok.sbxenv.yaml    an example recipe for a Next.js + Storyblok project
  .sbxenv.yaml                      the developer's own WSL defaults (synced to ~/.sbxenv.yaml)
```

Each kit is a folder with `<kit>.yaml` (a `kind: mixin` descriptor, `# syntax=docker/sandbox-kit:3`), a Dockerfile if it installs anything, and a short README: what it adds, its arguments, the network hosts it allows and what the recipe must supply. Kits are built by `sbx` from the local folder when a sandbox is created.

### The project recipe

Each project has an `sbxenv.yaml` that lists its kits, mounts, credentials and environment. It lives **outside the project folder** (the sandbox can write the project folder, and the recipe can run host commands), and outside the dotfiles (it's specific to one project and holds the developer's paths). Where exactly is left to the builder (e.g. a sibling folder of the project), as long as it's outside every sandbox-writable mount.

A recipe holds:
- `agent: claude`, the workspace (the project folder) and `name: <project>-ro`;
- the kits, by absolute path into the dotfiles' `sbx/kits/` on the host that runs `sbx` (a Linux path for `sbx` in WSL; a Windows path for `sbx.exe`) (or, once lifted out, a published reference), with their arguments;
- the read-only mounts the config kit needs (below);
- the project's secrets as `op://` references with `refresh: 1h`, under the service names the kits declare, and a binding approving each service's hosts (decided 2026-11-28: the kits declare each credential's variable, hosts and header format with `credential@1`, as an env file's secrets can't carry them; this replaces the trial's chosen placeholders);
- for the Storyblok CLI, `STORYBLOK_REGION` and `STORYBLOK_LOGIN` in `env`; with the `storyblok` kit's `STORYBLOK_TOKEN` the CLI logs in from them (decided 2026-11-29);
- only when the Windows `sbx` mounts a WSL folder (not needed with `sbx` in WSL, checked 2026-11-29: the same `git status` with mode checks on and off; nor with the Windows `sbx` on a Windows clone, checked 2026-11-30: `git status` clean), the trial's git file-mode fix as `env` entries: `GIT_CONFIG_COUNT=1`, `GIT_CONFIG_KEY_0=core.fileMode`, `GIT_CONFIG_VALUE_0=false` (found 2026-11-28: `sbx` merges its own `include.path` entry into an env file's git config, putting it at slot 0 and moving the file's entries up, so the trial's slot-1 form leaves a gap and git refuses to run);
- the `claude` kit's `model` argument (e.g. `opus`), if the user's settings don't set one (see the model finding).

**Sandboxes are long-lived** (my call, 2026-11-26): each project keeps its `<project>-ro` sandbox, re-entered with `sbx env run` (or `sbx run --name`), so Claude sessions (`--continue`), installed plugins and tool state survive between sessions. The config is a snapshot taken at creation, so picking up a change to the host's `~/.claude` means recreating the sandbox (`sbx env rm`, then `sbx env run`); the README says so.

A write session (`<project>-rw`) is a second recipe in its own folder, with the write secrets (decided 2026-11-28; the alternative was the same recipe renamed), keeping the trial's rule that a write session is created deliberately and removed afterwards.

`sbx env`, run with no path from a recipe's folder, loads a user-level `~/.sbxenv.yaml` first and applies the recipe over it (verified 2026-11-29 with `sbx env plan`), so the config, herdr and Context7 kits, their mounts and the model go there once. On Windows, `~` for `sbx.exe` is the Windows home, which the dotfiles' sync doesn't manage, so the README says to copy it there.

### `claude-user-config` kit (*provisional* name)

Brings a user's Claude Code config into the sandbox at creation.

**Inputs (read-only mounts, supplied by the recipe):**
- `~/.claude/settings.json` and `~/.claude/CLAUDE.md` at `/opt/host-claude/` (*provisional* path).
- `~/.claude/plugins/known_marketplaces.json` at `/opt/host-claude/plugins/`, for the marketplace sources (it names each marketplace's GitHub repo; it holds no secrets, but absolute host paths that the kit ignores).
- `~/.claude/hooks/` at **its host path** (e.g. `/home/<user>/.claude/hooks`), so hook commands that name absolute paths resolve. herdr's hook then runs and exits quietly, as it does on the host outside herdr (it needs `HERDR_ENV`, `HERDR_SOCKET_PATH` and `HERDR_PANE_ID`).
- Any folder the user's settings point at that must resolve at the same path, such as `CLAUDE_CODE_PLUGIN_DIRS`'s, at its host path.
- **The sandbox overlay** (my call, 2026-11-26), optional: `~/.claude/settings.sandbox.json` and `~/.claude/CLAUDE.sandbox.md` (*provisional* names), at `/opt/host-claude/`. They hold what should differ inside a sandbox, such as turning off a plugin or MCP server that can't work there, or a short "inside a sandbox" section. Kept beside the usual files, so the user sees both together; for the developer, they'd be added to the dotfiles and `dotfiles.json` if the review produces any.
- Every input is optional: a missing file is skipped, so a user with no `CLAUDE.md` or no local plugins still works.

**Install hook (as `agent`, after the `claude` kit's):**
1. Merge `settings.json`: the user's over `sbx`'s, then the sandbox overlay over that, with hook lists concatenated per event; then set `permissions.disableBypassPermissionsMode` to `"disable"` unless the kit's argument says otherwise (*provisional*: an argument such as `allowBypass`, default off). The user's `defaultMode` then applies; a user with no `defaultMode` gets Claude Code's default (prompts on), as the kit also drops `sbx`'s `defaultMode: bypassPermissions` when bypass is off (found in the final review, 2026-11-30). The user's `env` entries that may hold a credential (by name) and the credential helpers (`apiKeyHelper` and the like) are left out and logged; the overlay can set them (final review, 2026-11-30).
2. Append the user's `CLAUDE.md` after `sbx`'s guidance, under a heading that says it's the user's own instructions, then `CLAUDE.sandbox.md` if present.
3. Clone GitHub over HTTPS, so plugin clones don't try port 22: set `CLAUDE_CODE_PLUGIN_PREFER_HTTPS=1` in the merged settings' `env` (Claude Code probes `ssh -T git@github.com` itself before an `owner/repo` clone, which git's rewrite doesn't stop; found while building, 2026-11-27), and make git use HTTPS for GitHub (`url."https://github.com/".insteadOf` for `git@github.com:` and `ssh://git@github.com/`) for sources given as SSH URLs.
4. Add every marketplace named in `extraKnownMarketplaces` or in an enabled plugin's `@<marketplace>` suffix, taking its source from `extraKnownMarketplaces` or `known_marketplaces.json` (a marketplace with neither, such as `anthropic-plugin-directory`, is left to the sandbox's Claude Code, which knew it in the spike); then install every plugin in `enabledPlugins` set to `true`. A failure is logged and doesn't fail the creation.
5. Write a log to a fixed path (e.g. `/var/log/sbx-kits/` or `/tmp/`) listing what was copied, merged and installed, and what failed.

**Network (decided 2026-11-27):** allows `http-intake.logs.us5.datadoghq.com` and `browser-intake-us5-datadoghq.com`, the two Datadog intake hosts where Claude Code sends its operational telemetry, as it does outside a sandbox; denied, it queued an approval request in every sandbox. Chosen over `DISABLE_TELEMETRY=1`, which also turns off feature-flag fetching and with it synced skills and plugins, among others.

**Never copied:** `.credentials.json`, `history.jsonl`, `sessions/`, `projects/`, `file-history/`, `plugins/cache/`, `plugins/marketplaces/`, `backups/`, telemetry, and anything not on the allowlist.

**Skills in `~/.claude/skills`:** not copied (the folder is `sbx`'s read-only store). The README tells users to add their own skills to the store on the host with `sbx skills import` (shared across sandboxes). The developer's only entry is `synced`, so nothing is lost for them now.

### Review of the developer's `~/.claude` for sandbox use

Part of the plan, done with the developer: go through `settings.json` and `CLAUDE.md` item by item, and mark each as fine everywhere, to rework so it works in and out of a sandbox, or host-only. The developer decides each change. Known so far:
- `defaultMode: auto` works (with the setting above). Auto mode's classifier runs in the sandbox as on the host.
- The status line needs `jq` and `git`, both in the sandbox.
- herdr's `SessionStart` hook: harmless with the hooks mount at its host path.
- `chrome-devtools-mcp`: fails without Chrome; the `chrome` kit (below) should fix it, which the plan checks.
- `context7`: needs `mcp.context7.com` allowed and a sign-in per sandbox, or turning it off in the sandbox overlay. Fixed by the `context7` kit (below).
- The `storyblok` plugin's MCP server (enabled by the pilot's project settings) uses OAuth; it's never signed in to inside a sandbox (see the `storyblok` kit), and the overlay can turn it off.
- `CLAUDE.md`: several rules assume the host (`sudo`, live systems, 1Password steps, Windows/WSL). Inside a sandbox they're mostly moot rather than wrong; the review decides whether a short "inside a sandbox" section is needed, and where it lives (the user's `CLAUDE.md`, or text the kit adds).

### `herdr-status` kit (*provisional* name)

Makes herdr show a sandboxed Claude Code's status, and list it with Claude's icon, through the OSC 7501 codes the trial showed `sbx` passes through.
- **Why it's needed:** Claude Code reports its own status to herdr, but only after herdr answers its `OSC 7501 ; ?` question at startup, and `sbx` doesn't pass the answer back into the sandbox.
- Adds Claude Code hooks that send `ESC ]7501;state=<state>:app=claude-code[:kind=<kind>] BEL`, matching what Claude Code sends outside a sandbox (decided 2026-11-27, superseding `Stop` → `idle` and `Notification` → `blocked`):

  | Event | Sends |
  |---|---|
  | `SessionStart` | `idle` |
  | `UserPromptSubmit` | `working` |
  | `PermissionRequest` | `blocked`, `kind=permission` |
  | `PreToolUse` on `AskUserQuestion`, `Elicitation` | `blocked`, `kind=question` |
  | `PostToolUse`, `ElicitationResult` | `working` |
  | `Stop` | `done` |
  | `StopFailure` | `error` |
  | `SessionEnd` | `clear` |

- **How it reaches the terminal** (verified 2026-11-27): hooks have no `/dev/tty`, and a hook's `terminalSequence` output doesn't allow OSC 7501, so the script writes to the pty of its nearest parent process that has one (Claude). It writes only when the record changes, and always exits 0, so it can never block a prompt.
- Merges its hooks into `settings.json` with the same concatenating merge, so it works whichever of the two kits runs first, and on its own.
- Generic: it does nothing outside herdr, as a terminal that doesn't know OSC 7501 ignores it.
- No host-side wrapper around `sbx run` (decided 2026-11-26).

### Stack kits for the pilot

- **`node`:** Node.js at a version given as an argument (the pilot needs `22.23.4`, from its `.nvmrc`), with the network rules npm needs if they aren't on the balanced list. It also turns Next.js's telemetry off (`NEXT_TELEMETRY_DISABLED=1`; decided 2026-11-29, as every build otherwise asks to reach `telemetry.nextjs.org`).
- **`chrome`** (decided 2026-11-26): Google Chrome from Google's Debian repository. The pilot's `playwright.config.ts` uses `channel: 'chrome'` (the installed Chrome, not Playwright's own Chromium), and `chrome-devtools-mcp` needs a Chrome too. Playwright itself comes from the project's `node_modules`; Docker's `sbx/playwright` kit is only worth using if it brings Google Chrome.
- **`aspire`:** the Aspire CLI (the pilot's AppHost is TypeScript, so no .NET) and the ICU library it needs, with its telemetry off, and the network rules its run needs: NuGet, NuGet's certificate revocation hosts, and Microsoft's public `dotnet9` feed, bounded to that feed's paths as its host also serves private feeds. It sets `no_grpc_proxy=localhost,127.0.0.1,::1`, so an app's OTLP gRPC export to the dashboard doesn't go through the sandbox's proxy (decided 2026-11-29: the sandbox sets lowercase `https_proxy` but only uppercase `NO_PROXY`, and `@grpc/grpc-js` reads only lowercase names). With a `dashboardPort` argument it runs a small Node TCP forwarder at each start, from every address on the port above to the dashboard's loopback-only port, which `sbx port publish` can't reach; the recipe publishes the host's dashboard port to it (decided 2026-11-29).
- **`storyblok`** (decided 2026-11-26, option a): network rules for the Management API (`mapi.storyblok.com` for EU; the region's host as an argument, `apiHost`, since a kit argument can't map a region to its host) and the MCP server (`mcp.storyblok.com`), and a user-scope MCP server registered inside the sandbox at creation with `Authorization: Bearer ${STORYBLOK_TOKEN}`, the form the trial proved. The kit declares the token as two `sbx` credentials, `storyblok` (bare, for the Management API, variable `STORYBLOK_TOKEN`) and `storyblok-mcp` (`Bearer`, for MCP, no variable), as `sbx` 0.54.1 applies the first `inject` entry's format to every host of a credential (found 2026-11-29); the recipe supplies the token for each and a binding for each, and only the stand-in `proxy-managed` enters the VM. The `storyblok` plugin's own server uses OAuth, which would put a real token with the developer's full access in the VM, so it's never signed in to inside a sandbox. Rejected: OAuth per sandbox (a real write-capable token in the VM); an `.mcp.json` in the pilot repo (a change to a team repo that affects colleagues). A second argument, `deliveryHost`, allows the region's Content Delivery API (`api.storyblok.com` in the EU), which a site's build reads content from (decided 2026-11-29).
- **`mkcert-ca`** (added 2026-11-29, decided by the developer after the pilot): adds the host's mkcert root certificate, mounted read-only by the recipe (public part only), to the sandbox's system trust store at creation, so Aspire's health check (.NET's `HttpClient`) and `curl` trust the dev server's `next dev --experimental-https` certificate. It sets mkcert's `CAROOT` to a folder whose `rootCA.pem` links to the system's bundle, as `next dev --experimental-https` otherwise sets its server's `NODE_EXTRA_CA_CERTS` to the mkcert root alone and drops the proxy's CA (decided 2026-11-29). Without it `breckon-web` stays Unhealthy though it answers. The `chrome` kit rebuilds Chrome's CA policy from the system's store at every start, so Chrome trusts it too: `sbx` doesn't run install hooks in the recipe's order (decided 2026-11-29).
- **`npm-feed`** (added 2026-11-29): read-only access to one private npm feed that takes Basic authentication (Azure Artifacts): `GET`/`HEAD` on the feed's paths (arguments `host`, `paths`), and an inject-only credential (service `npm-feed`, `Authorization: Basic %s`) that replaces the header npm builds from a dummy token.
- **`context7`** (added 2026-11-27): the developer's `context7` plugin's MCP server needs a host rule and authentication in a sandbox. Same pattern as `storyblok`: network rule for `mcp.context7.com`, the API key declared as an `sbx` credential (service `context7`) that the proxy adds, with only a stand-in in the VM, a user-scope MCP server, and the plugin's own unauthenticated server set aside: the kit's server uses the plugin's exact URL, and Claude Code connects a user-scope server in place of a plugin's that points at the same URL. Rejected: OAuth per sandbox (a real token in the VM, a sign-in per sandbox).

### Pilot: `~/projects/brk/repos/breckon`

A Next.js 15 site on Storyblok, with Playwright tests and an optional Aspire AppHost. Its recipe uses the config, herdr, `node`, `mkcert-ca`, `chrome`, `aspire` and `storyblok` kits, plus:
- the host's mkcert root certificate (public part only), read-only, for the `mkcert-ca` kit;
- a read-only Storyblok personal access token from the developer's `Employee` vault, for the Management API and MCP (the developer creates it);
- the dev server's port published with `sbx port` (or the recipe's `ports`), so a Windows browser can reach it.

Known limits, accepted for the pilot:
- **`npm i` and the private feed (changed 2026-11-29):** in WSL, `npm i` stays on the host, which shares the clone. For the Windows clone, whose `node_modules` is Windows npm's, the sandbox gets Linux `node_modules` in a folder of their own mounted over the clone's, filled by `npm ci` inside; the `npm-feed` kit has the proxy set the feed's `Basic` header (`GET`/`HEAD` only), and `DEVOPS_PACKAGES_TOKEN` inside is a dummy (spike in plan Task 7b Step 2: npm's own header is replaced and the feed accepts the injected one).
- **`.env.local` is readable** inside (deferred, above).
- The repo's own `AGENTS.md` rules stand: the developer runs anything touching live Storyblok (`schema:push`, the CLI's login), and pushes to git from the host.
- Docker Compose and Caddy stay on the host.
- **The visual suite isn't addressed** (decided 2026-11-26): its baselines are all `*-darwin.png`, so it can't pass on Linux, in a sandbox or on WSL. That's not a sandbox issue.

Success for the pilot: the developer starts `breckon`'s sandbox from a herdr pane, gets their usual Claude Code (auto mode, Opus, their plugins and skills), herdr shows its status, and the agent can run `npm run lint`, `type-check`, `test`, the Playwright e2e suite (`test:a11y`) and Aspire, and read Storyblok through MCP, without anything installed by hand.

### The trial's unverified details

Each is checked during the plan and the answer recorded in the plan (and in the trial's Result where it corrects it):
1. **Whether `sbx rm` drops a value cached by `--refresh`:** probably not observable from outside; check `sbx`'s docs and release notes, and record "not verifiable" if nothing says.
2. **How long 1Password's `wslhost` and `sbx` approvals last:** check 1Password's docs on CLI app integration, then the developer times a few prompts to confirm.
3. **Whether the Storyblok CLI takes its token from an environment variable:** check its docs. It matters to the pilot (`schema:diff` in a sandbox).
4. **Where the trial's `context7` MCP server came from:** the trial's sandbox had no plugins, so check whether it's one of the developer's claude.ai connectors (through `mcp-proxy.anthropic.com`).
5. **What the blocked `http-intake.logs.us5.datadoghq.com` requests were:** check Claude Code's docs on telemetry, and decide whether to allow it or turn it off in the sandbox (e.g. by an environment variable).

## Left to the builder

- The exact kit, folder and argument names (all *provisional*), and the staging path.
- Where each project's recipe lives, within the rule above.
- Whether a write session is a second recipe or a variant of one.
- The node install method and the exact network rules for each kit (from `sbx policy log`).
- Whether the config kit's logic is an inline hook or a script file shipped in the kit's image.
- How tests work for the kits: at least a scripted check, run by the developer or Claude, that creates a sandbox from the example recipe and checks the merged settings, the plugin list and the mode, then removes it.

## Deferred

- `.env.local` secrets in sandboxed project folders (dotfiles `TODO.md`; `breckon`'s `TODO.md`).
- Kits for `dotnet`, `azure` and `cloudflare`, until a project needs them.
- Lifting `sbx/` into its own repo for the team, and publishing kits.
- From the trial: opencode, and the team's shared vaults and service accounts.
