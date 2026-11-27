# storyblok

A `sbx` mixin kit that lets a sandboxed Claude Code use Storyblok with a personal access token: it allows the Management API host for the space's region and Storyblok's MCP server, and registers an MCP server, `storyblok-token`, that sends the token.

## What it does

At creation, an install hook (as `agent`) runs:

```sh
claude mcp add --scope user --transport http storyblok-token https://mcp.storyblok.com/mcp \
  --header 'Authorization: Bearer ${STORYBLOK_PERSONAL_ACCESS_TOKEN}'
```

The header is stored in `~/.claude.json` with the variable's name, and Claude Code fills in the variable's value each time it connects, so the token's value is never written to a file. If the variable isn't set, Claude Code sends the text as written, and `claude mcp list` warns `Missing environment variables: STORYBLOK_PERSONAL_ACCESS_TOKEN`.

Storyblok's server accepts the MCP handshake without a valid token, so `claude mcp list` shows `storyblok-token` as connected either way; a tool call (such as listing stories) is what shows the token works.

## What the recipe supplies

The token, as an `sbx` secret exported to the sandbox as `STORYBLOK_PERSONAL_ACCESS_TOKEN` and sent to `mcp.storyblok.com` and the Management API host. The sandbox then holds only `sbx`'s placeholder, which its proxy swaps for the real token on requests to those hosts.

## Arguments

| Name | Values | Default | Meaning |
|---|---|---|---|
| `apiHost` | `mapi.storyblok.com` (EU), `api-us.storyblok.com` (US), `api-ca.storyblok.com` (Canada), `api-ap.storyblok.com` (Australia), `app.storyblokchina.cn` (China) | `mapi.storyblok.com` | The Management API host for the space's region |

## Hosts it allows

All in the runtime phase.

| Host | Why |
|---|---|
| `apiHost` | Storyblok's Management API, for tools and scripts that call it directly |
| `mcp.storyblok.com` | Storyblok's MCP server |

## Log

`/tmp/storyblok.log` in the sandbox has the hook's output, and a `failed:` line if it failed. A failure never fails the sandbox's creation.
