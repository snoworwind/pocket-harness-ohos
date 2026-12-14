#!/usr/bin/env bash
# Configure a prepared LibreOffice checkout for headless OHOS ARM64.
#
# The script only needs three environment variables:
#   OHOS_SDK       OpenHarmony SDK root containing native/sysroot
#   OHOS_LLVM_BIN  clang 22 tools using libc++ 22 with _LIBCPP_ABI_NAMESPACE __n1
#   PYTHON         optional, Python >= 3.11 used by the build side
#
# Host tools are compiled with the local GCC when it is >= 13, otherwise with
# clang; override with CC_FOR_BUILD/CXX_FOR_BUILD.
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

# LibreOffice's build side needs a Python >= 3.11 interpreter.
python_bin="${PYTHON:-python3}"
command -v "$python_bin" >/dev/null 2>&1 || {
  echo "python3 not found; LibreOffice needs Python >= 3.11 at build time" >&2
  exit 2
}
"$python_bin" -c 'import sys; raise SystemExit(0 if sys.version_info >= (3, 11) else 1)' || {
  echo "Python >= 3.11 is required for the build side (found $("$python_bin" -V 2>&1)); set PYTHON to a newer interpreter" >&2
  exit 2
}

# LibreOffice requires GCC >= 13 for host tools. Older distros can use clang.
pick_host_compiler() {
  if [[ -n "${CC_FOR_BUILD:-}" || -n "${CXX_FOR_BUILD:-}" ]]; then
    : "${CC_FOR_BUILD:?set both CC_FOR_BUILD and CXX_FOR_BUILD}"
    : "${CXX_FOR_BUILD:?set both CC_FOR_BUILD and CXX_FOR_BUILD}"
    return
  fi
  if command -v gcc >/dev/null 2>&1 && command -v g++ >/dev/null 2>&1; then
    local version major
    version=$( (gcc -dumpfullversion 2>/dev/null || gcc -dumpversion) | head -1)
    major=${version%%.*}
    if [[ "$major" =~ ^[0-9]+$ ]] && (( major >= 13 )); then
      CC_FOR_BUILD=gcc
      CXX_FOR_BUILD=g++
      return
    fi
  fi
  local candidate
  for candidate in clang++ clang++-22 clang++-21 clang++-20; do
    if command -v "$candidate" >/dev/null 2>&1; then
      CXX_FOR_BUILD=$candidate
      CC_FOR_BUILD=${candidate%++}
      return
    fi
  done
  echo "No host C++ compiler: install GCC >= 13 or clang, or set CC_FOR_BUILD/CXX_FOR_BUILD" >&2
  exit 2
}
pick_host_compiler
export CC_FOR_BUILD CXX_FOR_BUILD
echo "Host tools: $CC_FOR_BUILD / $CXX_FOR_BUILD (Python: $python_bin)"

# LibreOffice's Linux symbol maps also list glibc and libstdc++ compatibility
# exports that do not exist in the OHOS build.
prefix_map_flags=(
  "-ffile-prefix-map=$PWD=/build/libreoffice/core"
  "-fdebug-prefix-map=$PWD=/build/libreoffice/core"
  "-fmacro-prefix-map=$PWD=/build/libreoffice/core"
  "-ffile-prefix-map=$OHOS_SDK=/build/ohos/sdk"
  "-ffile-prefix-map=$project=/build/pocket-harness"
)
if [[ -n "${LO_WORK:-}" ]]; then
  prefix_map_flags+=("-ffile-prefix-map=$LO_WORK=/build/libreoffice")
fi
# Only include $HOME in CC/CXX when a build path actually lives under $HOME:
# bundled OpenSSL records the literal CC string into buildinf.h, which would
# otherwise embed the host username inside the -ffile-prefix-map flag itself.
if [[ -n "${HOME:-}" ]]; then
  case "$PWD:$OHOS_SDK:$project:${LO_WORK:-}" in
    *"$HOME"*) prefix_map_flags+=("-ffile-prefix-map=$HOME=/build/home") ;;
  esac
fi
target_flags="--target=$target --sysroot=$sysroot -fuse-ld=lld -Wl,--undefined-version -Qunused-arguments ${prefix_map_flags[*]}"
diagnostics=()
case "${LO_ASAN:-0}" in
  0) ;;
  1)
    target_flags+=" -fsanitize=address -shared-libsan -fno-omit-frame-pointer"
    diagnostics+=(--enable-symbols --enable-optimized=debug --disable-runtime-optimizations)
    ;;
  *) echo "LO_ASAN must be 0 or 1" >&2; exit 2 ;;
esac
# The OHOS compiler runtime and libc++ live under the SDK, not the clang
# resource directory; both search paths are required for crt/unwind/libc++.
target_libs="-L$sysroot/usr/lib/$target -L$OHOS_SDK/native/llvm/lib/$target"
export CC="$OHOS_LLVM_BIN/clang $target_flags $target_libs"
abi_object="$PWD/.pocket-harness-libcxx-abi.o"
# SDK libc++ lacks the hash entry point used by libc++ 22 headers. Embed the
# same compatibility implementation used by libnode, with local visibility.
"$OHOS_LLVM_BIN/clang++" --target="$target" --sysroot="$sysroot" -Qunused-arguments \
  "${prefix_map_flags[@]}" \
  -std=c++17 -O2 -fPIC -fvisibility=hidden -c \
  "$project/native/iec/scripts/optional/node-ohos/libcxx_abi_compat.cc" -o "$abi_object"
# Libtool can repeat compiler-supplied linker inputs when relinking a library.
"$OHOS_LLVM_BIN/llvm-objcopy" --weaken-symbol=_ZNSt4__n113__hash_memoryEPKvm "$abi_object"
export CXX="$OHOS_LLVM_BIN/clang++ $target_flags $target_libs -Wl,$abi_object"
export AR="$OHOS_LLVM_BIN/llvm-ar"
export NM="$OHOS_LLVM_BIN/llvm-nm"
export RANLIB="$OHOS_LLVM_BIN/llvm-ranlib"
export STRIP="$OHOS_LLVM_BIN/llvm-strip"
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
        --disable-libcmis --disable-online-update
        --disable-postgresql-sdbc --disable-mariadb-sdbc --disable-firebird-sdbc
        --disable-report-builder --disable-gstreamer-1-0 --disable-avmedia
        --without-system-libs --without-system-fontconfig --without-system-freetype
        --without-system-harfbuzz --without-system-graphite --without-system-cairo)

# The target worker uses PDFium for page rasterization. Host build tools do not
# need the PDF stack; use PDFium as the target's only PDF import backend.
case "${LO_ENABLE_PDFIUM:-1}" in
  1) pdf=(--enable-pdfimport --enable-pdfium --disable-poppler) ;;
  0) pdf=(--disable-pdfimport --disable-pdfium --disable-poppler) ;;
  *) echo "LO_ENABLE_PDFIUM must be 0 or 1" >&2; exit 2 ;;
esac

# LibreOffice's configure recognizes the musl Linux ABI. Clang still emits OHOS objects.
build=$(sh ./config.guess)
exec ./autogen.sh --build="$build" --host=aarch64-unknown-linux-musl --enable-mergelibs=no \
  "--with-theme=colibre colibre_svg colibre_dark colibre_dark_svg" \
  "${headless[@]}" "${common[@]}" "${pdf[@]}" "${diagnostics[@]}" \
  "--with-build-platform-configure-options=${headless[*]} ${common[*]} --disable-pdfimport --disable-pdfium --disable-poppler"
