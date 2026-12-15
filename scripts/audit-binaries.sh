#!/usr/bin/env bash
# 扫描随包归档里的可执行二进制：只允许本工程为鸿蒙编译的那几个 .node；
# 并检查 ELF 加固标志（RELRO / BIND_NOW / NX / stack canary）。
#
# 路径可配置（不再写死 /mnt/d）：
#   ROOT   仓库根目录
#   T      official-engine.tar.gz
#   N      npm.tar.gz
#   HAP    可选：HAP 路径（存在时顺便审计 entry/libs）
#   READELF llvm-readelf/readelf
set -euo pipefail
FAILED=0
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
T="${T:-$ROOT/entry/src/main/resources/rawfile/tools/official-engine.tar.gz}"
N="${N:-$ROOT/entry/src/main/resources/rawfile/tools/npm.tar.gz}"
HAP="${HAP:-$ROOT/entry/build/default/outputs/default/entry-default-unsigned.hap}"
READELF="${READELF:-$(command -v llvm-readelf 2>/dev/null || command -v readelf 2>/dev/null || true)}"
WA="$(mktemp -d "${TMPDIR:-/tmp}/pocket-harness-bin-audit.XXXXXX")"
trap 'rm -rf "$WA"' EXIT

[ -f "$T" ] || { echo "找不到引擎归档：$T" >&2; exit 1; }

EXPECTED='./node_modules/@deepseek-ai/node-addon-system-linux-arm64/bin/gnu/system.node
./node_modules/@deepseek-ai/node-addon-system-linux-arm64/bin/musl/system.node
./node_modules/node-addon-require-builtin/build/napi/napi-v9-linux-arm64-gnu/require_builtin.node
./node_modules/node-addon-require-builtin/build/napi/napi-v9-linux-arm64-musl/require_builtin.node
./node_modules/node-pty/build/Release/pty.node
./node_modules/@pocket-harness/harmony-image/harmony_image.node'

echo '=== 1. 引擎归档里的二进制 ==='
ACTUAL=$(tar -tf "$T" | grep -E '\.(node|so|dll|exe|dylib|a|lib|wasm)$' | sort)
echo "$ACTUAL" | sed 's/^/  /'
echo
echo '=== 2. 与预期比对 ==='
if [ "$(printf '%s\n' "$ACTUAL" | sort)" = "$(printf '%s\n' "$EXPECTED" | sort)" ]; then
  echo '  ok：只有本工程编译的 6 个 .node'
else
  echo '  差异：'
  diff <(printf '%s\n' "$EXPECTED" | sort) <(printf '%s\n' "$ACTUAL" | sort) | sed 's/^/    /'
  exit 1
fi

echo
echo '=== 3. npm 归档里的二进制 ==='
if [ -f "$N" ]; then
  BIN=$(tar -tf "$N" | grep -E '\.(node|so|dll|exe|dylib)$' || true)
  if [ -z "$BIN" ]; then
    echo '  （无）'
  else
    echo "$BIN" | sed 's/^/  /'
    FAILED=1
  fi
else
  echo '  MISS npm.tar.gz（构建产物）'
fi

check_nx() {
  local f="$1"
  local stack_flags
  stack_flags=$("$READELF" -l -W "$f" 2>/dev/null | awk '/GNU_STACK/{print $7}')
  if [ -z "$stack_flags" ]; then
    echo "unknown"
  elif printf '%s\n' "$stack_flags" | grep -q 'E'; then
    echo "no"
  else
    echo "yes"
  fi
}

echo
echo '=== 4. 引擎归档内的 ELF 加固 ==='
if [ -n "$READELF" ]; then
  tar -xf "$T" -C "$WA" >/dev/null 2>&1 || true
  found=0
  while IFS= read -r rel; do
    [ -n "$rel" ] || continue
    found=1
    f="$WA/$rel"
    [ -f "$f" ] || continue
    relro=no; now=no
    "$READELF" -l -W "$f" 2>/dev/null | grep -q 'GNU_RELRO' && relro=yes
    "$READELF" -d -W "$f" 2>/dev/null | grep -qE 'BIND_NOW|FLAGS.*NOW' && now=yes
    nx=$(check_nx "$f")
    canary=no
    "$READELF" -s -W "$f" 2>/dev/null | grep -q '__stack_chk_fail' && canary=yes
    printf '  %-28s RELRO=%s NOW=%s NX=%s CANARY=%s\n' "$(basename "$rel")" "$relro" "$now" "$nx" "$canary"
    if [ "$relro" != "yes" ] || [ "$nx" = "no" ]; then FAILED=1; fi
  done <<< "$ACTUAL"
  [ "$found" -eq 1 ] || echo '  （无 ELF）'
else
  echo '  跳过：找不到 llvm-readelf/readelf'
fi

echo
echo '=== 5. HAP 内原生库的 ELF 加固（有 HAP 时）==='
if [ -f "$HAP" ] && [ -n "$READELF" ]; then
  unzip -q "$HAP" 'libs/*' -d "$WA/hap" 2>/dev/null || true
  for f in "$WA/hap"/libs/*/*.so*; do
    [ -f "$f" ] || continue
    relro=no; now=no
    "$READELF" -l -W "$f" 2>/dev/null | grep -q 'GNU_RELRO' && relro=yes
    "$READELF" -d -W "$f" 2>/dev/null | grep -qE 'BIND_NOW|FLAGS.*NOW' && now=yes
    nx=$(check_nx "$f")
    canary=no
    "$READELF" -s -W "$f" 2>/dev/null | grep -q '__stack_chk_fail' && canary=yes
    printf '  %-24s RELRO=%s NOW=%s NX=%s CANARY=%s\n' "$(basename "$f")" "$relro" "$now" "$nx" "$canary"
    if [ "$nx" = "no" ]; then FAILED=1; fi
  done
else
  echo "  跳过：$([ -f "$HAP" ] && echo '找不到 readelf' || echo "找不到 HAP：$HAP")"
fi

exit "$FAILED"
