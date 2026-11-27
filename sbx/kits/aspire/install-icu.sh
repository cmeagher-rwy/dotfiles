#!/usr/bin/env bash
set -euo pipefail

# Installs ICU (libicu<version>), which the Aspire CLI, a .NET program, needs for globalization.
# Usage (as root): install-icu.sh
# The package's name carries ICU's major version, which differs between Debian releases, so it's looked up.

if ldconfig -p | grep -q 'libicuuc\.so\.'; then
  echo "skipped ICU: already installed"
  exit 0
fi

export DEBIAN_FRONTEND=noninteractive
apt-get update -q
package=$(apt-cache pkgnames libicu | grep -E '^libicu[0-9]+$' | sort -V | tail -n 1)
if [[ -z "$package" ]]; then
  echo "failed: no libicu package found"
  exit 1
fi
apt-get install -y -q --no-install-recommends "$package"
rm -rf /var/lib/apt/lists/*
echo "installed $package"
