# mkcert-ca

A `sbx` mixin kit that makes the sandbox trust the host's [mkcert](https://github.com/FiloSottile/mkcert) root certificate, for projects whose dev server serves HTTPS with an mkcert certificate (e.g. `next dev --experimental-https`).

## What it does

At creation, an install hook (as root) copies `/home/agent/.local/share/mkcert/rootCA.pem` to `/usr/local/share/ca-certificates/mkcert-rootCA.crt` and runs `update-ca-certificates`. Tools that read the system's trust store then accept the dev server's certificate: `curl`, and .NET's `HttpClient`, which Aspire's health checks use. Without it, a health check against `https://localhost:<port>` fails to connect and Aspire shows the resource as Unhealthy, though the server answers.

That path is where mkcert keeps its root for the sandbox user by default.

It also sets `CAROOT` (mkcert's own variable for where its root lives) to `/usr/local/share/mkcert-ca`, whose `rootCA.pem` is a link to the system's CA bundle (`/etc/ssl/certs/ca-certificates.crt`). `next dev --experimental-https` sets its server's `NODE_EXTRA_CA_CERTS` to `$(mkcert -CAROOT)/rootCA.pem`, replacing the sandbox's own setting (the same bundle). With the mkcert root alone, the server stops trusting the `sbx` proxy's CA, and its calls to hosts the proxy injects a credential for (the proxy re-signs only those) fail with `SELF_SIGNED_CERT_IN_CHAIN`. The bundle holds both. Because of it, `mkcert -install` or a new certificate from `mkcert` inside the sandbox fails: there's no CA key there, which is as intended.

If the file isn't there, the hook logs a line and changes nothing.

## With the `chrome` kit

The `chrome` kit passes the certificates in `/usr/local/share/ca-certificates` to Chrome at each sandbox start, so Chrome trusts this root too, whatever order the kits are listed or run in.

## What the recipe supplies

The root's public certificate, read-only, never its key (`rootCA-key.pem`). With the key, anything in the sandbox could issue certificates the host trusts.

```yaml
additionalWorkspaces:
  - path: '/home/<user>/.local/share/mkcert/rootCA.pem'
    target: /home/agent/.local/share/mkcert/rootCA.pem
    readOnly: true
```

`mkcert -CAROOT` on the host prints the folder that holds it.

## Arguments

None.

## Log

`/tmp/mkcert-ca.log` in the sandbox has the hook's output, and a `failed:` line if it failed. A failure never fails the sandbox's creation.
