#!/usr/bin/env bash
# Resolve the shipped plugin configuration in a fresh profile. Do not load OHOS addons.
set -euo pipefail
R="${NATIVE_ROOT:-/var/tmp/deepseek-harmony-native}"
P="$(cd "$(dirname "$0")/.." && pwd)"
profile="${1:-sdk}"
case "$profile" in sdk|web) ;; *) echo "expected sdk or web" >&2; exit 2;; esac
NODE="${NODE:-$R/host-node/bin/node}"
archive="${ENGINE_ARCHIVE:-$P/entry/src/main/resources/rawfile/tools/official-engine.tar.gz}"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/engine" "$work/home"
# GNU tar detects both legacy gzip and the current zstd streams on read.
tar -xf "$archive" -C "$work/engine"
dump() {
  ( cd "$1" && DSH_HOME="$work/home/$2" "$NODE" --jitless \
      node_modules/@deepseek-ai/dsh/lib/bin.js --profile "$profile" --dump-config ) > "$work/$2.yml"
  grep -q "name: '@deepseek-ai/dsh-" "$work/$2.yml"
}
dump "$work/engine" shipped
echo "$profile: $(grep -c "name: '" "$work/shipped.yml") entries"
if [ -d "$R/official-engine/node_modules" ]; then
  dump "$R/official-engine" full
  diff -u "$work/full.yml" "$work/shipped.yml"
  echo "$profile matches the full dependency tree"
fi
