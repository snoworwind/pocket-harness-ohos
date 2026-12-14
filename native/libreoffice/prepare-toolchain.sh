#!/usr/bin/env bash
# Assemble the clang-22 + libc++22(__n1) + OHOS sysroot toolchain used to build
# LibreOffice for aarch64-linux-ohos.
#
# Everything is created under $TOOLCHAIN_DIR; the system clang installation and
# the OpenHarmony SDK are only read. There are no machine-specific paths.
#
# Required:
#   OHOS_SDK      OpenHarmony SDK root (contains native/sysroot)
# Optional:
#   LO_WORK       work directory (default: /build/libreoffice)
#   TOOLCHAIN_DIR output directory (default: $LO_WORK/toolchain)
#   LLVM_PREFIX   LLVM 22 installation (default: /usr/lib/llvm-22)
#   CLANGXX       clang++ 22 binary (default: $LLVM_PREFIX/bin/clang++)
#   LIBCXX_INCLUDE libc++ headers (default: $LLVM_PREFIX/include/c++/v1)
set -euo pipefail

: "${OHOS_SDK:?Point OHOS_SDK at the OpenHarmony SDK containing native/sysroot}"
LO_WORK=${LO_WORK:-/build/libreoffice}
TOOLCHAIN_DIR=${TOOLCHAIN_DIR:-$LO_WORK/toolchain}
LLVM_PREFIX=${LLVM_PREFIX:-/usr/lib/llvm-22}
CLANGXX=${CLANGXX:-$LLVM_PREFIX/bin/clang++}
LIBCXX_INCLUDE=${LIBCXX_INCLUDE:-$LLVM_PREFIX/include/c++/v1}

die() { echo "prepare-toolchain: $*" >&2; exit 2; }
mkdir -p "$TOOLCHAIN_DIR/bin" "$TOOLCHAIN_DIR/libcxx22-n1/include/c++/v1"

# --- host clang 22 -----------------------------------------------------------
[[ -x "$CLANGXX" ]] || die "clang++ not found at $CLANGXX (set CLANGXX or install LLVM 22)"
version=$("$CLANGXX" --version | head -1)
echo "clang: $version"
case "$version" in
  *"version 22"*) ;;
  *) die "LibreOffice needs clang 22 with libc++ 22 headers, got: $version" ;;
esac

# --- libc++ 22 headers with the OHOS ABI namespace --------------------------
[[ -d "$LIBCXX_INCLUDE" ]] || die "libc++ headers not found at $LIBCXX_INCLUDE (set LIBCXX_INCLUDE)"
cp -a "$LIBCXX_INCLUDE/." "$TOOLCHAIN_DIR/libcxx22-n1/include/c++/v1/"
config_site="$TOOLCHAIN_DIR/libcxx22-n1/include/c++/v1/__config_site"
sed 's/^#define _LIBCPP_ABI_NAMESPACE __1$/#define _LIBCPP_ABI_NAMESPACE __n1/' \
  "$config_site" > "$config_site.tmp"
mv "$config_site.tmp" "$config_site"
grep -q '^#define _LIBCPP_ABI_NAMESPACE __n1$' "$config_site" \
  || die "could not switch libc++ to the __n1 ABI namespace"

# The SDK runtime predates libc++'s direct construction of exception_ptr.
# Use the headers' throw/catch fallback, including for AFDKO's ANTLR runtime.
for header in __configuration/availability.h __cxx03/__configuration/availability.h; do
  availability="$TOOLCHAIN_DIR/libcxx22-n1/include/c++/v1/$header"
  sed -i 's/^#define _LIBCPP_AVAILABILITY_HAS_INIT_PRIMARY_EXCEPTION .*/#define _LIBCPP_AVAILABILITY_HAS_INIT_PRIMARY_EXCEPTION 0/' \
    "$availability"
  grep -q '^#define _LIBCPP_AVAILABILITY_HAS_INIT_PRIMARY_EXCEPTION 0$' "$availability" \
    || die "could not configure the exception_ptr fallback in $header"
done

# --- clang resource directory overlay ---------------------------------------
# The OHOS SDK ships compiler-rt objects as clang_rt.crtbegin.o etc. while the
# upstream driver looks for GCC-style crtbeginS.o; link both into a private
# resource directory so nothing is written into the system installation.
resource_dir=$("$CLANGXX" -print-resource-dir)
[[ -d "$resource_dir/include" ]] || die "clang resource include dir missing: $resource_dir/include"
compiler_rt=$(ls -d "$OHOS_SDK"/native/llvm/lib/clang/*/lib/aarch64-linux-ohos 2>/dev/null | head -1)
[[ -n "$compiler_rt" ]] || die "OHOS compiler-rt for aarch64-linux-ohos not found under $OHOS_SDK/native/llvm/lib/clang"

overlay="$TOOLCHAIN_DIR/resource"
rm -rf "$overlay"
mkdir -p "$overlay/lib/aarch64-linux-ohos"
ln -s "$resource_dir/include" "$overlay/include"
for file in "$compiler_rt"/*; do
  ln -s "$file" "$overlay/lib/aarch64-linux-ohos/$(basename "$file")"
done
ln -sfn clang_rt.crtbegin.o "$overlay/lib/aarch64-linux-ohos/crtbeginS.o"
ln -sfn clang_rt.crtend.o "$overlay/lib/aarch64-linux-ohos/crtendS.o"

# --- wrappers ---------------------------------------------------------------
sysroot="$OHOS_SDK/native/sysroot"
libdirs="-L$sysroot/usr/lib/aarch64-linux-ohos -L$OHOS_SDK/native/llvm/lib/aarch64-linux-ohos"
prefix_maps="-ffile-prefix-map=$LO_WORK=/build/libreoffice -ffile-prefix-map=$OHOS_SDK=/build/ohos/sdk"
if [[ -n "${HOME:-}" ]]; then
  prefix_maps="$prefix_maps -ffile-prefix-map=$HOME=/build/home"
fi
ld_env=""
if [[ -n "${LLVM_LD_LIBRARY_PATH:-}" ]]; then
  ld_env="LD_LIBRARY_PATH=\"$LLVM_LD_LIBRARY_PATH\${LD_LIBRARY_PATH:+:\$LD_LIBRARY_PATH}\" "
fi
cat > "$TOOLCHAIN_DIR/bin/clang" <<EOF
#!/bin/sh
${ld_env}exec "$CLANGXX" --driver-mode=gcc -resource-dir="$overlay" $libdirs $prefix_maps "\$@"
EOF
cat > "$TOOLCHAIN_DIR/bin/clang++" <<EOF
#!/bin/sh
${ld_env}exec "$CLANGXX" -resource-dir="$overlay" $libdirs $prefix_maps -stdlib=libc++ -nostdinc++ \\
  -isystem "$TOOLCHAIN_DIR/libcxx22-n1/include/c++/v1" \\
  -D_LIBCPP_HAS_MUSL_LIBC -D_LIBCPP_PROVIDES_DEFAULT_RUNE_TABLE "\$@"
EOF
chmod +x "$TOOLCHAIN_DIR/bin/clang" "$TOOLCHAIN_DIR/bin/clang++"
for tool in llvm-ar llvm-nm llvm-ranlib llvm-strip llvm-objcopy llvm-readelf; do
  [[ -x "$LLVM_PREFIX/bin/$tool" ]] || die "missing $LLVM_PREFIX/bin/$tool"
  ln -sfn "$LLVM_PREFIX/bin/$tool" "$TOOLCHAIN_DIR/bin/$tool"
done

# --- probes -----------------------------------------------------------------
probe_dir=$(mktemp -d)
trap 'rm -rf "$probe_dir"' EXIT
cat > "$probe_dir/probe.cc" <<'EOF'
#include <cstddef>
#include <exception>
#include <string>
#include <vector>
#if !defined(__OHOS__) || _LIBCPP_VERSION / 10000 != 22
#error LibreOffice requires OHOS and libc++ 22
#endif
using std::__n1::size_t;
std::string probe() { std::vector<int> v{1, 2}; return std::to_string(v[0]); }
std::exception_ptr probe_exception() { return std::make_exception_ptr(1); }
EOF
"$TOOLCHAIN_DIR/bin/clang++" --target=aarch64-linux-ohos --sysroot="$sysroot" \
  -fPIC -shared -O2 -Wl,--no-undefined "$probe_dir/probe.cc" -o "$probe_dir/probe.so" -lc++
if command -v file >/dev/null 2>&1; then
  file "$probe_dir/probe.so" | grep -q 'ARM aarch64' \
    || die "probe did not produce an AArch64 shared object"
fi
"$TOOLCHAIN_DIR/bin/llvm-nm" -D "$probe_dir/probe.so" | grep -q '_ZNSt4__n1' \
  || die "probe does not reference the __n1 libc++ namespace"
echo "toolchain ready: $TOOLCHAIN_DIR"
echo "OHOS_LLVM_BIN=$TOOLCHAIN_DIR/bin"
