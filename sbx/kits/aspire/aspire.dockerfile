# syntax=docker/dockerfile:1
FROM debian:bookworm-slim AS fetch
ARG ASPIRE_VERSION
RUN apt-get update \
  && apt-get install -y --no-install-recommends ca-certificates curl \
  && rm -rf /var/lib/apt/lists/*
# Aspire's documented install script downloads the release for this platform and checks its SHA-512 sum. The release
# puts files beside the CLI, so it's installed to a folder of its own, with a link to it on the PATH. The script's
# marker file makes the CLI use the folder above its own as its home (for logs and caches), which a root-owned install
# can't write to; without it, the CLI uses ~/.aspire, as for any other install.
RUN set -eu; \
  curl -fsSL https://aspire.dev/install.sh -o /tmp/install.sh; \
  bash /tmp/install.sh --version "$ASPIRE_VERSION" --install-path /out/lib/aspire --skip-path; \
  rm /out/lib/aspire/.aspire-install.json; \
  mkdir /out/bin; \
  ln -s /usr/local/lib/aspire/aspire /out/bin/aspire; \
  chown -R 0:0 /out; \
  chmod -R a+rX /out
COPY --chmod=0755 install-icu.sh loopback-forward.js /out/lib/aspire-kit/

# The overlay holds only the CLI, the ICU install script and the dashboard forwarder.
FROM scratch
COPY --from=fetch /out/ /usr/local/
# Aspire's documented opt-out. Its telemetry also probes the cloud instance-metadata address, which a sandbox must
# never reach.
ENV ASPIRE_CLI_TELEMETRY_OPTOUT=true
# The sandbox sets lowercase https_proxy but only uppercase NO_PROXY, and @grpc/grpc-js reads only lowercase names,
# so an app's OTLP gRPC export to the dashboard on localhost would go through the proxy and fail. grpc-js checks
# no_grpc_proxy before no_proxy, and nothing else reads it.
ENV no_grpc_proxy=localhost,127.0.0.1,::1
