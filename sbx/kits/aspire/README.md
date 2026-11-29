# aspire

A `sbx` mixin kit that adds the Aspire CLI, at the version a project chooses, for running an AppHost whose own code needs no .NET (such as a TypeScript AppHost). Add the `node` kit too for a TypeScript AppHost.

## What it does

- **At build,** it runs Aspire's documented install script (`https://aspire.dev/install.sh`), which downloads the release for `version` and checks its SHA-512 sum. The release puts files beside the CLI, so it goes in `/usr/local/lib/aspire`, owned by root, with an `aspire` link in `/usr/local/bin`. The script's marker file (`.aspire-install.json`) is left out: with it, the CLI writes its logs and caches next to its root-owned binary, which fails; without it, the CLI uses `~/.aspire`, as for any other install.
- **At creation,** an install hook (as root) installs the ICU library (the newest `libicu` package), which the CLI needs and the sandbox lacks. It takes a few seconds.
- **It keeps an app's telemetry to the dashboard off the proxy** (`no_grpc_proxy=localhost,127.0.0.1,::1`). The sandbox sets lowercase `https_proxy` but only uppercase `NO_PROXY`, and Node's gRPC library (`@grpc/grpc-js`, used by OpenTelemetry's gRPC exporters) reads only lowercase names, so without it the export to `localhost` goes through the proxy and fails (`tlsv1 alert no application protocol`). grpc-js checks `no_grpc_proxy` first.
- **At each start, with `dashboardPort` set,** a startup hook (as `agent`) runs `loopback-forward.js`, a small Node TCP forwarder that listens on every address on the port above `dashboardPort` and passes connections to `127.0.0.1:<dashboardPort>`. The dashboard listens on loopback only, and `sbx port publish` forwards to the sandbox's network address, so without it the dashboard can't be opened from the host. It needs Node (the `node` kit); without Node, or with `dashboardPort` empty, the hook logs a line to `/tmp/aspire-dashboard.log` and does nothing.
- **It turns the CLI's telemetry off** (`ASPIRE_CLI_TELEMETRY_OPTOUT=true`, Aspire's documented opt-out). The telemetry goes to Application Insights and also probes the cloud instance-metadata address (`169.254.169.254`), which a sandbox should never reach.

## Arguments

| Name | Values | Default | Meaning |
|---|---|---|---|
| `version` | `x.y.z` | required | Aspire CLI release to install. Use the SDK version in the project's `aspire.config.json`: the CLI warns when the two differ. |
| `dashboardPort` | a port number, or empty | empty | The dashboard's port: the `https` one in the launch profile's `applicationUrl` in the project's `aspire.config.json`. The forwarder listens one port above it. |

## Hosts it allows

All in the runtime phase.

| Host | Requests | Why |
|---|---|---|
| `*.nuget.org` | all | NuGet (`api.nuget.org` and its search hosts), where the CLI finds templates and restores an AppHost's packages |
| `s.symcb.com`, `s.symcd.com`, `ts-ocsp.ws.symantec.com`, `ts-crl.ws.symantec.com` | all | Revocation lists for the certificates NuGet packages are signed with, which NuGet checks when it verifies a signature. Turning the check off (`NUGET_CERT_REVOCATION_MODE=offline`) would let a package signed with a revoked certificate install, which Microsoft advises against. |
| `www.microsoft.com` | `GET`, `HEAD` on `/pkiops/**`, `/pki/**` | The same, for Microsoft's certificates |
| `pkgs.dev.azure.com` | `GET`, `HEAD` on `/dnceng/public/**` and `/dnceng/9ee6d478-d288-47f7-aacc-f6e6d082ae6d/**` | Microsoft's public `dotnet9` feed, where the CLI also looks for packages. The second path is the same project by the ID the feed's index uses. |

The last two are bounded to those requests (`network-policy@2`), as the hosts serve much else. `pkgs.dev.azure.com` also serves private Azure DevOps feeds: in a sandbox with this kit, a request to one is refused with `403` rather than queueing an approval request, unless another kit allows it.

The DigiCert revocation hosts NuGet also uses (`crl3.digicert.com`, `crl4.digicert.com`) are allowed by `sbx`'s default `default-cert-validation` rule.

## What the recipe supplies

`version`, and for the dashboard, `dashboardPort` with a port published from the host's dashboard port to the one above it, so the login link Aspire prints works as it is:

```yaml
kits:
  - source: '/home/<user>/.dotfiles/sbx/kits/aspire'
    args:
      version: "13.6.4"
      dashboardPort: "17121"
ports:
  - sandbox: 17122
    host: 17121
```

## Running an AppHost

`aspire run` works as `agent`. Its development certificate is only partly trusted on Linux (the CLI says `PartiallyFailedToTrustTheCertificate`), and the dashboard listens on `localhost` inside the sandbox; to open it from the host, set `dashboardPort` and publish the forwarder's port (above). The login link, with its token, is in the AppHost's log under `~/.aspire/logs`.

## Log

`/tmp/aspire.log` in the sandbox has the ICU install's output, and `/tmp/aspire-dashboard.log` the dashboard forwarder's, each with a `failed:` line if it failed. A failure never fails the sandbox's creation. The CLI's own logs are in `~/.aspire/logs`.
