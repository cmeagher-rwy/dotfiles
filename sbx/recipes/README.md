# sbx recipes

Example `sbx` environment files (`sbxenv.yaml`) that put the kits in `../kits/` together:

- `user-defaults.sbxenv.yaml`: what every sandbox gets: your Claude Code config (`claude-user-config`), herdr status (`herdr-status`), Context7 (`context7`), and the model.
- `nextjs-storyblok.sbxenv.yaml`: a project recipe for a Next.js site on Storyblok, with Playwright tests and a TypeScript Aspire AppHost.

Copy them, then replace the `<…>` placeholders. Docker's [environment files docs](https://docs.docker.com/ai/sandboxes/configuration/environment-files/) cover every field.

## Where the files live

- **Your defaults** go in `~/.sbxenv.yaml` in the home of the machine that runs `sbx`: your Linux or WSL home for `sbx` installed there, `C:\Users\<user>\.sbxenv.yaml` for `sbx.exe` on Windows.
- **A project's recipe** goes in a folder of its own, **outside the project folder and every other mount**: an env file can run commands on your host, so the agent mustn't be able to edit it. A sibling folder works:

  ```text
  <projects>/
    repos/<project>/          the workspace
    sbx/<project>/sbxenv.yaml the recipe; workspace: ../../repos/<project>
  ```

  Relative paths in a recipe resolve from the recipe's folder. The examples use Linux paths, for `sbx` installed on Linux or in WSL. For `sbx.exe` on Windows, write Windows paths, or `\\wsl.localhost\<distro>\…` for files in WSL; but keep a project's workspace on the same side as `sbx`: over `\\wsl.localhost`, the sandbox can't follow the symlinks in `node_modules/.bin`, and Node tools are very slow.

`sbx env` loads your defaults only when you give it no path, so run it from the recipe's folder: `cd <projects>/sbx/<project> && sbx env run`. Lists such as `kits` and `additionalWorkspaces` from both files are joined, and maps such as `secrets` and `env` are merged, with the recipe winning.

## Using a recipe

- `sbx env plan` shows what would be created, changing nothing.
- `sbx env run` creates the sandbox (asking you to approve the plan once) and attaches to Claude Code, or re-attaches to the existing one. A sandbox is long-lived: its Claude sessions, plugins and tool state survive between runs.
- **Picking up a change** to your `~/.claude`, a kit, the kits list, mounts, secrets or ports needs the sandbox recreated: `sbx env rm`, then `sbx env run`. The config kits take a snapshot when the sandbox is created. Changed `env` values apply on the next run.

## Your defaults

- **Mounts:** the `claude-user-config` kit reads your config from read-only mounts (its README lists them). List only paths that exist: `sbx` creates a missing one as an empty folder. The example mounts `CLAUDE.sandbox.md`; add `settings.sandbox.json` once you have one.
- **Model:** in a sandbox Claude Code doesn't see your subscription and defaults to a smaller model, so the defaults set the `claude` kit's `model` argument (through `docker.io/sbx/claude`, the agent's own kit). A `model` in your own settings wins.

## Secrets

A kit that needs a credential declares it as one or more `sbx` services: the variable the sandbox sees, and the header the proxy sets on requests to each host. The sandbox sees only the stand-in `proxy-managed`; `sbx` on your host adds the real value to requests to those hosts. The env file supplies the value and approves the hosts:

```yaml
secrets:
  storyblok:                              # the service name the kit declares
    ref: op://<vault>/<item>/credential   # resolved on the host
    refresh: 1h
bindings:
  storyblok:
    apiKey:
      domains: [mapi.storyblok.com]
```

| Kit | Service | Variable | Hosts to bind |
|---|---|---|---|
| `context7` | `context7` | `CONTEXT7_API_KEY` | `mcp.context7.com` |
| `storyblok` | `storyblok` | `STORYBLOK_TOKEN` | the kit's `apiHost` (default `mapi.storyblok.com`) |
| `storyblok` | `storyblok-mcp` (the same token) | none | `mcp.storyblok.com` |

- **`refresh`:** how long `sbx` holds a resolved value before asking 1Password again. A service secret's default is 55 minutes; the examples set `1h` explicitly. `on-demand` asks on every request, which takes several seconds each time.
- **`op://` names** can hold only letters, digits, `-`, `_`, `.` and spaces (quote a reference with spaces). For any other character, such as brackets, rename the item or use its ID ([1Password's syntax](https://www.1password.dev/cli/secret-reference-syntax)). `sbx env plan` doesn't resolve references, so a bad one shows only when the sandbox is created.
- **1Password** asks once to allow `sbx` (and `wslhost`, when `sbx.exe` runs from WSL), and again after a while.
- **Where `sbx` keeps secrets in WSL:** in its file store under `~/.config/com.docker.sandboxes` when no keyring runs, but in GNOME Keyring as soon as one is running, and nothing unlocks a keyring at login in WSL, so `sbx` then prompts for its password. To keep the file store, stop the keyring's secrets service from starting on demand: per-user D-Bus files in `~/.local/share/dbus-1/services` for `org.freedesktop.secrets` and `org.gnome.keyring` with `Exec=/bin/false`, and `systemctl --user mask gnome-keyring-daemon.socket gnome-keyring-daemon.service`.
- **1Password from WSL:** `sbx` resolves `op://` by running `op`, and in WSL only the Windows `op.exe` can reach the 1Password app. Link it into an absolute `PATH` folder: `ln -s "$(command -v op.exe)" ~/.local/bin/op`.
- **Scope:** a secret belongs to its sandbox and is removed with it. A binding is saved in `sbx`'s global `credentials.yaml` and stays after `sbx env rm` unless you pass `--prune-bindings`, which removes the whole binding for each service the file names, including for other sandboxes.
- Without a binding, `sbx` still creates the sandbox but sends nothing, and says so.
- Use a token with the least access the work needs, e.g. read-only and limited to one space, and give it an expiry.

## Git on a folder from another OS

A recipe for `sbx` in WSL or Linux, or for the Windows `sbx` on a clone on the Windows disk, needs nothing here: the sandbox sees no mode changes. When the Windows `sbx` mounts a WSL folder, the sandbox sees every file as executable, so its git reports every file as a mode change. The recipe then turns mode checks off inside the sandbox only, through git's environment config, which outranks the repo's own:

```yaml
env:
  GIT_CONFIG_COUNT: "1"
  GIT_CONFIG_KEY_0: core.fileMode
  GIT_CONFIG_VALUE_0: "false"
```

`sbx` adds its own entry to these, putting it first and renumbering, so start at 0. Git on WSL keeps its own setting.

## A clone on the Windows disk

For `sbx.exe` with a clone on the Windows disk, the clone's `node_modules` is Windows npm's (Windows builds of native packages, `.cmd` shims), which the Linux sandbox can't run, and installing Linux ones into it would break the clone for Windows. Give the sandbox its own: an empty folder beside the recipe, mounted over the clone's `node_modules` (inside the sandbox a Windows path appears with its drive as a folder, `D:\…` → `/d/…`), then `npm ci` inside the sandbox. For a private feed, add the `npm-feed` kit (its README has the recipe entries).

```yaml
additionalWorkspaces:
  - path: node_modules
    target: /d/<path to the clone>/node_modules
```

Expect it to be slow: every file the sandbox reads comes over the mount from the Windows disk. On a Next.js project with about 2,000 packages, `npm ci` took about 20 minutes, `npm run lint` about 4 minutes and the Vitest suite about 5, against 29 s and 13 s in plain WSL.

## Ports

`ports` publishes a sandbox port on the host's loopback, so a browser on the host can reach the dev server. Creation fails if the host port is taken.

## A write session

The project recipe is read-only (`<project>-ro`): its tokens can't change anything. When the agent needs to write (e.g. to Storyblok), make a second recipe in its own folder, `name: <project>-rw`, with a short-lived write token as the secret. Create it when you need it, and remove it afterwards with `sbx env rm`, which removes its secret too. Then delete the token, or let it expire.
