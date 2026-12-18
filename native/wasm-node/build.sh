#!/usr/bin/env bash
# Run after the standalone wasm build, reusing its verified source archive.
set -euo pipefail
SRC=$(cd "$(dirname "$0")" && pwd)
IEC_ROOT="$SRC/../iec"
ENV_FILE="$IEC_ROOT/scripts/env.sh"
[[ -f "$ENV_FILE" ]] || ENV_FILE="$IEC_ROOT/scripts/env.sh.example"
source "$ENV_FILE"
source "$IEC_ROOT/scripts/lib/common.sh"
source "$IEC_ROOT/scripts/lib/node-version.sh"
NODE_SRC=${IEC_NODE_SRC:-${NATIVE_ROOT:-/var/tmp/deepseek-harmony-native}/node-v$NODE_VERSION}
header="$NODE_SRC/src/node_version.h"
[[ -f "$header" && -f "$NODE_SRC/src/node_api.h" ]] || iec_err "check IEC_NODE_SRC: $NODE_SRC"
ver=$(awk '/^#define NODE_(MAJOR|MINOR|PATCH)_VERSION / {print $3}' "$header" | paste -sd.)
[[ "$ver" == "$NODE_VERSION" ]] || iec_err "Node headers: expected $NODE_VERSION, got $ver"
WORK=${WASM_NODE_WORK:-$IEC_ROOT/build/wasm-node}
if [[ $# == 1 && $1 == --host-test ]]; then
    BUILD="$WORK/host"
    FLAGS=()
elif [[ $# == 0 ]]; then
    [[ $TARGET == aarch64-linux-ohos && $NATIVE_ARCH == arm64-v8a ]] || iec_err 'expected OHOS ARM64'
    BUILD="$WORK/ohos"
    FLAGS=(-DCMAKE_SYSTEM_NAME=Linux -DCMAKE_SYSTEM_PROCESSOR=aarch64
        -DCMAKE_C_COMPILER="$CLANG" -DCMAKE_ASM_COMPILER="$CLANG"
        -DCMAKE_C_COMPILER_TARGET="$TARGET" -DCMAKE_ASM_COMPILER_TARGET="$TARGET"
        -DCMAKE_SYSROOT="$SYSROOT" -DCMAKE_C_FLAGS="$IEC_PREFIX_MAP_FLAGS -ffile-prefix-map=$WORK=/build/wasm-node -ffile-prefix-map=$NODE_SRC=/build/node"
        -DCMAKE_EXE_LINKER_FLAGS=-fuse-ld=lld -DCMAKE_MODULE_LINKER_FLAGS=-fuse-ld=lld)
else
    iec_err "usage: bash $0 [--host-test]"
fi
commit=0fa421193212b3fb45c7f59ec53662cc2851fcc7
sha=b88e781ec4b27fc568de0f758a87dd1be13e8b275efaa32bcf9d5046493dc9e7
archive=${WAMR_ARCHIVE:-$IEC_ROOT/build/wasm/wamr-2.4.6.tar.gz}
iec_fetch_verified "https://codeload.github.com/wasm-micro-runtime/wasm-micro-runtime/tar.gz/$commit" "$archive" "$sha" 'WAMR 2.4.6'
mkdir -p "$BUILD/src"
tar -xzf "$archive" -C "$BUILD/src" --strip-components=1 \
    "wasm-micro-runtime-$commit/core" "wasm-micro-runtime-$commit/build-scripts"
patch --batch --fuzz=0 -p1 -d "$BUILD/src" < "$SRC/wasm-node.patch"
cmake -S "$SRC" -B "$BUILD" -DWAMR_ROOT_DIR="$BUILD/src" -DNODE_SRC="$NODE_SRC" -DCMAKE_BUILD_TYPE=Release "${FLAGS[@]}"
cmake --build "$BUILD" -j "$JOBS"
if [[ ${1:-} == --host-test ]]; then
    "${HOST_NODE:-node}" --jitless --expose-gc --disallow-code-generation-from-strings \
        "$SRC/../../tests/wasm-node/host.cjs" "$BUILD/wasm-node.cjs"
else
    "$CLANG_DIR/llvm-strip" --strip-unneeded "$BUILD/harmony_wasm.node"
    "$CLANG_DIR/llvm-nm" -D --defined-only "$BUILD/harmony_wasm.node" | grep ' T napi_register_module_v1$' >/dev/null
fi
