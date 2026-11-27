# sbx kits and recipes

Kits and recipes for running coding agents in [Docker Sandboxes](https://docs.docker.com/ai/sandboxes/) (`sbx`), set up to behave like your own Claude Code: your `~/.claude` config, your permission mode, and the tools each project needs.

- **Kits** (`kits/`) are `sbx` mixins, one per concern: your Claude Code config, a stack's tools, a service's network rules. Each kit's README says what it adds, its arguments, the hosts it allows and what a recipe must supply. Nothing personal is built in; your paths and names come from the recipe.
- **Recipes** (`recipes/`) are example `sbxenv.yaml` files: a user-level defaults file with the kits every sandbox gets, and a project recipe that adds that project's kits, secrets and ports. See `recipes/README.md`.

Kits and `sbx env` are experimental in `sbx`, so their syntax may change. These were written against `sbx` 0.54.1.

## Per-machine set-up

1. Install `sbx` and sign in, and bind your Anthropic login once: `sbx secret set anthropic`.
2. Check local kits are allowed: `sbx settings get kit.allowLocalKits` should print `true`.
3. For secrets from 1Password, install the 1Password CLI and turn on its app integration, so `sbx` can resolve `op://` references.
4. On Windows with WSL: `sbx.exe` runs on Windows and is called from WSL. Start it from inside a WSL folder with `.` as the path, which `sbx` resolves to `\\wsl.localhost\<distro>\…` (in bash, a typed `"\\wsl.localhost…"` loses a backslash).

## Using a recipe

From the folder holding a project's recipe, `sbx env run` creates the sandbox (showing the plan once for approval) or re-enters it. A sandbox is long-lived: its Claude sessions, installed plugins and tool state survive between runs.

Your own skills don't come in through a kit: inside a sandbox, `~/.claude/skills` is `sbx`'s shared skills store, linked in read-only. Add them to the store on the host with `sbx skills import`, and every sandbox sees them.

The config kits take a snapshot when the sandbox is created. To pick up a change to your `~/.claude` or to a kit, recreate it: `sbx env rm`, then `sbx env run`.
