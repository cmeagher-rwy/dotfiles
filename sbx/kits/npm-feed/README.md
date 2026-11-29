# npm-feed

A `sbx` mixin kit for installing packages from one private npm feed that takes Basic authentication, such as an Azure Artifacts feed, without the feed's token inside the sandbox.

## What it does

- **Network:** allows `GET` and `HEAD` on the feed's paths (`paths`) on its host (`host`). Installing only reads the feed, so nothing in the sandbox can publish to it.
- **Credential:** declares the inject-only service `npm-feed`. On every request to `host`, `sbx`'s proxy sets `Authorization: Basic <secret>`, replacing whatever npm sent.

npm only sends an `Authorization` header when the project's `.npmrc` gives it credentials for the feed, e.g. `username` and `_password=${TOKEN_VARIABLE}`. The recipe sets that variable to any base64 value (a dummy), so npm sends a header for the proxy to replace and never sees the real token.

## Arguments

| Name | Values | Default | Meaning |
|---|---|---|---|
| `host` | a host name | `pkgs.dev.azure.com` | The feed's host. |
| `paths` | a policy path pattern | required | The paths the feed is served under, e.g. `/<org>/**` for an Azure DevOps organisation. |

## Hosts it allows

| Host | Requests | Why |
|---|---|---|
| `host` | `GET`, `HEAD` on `paths` | The feed's package metadata and tarballs. |

The proxy adds the header to every request to `host`, not only to `paths`. On `pkgs.dev.azure.com` that includes other organisations' feeds a sandbox can reach, such as Microsoft's public feeds the `aspire` kit allows: the token goes to the same service, but outside your organisation's paths.

## What the recipe supplies

- The secret `npm-feed`: the Basic credential, `base64("<username>:<token>")`, resolved on the host. With npm's `_password`, the token is the value base64-decoded.
- A binding for `npm-feed` on `host`.
- In `env`, the variable the project's `.npmrc` reads, set to a dummy base64 value.

For an Azure Artifacts feed whose 1Password item holds the token base64-encoded (as npm's `_password` takes it), from `sbx.exe` on Windows:

```yaml
kits:
  - source: 'C:\Users\<user>\.dotfiles\sbx\kits\npm-feed'
    args:
      paths: /<org>/**
secrets:
  npm-feed:
    command: >-
      powershell -NoProfile -Command "$p = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String((op read 'op://<vault>/<item>/credential').Trim())); [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes('<org>:' + $p))"
    refresh: 1h
bindings:
  npm-feed:
    apiKey:
      domains: [pkgs.dev.azure.com]
env:
  # A dummy, so npm sends a header for the proxy to replace: base64("dummy").
  <TOKEN_VARIABLE>: ZHVtbXk=
```

From `sbx` on Linux or in WSL, the same secret as a shell command: `printf '<org>:%s' "$(op read 'op://<vault>/<item>/credential' | base64 -d)" | base64 -w0`.

`sbx` checks a `command:` secret when it creates the sandbox and gives it 30 seconds, so approve 1Password's prompt promptly; if it times out, run the command again.

## Log

None: the kit only declares network rules and a credential.
