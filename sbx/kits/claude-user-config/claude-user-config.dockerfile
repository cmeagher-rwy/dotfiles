# syntax=docker/dockerfile:1
# An overlay holding only the kit's scripts; the claude kit supplies Claude Code, jq and git.
FROM scratch
COPY --chmod=0755 merge-claude-config.sh list-claude-marketplaces.sh install-claude-plugins.sh /usr/local/lib/claude-user-config/
