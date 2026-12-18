#!/usr/bin/env bash
# The compiler, linker, and target libraries are Wasm, not OHOS executables.
set -euo pipefail
IEC_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
source "$IEC_ROOT/scripts/lib/common.sh"
SRC="$IEC_ROOT/../wasm-cc"
WORK="$IEC_ROOT/build/wasm-cc"
DEST="$IEC_ROOT/platform/ohos/har/src/main/resources/rawfile/tools"
VERSION=21.1.4-3
PKG=clang-$VERSION.tgz
SHA=9c082ea5cac9489966adbe381529bf13bde18646126e98b8b089d83f57fe5e27
if [[ $# != 0 && ( $# != 2 || $1 != --host-test ) ]]; then
    iec_err 'usage: build_wasm_cc.sh [--host-test /path/to/wasm]'
fi
mkdir -p "$WORK" "$DEST"
iec_fetch_verified "https://registry.npmjs.org/@yowasp/clang/-/$PKG" "$WORK/$PKG" "$SHA" "YoWASP clang $VERSION"
python3 "$SRC/package.py" "$WORK/$PKG" "$WORK/wasm-cc.tar"
zstd -q -15 -T2 -f "$WORK/wasm-cc.tar" -o "$WORK/wasm-cc.tar.zst"
zstd -dc "$WORK/wasm-cc.tar.zst" | cmp - "$WORK/wasm-cc.tar"
if [[ $# == 2 ]]; then
    python3 "$SRC/test_cc.py" "$WORK/wasm-cc.tar" "$2"
fi
cp "$WORK/wasm-cc.tar.zst" "$DEST/wasm-cc.tar.zst"
iec_log "done: $DEST/wasm-cc.tar.zst ($(wc -c < "$DEST/wasm-cc.tar.zst") bytes)"
