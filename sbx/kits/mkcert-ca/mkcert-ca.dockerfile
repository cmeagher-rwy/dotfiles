# syntax=docker/dockerfile:1
FROM debian:bookworm-slim AS link
# A folder for mkcert's CAROOT whose rootCA.pem is the system's CA bundle. `next dev --experimental-https` sets its
# server's NODE_EXTRA_CA_CERTS to "$(mkcert -CAROOT)/rootCA.pem"; the bundle holds the host's mkcert root (added by
# the install hook) and the sandbox proxy's CA, so the server trusts both. The default, the mkcert root alone, drops
# the proxy's CA, and the server's calls to hosts the proxy injects a credential for then fail.
RUN mkdir -p /out/usr/local/share/mkcert-ca \
  && ln -s /etc/ssl/certs/ca-certificates.crt /out/usr/local/share/mkcert-ca/rootCA.pem

FROM scratch
COPY --from=link /out/ /
ENV CAROOT=/usr/local/share/mkcert-ca
