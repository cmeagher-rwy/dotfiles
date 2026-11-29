# storyblok

A `sbx` mixin kit that lets a sandboxed Claude Code use Storyblok with a personal access token that never enters the sandbox: it allows the Management API host for the space's region and Storyblok's MCP server, has `sbx`'s proxy add the token to requests to both, and registers an MCP server, `storyblok-token`.

## What it does

- **The token:** the kit declares two `sbx` credential services for the same token, as the proxy sets each host's `Authorization` header in a different format and replaces whatever header the client sent:
  - `storyblok`: the bare token on requests to the Management API (`apiHost`), which refuses `Bearer`. Inside the sandbox, `STORYBLOK_TOKEN` holds only the stand-in `proxy-managed`.
  - `storyblok-mcp`: `Bearer <token>` on requests to the MCP server, which needs it. It sets no variable.

  One service with two `inject` entries would be simpler, but `sbx` (0.54.1) applies the first entry's format to every host, so the MCP server would get the bare token and refuse it.
- **The MCP server:** at creation, an install hook (as `agent`) runs:

```sh
claude mcp add --scope user --transport http storyblok-token https://mcp.storyblok.com/mcp \
  --header 'Authorization: Bearer ${STORYBLOK_TOKEN}'
```

In a sandbox the proxy replaces this header; it's set anyway so Claude Code doesn't fall back to an OAuth sign-in, and so the server also works outside `sbx` with the variable set to a real token. It's stored in `~/.claude.json` with the variable's name, which Claude Code expands each time it connects.

`claude mcp list` doesn't show whether the token works: Storyblok's server accepts the MCP handshake without a valid token, and with made-up tokens the list has shown both "Connected" and "Needs authentication". A tool call (such as listing stories) is what shows it.

## The Storyblok CLI

The kit doesn't install it; a project usually has it as a dev dependency (`storyblok`). The CLI (checked in 4.24.0's code; its docs only mention `storyblok login`) takes its login from `STORYBLOK_LOGIN`, `STORYBLOK_TOKEN` and `STORYBLOK_REGION` when all three are set, ahead of `~/.storyblok/credentials.json`, and sends the token as the bare `Authorization` header, which the proxy replaces on requests to `apiHost`. The kit's variable is `STORYBLOK_TOKEN` for this reason; the recipe sets the other two in `env` (`STORYBLOK_REGION` as `eu`, `us`, `ca`, `ap` or `cn`, matching `apiHost`; `STORYBLOK_LOGIN` any non-empty value, as the CLI only stores it). Untested in a sandbox, as are the hosts the CLI calls besides the Management API (its code also names `api.storyblok.com` and `app.storyblok.com`), which the network policy would hold for approval.

## What the recipe supplies

The token, once for each service, and the approval to send it, in the env file:

```yaml
secrets:
  storyblok:
    ref: op://<vault>/<item>/credential   # or another source sbx accepts
    refresh: 1h                           # how long sbx holds the value before asking the vault again (default 55m)
  storyblok-mcp:
    ref: op://<vault>/<item>/credential   # the same token
    refresh: 1h
bindings:
  storyblok:
    apiKey:
      domains: [mapi.storyblok.com]       # apiHost
  storyblok-mcp:
    apiKey:
      domains: [mcp.storyblok.com]
```

Each secret is scoped to the sandbox and removed with it. The bindings are saved in `sbx`'s global `credentials.yaml` and stays after `sbx env rm` unless you pass `--prune-bindings`. Without a binding, `sbx` creates the sandbox but sends nothing, and says so.

## Arguments

| Name | Values | Default | Meaning |
|---|---|---|---|
| `apiHost` | `mapi.storyblok.com` (EU), `api-us.storyblok.com` (US), `api-ca.storyblok.com` (Canada), `api-ap.storyblok.com` (Australia), `app.storyblokchina.cn` (China) | `mapi.storyblok.com` | The Management API host for the space's region |
| `deliveryHost` | `api.storyblok.com` (EU), `api-us.storyblok.com` (US), `api-ca.storyblok.com` (Canada), `api-ap.storyblok.com` (Australia), `app.storyblokchina.cn` (China) | `api.storyblok.com` | The Content Delivery API host for the space's region. Outside the EU it's the same host as `apiHost` |

## Hosts it allows

All in the runtime phase.

| Host | Why |
|---|---|
| `apiHost` | Storyblok's Management API, for tools and scripts that call it directly |
| `deliveryHost` | Storyblok's Content Delivery API, which a site's build and dev server read content from, with the project's own delivery token. The proxy adds nothing to these requests in the EU; elsewhere the host is `apiHost`'s, so it also gets the personal access token's `Authorization` header |
| `mcp.storyblok.com` | Storyblok's MCP server |

## Log

`/tmp/storyblok.log` in the sandbox has the hook's output, and a `failed:` line if it failed. A failure never fails the sandbox's creation.
