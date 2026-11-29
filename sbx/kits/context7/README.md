# context7

A `sbx` mixin kit that lets a sandboxed Claude Code use Context7 with an API key that never enters the sandbox: it allows Context7's MCP server, has `sbx`'s proxy add the key to requests to it, and registers an MCP server, `context7`. It takes the place of the `context7` plugin's own server, which sends no key, so it would need signing in to Context7 in each sandbox.

## What it does

- **The key:** the kit declares the `sbx` credential service `context7`. Inside the sandbox, `CONTEXT7_API_KEY` holds only the stand-in `proxy-managed`, and the proxy sets `Authorization: Bearer <key>` on each request to `mcp.context7.com`, replacing whatever header the client sent.
- **The MCP server:** at creation, an install hook (as `agent`) runs:

```sh
claude mcp add --scope user --transport http context7 'https://mcp.context7.com/mcp?client=claude-code-plugin' \
  --header 'Authorization: Bearer ${CONTEXT7_API_KEY}'
```

- **It replaces the plugin's server.** The URL is the plugin's own, and Claude Code connects a server only once when a user-scope server and a plugin's point at the same URL, using the user-scope one. So with the plugin enabled, `claude mcp list` shows only `context7`, not `plugin:context7:context7`. The tools are named `mcp__context7__…` instead of `mcp__plugin_context7_context7__…`. If the plugin's URL changes, both servers load, and the plugin's fails to connect.
- **Its header:** in a sandbox the proxy replaces it; it's set anyway so Claude Code doesn't fall back to an OAuth sign-in, and so the server also works outside `sbx` with the variable set to a real key. It's stored in `~/.claude.json` with the variable's name, which Claude Code expands each time it connects.

Context7's server accepts the MCP handshake with any `Bearer` value, so `claude mcp list` shows `context7` as connected even when the key is wrong; a tool call (such as looking up a library's docs) is what shows the key works.

## What the recipe supplies

The key and the approval to send it, in the env file:

```yaml
secrets:
  context7:
    ref: op://<vault>/<item>/credential   # or another source sbx accepts
    refresh: 1h                           # sbx holds the value for an hour instead of asking the vault on each request
bindings:
  context7:
    apiKey:
      domains: [mcp.context7.com]
```

The secret is scoped to the sandbox and removed with it. The binding is saved in `sbx`'s global `credentials.yaml` and stays after `sbx env rm` unless you pass `--prune-bindings`. Without a binding, `sbx` creates the sandbox but sends nothing, and says so.

## Arguments

None.

## Hosts it allows

| Host | Phase | Why |
|---|---|---|
| `mcp.context7.com` | runtime | Context7's MCP server |

## Log

`/tmp/context7.log` in the sandbox has the hook's output, and a `failed:` line if it failed. A failure never fails the sandbox's creation.
