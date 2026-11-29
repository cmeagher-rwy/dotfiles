# syntax=docker/dockerfile:1
FROM debian:bookworm-slim AS fetch
ARG NODE_VERSION
ARG TARGETARCH
RUN apt-get update \
  && apt-get install -y --no-install-recommends ca-certificates curl xz-utils \
  && rm -rf /var/lib/apt/lists/*
WORKDIR /tmp/node
RUN set -eu; \
  case "$TARGETARCH" in amd64) arch=x64 ;; arm64) arch=arm64 ;; *) echo "no Node.js build for $TARGETARCH" >&2; exit 1 ;; esac; \
  file="node-v${NODE_VERSION}-linux-${arch}.tar.xz"; \
  curl -fsSLO "https://nodejs.org/dist/v${NODE_VERSION}/${file}"; \
  curl -fsSL "https://nodejs.org/dist/v${NODE_VERSION}/SHASUMS256.txt" | grep " ${file}\$" | sha256sum -c -; \
  mkdir /out; \
  tar -xJf "$file" -C /out --strip-components=1 --no-same-owner --exclude='*/CHANGELOG.md' --exclude='*/README.md' --exclude='*/LICENSE'

# The overlay holds only Node.js, under /usr/local as the tarball lays it out.
FROM scratch
COPY --from=fetch /out/ /usr/local/
# Next.js sends usage telemetry to telemetry.nextjs.org, which the sandbox's policy holds for approval on every build;
# this is its documented opt-out.
ENV NEXT_TELEMETRY_DISABLED=1
