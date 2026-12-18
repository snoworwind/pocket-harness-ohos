#!/usr/bin/env bash
# WABT + Binaryen as a single IEC shared library, not executable launchers.
set -euo pipefail
IEC_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
ENV_FILE="$IEC_ROOT/scripts/env.sh"
[[ -f "$ENV_FILE" ]] || ENV_FILE="$IEC_ROOT/scripts/env.sh.example"
source "$ENV_FILE"
source "$IEC_ROOT/scripts/lib/common.sh"

SRC="$IEC_ROOT/../wasm-tools"
WORK="$IEC_ROOT/build/wasm-tools"
ROOT="${NATIVE_ROOT:-${NATIVE_BASE:-/var/tmp/deepseek-harmony-native}}"
if [[ $# == 1 && $1 == --host-test ]]; then
    BUILD="$WORK/host"
    FLAGS=()
elif [[ $# == 0 ]]; then
    [[ $TARGET == aarch64-linux-ohos && $NATIVE_ARCH == arm64-v8a ]] || iec_err 'wasm-tools: expected OHOS ARM64'
    BUILD="$WORK/ohos"
    CC22="${WASM_TOOLS_CC:-$ROOT/llvm22/usr/bin/clang-22}"
    CXX22="${WASM_TOOLS_CXX:-$ROOT/llvm22/usr/bin/clang++-22}"
    RESOURCE="${WASM_TOOLS_RESOURCE:-$ROOT/llvm22/usr/lib/clang/22}"
    HEADERS="$ROOT/libcxx22-n1/include/c++/v1"
    grep -Eq '^#define _LIBCPP_ABI_NAMESPACE __n1$' "$HEADERS/__config_site" || iec_err 'wasm-tools: prepare libcxx22-n1 via the Node build first'
    [[ -x $CC22 && -x $CXX22 && -x $CLANG_DIR/ld.lld && -d $SYSROOT ]] || iec_err 'wasm-tools: check OHOS_SDK and LLVM 22'
    [[ -f $RESOURCE/include/stddef.h && -f $RESOURCE/lib/$TARGET/libclang_rt.builtins.a ]] || iec_err 'wasm-tools: missing LLVM 22 resource dir with OHOS compiler-rt'
    PREFIX="$IEC_PREFIX_MAP_FLAGS -ffile-prefix-map=$ROOT=/build/native"
    if [[ $("$CXX22" -print-resource-dir) != "$RESOURCE" ]]; then
        PREFIX+=" -resource-dir=$RESOURCE"
    fi
    LINK="-fuse-ld=$CLANG_DIR/ld.lld -L$OHOS_SDK/native/llvm/lib/$TARGET"
    FLAGS=(-DCMAKE_SYSTEM_NAME=Linux -DCMAKE_SYSTEM_PROCESSOR=aarch64
           -DCMAKE_C_COMPILER="$CC22" -DCMAKE_CXX_COMPILER="$CXX22"
           -DCMAKE_C_COMPILER_TARGET="$TARGET" -DCMAKE_CXX_COMPILER_TARGET="$TARGET"
           -DCMAKE_AR="$CLANG_DIR/llvm-ar" -DCMAKE_RANLIB="$CLANG_DIR/llvm-ranlib"
           -DCMAKE_SYSROOT="$SYSROOT" -DCMAKE_C_FLAGS="$PREFIX"
           -DCMAKE_CXX_FLAGS="$PREFIX -nostdinc++ -isystem $HEADERS -D_LIBCPP_HAS_MUSL_LIBC -D_LIBCPP_PROVIDES_DEFAULT_RUNE_TABLE"
           -DCMAKE_CXX_FLAGS_MINSIZEREL='-Oz -DNDEBUG'
           -DCMAKE_EXE_LINKER_FLAGS="$LINK" -DCMAKE_SHARED_LINKER_FLAGS="$LINK -Wl,--icf=safe")
else
    iec_err 'usage: bash build_wasm_tools.sh [--host-test]'
fi

mkdir -p "$BUILD/wabt-src" "$BUILD/binaryen-src"
iec_fetch_verified https://codeload.github.com/WebAssembly/wabt/tar.gz/ff0ef7e0009402740c805a9744c09b05be063e48 \
    "$WORK/wabt.tar.gz" 08d1fe7f64b7eb1473dfcb4b312afabdaafaa8753b5176d95682bea674396e1e 'WABT 1.0.42'
iec_fetch_verified https://codeload.github.com/WebAssembly/binaryen/tar.gz/96cb28d3fa8d8a3cb2165579b1543f8f19eeea5f \
    "$WORK/binaryen.tar.gz" edd6a6357608db31ab2f001e742acfa041b2482fa1ecd4461b808e38295f60c7 'Binaryen version_134.a'
for lib in wabt binaryen; do
    tar xzf "$WORK/$lib.tar.gz" --strip-components=1 -C "$BUILD/$lib-src"
done
python3 "$SRC/trim_opt.py" "$BUILD/binaryen-src/src/tools/wasm-opt.cpp" "$BUILD/wasm-opt.cpp"
cmake -S "$SRC" -B "$BUILD" -DCMAKE_BUILD_TYPE=MinSizeRel \
    -DWABT_SRC="$BUILD/wabt-src" -DBINARYEN_SRC="$BUILD/binaryen-src" "${FLAGS[@]}"
cmake --build "$BUILD" --target wasmtools -j "${WASM_TOOLS_JOBS:-$JOBS}"

SO="$BUILD/libwasmtools.so"
if [[ ${1:-} == --host-test ]]; then
    python3 "$SRC/test_cli.py" "$SO"
else
    iec_check_no_undefined_wraps "$CLANG_DIR/llvm-nm" "$SO"
    diff -u <(awk '/^ *iec_/ {sub(/;$/, "", $1); print $1}' "$SRC/exports.map" | sort) \
        <("$CLANG_DIR/llvm-nm" -D --defined-only "$SO" | awk '{print $NF}' | sort) || iec_err 'wasm-tools: unexpected exports'
    "$CLANG_DIR/llvm-nm" -D --undefined-only "$SO" > "$BUILD/imports.txt"
    grep -q 'St4__n1' "$BUILD/imports.txt" || iec_err 'wasm-tools: missing libc++ __n1 imports'
    if grep -Eq 'St3__1| (popen|system|execv[^ ]*|posix_spawn[^ ]*)$' "$BUILD/imports.txt"; then
        iec_err 'wasm-tools: invalid C++ ABI or external command import'
    fi
    OUT="$IEC_ROOT/platform/ohos/har/libs/arm64-v8a"
    mkdir -p "$OUT"
    "$CLANG_DIR/llvm-strip" --strip-unneeded -o "$OUT/libwasmtools.so" "$SO"
    iec_log "done: $OUT/libwasmtools.so"
fi
