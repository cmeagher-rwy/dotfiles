# chrome

A `sbx` mixin kit that adds Google Chrome stable, for tools that drive the installed Chrome rather than bringing their own: Playwright's `chrome` channel, and `chrome-devtools-mcp`.

## What it does

At creation, an install hook (as root) runs `install-chrome.sh`, which:

1. Adds Google's Debian repository and signing key, and installs `google-chrome-stable` with the packages it needs. Google builds Chrome for Linux on amd64 only; on another architecture it logs a line and installs nothing.
2. Turns off Chrome's component updates (the `ComponentUpdatesEnabled` managed policy), which it would otherwise download in the background from hosts a sandbox doesn't allow.
3. Has Chrome trust the CAs added to the system's store under `/usr/local/share/ca-certificates`, through the `CACertificates` managed policy. `sbx`'s proxy re-signs HTTPS with its own CA, which it puts there; Chrome on Linux doesn't read the system's store, so without this every HTTPS page fails with `ERR_CERT_AUTHORITY_INVALID`. The policy applies to every Chrome profile, including the temporary ones test runners create. A startup hook rebuilds it from the store at every sandbox start (`trust-system-cas.sh`; if a certificate can't be read, the previous policy stays and the hook logs `failed`), as another kit's install hook can add a CA after Chrome's install has run (`sbx` doesn't run install hooks in the recipe's order), e.g. the `mkcert-ca` kit's local development CA.

The policies are files in `/etc/opt/chrome/policies/managed/`. Chrome's package also takes over `x-www-browser`; links opened with `xdg-open` still go to `sbx`, which opens them on the host.

It takes about a minute, and runs again each time a sandbox is created.

## Hosts it allows and denies

| Host | Phase | Rule | Why |
|---|---|---|---|
| `dl.google.com` | install | allow | Google's Debian repository and signing key. `sbx`'s default policy allows it too; the kit's own rule keeps the install working under a stricter one. |
| `accounts.google.com`, `clients2.google.com` | runtime | deny | Chrome calls them in the background each time it starts (sign-in, update checks). Denied outright, they fail quietly instead of queueing an approval request. A sandbox with this kit can't reach them for anything else either, such as testing a Google sign-in. |

## Arguments

None.

## What the recipe supplies

Nothing.

## Log

`/tmp/chrome.log` in the sandbox has the install's output and a `failed:` line if it failed. A failure never fails the sandbox's creation.
