#!/usr/bin/env bash
set -euo pipefail
R="${NATIVE_ROOT:-${XDG_CACHE_HOME:-$HOME/.cache}/pocket-harness-native}"
W="${RIPGREP_BUILD:-$R/ripgrep-build}"
RIPGREP_VERSION="${RIPGREP_VERSION:-14.1.1}"
# Expected SHA-256 of crates.io ripgrep-14.1.1.crate tarball; override when upgrading RIPGREP_VERSION.
RIPGREP_SHA256="${RIPGREP_SHA256:-4dad02a2f9c8c3c8d89434e47337aa654cb0e2f50e806582465f6776e030fa65}"
mkdir -p "$W"
cd "$W"
if [ ! -f ripgrep.tar.gz ]; then
  curl -fsSL --retry 2 "https://crates.io/api/v1/crates/ripgrep/${RIPGREP_VERSION}/download" -o ripgrep.tar.gz.part
  mv -f ripgrep.tar.gz.part ripgrep.tar.gz
fi
echo "${RIPGREP_SHA256}  ripgrep.tar.gz" | sha256sum -c -
if [ ! -d src ]; then mkdir -p src && tar -xzf ripgrep.tar.gz -C src --strip-components=1; fi
echo '=== layout ==='
ls src | head
echo '=== crates ==='
ls src/crates
echo '=== core crate ==='
sed -n '1,40p' src/crates/core/Cargo.toml
echo '=== lib entry of ripgrep crate ==='
grep -rn 'pub fn run' src/crates/core/src/*.rs | head -5
grep -n '^name' src/crates/core/Cargo.toml
