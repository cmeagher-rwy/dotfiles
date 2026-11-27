# context7

A `sbx` mixin kit that lets a sandboxed Claude Code use Context7 with an API key: it allows Context7's MCP server and registers an MCP server, `context7`, that sends the key. It takes the place of the `context7` plugin's own server, which sends no key, so it would need signing in to Context7 in each sandbox.

## What it does

At creation, an install hook (as `agent`) runs:

```sh
claude mcp add --scope user --transport http context7 'https://mcp.context7.com/mcp?client=claude-code-plugin' \
  --header 'Authorization: Bearer ${CONTEXT7_API_KEY}'
```

- **It replaces the plugin's server.** The URL is the plugin's own, and Claude Code connects a server only once when a user-scope server and a plugin's point at the same URL, using the user-scope one. So with the plugin enabled, `claude mcp list` shows only `context7`, not `plugin:context7:context7`. The tools are named `mcp__context7__…` instead of `mcp__plugin_context7_context7__…`. If the plugin's URL changes, both servers load, and the plugin's fails to connect.
- **It sends the key without writing it down.** The header is stored in `~/.claude.json` with the variable's name, and Claude Code fills in the variable's value each time it connects. If the variable isn't set, Claude Code sends the text as written, and `claude mcp list` warns `Missing environment variables: CONTEXT7_API_KEY`. With an `Authorization` header set, Claude Code doesn't fall back to signing in.

Context7's server accepts the MCP handshake with any `Bearer` value, so `claude mcp list` shows `context7` as connected even when the key is missing or wrong; a tool call (such as looking up a library's docs) is what shows the key works.

## What the recipe supplies

The key, as an `sbx` secret exported to the sandbox as `CONTEXT7_API_KEY` and sent to `mcp.context7.com`. The sandbox then holds only `sbx`'s placeholder, which its proxy swaps for the real key on requests to that host.

## Arguments

None.

## Hosts it allows

| Host | Phase | Why |
|---|---|---|
| `mcp.context7.com` | runtime | Context7's MCP server |

## Log

`/tmp/context7.log` in the sandbox has the hook's output, and a `failed:` line if it failed. A failure never fails the sandbox's creation.
