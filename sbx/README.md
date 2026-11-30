# sbx kits and recipes

Kits and recipes for running coding agents in [Docker Sandboxes](https://docs.docker.com/ai/sandboxes/) (`sbx`), set up to behave like your own Claude Code: your `~/.claude` config, your permission mode, and the tools each project needs.

- **Kits** (`kits/`) are `sbx` mixins, one per concern: your Claude Code config, a stack's tools, a service's network rules. Each kit's README says what it adds, its arguments, the hosts it allows and what a recipe must supply. Nothing personal is built in; your paths and names come from the recipe.
- **Recipes** (`recipes/`) are example `sbxenv.yaml` files: a user-level defaults file with the kits every sandbox gets, and a project recipe that adds that project's kits, secrets and ports. See `recipes/README.md`.

Kits and `sbx env` are experimental in `sbx`, so their syntax may change. These were written against `sbx` 0.54.1.

`.sbxenv.yaml` here is the one personal file: the repo owner's defaults for the WSL `sbx`, which sync places at `~/.sbxenv.yaml`. Use `recipes/user-defaults.sbxenv.yaml` as the starting point for your own.

**Don't run an agent in a sandbox on this repo.** Sync applies the working tree, uncommitted edits included, so an agent that edited `.sbxenv.yaml` (e.g. a `command:` secret, which runs on the host) would reach the host at the next sync. If you do, check `git diff sbx/` before syncing.

## Per-machine set-up

1. Install `sbx` and sign in (`sbx login`). For Claude Code, either sign in to your Claude subscription with `/login` inside Claude Code in your first sandbox (the sign-in runs on the host, and the sandbox gets only a stand-in), or store an Anthropic API key with `sbx secret set anthropic`. That command stores whatever you paste as an API key, so don't use it for a subscription ([Docker's Claude Code page](https://docs.docker.com/ai/sandboxes/agents/claude-code/)). In WSL, `sbx` runs on Linux: Docker supports it on Ubuntu 24.04 or later, and it needs your user in the `kvm` group. Then choose a network policy: `sbx policy init balanced`.
2. Check local kits are allowed: `sbx settings get kit.allowLocalKits` should print `true`.
3. For secrets from 1Password, install the 1Password CLI and turn on its app integration, so `sbx` can resolve `op://` references. In WSL, link the Windows `op.exe` as `op` (see `recipes/README.md`).
4. On Windows with WSL, prefer `sbx` installed in WSL for projects in WSL: `sbx.exe` on Windows reaches WSL folders only as `\\wsl.localhost\<distro>\…`, where Node projects don't work (see `recipes/README.md`). Use `sbx.exe` for projects on the Windows disk.

## Using a recipe

From the folder holding a project's recipe, `sbx env run` creates the sandbox (showing the plan once for approval) or re-enters it. A sandbox is long-lived: its Claude sessions, installed plugins and tool state survive between runs.

Your own skills don't come in through a kit: inside a sandbox, `~/.claude/skills` is `sbx`'s shared skills store, linked in read-only. Add them to the store on the host with `sbx skills import`, and every sandbox sees them.

The config kits take a snapshot when the sandbox is created. To pick up a change to your `~/.claude` or to a kit, recreate it: `sbx env rm`, then `sbx env run`.
