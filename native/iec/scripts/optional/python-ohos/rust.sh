#!/usr/bin/env bash
set -euo pipefail
# Build each locked upstream workspace independently. Keep only its Python
# entry point global so different PyO3 and Rust runtime versions can coexist.
root=$PWD
export CARGO_TARGET_DIR="$root/target"
target=aarch64-unknown-linux-ohos
export PYO3_CROSS=1 PYO3_CROSS_PYTHON_VERSION=3.12 PYO3_BUILD_EXTENSION_MODULE=1
export PYO3_PYTHON="${HOST_PYTHON:-python3.12}"
export CC_aarch64_unknown_linux_ohos="$root/cc"
export AR_aarch64_unknown_linux_ohos="$OHOS_SDK/native/llvm/bin/llvm-ar"
export OPENSSL_DIR="$IEC_OPENSSL_DIR" OPENSSL_STATIC=1
export CARGO_PROFILE_RELEASE_OPT_LEVEL=s CARGO_PROFILE_RELEASE_LTO=false CARGO_PROFILE_RELEASE_DEBUG=0
export CARGO_TARGET_AARCH64_UNKNOWN_LINUX_OHOS_RUSTFLAGS="-C relocation-model=pic --remap-path-prefix=$root=/build/py --remap-path-prefix=${CARGO_HOME:-$HOME/.cargo}=/build/cargo --remap-path-prefix=$HOME=/build/home"
cp "$SCRIPTS/tiktoken.lock" tiktoken/Cargo.lock
rust_module() {
  local pkg=$1 lib=$2 symbol=$3
  shift 3
  echo "Build $pkg"
  (cd "$pkg" && cargo rustc --locked --target "$target" --lib --release --crate-type staticlib -j "${JOBS:-4}" "$@")
  ld.lld-22 -r --gc-sections --force-group-allocation --strip-debug -u "PyInit_$symbol" "$CARGO_TARGET_DIR/$target/release/lib$lib.a" -o "$pkg.o"
  "$OHOS_SDK/native/llvm/bin/llvm-objcopy" --remove-section=.llvmbc --keep-global-symbol="PyInit_$symbol" "$pkg.o" "objects/$pkg.o"
  nm -g --defined-only "objects/$pkg.o" | grep -w "PyInit_$symbol"
}
rust_module watchfiles _rust_notify _rust_notify
rust_module bcrypt bcrypt_rust _bcrypt --manifest-path src/_bcrypt/Cargo.toml
rust_module jiter jiter_python jiter -p jiter-python
rust_module pydantic_core _pydantic_core _pydantic_core
rust_module ormsgpack ormsgpack ormsgpack
rust_module tiktoken tiktoken _tiktoken --features python
rust_module orjson orjson orjson
cp "$BLD"/build/lib.*/_sysconfigdata*.py prefix/lib/
export CFLAGS_aarch64_unknown_linux_ohos="-I$root/prefix/include/python3.12"
export PYO3_CROSS_LIB_DIR="$root/prefix/lib"
rust_module cryptography cryptography_rust _rust -p cryptography-rust
