# syntax=docker/dockerfile:1
# An overlay holding only the kit's scripts; the claude kit supplies bash and jq.
FROM scratch
COPY --chmod=0755 herdr-status.sh merge-herdr-hooks.sh /usr/local/lib/herdr-status/
