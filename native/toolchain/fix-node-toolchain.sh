#!/usr/bin/env bash
set -euo pipefail
ROOT=${NATIVE_BASE:-/var/tmp/deepseek-harmony-native}
mkdir -p "$ROOT/compiler/bin"
RESOURCE="$ROOT/llvm22/usr/lib/clang/22"
H="$ROOT/libcxx22-n1/include/c++/v1"
rm -rf "$ROOT/libcxx22-n1"
mkdir -p "$(dirname "$H")"
cp -r "$ROOT/llvm22/usr/include/c++/v1/." "$H/"
sed -i 's/^#define _LIBCPP_ABI_NAMESPACE __1$/#define _LIBCPP_ABI_NAMESPACE __n1/' "$H/__config_site"
cat > "$ROOT/compiler/bin/clang" <<EOF
#!/bin/sh
export LD_LIBRARY_PATH="$ROOT/llvm22/usr/lib/x86_64-linux-gnu"
exec "$ROOT/llvm22/usr/bin/clang-22" -resource-dir="$RESOURCE" -L"$ROOT/sdk/native/llvm/lib/aarch64-linux-ohos" "\$@"
EOF
cat > "$ROOT/compiler/bin/clang++" <<EOF
#!/bin/sh
export LD_LIBRARY_PATH="$ROOT/llvm22/usr/lib/x86_64-linux-gnu"
exec "$ROOT/llvm22/usr/bin/clang++-22" -resource-dir="$RESOURCE" -stdlib=libc++ -nostdinc++ -isystem "$H" -D_LIBCPP_HAS_MUSL_LIBC -D_LIBCPP_PROVIDES_DEFAULT_RUNE_TABLE -L"$ROOT/ndk-cxx/lib/aarch64-linux-ohos" -L"$ROOT/sdk/native/llvm/lib/aarch64-linux-ohos" "\$@"
EOF
chmod +x "$ROOT/compiler/bin/clang" "$ROOT/compiler/bin/clang++"
echo WRAPPER_UPDATED
PROBE_OBJ=$(mktemp /tmp/probe-neon.XXXXXX.o)
trap 'rm -f "$PROBE_OBJ"' EXIT
"$ROOT/compiler/bin/clang" --target=aarch64-linux-ohos --sysroot="$ROOT/sdk/native/sysroot" -x c -c -o "$PROBE_OBJ" - <<<'#include <arm_neon.h>
int probe(void){ return (int)vaddvq_u8(vdupq_n_u8(1)); }' && echo NEON_PROBE_OK
