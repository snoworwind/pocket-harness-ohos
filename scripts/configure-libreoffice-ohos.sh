#!/usr/bin/env bash
# Configure a prepared LibreOffice checkout for headless OHOS ARM64.
set -euo pipefail

if [[ $# -ne 1 ]]; then
  echo "Usage: OHOS_SDK=... OHOS_LLVM_BIN=... $0 <LibreOffice-core>" >&2
  exit 2
fi

: "${OHOS_SDK:?Point OHOS_SDK at the OpenHarmony SDK containing native/sysroot}"
: "${OHOS_LLVM_BIN:?Point OHOS_LLVM_BIN at the OHOS Clang 22 tools using libc++ 22 and __n1}"
project=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
sysroot="$OHOS_SDK/native/sysroot"
target=aarch64-linux-ohos
[[ -d "$sysroot" && -x "$OHOS_LLVM_BIN/clang" && -x "$OHOS_LLVM_BIN/clang++" ]] || {
  echo "Incomplete OHOS SDK or compiler directory" >&2
  exit 2
}

cd "$1"
[[ -f bridges/source/cpp_uno/gcc3_linux_aarch64/vtablesnippets.s ]] || {
  echo "Prepare the static OHOS UNO bridge before configuring LibreOffice" >&2
  exit 2
}

# LibreOffice's Linux symbol maps also list glibc and libstdc++ compatibility
# exports that do not exist in the OHOS build.
target_flags="--target=$target --sysroot=$sysroot -fuse-ld=lld -Wl,--undefined-version -Qunused-arguments"
export CC="$OHOS_LLVM_BIN/clang $target_flags"
abi_object="$PWD/.pocket-harness-libcxx-abi.o"
# SDK libc++ lacks the hash entry point used by libc++ 22 headers. Embed the
# same compatibility implementation used by libnode, with local visibility.
"$OHOS_LLVM_BIN/clang++" --target="$target" --sysroot="$sysroot" -Qunused-arguments \
  -std=c++17 -O2 -fPIC -fvisibility=hidden -c \
  "$project/native/iec/scripts/optional/node-ohos/libcxx_abi_compat.cc" -o "$abi_object"
# Libtool can repeat compiler-supplied linker inputs when relinking a library.
"$OHOS_LLVM_BIN/llvm-objcopy" --weaken-symbol=_ZNSt4__n113__hash_memoryEPKvm "$abi_object"
export CXX="$OHOS_LLVM_BIN/clang++ $target_flags -Wl,$abi_object"
export AR="$OHOS_LLVM_BIN/llvm-ar"
export NM="$OHOS_LLVM_BIN/llvm-nm"
export RANLIB="$OHOS_LLVM_BIN/llvm-ranlib"
export STRIP="$OHOS_LLVM_BIN/llvm-strip"
export CC_FOR_BUILD="${CC_FOR_BUILD:-gcc}"
export CXX_FOR_BUILD="${CXX_FOR_BUILD:-g++}"
export PKG_CONFIG_FOR_BUILD="${PKG_CONFIG_FOR_BUILD:-pkg-config}"
export PKG_CONFIG_PATH=
export PKG_CONFIG_LIBDIR="$sysroot/usr/lib/$target/pkgconfig:$sysroot/usr/share/pkgconfig"
export PKG_CONFIG_SYSROOT_DIR="$sysroot"

"$OHOS_LLVM_BIN/clang++" --target="$target" --sysroot="$sysroot" -Qunused-arguments -x c++ \
  -fsyntax-only - <<'CPP'
#include <cstddef>
#if !defined(__OHOS__) || _LIBCPP_VERSION / 10000 != 22
#error LibreOffice requires OHOS and libc++ 22
#endif
using std::__n1::size_t;
CPP

headless=(--disable-gui --without-x --disable-gtk3 --disable-gtk4 --disable-qt5
          --disable-qt6 --disable-kf5 --disable-kf6 --disable-gen --disable-skia)
common=(--without-java --enable-python=no --without-help --without-doxygen
        --without-fonts --with-galleries=no --with-templates=no
        --disable-compiler-plugins --disable-scripting --disable-cups
        --disable-gpgmepp --disable-nss --disable-curl --without-webdav
        --disable-libcmis --disable-pdfimport --disable-online-update
        --disable-postgresql-sdbc --disable-mariadb-sdbc --disable-firebird-sdbc
        --disable-report-builder --disable-gstreamer-1-0 --disable-avmedia
        --without-system-libs --without-system-fontconfig --without-system-freetype
        --without-system-harfbuzz --without-system-graphite --without-system-cairo)

# LibreOffice's configure recognizes the musl Linux ABI. Clang still emits OHOS objects.
build=$(sh ./config.guess)
exec ./autogen.sh --build="$build" --host=aarch64-unknown-linux-musl --enable-mergelibs=no \
  "${headless[@]}" "${common[@]}" \
  "--with-build-platform-configure-options=${headless[*]} ${common[*]}"
