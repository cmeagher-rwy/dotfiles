# node

A `sbx` mixin kit that adds Node.js and npm, at the version a project chooses, from nodejs.org's official Linux tarball.

## What it does

At build, it downloads `node-v<version>-linux-<arch>.tar.xz` from `nodejs.org/dist`, checks it against that release's `SHASUMS256.txt`, and lays it out under `/usr/local` (`node`, `npm` and `npx` in `/usr/local/bin`), owned by root. Nothing runs at creation.

It sets `NEXT_TELEMETRY_DISABLED=1`, Next.js's documented telemetry opt-out: otherwise every `next build` or `next dev` asks to reach `telemetry.nextjs.org`, which the sandbox's policy holds for approval. Other tools ignore it.

`sbx` sets `NODE_USE_ENV_PROXY=1`, so Node's own `fetch` goes through the sandbox's proxy. Node 22 calls that experimental and prints `Warning: EnvHttpProxyAgent is experimental` once per process, on standard error. It's harmless.

## Arguments

| Name | Values | Default | Meaning |
|---|---|---|---|
| `version` | `<major>.<minor>.<patch>`, e.g. `22.23.4` | none: required | The Node.js release, usually a project's `.nvmrc` |

Pass it as `--kit-arg node.version=22.23.4`, or in a recipe under the kit's `args`.

## Hosts it allows

None. npm's registry, `registry.npmjs.org`, is already allowed by `sbx`'s default policy. A private registry needs its own rule and credentials in the project's recipe.

## What the recipe supplies

The `version` argument.
