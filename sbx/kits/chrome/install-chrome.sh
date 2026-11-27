#!/usr/bin/env bash
set -euo pipefail

# Installs Google Chrome stable from Google's Debian repository, with the packages it depends on, and has it trust the
# CAs added to the system's store under /usr/local/share/ca-certificates (such as a sandbox proxy's).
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

# Chrome on Linux doesn't read the system's CA store, so a CA added there is passed to it with the CACertificates
# managed policy, which applies to every profile, including the temporary ones test runners create.
policy=$policies/local-ca-certificates.json
shopt -s nullglob
cas=(/usr/local/share/ca-certificates/*.crt)
if [[ ${#cas[@]} -eq 0 ]]; then
  echo "skipped Chrome CA policy: no CAs in /usr/local/share/ca-certificates"
  exit 0
fi
for ca in "${cas[@]}"; do openssl x509 -in "$ca" -outform DER | base64 -w0 | jq -R .; done | jq -s '{CACertificates: .}' > "$policy"
chmod 644 "$policy"
echo "Chrome trusts: $(basename -a "${cas[@]}" | paste -sd ' ')"
