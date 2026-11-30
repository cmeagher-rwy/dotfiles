#!/usr/bin/env bash
set -euo pipefail

# Has Chrome trust the CAs added to the system's store under /usr/local/share/ca-certificates (such as a sandbox
# proxy's, or a local development CA another kit adds), through the CACertificates managed policy. Chrome on Linux
# doesn't read the system's store; the policy applies to every profile, including the temporary ones test runners
# create. Safe to run again: it rewrites the policy from what's in the store now.
# Usage (as root): trust-system-cas.sh [<ca-dir> <policy-file>]
# The two paths default to the system's; the policy is replaced only once every CA has been read, so a failure leaves
# Chrome with the CAs it trusted before.

if ! command -v google-chrome > /dev/null; then
  echo "skipped Chrome CA policy: Chrome isn't installed"
  exit 0
fi

store=${1:-/usr/local/share/ca-certificates}
policy=${2:-/etc/opt/chrome/policies/managed/local-ca-certificates.json}
mkdir -p "$(dirname "$policy")"
shopt -s nullglob
cas=("$store"/*.crt)
if [[ ${#cas[@]} -eq 0 ]]; then
  rm -f "$policy"
  echo "skipped Chrome CA policy: no CAs in $store"
  exit 0
fi
trap 'rm -f "$policy.tmp"' EXIT
for ca in "${cas[@]}"; do openssl x509 -in "$ca" -outform DER | base64 -w0 | jq -R .; done | jq -s '{CACertificates: .}' > "$policy.tmp"
chmod 644 "$policy.tmp"
mv "$policy.tmp" "$policy"
echo "Chrome trusts: $(basename -a "${cas[@]}" | paste -sd ' ')"
