#!/usr/bin/env bash
set -euo pipefail

# Installs Google Chrome stable from Google's Debian repository, with the packages it depends on, and has it trust the
# CAs added to the system's store under /usr/local/share/ca-certificates (such as a sandbox proxy's), with
# trust-system-cas.sh beside it.
# Usage (as root): install-chrome.sh
# Google builds Chrome for Linux on amd64 only; on another architecture it prints a line and exits 0.

arch=$(dpkg --print-architecture)
if [[ "$arch" != amd64 ]]; then
  echo "skipped Google Chrome: no build for $arch"
  exit 0
fi

# Chrome's own package writes this same source file, so its updates keep working after the install.
key=/usr/share/keyrings/google-chrome.asc
curl -fsSL https://dl.google.com/linux/linux_signing_key.pub -o "$key"
echo "deb [arch=amd64 signed-by=$key] https://dl.google.com/linux/chrome/deb/ stable main" > /etc/apt/sources.list.d/google-chrome.list

export DEBIAN_FRONTEND=noninteractive
apt-get update -q
apt-get install -y -q --no-install-recommends google-chrome-stable
rm -rf /var/lib/apt/lists/*
echo "installed $(google-chrome --version)"

# Chrome downloads its components in the background, from hosts a sandbox
# doesn't allow; the ComponentUpdatesEnabled policy turns that off.
policies=/etc/opt/chrome/policies/managed
mkdir -p "$policies"
echo '{"ComponentUpdatesEnabled": false}' > "$policies/component-updates.json"
chmod 644 "$policies/component-updates.json"
echo "turned off Chrome's component updates"

bash "$(dirname "$0")/trust-system-cas.sh"
