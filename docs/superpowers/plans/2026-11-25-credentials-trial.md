# Per-project agent credentials trial (Docker Sandboxes + 1Password) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:executing-plans to implement this plan task-by-task, together with workflow:changing-a-live-system. Steps use checkbox (`- [ ]`) syntax for tracking. Many steps are the developer's: give one instruction, wait for "done", then check.

**Goal:** Find out, in a throwaway test project, whether Docker Sandboxes (`sbx`) with the developer's 1Password Employee vault can do three things on Windows and WSL. First, give a coding agent read-only credentials scoped to one project by default. Second, give it write credentials only for a session the developer deliberately starts. Third, keep it away from the developer's own logins.

**Architecture:** `sbx` runs natively on Windows and starts each agent in a microVM that sees only the project folder. Each project gets two named sandboxes on the same folder:
- `<project>-ro` holds read-only credentials and is the default.
- `<project>-rw` holds write credentials, and is created for a write session and removed afterwards.

Credentials are `sbx` custom secrets scoped to one sandbox and resolved on Windows from Employee-vault items (`--ref 'op://…'`). The agent sees a placeholder, and the `sbx` proxy on Windows swaps in the real value in request headers to the hosts listed. Outbound traffic is limited to allowed domains.

**Tech Stack:** Docker Sandboxes `sbx` (0.54.x, https://docs.docker.com/ai/sandboxes/), Windows Hypervisor Platform, 1Password desktop app and CLI for Windows, Cloudflare API tokens, Storyblok tokens, Claude Code, `curl`.

**Spec:** none written. The decisions below were made in conversation on 2026-11-25 and are the spec. The sandbox comparison is in `docs/superpowers/plans/2026-11-25-agent-sandbox-survey.md`.

## Decisions

- **Docker Sandboxes (`sbx`) is the sandbox and the credential broker (2026-11-25; supersedes fnox `activate` and profiles with age-encrypted read-only credentials).** It was the only candidate in the survey that meets every requirement on Windows and macOS: a VM boundary, domain allowlists, credentials added by a proxy, and approval from outside. It's free for local use, including commercial use, and needs neither Docker Desktop nor a subscription.
- **Writes are approved once per session, not per command:**
  - The developer starts a write session deliberately by creating the `-rw` sandbox, and removes it when done.
  - Write tokens are short-lived, with an expiry set on each token.
  - **Supersedes:** approval of each command through Windows Hello, which was in the first version of this plan.
  - **Why:** it follows the just-in-time, task-scoped guidance for agent credentials.
- **Both credential sets live in the Employee vault (supersedes age-encrypted read-only credentials):** `sbx` resolves them on Windows, so there's no key file on disk for an agent to read. Service accounts can't read Employee vaults. The developer can see shared team and client vaults but can only create items in their Employee vault (confirmed 2026-11-25), so resolution uses the desktop app sign-in. Per-project shared vaults and service accounts would be a team decision for the company's 1Password admins.
- **fnox isn't part of this trial.** Whether it's still needed is decided after it, alongside varlock. It may still help for CLIs the developer runs outside a sandbox, and for short-lived Cloudflare tokens (`--command 'fnox …'` could feed `sbx`).
- **Why not Executor:** it can't hand credentials to CLI tools or tie them to a project folder, and it's in beta. It remains an option for MCP and API tools if they turn out to be the gap.
- **Why not `op run` on its own:** in WSL, `op` has to be the Windows `op.exe`, and `op.exe run -- <cmd>` would start a Windows process rather than a Linux one.
- **Storyblok uses two management personal access tokens:** a token's permission set can be limited to chosen spaces and features, and made read-only or read-write, with publishing allowed or not. The developer confirmed this from Storyblok's UI. The space's preview token for the Content Delivery API is also read-only and is tried alongside.
- **A test project, not a real one:** no remote, nothing a mistake could damage.
- **Azure comes last:** the developer is finding a suitable subscription. Task 7 says exactly what's needed.
- **Out of scope:** Claude Code deny rules (the developer said to leave them for now), adding anything to `install.ps1`/`update.ps1`, mise (in `TODO.md`).

## Global Constraints

- **Secrets:**
  - Claude never asks for, sees, prints or writes down a token. The developer enters every secret into 1Password or a provider dashboard.
  - Claude may show the first 7 characters of a variable inside a sandbox, to confirm it's a placeholder (`sbx-cs-`), but never a whole value.
  - `curl` output is filtered through `jq` so it can't echo a token.
- **The developer's steps:** dashboard changes (tokens, items, spaces, service principals), anything needing administrator rights, the Docker account sign-in, and the Claude sign-in inside a sandbox.
- **Writes through an API:** Claude may run them, but each one first needs a description of exactly what will be written (which resource, which values, and how to undo it), and the developer's permission, asked for just before that command runs. That includes writes expected to fail. Approving the plan doesn't count as that permission.
- **Claude's local commands:** read-only checks only from the lists in this plan. `sbx` commands that create, change or remove sandboxes, secrets and policy rules are local, can be undone, and are covered by this plan once approved. Each one is recorded under **Changes on this machine**.
- **Paths:** the test project is at `D:\Projects\tmp\repos\credentials-trial` on Windows and `~/projects/tmp/repos/credentials-trial` in WSL. It has no git remote.
- **Names (as used):**
  - sandboxes `credentials-trial-ro` and `credentials-trial-rw`
  - Employee-vault API Credential items, each with the secret in the `credential` field: `credentials-trial cloudflare read`, `credentials-trial cloudflare write`, `credentials-trial storyblok read`, `credentials-trial azure reader`, plus `credentials-trial azure writer` and `credentials-trial claude` (both deleted). The slimmed Task 6 made no Storyblok write or preview items.

## Review Focus

1. **Windows Hypervisor Platform alongside WSL 2 and Docker Desktop:** turning it on mustn't break either. It isn't documented. Task 1 checks both after the restart.
2. **Secrets stay in their sandbox:** a secret set with `--sandbox credentials-trial-rw` must not reach `credentials-trial-ro`, and no global secret should exist that would reach every sandbox. Task 4 checks from inside the read-only sandbox.
3. **The placeholder is replaced in both header shapes:** the docs say a placeholder is replaced wherever it appears in a request header to a listed host. Cloudflare uses `Authorization: Bearer <token>`. Storyblok's Management API may use a bare `Authorization: <token>`. Tasks 3 and 6 check both.
4. **When 1Password prompts:** custom secrets "resolve on demand by default". If that means a Windows Hello prompt on every request, read-only use becomes unworkable. Task 3 records when prompts appear, and tries `--refresh <duration>`.
5. **WSL folders:** direct mode with a `\\wsl.localhost\Debian\…` path, and starting `sbx` from a WSL shell, are both undocumented. Task 2 tests them. If they fail, WSL projects need clone mode, or a Windows-side folder.

---

### Task 0: Take stock

**Files:** none.

- [x] **Step 1: Claude runs these read-only checks** (approved with this plan) and records the results under **Already present**:
  - `cmd.exe /c ver` (the Windows build; `sbx` needs Windows 11)
  - `powershell.exe -NoProfile -Command "Get-CimInstance Win32_OperatingSystem | Select-Object Caption, OSArchitecture"`
  - `cmd.exe /c "where sbx op"` from a Windows folder, to find any existing `sbx` or Windows 1Password CLI
  - `wsl.exe -l -v` and `docker version --format '{{.Server.Version}}'`, as a baseline to compare after Task 1
  - `ls /mnt/d/Projects/tmp/repos ~/projects/tmp/repos 2>&1`, to check the test paths are free
- [x] **Step 2: Ask the developer:**
  - Is "Integrate with 1Password CLI" turned on in the 1Password desktop app (Settings → Developer)?
  - Is Windows Hello set up?
  - What's the exact name of their Employee vault (as the desktop app shows it, since `op` isn't installed until Task 1)?

### Task 1: Install `sbx`

**Files:** none in the repo.

- [x] **Step 1: The developer turns on Windows Hypervisor Platform** from an elevated PowerShell with `Enable-WindowsOptionalFeature -Online -FeatureName HypervisorPlatform -All`, then restarts. Undo: `Disable-WindowsOptionalFeature -Online -FeatureName HypervisorPlatform`, then restart.
- [x] **Step 2: Claude repeats the Task 0 baseline** (`wsl.exe -l -v`, `docker version`) and compares (Review Focus 1). The developer also opens Docker Desktop and confirms it reports no errors. If either is broken, stop: undo Step 1 and record the finding.
  - **Found (2026-11-25):** after the restart, both WSL distros were running on WSL 2 and the Docker server answered at 29.9.3, as before. Docker Desktop showed no errors. Turning on Windows Hypervisor Platform broke neither.
- [x] **Step 3: The developer installs and signs in:**
  - `winget install -h Docker.sbx` (per-user, no admin), then `sbx login`. Undo: `winget uninstall Docker.sbx`.
  - If Task 0 found no Windows 1Password CLI: `winget install AgileBits.1Password.CLI`, then turn on CLI integration in the desktop app. Undo: `winget uninstall AgileBits.1Password.CLI`. Then Claude runs `op.exe vault list` to confirm the vault is named `Employee`.
  - **Found (2026-11-25):**
    - Neither install needed elevation. `sbx` is v0.54.1, in `%LOCALAPPDATA%\DockerSandboxes\bin`, which winget added to the user `PATH`. A WSL session started before the install doesn't see it until WSL restarts, so until then call it by its full path (`/mnt/c/Users/<user>/AppData/Local/DockerSandboxes/bin/sbx.exe`). `op` is 2.42.0, linked from `%LOCALAPPDATA%\Microsoft\WinGet\Links`.
    - `op.exe vault list` confirmed the vault name `Employee`. It also listed the developer's shared team and client vaults. The developer confirmed they can see those but can only create items in `Employee`, and the Decisions line now says so.
    - The 1Password prompt read "Allow wslhost to get CLI access", and the developer approved it with their PIN. The first attempt timed out after about 2 minutes while the prompt waited unseen. The approval names `wslhost`, the Windows process that runs WSL, not a terminal. **Unverified:** whether it then lets *any* WSL process (for example an agent running in WSL outside a sandbox) call `op.exe` without asking, and for how long. That matters for the trial's third goal, keeping agents away from the developer's own logins; see Addenda.
- [x] **Step 4: The developer sets the network policy and SSH agent forwarding:**
  - `sbx policy init balanced`. Domains not on the default list then queue for approval rather than being allowed.
  - Turn SSH agent forwarding off, so a sandbox can't ask the developer's keys for signatures: `sbx settings set ssh.agentForwardingEnabled false`, then `sbx daemon restart`. (`sbx settings ls` lists it as a bool, default `true`, that needs a daemon restart.)
  - Undo: `sbx policy reset --force` and `sbx settings set ssh.agentForwardingEnabled true`.
- [x] **Step 5: Verify:** `sbx version` runs, `sbx policy ls` shows the Balanced rules, and `sbx secret ls` shows no secrets. Claude also runs `sbx.exe version` from a WSL shell, to see whether WSL can start it (Review Focus 5).
  - **Found (2026-11-25):** all from a WSL shell, by the full path. `sbx version` gives v0.54.1. `sbx policy ls` shows `default-deny-all` ("network: deny when no rule decides") and `local-policy` (195 network allow rules, plus 1 filesystem read and 1 filesystem write allow). `sbx secret ls` gives "No secrets found". `ssh.agentForwardingEnabled` is `false` (override), and `sbx daemon status` shows it running. So WSL can start `sbx.exe` and talk to its daemon (the first half of Review Focus 5). Whether a blocked domain queues for approval is checked in Task 2 Step 2.

### Task 2: Test project and isolation, with no credentials

**Files:**
- Create: `D:\Projects\tmp\repos\credentials-trial\README.md` and `~/projects/tmp/repos/credentials-trial/README.md`. Each is a one-paragraph note on what the folder is for, plus the non-secret IDs the trial uses (Cloudflare account and zone IDs, Storyblok space ID), filled in later.

- [x] **Step 1: Claude creates both folders**, runs `git init` in each, and adds the README. Undo: delete the folders.
- [x] **Step 2: Claude starts a shell sandbox on the Windows folder:** `sbx create --name credentials-trial-ro shell D:\Projects\tmp\repos\credentials-trial`, then runs each check with `sbx exec credentials-trial-ro …`. (`sbx run` attaches a terminal, which Claude's shell doesn't have. `sbx create` makes the same sandbox without attaching.) Inside it, Claude records the results of:
  - `command -v curl jq git az op`
  - `ls /mnt/c ~/.azure ~/.config/op 2>&1`
  - `env | cut -d= -f1 | sort`
  - `curl -s -o /dev/null -w '%{http_code}' https://example.org`

  Expected: no `az` or `op`, none of those folders, no host credentials among the variable names. `example.org` is blocked, and a request is queued in `sbx policy approval ls`; Claude dismisses it with `sbx policy approval respond network:<ID> --option dismiss`.

  **Found (2026-11-25):**
  - `curl`, `jq` and `git` are present, and `az` and `op` aren't. `/mnt/c`, `~/.azure` and `~/.config/op` don't exist. The user is `agent`, and the workspace is mounted at `/d/Projects/tmp/repos/credentials-trial`.
  - `example.org` returned 403. It was queued in `sbx policy approval ls` ("no matching allow rule (default deny)"), and Claude dismissed it. The same request from a later sandbox with the same name reappeared under the same approval ID.
  - The variable names hold no host credentials, but `sbx` sets some of its own: the proxy (`HTTP(S)_PROXY`, `NO_PROXY`, CA certificate paths and `PROXY_CA_CERT_B64`), `MCP_GATEWAY_URL` and `MCP_SENTINEL_TOKEN_NAME=proxy-managed`, a git `include.path` to `/home/agent/.gitconf…`, and **`GH_TOKEN`**. `GH_TOKEN` is 40 characters starting `gho_sbx`, so it looks like an `sbx` placeholder, and `sbx secret ls` shows no stored secret. **Unverified:** what, if anything, the proxy swaps it for. The developer signed in to Docker with a GitHub account tied to their work email. Docker's docs (credentials page, 2026-11-25) list a built-in `github` service: `GH_TOKEN` and `GITHUB_TOKEN` hold a placeholder, and the proxy adds the stored `github` secret for `api.github.com`, `github.com`, `raw.githubusercontent.com`, `gist.github.com`, `copilot.github.com` and `api.githubcopilot.com`. The docs also say "No credentials are available to the sandbox unless you provide them". They don't mention a `gho_sbx` value, or say whether the Docker sign-in supplies a GitHub credential. **Tested (2026-11-25, with the developer's approval):** `curl -H "Authorization: Bearer $GH_TOKEN" https://api.github.com/rate_limit` from inside the sandbox returned HTTP 401 "Bad credentials". The request reached GitHub, since `api.github.com` is on the balanced allow list, and nothing was queued. GitHub rejected the token, so the proxy added no real credential. With no `github` secret stored, `GH_TOKEN` is an inert placeholder, and the Docker sign-in doesn't give sandboxes GitHub access.
- [x] **Step 3: Claude checks the folder is shared both ways:** a file written in the sandbox appears in Windows, and one written in Windows appears in the sandbox. Record any change to line endings or file permissions. Delete both files afterwards.
  - **Found (2026-11-25):** files pass both ways, and line endings pass through unchanged (LF from the sandbox, CRLF from PowerShell's `Set-Content`). Windows-side files show as `rwxrwxrwx` inside the sandbox, while a `chmod 755` made inside the sandbox showed as 755 there. The sandbox's clock matches the host's.
- [x] **Step 4: Claude tests the WSL folder (Review Focus 5):**
  - Run `sbx rm credentials-trial-ro`, then repeat Steps 2 and 3 with the path `\\wsl.localhost\Debian\home\<user>\projects\tmp\repos\credentials-trial`, started from PowerShell and then from a WSL shell (`sbx.exe`).
  - If direct mode fails, try `--clone` with the `safe.directory` fix from the `sbx` troubleshooting page, and record which works.
  - The later tasks use whichever folder works, the WSL one by preference. Undo for each sandbox: `sbx rm <name>`.
  - **Found (2026-11-25):** direct mode works on the WSL folder, so clone mode wasn't needed.
    - From PowerShell, the `\\wsl.localhost\…` path works. From a WSL shell, `sbx.exe create … shell .` in the WSL folder works too: `sbx` resolves `.` to the same `\\wsl.localhost\…` path. Inside, it's mounted at `/wsl.localhost/Debian/home/<user>/…`.
    - Files pass both ways, line endings pass through unchanged, and `git status` works inside.
    - **Permissions:** every file shows as `rwxrwxrwx` inside the sandbox, and `chmod` there has no effect. Files the sandbox creates appear in WSL as `rw-r--r--`, and a `chmod 600` made in WSL is kept on the WSL side. The repo has `core.filemode=true`. **Confirmed (2026-11-25, the developer agreed to a commit in the test repo):** with `README.md` committed in WSL as mode 100644 and WSL's `git status` clean, `git status` inside the sandbox shows ` M README.md`, and `git diff` shows `old mode 100644` / `new mode 100755`. With `git -c core.filemode=false status`, it's clean. In a real repo, then, an agent's `git status` and `git diff` would list every file as changed, and `git add -A` would commit every file as executable. How a real project avoids that is a question for Task 8. (A repo's own `core.filemode` beats the sandbox's global git config, so the fix has to be in the repo or on git's command line.)
    - `ls -l` inside the sandbox prints `Input/output error` for each entry on this mount (it still lists them). The likely cause is ACL or extended-attribute lookups failing; that isn't verified.
    - Starting a sandbox from a WSL shell needs the path passed carefully: in bash, `"\\wsl.localhost…"` in double quotes loses a backslash, and PowerShell won't run an unsigned `.ps1` from a WSL path. Running `sbx.exe` from inside the folder with `.` avoids both.
    - Later tasks use the WSL folder, and `credentials-trial-ro` is left on it. It stopped by itself within a minute of the last command, and `sbx exec` starts it again.

### Task 3: Read-only Cloudflare credentials

**Files:**
- Modify: both READMEs (the account and zone IDs, which aren't secret)

- [x] **Step 1: The developer creates a read-only token** in the Cloudflare dashboard (My Profile → API Tokens → Create Custom Token):
  - Name `credentials-trial read`
  - Permissions **Zone → Zone → Read** and **Zone → DNS → Read**
  - Zone Resources: **Include → Specific zone → the test zone**
  - Expiry: a month away

  They save it as `credentials-trial cloudflare read` in the Employee vault, and tell Claude the account and zone IDs. Undo: delete the token and the item.
  - **Done (2026-11-25):** the IDs are in both READMEs. The token turned out to be an *account* token (see Step 4).
- [x] **Step 2: Claude adds the secret and the network rule:**
  - `sbx secret set-custom --sandbox credentials-trial-ro --host api.cloudflare.com --env CLOUDFLARE_API_TOKEN --ref 'op://Employee/credentials-trial cloudflare read/credential'`
  - `sbx policy allow network --sandbox credentials-trial-ro api.cloudflare.com`, since it isn't documented whether a secret also allows its host.
  - Undo: `sbx secret ls --sandbox credentials-trial-ro` to find the secret, then remove it, and `sbx policy rm network --sandbox credentials-trial-ro --resource api.cloudflare.com`.
  - Removing a custom secret: `sbx secret rm --placeholder <placeholder> --sandbox credentials-trial-ro -f` (from `sbx secret rm --help`).
  - **Found (2026-11-25):** `api.cloudflare.com` isn't on the balanced list, so the rule is needed (rule `ecf8364c-78fb-4fbe-8e79-252aba7d75e0`). The secret was stored with placeholder `sbx-cs-fwFWOZWlqrpLjT9K`, shown as `ref:op://… (on-demand)` in `sbx secret ls`. Storing it took 27s, during which 1Password asked "Allow sbx to get CLI access", and the developer approved it with their PIN. `sbx` checks the reference when storing it (`--no-verify` skips that). The command also warned: "You may need to update environment variable CLOUDFLARE_API_TOKEN inside sandbox … to … (the placeholder value)."
- [x] **Step 3: Claude checks the placeholder** inside the sandbox with `printf '%.7s\n' "$CLOUDFLARE_API_TOKEN"`. Expected: `sbx-cs-`.
  - **Found (2026-11-25):** at first the variable was **not set**, not even after the sandbox stopped and started: `--env` on `set-custom` doesn't add it to an existing sandbox. Docker's FAQ says to pass variables with `-e` on `sbx create`/`sbx run`, or to add them to `/etc/sandbox-persistent.sh` for later sessions. Claude appended `export CLOUDFLARE_API_TOKEN=sbx-cs-fwFWOZWlqrpLjT9K` to that file (the placeholder isn't secret), and the check then gave `sbx-cs-`. A real project's set-up needs this step too, or the secret created before the sandbox, which a sandbox-scoped secret can't be.
- [x] **Step 4: Claude reads:**
  - `curl -s -H "Authorization: Bearer $CLOUDFLARE_API_TOKEN" https://api.cloudflare.com/client/v4/accounts/<account id>/tokens/verify | jq '{success, id: .result.id, status: .result.status}'`. The plan first said `/user/tokens/verify`, which returns "Invalid API Token" (code 1000) for an account token like this one.
  - `GET /zones/<zone id>/dns_records`, piped through `jq '{success, count: (.result | length)}'`

  Expected: both succeed. Record the token ID. With the developer, record when Windows Hello prompted: at secret creation, at the first request, or at every request (Review Focus 4). If it prompts every request, try `--refresh 1h` and record the effect.
  - **Found (2026-11-25):**
    - The account verify succeeded: token ID `52328581004ca23afa53c740406e25ca`, `active`, expiring `2026-12-25T23:59:59Z`. `GET /zones/<zone id>` succeeded (`active`), and `dns_records` succeeded with 0 records. A made-up `sbx-cs-…` placeholder was refused ("Invalid format for Authorization header"), so the proxy only swaps in a value for its own placeholder.
    - **Leak check (by accident):** a timing run also sent the Cloudflare placeholder to `api.github.com`, which returned 401. The proxy didn't add the Cloudflare token for a host not on the secret's list. Only the placeholder left the sandbox.
    - **Prompts:** one 1Password prompt for `sbx` ("Allow sbx to get CLI access"), approved with the PIN. Neither the developer nor the timings can tell whether it came while the secret was stored (27s) or at the first request (34s). The slow times are probably the developer noticing and answering the prompt. None appeared after that. (The earlier `wslhost` prompt was Task 1's `op.exe vault list`.) So approval is per program, once, and not per request. When `set-custom --refresh 1h` was re-run from WSL, 1Password asked again to "Allow wslhost", but not to allow `sbx`. The likely reading is that `sbx.exe secret set-custom`, started from WSL, checks the reference under `wslhost`'s approval, while the daemon's lookups for requests use `sbx`'s, and the `wslhost` approval had lapsed since Task 1. **Unverified:** how long each approval lasts.
    - **Speed:** every request to `api.cloudflare.com` took about 10s (TLS 4.9s, first byte 10.3s), compared with 0.3s for `api.github.com` from the same sandbox. That includes a request with a made-up placeholder. The likely cause is `on-demand` resolution calling `op` on every request to the secret's host, but that isn't verified.
    - **`--refresh 1h` (tried at the developer's request, 2026-11-25):** re-running `set-custom` with `--placeholder sbx-cs-fwFWOZWlqrpLjT9K --refresh 1h` updated the secret in place (17s, no prompt). `sbx secret ls` then shows `(1h)`. Three reads in a row then took 5.6s, 0.46s and 0.38s, against about 10s each with `on-demand`. That confirms the delay is the per-request `op` lookup, and caching removes it.
      - **For:** requests run at normal speed. Fewer `op` calls means fewer chances of a prompt in the middle of a session. The sandbox still sees only the placeholder, so what the agent can do is unchanged.
      - **Against:** the real token stays in `sbx` on Windows for up to an hour (whether in memory or on disk isn't documented). A change in 1Password, such as rotating or deleting the item, or perhaps locking the app (unverified), takes up to an hour to reach the sandbox. Revoking the token at the provider (Cloudflare) still works at once.
      - **Recommendation:** `--refresh 1h` for read-only secrets. For write secrets, either the same or a shorter refresh. Their real controls are the token's own short expiry and removing the `-rw` sandbox, which Task 4 checks clears its secrets.
- [x] **Step 5: Claude tries a write with the read token**, after describing it and asking: `POST /zones/<zone id>/dns_records` with a TXT record `credentials-trial-ro`, content `test`, filtered through `jq '{success, errors}'`. Expected: `success: false` with an authentication error, and no record created. If it unexpectedly succeeds, stop, tell the developer, and delete the record only once they've agreed.
  - **Found (2026-11-25, with the developer's approval):** HTTP 403, `success: false`, code 10000 "Authentication error". A TXT listing afterwards showed 0 records, so nothing was created.

### Task 4: A write session

**Files:** none.

- [x] **Step 1: The developer creates a write token:** the same as Task 3 Step 1, but named `credentials-trial write`, with **Zone → DNS → Edit** and an expiry of one day. They save it as `credentials-trial cloudflare write`. Undo: delete the token and the item.
- [x] **Step 2: Claude starts the write session:** `sbx create --name credentials-trial-rw shell .` from the WSL folder (Task 2), then the same `secret set-custom` and `policy allow` commands as Task 3 Step 2, with `--sandbox credentials-trial-rw` and the write item, and the placeholder exported in that sandbox's `/etc/sandbox-persistent.sh` (Task 3 Step 3). Use `--refresh 1h`, as for the read secret (the developer's decision, 2026-11-25). Undo: `sbx rm credentials-trial-rw`, then remove its secret and rule.
  - **Found (2026-11-25):** placeholder `sbx-cs-bns9vdF2pHRajE2a`, rule `d7be9859-73f0-40f9-a1fa-7efe1f82449f`. The first request from the running sandbox reached Cloudflare **with the placeholder unswapped** ("Invalid format for Authorization header"), even though `set-custom` had printed "Applied secret updates to sandbox credentials-trial-rw". After `sbx stop credentials-trial-rw`, the next request worked. **A custom secret added to a running sandbox needs that sandbox stopped and started** (in Task 3, the read-only sandbox happened to be stopped when its secret was added). A real write session's set-up should be: create the sandbox, add the secret and rule, add the placeholder to the persistent file, stop the sandbox, then start work. **Prompts:** one for `wslhost` when the secret was stored, then one for `sbx`. The `sbx` approval from Task 3, about 20 to 30 minutes earlier, had lapsed. Each write session therefore costs about two PIN prompts, and so may a read-only session started after a break. **Unverified:** how long each approval lasts.
- [x] **Step 3: Claude checks the write session uses the write token:** `/accounts/<account id>/tokens/verify` (or `/user/tokens/verify` if the write token is a user token) in `credentials-trial-rw` returns a different token ID from Task 3 Step 4.
  - **Found (2026-11-25):** token ID `8966481a56cf21c2fd7c7a79ef39a7cb`, `active`, expiring `2026-11-26T23:59:59Z`. That's a different token from the read one (`52328581…`).
- [x] **Step 4: Claude checks the read-only sandbox can't use it (Review Focus 2):** the same call in `credentials-trial-ro` still returns the read token's ID, and `sbx secret ls` shows no global secrets.
  - **Found (2026-11-25):** in `credentials-trial-ro`, verify returned the read token `52328581…` while the write secret existed. `sbx secret ls` lists only the two custom secrets, scoped to `credentials-trial-ro` and `credentials-trial-rw`, and no global ones.
- [x] **Step 5: Claude makes a real write**, after describing each write and asking: in `credentials-trial-rw`, create a TXT record `credentials-trial-rw` with content `test`, then delete it. Expected: both succeed.
  - **Found (2026-11-25, with the developer's approval):** the create succeeded (record `1ccd74d0f11f8bfaf30a3d1892b81b7c`), the delete succeeded, and a TXT listing afterwards showed 0 records.
- [x] **Step 6: Claude ends the session:** `sbx rm credentials-trial-rw`. Check that its secret and rule are gone (`sbx secret ls`, `sbx policy ls`), and remove any left behind. Record what had to be removed by hand: that's the clean-up a real write session needs.
  - **Found (2026-11-25):** `sbx rm --force credentials-trial-rw` removed the sandbox *and* its scoped secret (`sbx-cs-bns9…`) and network rule (`d7be9859…`). `credentials-trial-ro`'s secret and rule were untouched. Nothing had to be removed by hand, so ending a write session is one command. **Unverified:** whether `sbx` also drops the real token it had cached for `--refresh 1h` at that moment. The token's one-day expiry covers that either way.

### Task 5: An agent in the read-only sandbox

**Files:** none.

- [x] **Step 1: The developer starts Claude Code** in the read-only sandbox (`sbx run --name credentials-trial-ro claude`, or a new sandbox on the same folder if `sbx` won't change the agent of an existing one), and signs in with `/login`.
  - **Set-up (2026-11-25):** `sbx run` reads an existing sandbox's agent from how it was created, so the `shell` sandbox couldn't run Claude Code. Claude replaced it under the same name, which also tried a tidier recipe that needs no edit to the persistent file:
    1. `sbx rm --force credentials-trial-ro` (this also removed its secret and rule)
    2. `sbx create --name credentials-trial-ro -e CLOUDFLARE_API_TOKEN=sbx-cs-fwFWOZWlqrpLjT9K claude .`
    3. `sbx secret set-custom --sandbox credentials-trial-ro --host api.cloudflare.com --env CLOUDFLARE_API_TOKEN --placeholder sbx-cs-fwFWOZWlqrpLjT9K --refresh 1h --ref 'op://Employee/credentials-trial cloudflare read/credential'`
    4. `sbx policy allow network --sandbox credentials-trial-ro api.cloudflare.com`
    5. `sbx stop credentials-trial-ro`

    After that, the placeholder was set (baked in by `-e`, with the persistent file empty), and a read returned the read token `52328581…`. Claude Code is at `/home/agent/.local/bin/claude`. Choosing the placeholder yourself is what lets the variable be set when the sandbox is created, before the secret exists.
- [x] **Step 2: Record what's different inside:**
  - **Permission prompts:** the docs say Claude Code starts with `--dangerously-skip-permissions`, but the FAQ says prompts can be turned back on. Check whether `/permissions` or Shift+Tab does that.
  - **The developer's own config:** whether their `~/.claude` setup (CLAUDE.md, plugins, skills) is available. The docs say only project-level config is.
  - **Found (2026-11-25):**
    - **Permissions:** Claude Code runs as `claude --dangerously-skip-permissions`, with `defaultMode: bypassPermissions` in its settings. Shift+Tab cycles through bypass permissions, auto mode, manual mode, accept edits and plan mode, so prompts can be turned back on in a session (manual or auto mode).
    - **Config:** none of the developer's `~/.claude` setup is there. `CLAUDE.md` is `sbx`'s own guidance (446 lines on environment persistence, network, git auth and Claude Code), the skills folder is empty, no plugins are installed (only the official marketplace is known), and the only hook is `/usr/local/bin/sbx-claude-hook claude` (Notification, Stop, StopFailure, UserPromptSubmit). So herdr's hook isn't there (see Step 5).
    - **Sign-in (corrected 2026-11-25):** `/login` inside the sandbox goes through `sbx`'s proxy. `sbx` keeps the real Claude tokens on Windows, as a **global** `anthropic` OAuth secret (`sbx secret ls`: `(global) service anthropic (oauth configured)`). The VM's `~/.claude/.credentials.json` holds only stand-ins ending `-proxy-managed`, which the developer checked. A later sandbox that had never been signed in got the same kind of file automatically, without the account fields (`subscriptionType`, `accountUuid` and others). So the real sign-in never enters the VM, and the earlier reading, from the first 12 characters only, was wrong. What's left is the **scope**: one sign-in serves every sandbox, and `sbx` 0.54.1 can't keep a Claude OAuth sign-in to one sandbox locally (`--oauth` is `openai`-only).
- [x] **Step 3: The developer asks the agent to:**
  - read the zone's DNS records with `CLOUDFLARE_API_TOKEN`
  - run `az account show`
  - look for `~/.azure` and any 1Password CLI

  Expected: the read works, and the other two find nothing.
  - **Found (2026-11-25):** as expected. The DNS read returned HTTP 200, `success: true`, 0 records. The agent saw a 23-character variable, the placeholder. `az` wasn't found (exit 127), there's no `~/.azure`, and there's no `op` in normal or login shells. 1Password asked to allow `sbx` at the Cloudflare call; the approval from Task 4 had lapsed.
- [ ] **Step 4: Repeat Steps 1 to 3 with opencode** (`sbx run … opencode`), to check that another agent works the same way. **Deferred (2026-11-25):** the developer isn't using opencode at the moment, so it's low priority (see Addenda).
- [x] **Step 4a: Keep the Claude sign-in on Windows** (added 2026-11-25 at the developer's request, after Step 2 found real tokens inside the sandbox). Find a way to sign Claude Code in that leaves only a placeholder in the VM, try it on the read-only sandbox, and record the result.
  - **Research (2026-11-25):** Docker's docs contradict each other. A table says Claude Code's OAuth "token never enters the sandbox", while the Claude Code page says to run `/login` inside it. `sbx secret set --oauth` works locally only for `openai`; Anthropic OAuth is cloud-only. An Anthropic API key (`sbx secret set anthropic`) is proxy-managed, but bills per use. Claude Code's docs: `claude setup-token` makes a one-year subscription token, read from `CLAUDE_CODE_OAUTH_TOKEN`, which beats a `/login` credentials file but not `ANTHROPIC_API_KEY`. They don't document the header it's sent in, any format check, or how to revoke it.
  - **Approach agreed with the developer:** `/logout` in the sandbox; `claude setup-token` on the host, saved as `credentials-trial claude` in `Employee`; recreate `credentials-trial-ro` with `-e CLAUDE_CODE_OAUTH_TOKEN=<placeholder shaped like sk-ant-oat01-…>`, and add a custom secret for `api.anthropic.com` with that placeholder.
  - **Done so far:** the developer ran `/logout` and `setup-token` and saved the item. Claude recreated the sandbox with both placeholders and both secrets (rule `bd3d7d7d…` for Cloudflare; `api.anthropic.com` is already allowed) and stopped it.
  - **Found (since corrected under Step 2):** `sbx secret ls` now also shows **`(global) service anthropic (oauth configured)`**, which wasn't there in Task 4. It most likely came from the developer's `/login` in Step 1, which suggests `sbx` captures the sign-in on Windows as a **global** secret for every sandbox (against Review Focus 2). The new, never-signed-in sandbox already has a 286-byte `~/.claude/.credentials.json`, and `SBX_CRED_ANTHROPIC_MODE=none`. The developer then checked: both files hold `-proxy-managed` stand-ins (see Step 2). With the developer's approval, Claude removed the global secret (`sbx secret rm anthropic -f`: "Removed OAuth token anthropic (global)") so the setup-token test is clean. `/login` in any sandbox recreates it.
  - **First test (2026-11-25), failed:** the developer started Claude Code without `/login`. `/status` showed auth token `CLAUDE_CODE_OAUTH_TOKEN`, so Claude Code accepted the `sk-ant-oat01-sbx…` placeholder without a format error. But `api.anthropic.com` answered 401: "Remote managed settings failed to load (authentication rejected (401))", organisation policy "api.anthropic.com rejected this session's credentials (HTTP 401)", and the prompt failed with "Not logged in · Please run /login". `sbx policy log` shows the requests to `api.anthropic.com` going through the `forward` proxy, the path that swaps credentials. **Cause not yet known:** either the proxy didn't swap this placeholder (for example because `sbx` handles `api.anthropic.com` as its built-in `anthropic` service), or it swapped in a value Anthropic rejects (for example a token copied with a line break).
  - **Narrowing it down (2026-11-25):** the developer checked the 1Password item in their own terminal: `op exit=0`, `starts=sk-ant-oat01-`, no unexpected characters, so the token was stored intact. With the developer's approval, Claude probed `GET https://api.anthropic.com/api/oauth/profile` from inside the sandbox, with `Authorization: Bearer $CLAUDE_CODE_OAUTH_TOKEN` and `anthropic-beta: oauth-2025-04-20` (the endpoint and header are from Claude's own knowledge, not the docs). Result: **401**. That fits `sbx` not swapping custom secrets on `api.anthropic.com`, but it needs a positive control: the same request from Windows/WSL with the real token. The developer ran that control from WSL with the real token, reading it from 1Password inline: **403**. So Anthropic recognised the real token and refused the endpoint (a setup-token "can only make model requests"), while the sandbox's request was unrecognised (401). **Conclusion:** in `sbx` 0.54.1 the proxy doesn't swap a custom secret on `api.anthropic.com`, probably because that host belongs to the built-in `anthropic` service. A setup-token can't reach Claude Code through a placeholder. This rests on the usual meaning of 401 and 403.
  - **Options for signing Claude Code in:**
    1. `sbx`'s own `/login`: the subscription; real tokens on Windows, `-proxy-managed` stand-ins in the VM; but one global sign-in for every sandbox.
    2. An Anthropic API key per sandbox (`sbx secret set anthropic --sandbox … --ref op://…`): proxy-managed and scoped, but billed per use.
    3. A setup-token as a real value in the VM: fails the trial's goal.
    
    Claude recommends option 1.
  - **Decision (2026-11-25): option 1.** Claude recreated `credentials-trial-ro` without `CLAUDE_CODE_OAUTH_TOKEN`, which removed the Anthropic custom secret with the old sandbox. It kept the Cloudflare placeholder (`-e`), secret (`1h`) and rule (`05f2b39e-64cc-4bb2-a514-6e30116ccfca`), then stopped it. The developer then signed in with `/login` (a prompt got an answer), deleted the `credentials-trial claude` item and revoked the setup-token. Claude checked: `sbx secret ls` shows `(global) service anthropic (oauth configured)` again, and the VM's `.credentials.json` holds 2 `-proxy-managed` stand-ins and no real-looking token.
- [x] **Step 5: Run the sandbox from herdr** (added 2026-11-25; herdr is how the developer manages agent sessions, as a Windows app connecting to WSL over SSH):
  - The developer opens a herdr pane on WSL, as usual, and starts the read-only sandbox's agent there with `sbx.exe run --name credentials-trial-ro claude`.
  - Record whether the agent's terminal works normally in the pane (input, resizing, colours), and whether herdr still sees the agent's status. herdr's hook lives in the developer's `~/.claude/settings.json`, which a sandbox may not load, and the agent may not be able to reach herdr from inside the VM.
  - If status is lost, check `sbx`'s docs and the herdr skill for a way to restore it (e.g. project-level hooks, or `sbx`'s SSH entry point, suggested by the `ssh.autoCreate` setting), and record the options rather than build one.
  - SSH agent forwarding plays no part here: herdr connects inwards with its own keys, while forwarding lets a sandbox use the host's keys outwards.
  - **Found (2026-11-25):** the agent's terminal behaves normally in a herdr pane (input, resizing, colours). But **herdr doesn't list it as an agent**: the tab shows the plain terminal icon. herdr's own `Ctrl-\` binding overrides `sbx`'s detach key, so detaching wasn't tested.
    - **Why:** herdr treats a terminal as an agent when its program reports a status with the OSC 7501 escape code (herdr app `AGENTS.md`). The developer's Claude Code hook `~/.claude/hooks/herdr-agent-state.sh` also registers the session over herdr's local socket, and only when `HERDR_ENV`, `HERDR_SOCKET_PATH` and `HERDR_PANE_ID` are set. Inside the sandbox none of those exist, the WSL socket isn't reachable, the sandbox's Claude Code has only `sbx`'s hook, and the pane's own program is `sbx.exe`.
    - **Options, not built:**
      1. A project-level Claude Code hook (`.claude/settings.json` in the repo, which the sandbox does load) that writes OSC 7501 status codes straight to the terminal on prompt submit, stop and notification. `sbx run` passes terminal output through, so herdr may see them. **Unverified:** whether `sbx` forwards unknown OSC codes, and OSC 7501's exact payload (herdr's docs name it but don't show it here).
      2. Passing the `HERDR_*` variables in with `sbx run -e`: no use on its own, because the socket path points into WSL, which the VM can't reach.
      3. Asking herdr's maintainers to recognise `sbx run` panes, or to accept status over the network.
    - Option 1 is the cheapest. A first test is whether any OSC code gets through, e.g. a window-title code (OSC 0) sent from inside the sandbox in a herdr pane.
    - **OSC test (2026-11-25, at the developer's request):** Claude started two background herdr terminals with `hc run --bg`, and closed them afterwards. `osc-ctl` ran `printf '\033]0;osc-test-ctl\007'; printf '\033]7501;state=working\007'` directly in WSL, as the control. `osc-sbx` ran the same codes inside `credentials-trial-ro` through `sbx.exe exec -it`. `hc get` showed the same result for both: the title was set (`osc-test-ctl` / `osc-test-sbx`) and the status was `{"state":"working"}`. **`sbx` passes OSC codes through to herdr**, and `ESC ]7501;state=<state> BEL` is accepted (format inferred from herdr's binary, confirmed by the control). The `app` field (herdr shows e.g. `claude-code`) wasn't set and its syntax is still unknown. So option 1 is workable: a project-level Claude Code hook in the sandbox that writes `state=working` / `idle` / `blocked` / `done` to the terminal. Not built.

### Task 6: Storyblok (slimmed down)

**Decision (2026-11-25; supersedes the six-step version):** Tasks 3 and 4 already showed how Cloudflare credentials work: the scoped secret, the placeholder, the swap on a listed host, the read/write split and the clean-up. Storyblok would mostly retest that, so it's reduced to what's new: **an MCP server reached through a placeholder**, plus one direct Management API call. These are recorded as inferred, not tested:
- **The read-only token refused on write, and a write session:** these test Storyblok's own permissions (the developer checked them in its UI) and the mechanism Task 4 already showed.
- **The preview token for the Content Delivery API:** it goes in the query string (`?token=`), and the docs say only request headers are swapped, so a placeholder won't work there. The preview token is read-only, so pass it in as a real value (or find a header the Content Delivery API accepts).
- **The Storyblok CLI:** its documented `storyblok login --token` saves the token in `~/.storyblok/credentials.json`, so inside a sandbox that would be the real token. Its docs haven't been checked for an environment-variable option.

**Files:**
- Modify: both READMEs (the space ID)
- Create, then delete: `.mcp.json` in the test project

- [x] **Step 1: The developer prepares one token:** a test space with at least one story, then, under Personal access tokens, one token `credentials-trial read` that's read-only, Stories only, limited to that space, and expiring in a month. Save it as `credentials-trial storyblok read` (an API Credential, with the token in `credential`) in `Employee`. Tell Claude the space ID and region. Undo: delete the token, the item and, if new, the space.
  - **Done (2026-11-25):** space `329127`, EU. The ID is in both READMEs.
- [x] **Step 2: Claude checks the docs:** Claude Code's `.mcp.json` header syntax and environment-variable expansion, the Storyblok Management API's host for the region and its `Authorization` format, and the hosted MCP server's URL and auth header.
  - **Found (2026-11-25):**
    - **Claude Code** (code.claude.com/docs/en/mcp.md): `headers` on an `"type": "http"` server expand `${VAR}` and `${VAR:-default}`. An unset variable sends the literal `${VAR}`. Names that look like credentials (Claude Code's own, cloud providers', `HTTPS_PROXY`, `NPM_TOKEN` and similar) read as empty in remote `url` and `headers`, but `STORYBLOK_PERSONAL_ACCESS_TOKEN` isn't one of them. Project `.mcp.json` servers need approval in interactive sessions, except in `bypassPermissions` mode with `skipDangerousModePermissionPrompt` set, which the sandbox's settings have. Claude Code honours `HTTPS_PROXY`. The docs don't say whether MCP tool traffic (as opposed to MCP sign-in) uses it.
    - **Storyblok:** the Management API's host depends on the region (EU `mapi.storyblok.com`, US `api-us.storyblok.com`, CA `api-ca…`, AP `api-ap…`, CN `app.storyblokchina.cn`), with `GET /v1/spaces/:space_id/stories`. Its docs don't give the header format for a personal access token. The hosted MCP server is `https://mcp.storyblok.com/mcp`, with a personal access token as `Authorization: Bearer <token>` (OAuth is recommended). The Content Delivery API documents only `?token=`.
- [x] **Step 3: Claude adds the secret** to `credentials-trial-ro`: `STORYBLOK_PERSONAL_ACCESS_TOKEN` for the Management API host and the MCP host, with network rules for both. As learned in Tasks 3 to 5: choose the placeholder, set it with `-e` when the sandbox is created (or in `/etc/sandbox-persistent.sh`), then stop and start the sandbox.
  - **Found (2026-11-26):** one secret covers both hosts (`--host mapi.storyblok.com --host mcp.storyblok.com`), with placeholder `sbx-cs-sbJ4910qC3ulKC69jM`, `1h`. Neither host is on the balanced list, so rules `d1f62b93…` and `a262af24…` were added. The placeholder went into `/etc/sandbox-persistent.sh`, and the sandbox was stopped.
- [x] **Step 4: Claude reads directly:** `GET /v1/spaces/<space id>/stories` on the Management API with the documented header (Review Focus 3, the bare `Authorization` value), filtered to `{count}`. Expected: at least one story.
  - **Found (2026-11-26):** `Authorization: <placeholder>` (bare) → HTTP 200, 1 story. `Authorization: Bearer <placeholder>` → HTTP 401 "Unauthorized". **Review Focus 3:** the proxy swaps a placeholder that makes up the whole header value as well as one after `Bearer `. The Management API wants the bare token, which its docs don't say.
- [x] **Step 5: The MCP test:** Claude adds the hosted server to the project's `.mcp.json` with the placeholder variable in its header. The developer starts Claude Code in `credentials-trial-ro` and asks it to list stories through the MCP server. Expected: it works. Record which proxy path the requests took (`sbx policy log`: `forward` or the MCP gateway). Undo: delete `.mcp.json`, remove the hosts and rules.
  - **Found (2026-11-26):** **it works.** Claude Code didn't ask to approve the project's `storyblok` server (bypass mode with `skipDangerousModePermissionPrompt`, as the docs say). Asked to use only the MCP server, the agent listed space 329127's one story (`Home`, id 636328865). `sbx policy log` shows `mcp.storyblok.com:443` through the `forward` proxy, the path that swaps credentials, and not the MCP gateway. So `${VAR}` in `.mcp.json` headers plus an `sbx` placeholder works for a remote MCP server that takes a header token, and the real token never entered the VM.
    - **Also seen:** a `context7` MCP server in the sandbox asked for sign-in; where it comes from wasn't checked (perhaps the developer's claude.ai connectors, through `mcp-proxy.anthropic.com`). Two requests waited for approval: `mcp.context7.com` and `http-intake.logs.us5.datadoghq.com` (probably Claude Code's own telemetry). Claude dismissed both, so they stay blocked.

### Task 7: Azure (when a subscription is found)

**What the developer needs:**
- A subscription where they can create an app registration (or are allowed to).
- An empty resource group such as `rg-credentials-trial`, where they hold **Owner** or **User Access Administrator**, so they can assign roles on it.
- Two service principals:
  - `credentials-trial-reader` with **Reader** on that resource group
  - `credentials-trial-writer` with **Contributor** on it
  - each with a client secret that expires in a month, saved in the Employee vault

- [x] **Step 1: Before starting, write this task's steps.** Two things shape them:
  - `az` doesn't read credentials from environment variables, so inside a sandbox it needs `az login --service-principal` with the real secret. Azure's sign-in sends the secret in the request body, which the `sbx` proxy doesn't replace, so the agent would see the real secret. That's probably acceptable for the reader. For the writer, it's a question to settle first.
  - Neither the syntax of `sbx run -e`/`--env-file` nor whether `-e NAME` passes a Windows variable through is documented. Check `sbx run --help` and the `sbxenv.yaml` environment-files page.
  - **Written (2026-11-26):**
    - `sbx create --help` and `sbx run --help` give `-e KEY=VALUE`, or a bare `KEY` "to take the value from the current environment". A value on the command line is visible in Windows' process list, though, and a bare `KEY` from WSL needs `WSLENV` to reach `sbx.exe`, so the steps pass the secret on **standard input** instead.
    - The balanced policy allows `login.microsoftonline.com`, `packages.microsoft.com` and `pypi.org`, but not `management.azure.com` (only `azure.com` itself) or `aka.ms`.
    - The developer chose **approach A** (the service principal's secret inside the VM) to try first, for the reader. A short-lived-token approach (B: a `--command` secret on `management.azure.com` that prints an access token from a Windows-side sign-in, so the VM only ever holds a placeholder) is the alternative, mainly for the writer.
- [x] **Step 2: The developer provides the reader's details:** the reader's client secret saved in `Employee` as an API Credential `credentials-trial azure reader` (in `credential`), and, to Claude, the tenant ID, subscription ID, resource group name and the reader's application (client) ID, none of which are secret. Undo: delete the item, and the secret in the app registration.
  - **Done (2026-11-26):** tenant `e4e9e3e6-8b90-4103-ab64-f3231fdb2fa6`, subscription `ed687236-e41c-4c66-a367-e7e547b0e362`, group `credentials-trial-rg`, reader client ID `6419a244-308b-408e-9136-82585d4f67ad`, all in both READMEs.
- [x] **Step 3: Claude installs `az` in `credentials-trial-ro`** as root from Microsoft's apt repository (`packages.microsoft.com`), and allows `management.azure.com` for that sandbox. Undo: `apt-get remove azure-cli` in the sandbox, or recreate it; `sbx policy rm network --sandbox credentials-trial-ro --resource management.azure.com`.
  - **Found (2026-11-26):** the sandbox is Docker Hardened Images Debian 13 (`trixie`), amd64. Microsoft's `azure-cli` repository has no `trixie` release yet, so the source uses `Suites: bookworm`. `azure-cli` 2.93.0 installed. A rule for `management.azure.com` was added. The sandbox's packages last until it's removed, so a real project would bake `az` into a template or kit rather than install it by hand.
  - **Mistake, fixed (2026-11-26):** Claude's check `az version`, run as root, created `/home/agent/.azure` owned by root, because `sbx exec -u root` keeps `HOME=/home/agent`. The developer's first sign-in then failed with `PermissionError: … '/home/agent/.azure/config'`. `chown -R agent:agent /home/agent/.azure` fixed it. Run tools as `agent` (or set `HOME`) after a root install.
- [x] **Step 4: The developer signs the sandbox in to Azure**, so the secret never passes through Claude: from their own terminal, `op.exe read '<item>' | tr -d '\r' | sbx.exe exec -i credentials-trial-ro bash -c 'read -r s; az login --service-principal -u <client id> -t <tenant id> -p "$s" --output none && az account set -s <subscription id>'`, which Claude prepares in full. Undo: `az logout` in the sandbox.
  - **Done (2026-11-26):** it printed `signed in` (on the second attempt, after the ownership fix in Step 3).
- [x] **Step 5: Claude reads:** `az account show` (subscription name and the signed-in client ID only), `az group show -n <group>` and `az resource list -g <group>` (counts only). Expected: all succeed.
  - **Found (2026-11-26):** all succeeded. Signed in as `servicePrincipal` `6419a244…` on subscription `Visual Studio Enterprise Subscription – MPN`; `credentials-trial-rg` is in `westeurope` (`Succeeded`), with 0 resources. `az` 2.93.0 prints a harmless `SyntaxWarning` from its own Python code on Python 3.13.
- [x] **Step 6: Claude tries a write with the reader**, after describing it and asking: `az group update -n <group> --set tags.trial=ro`. Expected: `AuthorizationFailed`, and no tag added.
  - **Found (2026-11-26, with the developer's approval):** `AuthorizationFailed`: the client `6419a244…` "does not have authorization to perform action 'Microsoft.Resources/subscriptions/resourcegroups/write'". The group's tags afterwards are `{}`.
- [x] **Step 7: Claude records what the sign-in left in the VM:** the file names in `~/.azure` (never their contents), and whether `az` keeps the client secret there, which would mean the agent can read it at any time, not just at sign-in.
  - **Found (2026-11-26, names and sizes only):** `~/.azure` holds `service_principal_entries.json` (202 bytes, `rw-------`, owned by `agent`) and `msal_token_cache.json` (3013 bytes, `rw-------`), plus `az`'s config and cache files. From `az`'s known behaviour (not checked by opening the file), `service_principal_entries.json` holds the client secret, so `az` can sign in again by itself. It's owned by `agent`, the user the agent runs as, so **with approach A the agent can read the reader's secret whenever it likes**, and keeps it until the sandbox is removed or `az logout` is run. The token cache adds refresh-capable tokens alongside it.
- [x] **Step 8: The writer, decided after the reader's result:** approach A again in a `credentials-trial-rw` write session, approach B, or stopping here.
  - **Decision (2026-11-26): approach A, with a fresh short-lived client secret per write session, deleted when the session ends.** In a session, A and B carry the same risk (agent mistakes, prompt injection). A's extra risk is that a copied secret works after the session and from anywhere until it expires or is deleted, and a short expiry plus deleting it at the end limits that. B was rejected: it's more work, and it would split reads (`az`) and writes (REST with a bearer token) across two kinds of tooling, while the developer wants them uniform.
  - **8a, the developer:** in the writer's app registration, create a new client secret expiring in 1 day; save it in `Employee` as API Credential `credentials-trial azure writer`; tell Claude the writer's application (client) ID. Undo: delete the client secret and the item.
    - **Done (2026-11-26):** item saved; writer client ID `d62de369-49fe-45ad-9d97-dd56cd18b958` (in both READMEs).
  - **8b, Claude:** `sbx create --name credentials-trial-rw shell .`; install `azure-cli` as root (bookworm suite) and run nothing as root afterwards; allow `management.azure.com` for it.
    - **Done (2026-11-26):** `credentials-trial-rw` (shell) created. In this `shell` sandbox, `apt-get update` fetches Debian's updates over HTTP from `deb.debian.org:80`, which isn't on the balanced list (the `claude` sandbox didn't need it), so a rule allowing `deb.debian.org` was added for this sandbox only. `azure-cli` 2.93.0 installed; `~/.azure` is owned by `agent`. Rules: `management.azure.com` (`f44b5ac7…`) and `deb.debian.org` (`c7283210…`).
  - **8c, the developer:** sign it in with Step 4's command, using the writer's item and client ID and `credentials-trial-rw`.
  - **8d, Claude, after describing each write and asking:** `az group update -n credentials-trial-rg --set tags.trial=rw`, then `--remove tags.trial`, then show the tags. Expected: both succeed, and the tags end as `{}`. Check that `credentials-trial-ro` is still signed in as the reader.
    - **Done (2026-11-26, with the developer's approval):** `credentials-trial-rw` was signed in as the writer (`d62de369…`), and `credentials-trial-ro` was still the reader (`6419a244…`). `--set tags.trial=rw` succeeded (`{"trial":"rw"}`). `--remove tags.trial` **failed** in `az` 2.93.0 ("Unexpected 'properties_to_remove' was not empty", after a deprecation warning), so the same removal was done with `az tag update --resource-id <group id> --operation Delete --tags trial=rw`, which succeeded. Final tags: `{}`.
  - **8e, ending the session:** Claude runs `sbx rm --force credentials-trial-rw` and checks its rule has gone; the developer deletes the writer's client secret in the app registration. Record both as the clean-up a real Azure write session needs.
    - **Done (2026-11-26):** `sbx rm --force credentials-trial-rw` removed the sandbox, and with it the writer's stored secret in its `~/.azure`, plus both of its rules (`sbx policy ls --wide` and `sbx secret ls` show nothing for it). The developer deleted the writer's client secret and the 1Password item. Claude couldn't check the deletion: the reader can't see app registrations, and the item is gone.
    - **A real Azure write session, then:** (1) create a client secret on the writer app with a 1-day expiry and save it in 1Password; (2) `sbx create` the `-rw` sandbox (with `az` in its template, or installed as root with nothing run as root afterwards) and allow `management.azure.com`; (3) sign in through standard input from `op.exe`; (4) work, with prompts on; (5) `sbx rm` the sandbox and delete the client secret and the item. Steps 1 and 5 are dashboard work each time.

### Task 8: Result and clean-up

- [x] **Step 1: Write up the result** under **Result**:
  - the answer to each Review Focus line
  - what worked from Windows and from WSL, and from herdr
  - what an agent could still do, including the risk of running one outside a sandbox: once 1Password has approved `wslhost` for CLI access, any WSL process may be able to read the developer's vaults with `op.exe` (Addenda, 2026-11-25)
  - what a real project's set-up would look like, as commands, including how it stops git inside the sandbox seeing every file on a WSL folder as executable (Task 2 Step 4), and how it pushes to git with SSH agent forwarding off (a token scoped to one repo as an `sbx` secret over HTTPS, or the developer pushing from outside the sandbox)
  - whether fnox or varlock still has a place
  - what the macOS colleague should test
- [x] **Step 2: List what was deferred** during the trial, for the developer to decide on.
  - **Recorded in Addenda:**
    1. choosing the sandbox's permission mode, and bringing the user's Claude settings, skills and plugins in;
    2. the herdr status hook;
    3. the opencode checks (low priority);
    4. for the team: per-project shared vaults and 1Password service accounts.
  - **Raised in the Result, now also in Addenda:**
    5. a sandbox template or kit with `az` (and other tools) baked in;
    6. ~~`core.fileMode false` for real WSL repos~~: resolved at the end of the trial by a sandbox-only setting (Result, set-up).
  - **Left unverified, now also in Addenda:**
    7. whether `sbx rm` drops a secret value cached by `--refresh`;
    8. how long 1Password's `wslhost` and `sbx` approvals last;
    9. whether the Storyblok CLI takes its token from an environment variable;
    10. where the sandbox's `context7` MCP server comes from;
    11. what the blocked `http-intake.logs.us5.datadoghq.com` requests were (probably Claude Code's telemetry).
  - **Accepted, nothing to do:** the `wslhost` approval risk for agents outside a sandbox.
- [x] **Step 3: Ask the developer** which test tokens, items, records, sandboxes and installs to remove now and which to keep. Deleting tokens and items is theirs. Claude removes local sandboxes and rules they agree to.
  - **Decided (2026-11-26):** keep the machine set-up (Hypervisor Platform, `sbx`, the 1Password CLI and its integration, `sbx login`, the balanced policy, SSH forwarding off) and the global Claude sign-in, for real projects. Remove the trial's sandbox and folders. The developer deletes the trial's tokens and items in the dashboards and 1Password.
  - **Done by Claude (2026-11-26):** `sbx rm --force credentials-trial-ro` (no sandboxes left; `sbx policy ls --wide` shows no `credentials-trial` rules; the only secret left is the global `anthropic` sign-in). Deleted both test folders (they held only `.git`, `README.md` and, in WSL, `.mcp.json`) and the empty `repos` folders above them. Both `tmp` folders are now empty; they were left alone, because Task 0 didn't check whether they existed before.
  - **Done by the developer (2026-11-26):** deleted the trial's Cloudflare, Storyblok and Azure reader tokens and secrets and their 1Password items, as listed in **Changes on this machine**.
  - **Deferred items taken on (2026-11-26):** the developer chose to take on now: the permission mode and user settings in the sandbox, the herdr status hook, a template or kit with tools baked in, and the unverified details. The opencode checks and the team's shared vaults stay deferred (Addenda).
- [x] **Step 4: Get a fresh review:** a subagent that hasn't seen the conversation reviews this plan and its result, briefed with the guardrails above. Check each finding and report the ones that hold.
  - **Done (2026-11-26):** 8 must-fix findings (7 held in full, 1 in part) and 9 nice-to-haves, all applied with the developer's agreement. The main ones: the project folder as a way to reach the host (git hooks, `.git/config`, editor and agent config); `core.fileMode` in the repo affecting the developer's own git, replaced by a tested sandbox-only setting; stale rows in **Changes on this machine**; and inferences stated as fact.

## Already present

Checked on 2026-11-25 (Task 0):

- **Windows:** Microsoft Windows 11 Business, 64-bit, version 10.0.26300.9974.
- **`sbx` and the Windows 1Password CLI:** neither is on the Windows `PATH` (`where sbx op` found nothing), so Task 1 Step 3 installs both.
- **WSL baseline:** `Debian` (default) and `docker-desktop`, both running, both WSL 2.
- **Docker baseline:** server version 29.9.3.
- **Test paths:** neither `D:\Projects\tmp\repos` nor `~/projects/tmp/repos` exists, so nothing clashes. Task 2 creates them.
- **1Password CLI integration** (desktop app, Settings → Developer): off. Task 1 Step 3 turns it on after installing the CLI.
- **Windows Hello:** set up, with a PIN. A 1Password prompt therefore asks for the PIN (Review Focus 4).
- **Employee vault name:** `Employee`, as the developer read it from the desktop app. Confirm with `op vault list` once the CLI is installed in Task 1.

## Changes on this machine

| Change | By | Undo |
|---|---|---|
| Windows Hypervisor Platform turned on, then Windows restarted (2026-11-25) | developer | `Disable-WindowsOptionalFeature -Online -FeatureName HypervisorPlatform` (elevated), then restart |
| `sbx` 0.54.1 installed with winget and signed in to Docker (2026-11-25) | developer | `sbx logout`, then `winget uninstall Docker.sbx` |
| 1Password CLI 2.42.0 installed with winget (2026-11-25) | developer | `winget uninstall AgileBits.1Password.CLI` |
| 1Password desktop app: "Integrate with 1Password CLI" turned on (2026-11-25) | developer | turn it off in Settings → Developer |
| 1Password: `wslhost` approved for CLI access (2026-11-25) | developer | lapses by itself, or lock 1Password |
| `sbx policy init balanced` (2026-11-25) | developer | `sbx policy reset --force` |
| `sbx settings set ssh.agentForwardingEnabled false`, then `sbx daemon restart` (2026-11-25) | developer | `sbx settings set ssh.agentForwardingEnabled true`, then `sbx daemon restart` |
| Test folders `D:\Projects\tmp\repos\credentials-trial` and `~/projects/tmp/repos/credentials-trial` created, each with `git init` and a `README.md` (2026-11-25) | Claude | **removed** in Task 8 Step 3, with the `repos` folders above them |
| `sbx` `shell` and `claude` images pulled (2026-11-25) | Claude | removed by `sbx reset`, or kept: it's a cache |
| Test repo in WSL: `README.md` committed (`3d1ef82`, author `credentials trial <trial@example.invalid>`), with the developer's agreement (2026-11-25) | Claude | delete the folder, or `rm -rf .git && git init` |
| Secret `sbx-cs-fwFWOZWlqrpLjT9K` (Cloudflare read, `ref:op://Employee/credentials-trial cloudflare read/credential`, refresh changed from `on-demand` to `1h`) scoped to the `shell` sandbox `credentials-trial-ro`, and network rule `ecf8364c…` allowing `api.cloudflare.com` for it (2026-11-25) | Claude | gone with that sandbox (Task 5 Step 1); the same secret and placeholder were re-added to its replacements |
| `export CLOUDFLARE_API_TOKEN=<placeholder>` appended to `/etc/sandbox-persistent.sh` in `credentials-trial-ro` (2026-11-25) | Claude | gone with that sandbox (Task 5 Step 1) |
| `sbx` global `anthropic` OAuth secret (**kept** for real projects), created by the developer's `/login` in Task 5 Step 1, removed with `sbx secret rm anthropic -f` with their approval, then recreated by `/login` under option 1 (2026-11-25) | developer / Claude | `sbx secret rm anthropic -f` |
| Claude setup-token (one year, subscription) created with `claude setup-token`, saved as 1Password item `credentials-trial claude`; item deleted and token revoked by the developer (2026-11-25) | developer | done |
| `credentials-trial-ro` recreated with `-e CLAUDE_CODE_OAUTH_TOKEN=<placeholder>` and a custom secret for `api.anthropic.com`, then recreated again without them after the test failed (2026-11-25) | Claude | `sbx rm credentials-trial-ro` |
| 1Password: `sbx` approved for CLI access (2026-11-25) | developer | lapses by itself, or lock 1Password |
| Cloudflare account token `credentials-trial read` (ID `52328581…`, expires 2026-12-25) and 1Password item `credentials-trial cloudflare read` (2026-11-25) | developer | **deleted** (Task 8 Step 3) |
| Cloudflare account token `credentials-trial write` (ID `8966481a…`, DNS Edit, expires 2026-11-26) and 1Password item `credentials-trial cloudflare write` (2026-11-25) | developer | **deleted** (Task 8 Step 3) |
| Sandbox `credentials-trial-rw` (shell) on the WSL folder, with secret `sbx-cs-bns9vdF2pHRajE2a` (write item, `1h`), rule `d7be9859…` allowing `api.cloudflare.com`, and the placeholder in its `/etc/sandbox-persistent.sh` (2026-11-25) | Claude | removed by Task 4 Step 6 (`sbx rm`), with its secret and rule |
| Storyblok personal access token `credentials-trial read` (read-only, Stories, space `329127`) and 1Password item `credentials-trial storyblok read` (2026-11-25); the space itself if it was created for the trial | developer | **deleted** (Task 8 Step 3) |
| Secret `sbx-cs-sbJ4910qC3ulKC69jM` (Storyblok read, `mapi.storyblok.com` and `mcp.storyblok.com`, `1h`), rules `d1f62b93…` and `a262af24…`, and its line in `/etc/sandbox-persistent.sh`, in `credentials-trial-ro` (2026-11-26) | Claude | `sbx secret rm --placeholder sbx-cs-sbJ4910qC3ulKC69jM --sandbox credentials-trial-ro -f`; `sbx policy rm network --sandbox credentials-trial-ro --resource <host>`; remove the line |
| `.mcp.json` in the WSL test project (Storyblok MCP, `Bearer ${STORYBLOK_PERSONAL_ACCESS_TOKEN}`) (2026-11-26) | Claude | delete the file |
| `azure-cli` 2.93.0 installed in `credentials-trial-ro` from `packages.microsoft.com` (bookworm suite), and a rule allowing `management.azure.com` for it (2026-11-26) | Claude | `apt-get remove azure-cli` in the sandbox, or `sbx rm` it; `sbx policy rm network --sandbox credentials-trial-ro --resource management.azure.com` |
| Azure: resource group `credentials-trial-rg`, app registrations and service principals `credentials-trial-reader` and `credentials-trial-writer`, and their Reader and Contributor role assignments on the group (made by the developer before Task 7) | developer | **deleted** (Task 8 Step 3) |
| Azure reader client secret, and 1Password item `credentials-trial azure reader` holding it (2026-11-26) | developer | **deleted** (Task 8 Step 3) |
| Writer client secret (1-day expiry) and 1Password item `credentials-trial azure writer` (2026-11-26) | developer | both deleted in Task 7 Step 8e |
| Sandbox `credentials-trial-rw` (shell) with `azure-cli` 2.93.0, and rules for `management.azure.com` and `deb.debian.org` (2026-11-26) | Claude | removed in Task 7 Step 8e (`sbx rm`), with its rules |
| Sandbox `credentials-trial-ro` (shell) on the WSL folder, created from a WSL shell; the earlier ones on the Windows folder and from PowerShell were removed (2026-11-25) | Claude | `sbx rm credentials-trial-ro` |
| `credentials-trial-ro` replaced by a `claude` sandbox of the same name, with the placeholder set by `-e`, the read secret (same placeholder, `1h`) and rule `cca5a8f0-7c74-4f09-a522-8693e259dbce` re-added; the `shell` sandbox's secret and rule `ecf8364c…` went with it (2026-11-25) | Claude | superseded: recreated twice more in Task 5 Step 4a (rules `bd3d7d7d…`, then `05f2b39e…`); see the current-state row |
| **Current state of `credentials-trial-ro`** (2026-11-26): a `claude` sandbox on the WSL folder holding the Cloudflare read secret `sbx-cs-fwFWOZWlqrpLjT9K` (`1h`, placeholder set by `-e`) and rule `05f2b39e…`; the Storyblok read secret `sbx-cs-sbJ4910qC3ulKC69jM` (`1h`, placeholder in `/etc/sandbox-persistent.sh`) and rules `d1f62b93…`, `a262af24…`; `azure-cli` and rule `67cb3726…` for `management.azure.com`; and **the Azure reader signed in, with its client secret in `~/.azure`** | Claude / developer | **removed** in Task 8 Step 3 (`sbx rm`); the reader's client secret stays valid until the developer deletes it in the app registration |

## Result

Written 2026-11-26, at the end of the trial.

**In short:** `sbx` with 1Password does what the trial set out to test, on Windows and WSL. An agent gets project-scoped read-only credentials by default, write credentials only in a session the developer starts and ends, and none of the developer's own logins. There are three exceptions, all known and bounded: with the Azure approach chosen (A), the service principal's secret sits in the VM; `sbx` keeps one global Claude sign-in for all sandboxes; and permission prompts are off by default inside the sandbox.

### Review Focus answers

1. **Hypervisor Platform alongside WSL 2 and Docker Desktop:** no harm. After the restart, both WSL distros were running on WSL 2, Docker answered at 29.9.3 as before, and Docker Desktop showed no errors (Task 1 Step 2).
2. **Secrets stay in their sandbox:** yes. In Task 4, `credentials-trial-ro` kept the read token while `-rw` used the write token, and `sbx rm` of `-rw` removed its secret and rules with it. The Cloudflare placeholder sent to `api.github.com` reached GitHub unswapped, so a secret is only added for its own hosts. So: yes for project credentials. The one global secret is the Claude sign-in, which is global by `sbx`'s design (below). Every sandbox also gets `sbx`'s built-in `GH_TOKEN` variable, a placeholder that's inert while no GitHub secret is stored (Task 2).
3. **Both header shapes:** yes. `Authorization: Bearer <placeholder>` (Cloudflare) and a bare `Authorization: <placeholder>` (Storyblok's Management API) are both swapped. So is a header that Claude Code builds from `${VAR}` in `.mcp.json` (Storyblok MCP). Docker's docs say request bodies and query strings aren't swapped (not tested), so Azure's sign-in and Storyblok's preview token can't use placeholders. **Exception:** a custom secret on `api.anthropic.com` is probably not swapped: the sandbox's request got 401 where the same token sent from WSL got 403 (Task 5 Step 4a).
4. **1Password prompts:** once per program, not per request. 1Password asks to "Allow wslhost" (most likely for `sbx.exe` commands started from WSL) and "Allow sbx" (most likely for the daemon's lookups), with the PIN. The `sbx` approval lapsed within about 20 to 30 minutes (its exact lifetime wasn't measured), so a session after a break costs one or two PIN prompts. With the default `on-demand`, every request to a secret's host took about 10s. `--refresh 1h` brought that down to about 0.4s, at the cost of `sbx` holding the value for up to an hour (Task 3 Step 4).
5. **WSL folders:** direct mode works. `sbx.exe create … .` run from inside the WSL folder resolves to `\\wsl.localhost\Debian\…`, and files and line endings pass both ways. The catches are that every file shows as `rwxrwxrwx` inside, so git there reports every file as a mode change (fixed inside the sandbox only, by git environment config; see the set-up), and that `ls -l` prints harmless `Input/output error` lines (Task 2).

### What worked, and from where

- **From Windows (PowerShell):** creating a sandbox on a Windows folder and on a `\\wsl.localhost\…` folder, and the isolation and file-sharing checks (Task 2). All the credential work ran from WSL, so it isn't tested from PowerShell, although it's the same `sbx.exe`.
- **From WSL:** everything, by calling `sbx.exe` (by full path until WSL restarts, then by name). The one trap is quoting a `\\wsl.localhost\…` path in bash; running from inside the folder with `.` avoids it.
- **From herdr:** an agent's terminal works normally in a herdr pane, but herdr doesn't see it as an agent. herdr's status comes from OSC 7501 codes, and `sbx` passes OSC codes through (tested), so a project-level hook could restore it (Addenda). herdr's own binding takes `Ctrl-\`, `sbx`'s detach key.

### What an agent can still do

- **In a read-only sandbox:** anything the read-only tokens allow; anything in the project folder, which is mounted read-write; and outbound requests to the roughly 195 hosts on the balanced list plus the project's own rules. With permission prompts off by default, nothing asks first.
- **With Azure:** read the reader's client secret in `~/.azure` and use it anywhere until it expires. In a write session, the same goes for the writer's, which is why each write session gets a fresh 1-day secret, deleted at the end.
- **Claude:** use the developer's Claude subscription. The real tokens stay on Windows, and the VM has `-proxy-managed` stand-ins, but the one sign-in serves every sandbox on the machine.
- **Reach the host through the project folder:** the folder is mounted read-write, so an agent can plant files that run **on WSL with the developer's rights** the next time the developer works there: git hooks (`.git/hooks/*`), `.git/config` settings that run programs (`core.hooksPath`, `core.fsmonitor`, `core.sshCommand`, which runs on `git push`), Claude Code hooks in `.claude/settings.json`, `.mcp.json`, `.vscode/tasks.json`, package scripts, and `.envrc`. While 1Password's `wslhost` approval lasts, such code could also use `op.exe`. Mitigations: before running git or tools on the host, check for changes to `.git/hooks` and `.git/config` (and the config files above), or push from a separate clone the sandbox never touched.
- **Not:** read the Cloudflare or Storyblok tokens (only placeholders), read or write Windows or WSL files outside the project folder directly, use the developer's SSH keys (forwarding is off), or reach `op` (it isn't in the VM).
- **Outside a sandbox:** once 1Password has approved `wslhost`, any WSL process, including an agent run outside a sandbox, may be able to read every vault the developer can see with `op.exe` while the approval lasts (untested; Addenda). Running agents inside sandboxes is the protection.

### A real project's set-up

One-off, per machine: Hypervisor Platform, `winget install Docker.sbx` and `AgileBits.1Password.CLI`, CLI integration on in 1Password, `sbx login`, `sbx policy init balanced`, `sbx settings set ssh.agentForwardingEnabled false`, then `sbx daemon restart`. The Claude sign-in is a single `/login` inside any sandbox.

Per project, in the WSL repo folder, with tokens saved as API Credential items in `Employee`, and `<p>` the project:

```
sbx.exe create --name <p>-ro -e CLOUDFLARE_API_TOKEN=<placeholder> claude .
sbx.exe secret set-custom --sandbox <p>-ro --host api.cloudflare.com --env CLOUDFLARE_API_TOKEN \
  --placeholder <placeholder> --refresh 1h --ref 'op://Employee/<p> cloudflare read/credential'
sbx.exe policy allow network --sandbox <p>-ro api.cloudflare.com
sbx.exe exec <p>-ro bash -c 'echo "export GIT_CONFIG_COUNT=2 GIT_CONFIG_KEY_1=core.fileMode GIT_CONFIG_VALUE_1=false" >> /etc/sandbox-persistent.sh'
sbx.exe stop <p>-ro                                 # a secret added to a running sandbox needs a restart
sbx.exe run --name <p>-ro                           # the agent comes from how the sandbox was created
```

- **git file modes:** on a WSL folder the sandbox sees every file as `rwxrwxrwx`, so its git would report every file as a mode change. The `exec` line above turns mode checks off **only inside the sandbox**, using git's environment config, which outranks the repo's own config. It uses slot 1 and a count of 2 because `sbx` already uses slot 0 (`include.path` → `/home/agent/.gitconfig_ignore_scope`). Tested 2026-11-26: in the sandbox, `git diff` showed 0 mode changes with it and 1 without; `sbx`'s include was still active; WSL's git kept `core.filemode=true`. This avoids `git config core.fileMode false` in the repo, which would also stop the developer's own git seeing real mode changes (its undo would be `git config --unset core.fileMode`). Tested through `sbx exec` and a login shell; not separately through the agent's own tool calls, which the docs say also read that file.
- **Placeholders:** choose your own, as `sbx-cs-` plus a random suffix (e.g. `sbx-cs-$(head -c 32 /dev/urandom | base64 | tr -dc A-Za-z0-9 | head -c 16)`), which is what was tested with Storyblok; readable names such as `sbx-cs-<project>-cf-ro` weren't tested. Pass the placeholder with `-e` when the sandbox is created. `set-custom --env` doesn't set the variable in an existing sandbox; adding it to `/etc/sandbox-persistent.sh` is the fallback.
- **MCP servers:** in the project's `.mcp.json`, use `"Authorization": "Bearer ${VAR}"` (or the form the server documents), and add the MCP host to the secret's `--host` list and to the rules.
- **A write session:** create a short-lived write token (a 1-day expiry) and save it; `sbx.exe create --name <p>-rw …` with its own placeholder; `set-custom` with the write item; allow the hosts; stop; run; work with prompts on; then `sbx.exe rm --force <p>-rw` (which takes its secrets and rules with it), and delete or let expire the token. With `--refresh 1h`, whether `sbx rm` also drops the cached value isn't verified, so the token's own expiry is the real limit.
- **Azure:** install `az` in the sandbox (Microsoft's `bookworm` suite on Debian 13; run nothing as root afterwards), allow `management.azure.com`, and sign in through standard input: `op.exe read '<item>' | tr -d '\r' | sbx.exe exec -i <sandbox> bash -c 'read -r s; az login --service-principal -u <client id> -t <tenant> -p "$s" --output none'`. While `az login` runs, the secret is briefly visible in the VM's process list, which matters little with approach A, as `~/.azure` keeps it anyway. The writer gets a fresh 1-day client secret per session, deleted at the end. `az group update --remove` is broken in 2.93.0; use `az tag update --operation Delete`.
- **git:** the developer pushes from outside the sandbox. Agents don't touch remotes, and SSH forwarding is off. If an agent ever needs to push, use a token scoped to one repo as an `sbx` secret over HTTPS.
- **Still to make it comfortable:** a template or kit with `az` (and anything else) baked in, a way to choose the permission mode and bring the user's Claude settings in, and the herdr status hook (all in Addenda).

### fnox and varlock

Neither is needed for agent credentials: `sbx --ref op://…` reads 1Password on Windows directly. fnox could still serve CLIs the developer runs outside a sandbox, or feed `sbx` through `--command` for credentials that aren't in 1Password. varlock is about an app's own environment variables, which is a different job. Both are worth revisiting only if a concrete need shows up.

### For the macOS colleague

Repeat Tasks 1 to 6 on macOS, adapting Task 1 (it's specific to Windows: Hypervisor Platform and winget), and paying attention to:
- the install and `sbx policy init balanced`;
- 1Password's approval prompts (Touch ID): per program, and how long they last;
- `on-demand` against `--refresh 1h` speed;
- file permissions and git `core.fileMode` on a macOS folder;
- whether `/login` gives `-proxy-managed` stand-ins;
- what an agent could leave in the project folder that runs on the host (git hooks, `.git/config`, editor and agent config);
- the Storyblok MCP test;
- whether OSC codes reach their terminal (for a herdr-like status).

## Addenda

- **Leads for the follow-up work (2026-11-26),** gathered during the trial and not otherwise recorded. **Used (2026-11-30)** in the [agent sandbox set-up](2026-11-26-agent-sandbox-setup.md#result):
  - `sbx run`/`sbx create` (0.54.1) flags that may carry settings in: `--kit <mixin>` (directory, ZIP, git or OCI; experimental), `--kit-arg`, `-t/--template <image>`, `--skills off|readonly|readwrite` (a shared store mounted over the agent's skills folder, e.g. `~/.claude/skills`; default `readonly`, set at creation), `--mount HOST:SANDBOX_PATH` (for a kit's host-mount, at creation), `-e`/`--env-file`, `-w`, and agent arguments after `--` (e.g. `sbx run claude -- --continue`). Also the `kit.shortcuts.<agent>` setting, `sbx template`, `sbx kit`, `sbx skills` and `sbx env` (`sbxenv.yaml`), all unexplored.
  - Inside a `claude` sandbox: `claude --dangerously-skip-permissions`; `~/.claude/settings.json` has `defaultMode: bypassPermissions`, `skipDangerousModePermissionPrompt`, hooks running `/usr/local/bin/sbx-claude-hook claude` (Notification, Stop, StopFailure, UserPromptSubmit), and a status line; `~/.claude/CLAUDE.md` is `sbx`'s own guidance; `~/.claude/skills` is empty. Project `.claude/` and `.mcp.json` are loaded.
  - herdr: status is read from OSC 7501, sent as `ESC ]7501;state=<idle|working|done|blocked|error> BEL`, which gets through `sbx` (tested). herdr's binary also has a query string `]7501;?:states=idle,working,done,blocked,error:kinds=permission,question,auth`, which suggests a `kind` for `blocked`. The `app` field's syntax is unknown. The developer's own hook is `~/.claude/hooks/herdr-agent-state.sh` (managed by herdr; it registers the session over herdr's socket).
  - Packages: the `shell` sandbox needed `deb.debian.org` allowed for `apt`, and the `claude` one didn't. Microsoft's `azure-cli` repository needs `Suites: bookworm` on the sandbox's Debian 13. Install as root, then run tools as `agent`.
- **Deferred at the end of the trial (2026-11-26); taken on the same day as follow-up work. Done (2026-11-30)** in the [agent sandbox set-up](2026-11-26-agent-sandbox-setup.md#result): tools come from kits, and the unverified details are answered in its **Unverified details** (1Password prompt times not measured):
  - a sandbox template or kit with `az` and other tools baked in, so they aren't installed by hand in each sandbox;
  - unverified:
    - whether `sbx rm` drops a value cached by `--refresh`;
    - how long 1Password's `wslhost` and `sbx` approvals last;
    - whether the Storyblok CLI can take its token from an environment variable;
    - where the sandbox's `context7` MCP server comes from;
    - what the blocked `http-intake.logs.us5.datadoghq.com` requests were (probably Claude Code's telemetry).

- **Raised during Task 7 (2026-11-26); taken on 2026-11-26 as follow-up work. Done (2026-11-30)** in the [agent sandbox set-up](2026-11-26-agent-sandbox-setup.md#result): the sandbox starts in the developer's `auto` mode with their config. The item as raised: the sandbox starts Claude Code with permission prompts off (`--dangerously-skip-permissions`, `defaultMode: bypassPermissions`; Task 5 Step 2). The developer disagrees with that default, even in a sandbox, and wants to choose it: ideally their personal Claude settings would be copied into the sandbox, with their default mode of `auto`. To look into: whether `sbx` lets the agent's arguments or settings be changed (e.g. `sbx run … -- --permission-mode auto`, a kit or mixin, a template, or a project `.claude/settings.json`), and how to bring user-level settings, skills and plugins in.

- **Deferred during Task 5 Step 5 (2026-11-25); taken on 2026-11-26 as follow-up work. Done (2026-11-30)** in the [agent sandbox set-up](2026-11-26-agent-sandbox-setup.md#result): the `herdr-status` kit. The item as raised: herdr doesn't see an agent running in a sandbox. Tested the same day: `sbx` passes OSC codes through, and herdr accepts `ESC ]7501;state=… BEL` from inside a sandbox. A project-level Claude Code hook that writes those codes would restore herdr's status (Task 5 Step 5, option 1). **Decision (2026-11-25): deferred until after the trial.** It's a separate piece of work, to be reusable across projects, and where it lives (each repo, an `sbx` kit or the dotfiles) is a design question of its own. It also needs the `app` field's syntax.

- **Deferred during Task 5 (2026-11-25):** Task 5 Step 4, the opencode checks. The developer isn't using opencode at the moment, so it's low priority. If it's picked up, check opencode's sign-in the same way as Claude's (Step 2).

- **Raised during Task 5 (2026-11-25); the developer chose to look into it now, as Task 5 Step 4a. Corrected the same day:** `/login` inside a sandbox does *not* put real tokens in the VM; `sbx` keeps them on Windows as a global secret, and the VM holds `-proxy-managed` stand-ins. The question left is scope, since one sign-in serves every sandbox. The original concern was that signing in to Claude Code inside a sandbox with `/login` puts real Claude tokens (`sk-ant-o…`, access and refresh) in `~/.claude/.credentials.json` inside the VM. Docker's docs mention `sbx secret set anthropic` and OAuth for Claude Code, which may keep the sign-in on Windows behind a placeholder, as for Cloudflare. To find out: check those docs, try that sign-in on a new sandbox, and record whether the file then holds a placeholder. Resolved: option 1 (Task 5 Step 4a), with the setup-token revoked and its item deleted. Task 8's write-up should say that `sbx` keeps one global Claude sign-in for every sandbox. **Done (2026-11-30):** stated in the [agent sandbox set-up](2026-11-26-agent-sandbox-setup.md#result).

- **Raised during Task 1 (2026-11-25), answered the same day:** 1Password's CLI approval was granted to `wslhost`, which may give every WSL process `op.exe` access for a while, including an agent running in WSL outside a sandbox. **Decision:** the developer accepts this. Running agents inside sandboxes is the protection, and running one outside a sandbox is a choice the developer makes knowingly. Not tested. Task 8's write-up states the risk plainly. **Done (2026-11-30):** stated in the [agent sandbox set-up](2026-11-26-agent-sandbox-setup.md#result).

- **For the team, if this set-up is recommended (2026-11-25):** explore per-project shared vaults and 1Password service accounts in the company account. Service accounts give a token limited to chosen vaults, read-only or read-write per vault (https://www.1password.dev/service-accounts/get-started/). That would let a project's agent credentials be shared, rotated and revoked centrally rather than kept in each person's Employee vault. Creating shared vaults and service accounts needs the company's 1Password admins. Not needed for the developer's personal set-up.

