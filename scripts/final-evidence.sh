#!/usr/bin/env bash
# 收尾验收：把可离线验证的证据一次性打印出来。
set -euo pipefail

P="${REPO_ROOT:-$(cd "$(dirname "$0")/.." && pwd)}"
HAP="${HAP:-$P/entry/build/default/outputs/default/entry-default-unsigned.hap}"
ENGINE_TAR="${ENGINE_TAR:-$P/entry/src/main/resources/rawfile/tools/official-engine.tar.gz}"
NODE_BIN="${NODE_BIN:-$(command -v node)}"

echo "== HAP =="
ls -la "$HAP" | awk '{printf "  %s bytes\n", $5}'
echo "== manifest =="
grep '"name"' "$P/entry/src/main/resources/rawfile/tools/runtime-manifest.json" | sed 's/^/  /'
echo "== entry/libs =="
ls "$P/entry/libs/arm64-v8a" | sed 's/^/  /'
echo "== engine archive =="
zstd -dc "$ENGINE_TAR" | tar -tf - | wc -l | awk '{print "  entries:", $1}'
echo "== host tests =="
"$NODE_BIN" "$P/scripts/test.cjs" 2>&1 | grep -E '^# (pass|fail)|pass [0-9]+|fail [0-9]+' | tail -3
