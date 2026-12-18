#!/usr/bin/env bash
# WAMR interpreter as an IEC command. --host-test builds and tests the same
# shared library on Linux, without needing the OHOS SDK (requires wabt).
set -euo pipefail

IEC_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
ENV_FILE="$IEC_ROOT/scripts/env.sh"
[[ -f "$ENV_FILE" ]] || ENV_FILE="$IEC_ROOT/scripts/env.sh.example"
source "$ENV_FILE"
source "$IEC_ROOT/scripts/lib/common.sh"

SRC="$IEC_ROOT/../wasm"
WORK="$IEC_ROOT/build/wasm"
WAMR_COMMIT=0fa421193212b3fb45c7f59ec53662cc2851fcc7
WAMR_SHA=b88e781ec4b27fc568de0f758a87dd1be13e8b275efaa32bcf9d5046493dc9e7
ARCHIVE="$WORK/wamr-2.4.6.tar.gz"
if [[ $# == 1 && $1 == --host-test ]]; then
    BUILD="$WORK/host"
    FLAGS=(-DWASM_HOST_TEST=ON)
elif [[ $# == 0 ]]; then
    [[ "$TARGET" == aarch64-linux-ohos && "$NATIVE_ARCH" == arm64-v8a ]] || iec_err "wasm: expected OHOS ARM64"
    [[ -x "$CLANG" && -d "$SYSROOT" ]] || iec_err "wasm: check OHOS_SDK in scripts/env.sh"
    BUILD="$WORK/ohos"
    FLAGS=(-DCMAKE_SYSTEM_NAME=Linux -DCMAKE_SYSTEM_PROCESSOR=aarch64
        -DCMAKE_C_COMPILER="$CLANG" -DCMAKE_ASM_COMPILER="$CLANG"
        -DCMAKE_C_COMPILER_TARGET="$TARGET" -DCMAKE_ASM_COMPILER_TARGET="$TARGET"
        -DCMAKE_SYSROOT="$SYSROOT" -DCMAKE_C_FLAGS="$IEC_PREFIX_MAP_FLAGS"
        -DCMAKE_EXE_LINKER_FLAGS=-fuse-ld=lld -DCMAKE_SHARED_LINKER_FLAGS=-fuse-ld=lld)
else
    iec_err "usage: bash $0 [--host-test]"
fi

mkdir -p "$BUILD/src"
iec_fetch_verified "https://codeload.github.com/wasm-micro-runtime/wasm-micro-runtime/tar.gz/$WAMR_COMMIT" \
    "$ARCHIVE" "$WAMR_SHA" "WAMR 2.4.6"
tar -xzf "$ARCHIVE" -C "$BUILD/src" --strip-components=1 \
    "wasm-micro-runtime-$WAMR_COMMIT/core" "wasm-micro-runtime-$WAMR_COMMIT/build-scripts"
patch --batch --fuzz=0 -p1 -d "$BUILD/src" < "$SRC/wamr.patch"
patch --batch --fuzz=0 -p1 -d "$BUILD/src" < "$SRC/budget.patch"
patch --batch --fuzz=0 -p1 -d "$BUILD/src" < "$SRC/grants.patch"
patch --batch --fuzz=0 -p1 -d "$BUILD/src" < "$SRC/features.patch"
source "$SRC/proposals/prepare.sh"
cmake -S "$SRC" -B "$BUILD" -DWAMR_ROOT_DIR="$BUILD/src" -DCMAKE_BUILD_TYPE=Release "${FLAGS[@]}"
cmake --build "$BUILD" -j "$JOBS"

if [[ ${1:-} == --host-test ]]; then
    python3 "$SRC/test_cli.py" "$BUILD/wasm"
    python3 "$SRC/proposals/test_proposals.py" "$BUILD/wasm"
    python3 "$SRC/test_grants.py" "$BUILD/wasm"
    python3 "$SRC/network/test_network.py" "$BUILD/wasm" "$BUILD/src"
    python3 "$SRC/python/test_python.py" "$BUILD/libwasmcmd.so"
else
    SO="$BUILD/libwasmcmd.so"
    "$CLANG_DIR/llvm-nm" -D --defined-only "$SO" | grep ' T iec_wasm_main$' >/dev/null \
        || iec_err "wasm: missing iec_wasm_main"
    "$CLANG_DIR/llvm-nm" -D --defined-only "$SO" | grep ' T iec_wasm_python_v1$' >/dev/null \
        || iec_err "wasm: missing Python bridge"
    iec_check_no_undefined_wraps "$CLANG_DIR/llvm-nm" "$SO"
    OUT="$IEC_ROOT/platform/ohos/har/libs/arm64-v8a"
    mkdir -p "$OUT"
    "$CLANG_DIR/llvm-strip" --strip-unneeded -o "$OUT/libwasmcmd.so" "$SO"
    iec_log "done: $OUT/libwasmcmd.so"
fi
