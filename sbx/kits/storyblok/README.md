# storyblok

A `sbx` mixin kit that lets a sandboxed Claude Code use Storyblok with a personal access token that never enters the sandbox: it allows the Management API host for the space's region and Storyblok's MCP server, has `sbx`'s proxy add the token to requests to both, and registers an MCP server, `storyblok-token`.

## What it does

- **The token:** the kit declares the `sbx` credential service `storyblok`. Inside the sandbox, `STORYBLOK_PERSONAL_ACCESS_TOKEN` holds only the stand-in `proxy-managed`, and the proxy sets the `Authorization` header on each request to the two hosts: the bare token for the Management API (which doesn't accept `Bearer`), `Bearer <token>` for the MCP server. It replaces whatever header the client sent.
- **The MCP server:** at creation, an install hook (as `agent`) runs:

```sh
claude mcp add --scope user --transport http storyblok-token https://mcp.storyblok.com/mcp \
  --header 'Authorization: Bearer ${STORYBLOK_PERSONAL_ACCESS_TOKEN}'
```

In a sandbox the proxy replaces this header; it's set anyway so Claude Code doesn't fall back to an OAuth sign-in, and so the server also works outside `sbx` with the variable set to a real token. It's stored in `~/.claude.json` with the variable's name, which Claude Code expands each time it connects.

`claude mcp list` doesn't show whether the token works: Storyblok's server accepts the MCP handshake without a valid token, and with made-up tokens the list has shown both "Connected" and "Needs authentication". A tool call (such as listing stories) is what shows it.

## What the recipe supplies

The token and the approval to send it, in the env file:

```yaml
secrets:
  storyblok:
    ref: op://<vault>/<item>/credential   # or another source sbx accepts
    refresh: 1h                           # sbx holds the value for an hour instead of asking the vault on each request
bindings:
  storyblok:
    apiKey:
      domains: [mapi.storyblok.com, mcp.storyblok.com]   # apiHost, and the MCP server
```

The secret is scoped to the sandbox and removed with it. The binding is saved in `sbx`'s global `credentials.yaml` and stays after `sbx env rm` unless you pass `--prune-bindings`. Without a binding, `sbx` creates the sandbox but sends nothing, and says so.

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
