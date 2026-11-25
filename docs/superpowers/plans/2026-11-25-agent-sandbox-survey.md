# Agent sandbox survey Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:executing-plans to implement this plan task-by-task. This is research: it reads docs and runs only the read-only checks listed here. It installs nothing and changes nothing on this machine or in any account. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Choose one or two ways to run coding agents in a sandbox, for a hands-on trial: somewhere the agent can't reach the developer's own logins, and gets only the credentials it's started with.

**Architecture:** Research each candidate against the same questions (below), record the answers in one comparison table with a source for each, then shortlist. The answers feed back into the credentials trial (`docs/superpowers/plans/2026-11-25-credentials-trial.md`), which is on hold until this is done.

**Tech Stack:** docs and release pages only; web research through subagents.

**Spec:** none written; the requirements below were agreed in conversation on 2026-11-25.

## Requirements

- **Platforms:** Windows and WSL now; macOS too if it's to be recommended to the team.
- **Works with any agent:** Claude Code, opencode and other CLIs. Not Claude Code's own sandbox.
- **Keeps the agent away from the developer's logins:**
  - Windows programs run from WSL through `/mnt/c`, such as the Windows `az`, which runs with the developer's full and sometimes elevated login
  - the developer's 1Password session (`op` / `op.exe`)
  - login caches and config folders such as `~/.azure`, `~/.storyblok` and `%USERPROFILE%\.azure`
- **Credentials:**
  - **At start:** the credentials a project needs (read-only by default, or a write set for one session) can be passed in when the sandbox starts. This is the decision recorded in the credentials trial: writes are approved once per session.
  - **Kept outside (a plus, not required):** credentials can stay outside, with the agent seeing placeholders and something outside adding the real token to allowed requests.
- **Day-to-day development still works:**
  - project files edited from the host (VS Code)
  - git
  - dev servers reachable through the machine's dev proxy (`dev-proxy/README.md`)
  - the agent's own sign-in (e.g. a Claude subscription) works inside

## Candidates

The developer named the first three. "devvm" and "unkernel" need identifying first: find the project each name refers to and confirm it with the developer before researching it.

| Candidate | Kind |
|---|---|
| Docker Sandboxes | containers or microVMs for agents, from Docker |
| devvm | to identify |
| unkernel | to identify |
| Dev Containers (the `devcontainer` CLI and VS Code) | containers described by `devcontainer.json` |
| A separate WSL distro per agent, with Windows interop and automount off | WSL's own isolation |
| Anthropic sandbox-runtime (`srt`) | wraps any command with bubblewrap (Linux) or Seatbelt (macOS) |
| container-use (Dagger) and microsandbox | names to check: agent sandboxes seen in passing, not yet verified |
| Credential brokers: fnox proxy, varlock proxy, Executor | not sandboxes; they hold credentials outside a sandbox and add them to requests |

Add any others the research turns up that meet the platform requirement, saying where each was found.

## Questions for each candidate

1. **Platforms:** native Windows, WSL 2, macOS. What it needs installed (Docker Desktop, Hyper-V, a VM), and whether that needs administrator rights.
2. **What the agent can reach:** host files (all of them, or only mounted folders), Windows programs through interop, the host's `localhost` and network, outbound internet (and whether it can be limited to listed domains). Which of these are on by default.
3. **Getting credentials in:** environment variables at start, mounted files, a built-in secret or credential feature, a proxy that adds credentials. Whether different sets can be chosen per start (read or write).
4. **Approval from outside:** can anything on the host be asked to approve an action from inside the sandbox?
5. **Development:** how project files are shared (bind mount, copy, sync) and how fast; VS Code; git and its signing; ports for dev servers; the agent's own sign-in.
6. **Maturity and cost:** licence, latest version and release date, how active it is. Licensing terms for company use (e.g. Docker Desktop needs a paid subscription in larger companies; check whether that applies and whether the company already has one, which is the developer's question to ask).

---

### Task 0: Take stock

**Files:** none.

- [x] **Step 1: Claude runs these read-only checks** (approved with this plan) and records the results under **Already present**:
  - `wsl.exe -l -v` (distros and WSL version)
  - `cat /etc/wsl.conf` (interop and automount settings)
  - `command -v docker podman devcontainer bwrap srt`
  - `cmd.exe /c "where docker"`, then `docker version --format '{{.Client.Version}} {{.Server.Version}}'` if Docker is found
  - `ls "/mnt/c/Program Files/Docker" 2>&1 | head -3`
- [x] **Step 2: Ask the developer:**
  - What "devvm" and "unkernel" are, if they have links.
  - Whether the company has a Docker subscription.
  - Whether a Mac is available for testing later.

### Task 1: Research the candidates

**Files:**
- Modify: this plan, filling in **Comparison** and **Sources**

- [x] **Step 1: Research in parallel:** send one research subagent per two or three candidates, each briefed with the Requirements, the six Questions, and these guardrails:
  - read docs only
  - install and run nothing
  - never fetch authenticated pages
  - cite a URL for every fact
  - say "not documented" rather than guess
- [x] **Step 2: Check what comes back:** check each claim the shortlist will rest on against its source yourself. Mark anything only a vendor blog states as such.
- [x] **Step 3: Fill in the Comparison table:** one row per candidate, one column per question. Each cell is a short answer: ✓, ✗ or partial, with a few words.

### Task 2: Shortlist and feed back into the credentials trial

**Files:**
- Modify: this plan (**Result**), `docs/superpowers/plans/2026-11-25-credentials-trial.md`, `TODO.md`

- [x] **Step 1: Shortlist:** pick one or two candidates for a hands-on trial, with the reasons and what each gives up. Say what a trial would need from the developer: installs, administrator rights, licences.
- [x] **Step 2: Write down what the shortlist means for the credentials trial:**
  - how credentials get in (environment variables at start, or a broker)
  - whether the age-encrypted read-only set still makes sense
  - whether a credential broker (fnox proxy, varlock proxy, Executor) earns a place

  Propose the edits to the credentials trial's Goal, Architecture, Review Focus and Tasks 4 and 5, and make them once the developer agrees.
- [x] **Step 3: List what was deferred** during the survey, for the developer to decide on.

## Already present

Checked 2026-11-25:
- **WSL:** distros `Debian` (default, WSL 2) and `docker-desktop` (WSL 2), both running.
- **`/etc/wsl.conf`:** only `[boot] systemd=true`. Interop and automount are on by default, and the Windows `PATH` is added to WSL's.
- **Docker Desktop:** installed on Windows, client and server 29.9.3. In WSL, `docker` is Docker Desktop's integration (`/usr/bin/docker` points into `/mnt/wsl/docker-desktop/cli-tools`). The old `docker sandbox` command says it "is deprecated and has been removed", and points to Docker Sandboxes as a separate product.
- **Not installed in WSL:** `podman`, `devcontainer`, `bwrap`, `srt`.
- **From the developer:**
  - devvm is https://devvm.dev/ and unkernel is https://unkernel.dev/.
  - The company has no Docker subscription, and is small.
  - No Mac is available. Hands-on trials cover Windows and WSL. macOS is researched and documented alongside them, and a colleague tests it on their Mac once the developer is happy with the result.

## Comparison

Researched 2026-11-25 from public docs; nothing was installed or run. ✓ = documented, ✗ = documented as missing, ? = not documented. All macOS details are documented but untested. Sources are listed below.

| Candidate | 1. Platforms (admin) | 2. What the agent can reach | 3. Credentials in | 4. Approval from outside | 5. Development | 6. Maturity, cost |
|---|---|---|---|---|---|---|
| **Docker Sandboxes (`sbx`)** | Windows 11 x64 ✓ (Windows Hypervisor Platform, enabled once as admin; CLI installs per-user with winget); macOS 14+ Apple silicon ✓; Linux: Ubuntu 24.04+ only; running from inside WSL ? (it can work on repos in WSL from Windows) | microVM per sandbox: only mounted folders, no Windows interop, no host `localhost` unless a port is allowed; outbound denied by default, with domain allowlists | Placeholder in the sandbox, real value added to request headers by the host proxy ✓; custom secrets for any host (experimental); resolved on the host from `op://` or a command ✓; per-sandbox scope ✓; `-e`/`--env-file` ✓ | ✓ Blocked requests queue on the host for `sbx policy approval respond` | Folder shared live (direct mode) or a private clone; VS Code on the host or over SSH; ports with `--publish`; host SSH agent forwarded by default; agent signs in inside | Proprietary, v0.54.1 (24 Nov), very active, pre-1.0; free locally, including commercial use; needs a Docker account |
| **microsandbox** | Windows preview (Windows Hypervisor Platform, admin); Linux KVM; macOS Apple silicon; WSL as host ? | microVM: mounts only; host, LAN and loopback blocked by default; egress allowlists | Placeholder injection per host ✓ (from host env vars) | ? | Mounts, ports; sign in inside; no VS Code guide | Apache-2.0, v0.8.2, "beta… expect breaking changes" |
| **Anthropic sandbox-runtime (`srt`)** | Linux/WSL 2 (bubblewrap) ✓, macOS (Seatbelt) ✓, Windows alpha (admin install) | Writes and network denied by default; **reads allowed by default** (`~/.azure` etc. must be denied); Windows interop through `/mnt/c` ? (Unix sockets are blocked on Linux, which may stop it, untested) | Env vars and files can be masked, with the real value added for listed hosts (needs a TLS-intercepting CA) | ✗ (Claude Code adds prompts; srt alone has none) | Runs in place, no VM; local dev ports awkward on Linux | Apache-2.0, "beta research preview", no releases |
| **fnox proxy** (credential broker) | Proxy: Linux, macOS; `--sandbox`: Linux (bwrap), macOS; Windows: `--sandbox` errors, proxy untested | Strict egress by default; with `--sandbox`, home is readable apart from a hidden list | Placeholders; real value per domain, header or query, method and path ✓; short-lived leases ✓ | ✗ | Any CLI; reaching it from a container needs CA and proxy variables passed in | Part of fnox v1.50.0 |
| **varlock proxy** | Sandbox macOS only, or Docker/Podman on Linux; Windows ? | Egress permissive by default | Placeholders, per domain | Planned | — | "Early preview" |
| **Executor** (MCP broker) | Windows, macOS, Linux | Not a sandbox | Credentials stay in Executor, for its MCP and API tools only; nothing for CLIs | ✓ Per tool | — | Beta (2.0.0-beta.74) |
| **Dev Containers** | Windows through Docker Desktop or Docker Engine in WSL; macOS; Linux | Mounted folders only, but **VS Code forwards the host's git credential helper and SSH agent**; egress open (an allowlist needs your own iptables or Docker Business) | Env vars, env files, mounts; no secrets store or proxy | ✗ | Best: VS Code inside, ports, git | MIT spec and CLI; Docker Desktop free for <250 staff and <$10M revenue, or Docker Engine in WSL |
| **Separate WSL distro** | Windows only | Can turn off interop and automount per distro, but root can undo both; all distros share one kernel, `localhost` and `/mnt/wsl` | Env vars only | ✗ | VS Code Remote-WSL | Built into Windows |
| **devvm** | macOS 13+ Apple silicon, Linux (QEMU/KVM); **Windows and WSL ?** | VM, project folder only, allowlist egress by default | Placeholder proxy for Claude, GitHub and agent logins; custom secrets ? | ? | VS Code over SSH, ports forwarded | MIT, v0.1.0 (6 Nov 2026) |
| **container-use** | Docker + git; Windows ? | **The agent stays on the host**; only its MCP tool calls run in containers | Env vars in the container | ✗ | Branch per environment | Apache-2.0, v0.4.2 (Aug), uneven activity |
| **unkernel** | Browser or Node | Not an agent sandbox: a Linux kernel compiled to WebAssembly | — | — | — | GPL-2.0/MIT, experimental |

Also found, none documented for both Windows/WSL and macOS: mattolson/agent-sandbox (Docker + mitmproxy, macOS), agentkernel (Linux, macOS), Infisical Local Agent Proxy (deprecated).

## Sources

- **Docker Sandboxes:**
  - https://docs.docker.com/ai/sandboxes/install/ (checked: Windows 11 x64 and Windows Hypervisor Platform from an elevated PowerShell; "You can install it without administrator privileges"; "You don't need Docker Desktop or Docker Engine to use `sbx`"; Ubuntu 24.04+ only)
  - https://docs.docker.com/ai/sandboxes/configuration/credentials/ (checked: "the sandbox sees only a sentinel"; custom secrets "are experimental"; `--ref 'op://…'`; "Sandbox-scoped secrets take precedence over global secrets"; custom secrets replace "only… HTTP request headers")
  - https://docs.docker.com/ai/sandboxes/faq/ (checked: "free to use, including for commercial and professional work"; `-e`/`--env-file` since 0.39.0; "The sandbox itself is the safety boundary")
  - https://docs.docker.com/ai/sandboxes/troubleshooting/ (checked: WSL mentioned only for clone mode against `\\wsl.localhost` paths, and for secret storage)
  - https://docs.docker.com/ai/sandboxes/architecture/, https://docs.docker.com/ai/sandboxes/security/, https://docs.docker.com/ai/governance/local/network-rules/, https://docs.docker.com/ai/governance/local/approvals/ (search results only), https://docs.docker.com/ai/sandboxes/workflows/git/, https://docs.docker.com/ai/sandboxes/integrations/vscode/, https://github.com/docker/sbx-releases
- **microsandbox:** https://docs.microsandbox.dev/troubleshooting/windows.md (checked: "Windows support is currently in preview"; Windows Hypervisor Platform "is separate from VirtualMachinePlatform, which Docker Desktop and WSL2 commonly enable"), https://docs.microsandbox.dev/sandboxes/secrets.md, https://docs.microsandbox.dev/networking/overview.md, https://github.com/superradcompany/microsandbox
- **sandbox-runtime:** https://github.com/anthropic-experimental/sandbox-runtime, https://code.claude.com/docs/en/sandboxing
- **fnox, varlock, Executor:** https://fnox.jdx.dev/guide/proxy.html, https://varlock.dev/guides/proxy/, https://varlock.dev/guides/proxy/sandboxing/, https://executor.sh/docs, https://executor.sh/docs/mcp
- **Dev Containers:** https://containers.dev/implementors/json_reference/, https://code.visualstudio.com/remote/advancedcontainers/sharing-git-credentials, https://code.claude.com/docs/en/devcontainer, https://docs.docker.com/subscription/desktop-license/
- **WSL:** https://learn.microsoft.com/en-us/windows/wsl/wsl-config, https://learn.microsoft.com/en-us/windows/wsl/about, https://learn.microsoft.com/en-us/windows/wsl/networking
- **devvm, container-use, unkernel:** https://devvm.dev/, https://devvm.dev/docs/safety/network/, https://container-use.com/quickstart, https://github.com/pithings/unkernel

## Result

### Shortlist

1. **Docker Sandboxes (`sbx`): first choice for a hands-on trial.**
   - **Why:** it's the only candidate that meets every requirement in its docs on Windows and macOS. The agent is in a microVM with no Windows interop, no `op` session and no `~/.azure`, and outbound traffic is denied by default. Credentials stay on the host and are added to allowed requests. Requests the policy doesn't allow queue on the host for approval. It's free for local use and needs neither Docker Desktop nor a subscription.
   - **What it gives up:**
     - proprietary and pre-1.0, with frequent changes
     - needs a Docker account
     - custom secrets are experimental
     - credentials are only added to request headers
     - running it from inside WSL isn't documented, so in WSL it would be the Windows `sbx` working on a WSL folder, which needs testing
     - the agent's own permission prompts are off by default; they can be turned back on
   - **What a trial needs from the developer:** turning on Windows Hypervisor Platform (admin, possibly a restart), `winget install -h Docker.sbx` (no admin), and a Docker account sign-in. Not documented: whether Windows Hypervisor Platform clashes with WSL 2 or Docker Desktop (microsandbox's docs say they're separate features).
2. **sandbox-runtime (`srt`) with fnox's proxy, inside WSL: open-source fallback.**
   - **Why:** no VM, works with any CLI, and runs on Linux/WSL 2 and macOS. fnox's proxy keeps credentials outside the agent and adds them per domain, method and path, with short-lived leases.
   - **What it gives up:**
     - both are beta
     - reads are allowed by default, so every login cache has to be listed
     - whether it blocks Windows interop is untested
     - native Windows is alpha (srt) or unsupported (fnox `--sandbox`)
     - no approval from outside
3. **Not shortlisted:**
   - **microsandbox:** close to `sbx`, but its Windows support is a preview and it's beta with breaking changes. Reserve.
   - **devvm:** no Windows or WSL. Worth suggesting to macOS colleagues later.
   - **Dev Containers:** no egress control or proxy, and forwards git credentials by default. Best developer experience, so a fallback if both shortlisted options fail.
   - **A separate WSL distro:** not a firm boundary, but cheap. Could be a layer under option 2.
   - **container-use:** the agent isn't isolated.
   - **unkernel:** not an agent sandbox.
   - **varlock proxy:** too early.
   - **Executor:** only for MCP and API tools. Look again if MCP credentials become the gap.

### What this means for the credentials trial (applied 2026-11-25: the trial was rewritten around `sbx`)

- **With `sbx`, credentials go in two ways:**
  - **As placeholders, added by the host proxy (custom secrets per sandbox):** this fits services that authenticate with a header, like Cloudflare and Storyblok's APIs.
  - **As plain environment variables with `-e`/`--env-file`:** for tools that need the value itself, such as `az login --service-principal`, whose credentials don't travel in a header. Plain variables are visible to the agent, which is acceptable for the read-only set.
- **Secrets are resolved on Windows by the Windows `sbx`** through `op://` references or a command. The 1Password desktop app on Windows is then used directly, with no `op.exe` from WSL, and the read-only set can live in the Employee vault with no age key on disk.
- **Open question: is fnox still needed?** `sbx` secrets per sandbox and `op://` references may cover per-project, read or write. fnox would still be used when the developer runs CLIs outside a sandbox, and for short-lived Cloudflare tokens (`sbx secret set-custom --command 'fnox …'` could combine the two).
- **The trial's Tasks 4 and 5 become:**
  - start a sandbox for the test project with the read-only set
  - start one with the write set
  - check that the agent sees placeholders, that reads work, that writes fail with the read-only set and work with the write set
  - check that the agent can't reach the Windows `az`, `op` or `~/.azure`

### Deferred during the survey

- Whether Windows Hypervisor Platform coexists with WSL 2 and Docker Desktop: becomes a step in the `sbx` trial.
- devvm for macOS colleagues: revisit when the colleague tests on their Mac.

## Addenda

