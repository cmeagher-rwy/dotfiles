# sbx recipes

Example `sbx` environment files (`sbxenv.yaml`) that put the kits in `../kits/` together:

- `user-defaults.sbxenv.yaml`: what every sandbox gets: your Claude Code config (`claude-user-config`), herdr status (`herdr-status`), Context7 (`context7`), and the model.
- `nextjs-storyblok.sbxenv.yaml`: a project recipe for a Next.js site on Storyblok, with Playwright tests and a TypeScript Aspire AppHost.

Copy them, then replace the `<…>` placeholders. Docker's [environment files docs](https://docs.docker.com/ai/sandboxes/configuration/environment-files/) cover every field.

## Where the files live

- **Your defaults** go in `~/.sbxenv.yaml`. On Windows that's `C:\Users\<user>\.sbxenv.yaml`, as `sbx.exe` reads the Windows home, even when you call it from WSL. Dotfiles sync doesn't manage it, so copy it there yourself.
- **A project's recipe** goes in a folder of its own, **outside the project folder and every other mount**: an env file can run commands on your host, so the agent mustn't be able to edit it. A sibling folder works:

  ```text
  <projects>/
    repos/<project>/          the workspace
    sbx/<project>/sbxenv.yaml the recipe; workspace: ../../repos/<project>
  ```

  Relative paths in a recipe resolve from the recipe's folder. Kit sources and host mounts are absolute `\\wsl.localhost\<distro>\…` paths when `sbx.exe` runs on Windows.

`sbx env` loads your defaults only when you give it no path, so run it from the recipe's folder: `cd <projects>/sbx/<project> && sbx.exe env run`. Lists such as `kits` and `additionalWorkspaces` from both files are joined, and maps such as `secrets` and `env` are merged, with the recipe winning.

## Using a recipe

- `sbx env plan` shows what would be created, changing nothing.
- `sbx env run` creates the sandbox (asking you to approve the plan once) and attaches to Claude Code, or re-attaches to the existing one. A sandbox is long-lived: its Claude sessions, plugins and tool state survive between runs.
- **Picking up a change** to your `~/.claude`, a kit, the kits list, mounts, secrets or ports needs the sandbox recreated: `sbx env rm`, then `sbx env run`. The config kits take a snapshot when the sandbox is created. Changed `env` values apply on the next run.

## Your defaults

- **Mounts:** the `claude-user-config` kit reads your config from read-only mounts (its README lists them). List only paths that exist: `sbx` creates a missing one as an empty folder. The example mounts `CLAUDE.sandbox.md`; add `settings.sandbox.json` once you have one.
- **Model:** in a sandbox Claude Code doesn't see your subscription and defaults to a smaller model, so the defaults set the `claude` kit's `model` argument (through `docker.io/sbx/claude`, the agent's own kit). A `model` in your own settings wins.

## Secrets

A kit that needs a credential declares it as an `sbx` service: the variable the sandbox sees, and the header the proxy sets on requests to each host. The sandbox sees only the stand-in `proxy-managed`; `sbx` on your host adds the real value to requests to those hosts. The env file supplies the value and approves the hosts:

```yaml
secrets:
  storyblok:                              # the service name the kit declares
    ref: op://<vault>/<item>/credential   # resolved on the host
    refresh: 1h
bindings:
  storyblok:
    apiKey:
      domains: [mapi.storyblok.com, mcp.storyblok.com]
```

| Kit | Service | Variable | Hosts to bind |
|---|---|---|---|
| `context7` | `context7` | `CONTEXT7_API_KEY` | `mcp.context7.com` |
| `storyblok` | `storyblok` | `STORYBLOK_TOKEN` | the kit's `apiHost` (default `mapi.storyblok.com`), `mcp.storyblok.com` |

- **`refresh`:** how long `sbx` holds a resolved value before asking 1Password again. A service secret's default is 55 minutes; the examples set `1h` explicitly. `on-demand` asks on every request, which takes several seconds each time.
- **`op://` names** can hold only letters, digits, `-`, `_`, `.` and spaces (quote a reference with spaces). For any other character, such as brackets, rename the item or use its ID ([1Password's syntax](https://www.1password.dev/cli/secret-reference-syntax)). `sbx env plan` doesn't resolve references, so a bad one shows only when the sandbox is created.
- **1Password** asks once to allow `sbx` (and `wslhost`, when `sbx.exe` runs from WSL), and again after a while.
- **Scope:** a secret belongs to its sandbox and is removed with it. A binding is saved in `sbx`'s global `credentials.yaml` and stays after `sbx env rm` unless you pass `--prune-bindings`, which removes the whole binding for each service the file names, including for other sandboxes.
- Without a binding, `sbx` still creates the sandbox but sends nothing, and says so.
- Use a token with the least access the work needs, e.g. read-only and limited to one space, and give it an expiry.

## Git on a WSL folder

On a WSL folder the sandbox sees every file as executable, so its git reports every file as a mode change. The project recipe turns mode checks off inside the sandbox only, through git's environment config, which outranks the repo's own:

```yaml
env:
  GIT_CONFIG_COUNT: "1"
  GIT_CONFIG_KEY_0: core.fileMode
  GIT_CONFIG_VALUE_0: "false"
```

`sbx` adds its own entry to these, putting it first and renumbering, so start at 0. Git on WSL keeps its own setting.

## Ports

`ports` publishes a sandbox port on the host's loopback, so a browser on the host can reach the dev server. Creation fails if the host port is taken.

## A write session

The project recipe is read-only (`<project>-ro`): its tokens can't change anything. When the agent needs to write (e.g. to Storyblok), make a second recipe in its own folder, `name: <project>-rw`, with a short-lived write token as the secret. Create it when you need it, and remove it afterwards with `sbx env rm`, which removes its secret too. Then delete the token, or let it expire.
