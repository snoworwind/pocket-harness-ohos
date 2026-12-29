#!/usr/bin/env bash
# Build @pocket-harness/harmony-image (N-API v9 pure-C image addon).
#
# Usage:
#   bash native/image-addon/build.sh          # cross-compile for aarch64-linux-ohos -> $ADDON_STAGE
#   bash native/image-addon/build.sh --host   # compile for host Linux -> $HOST_IMAGE_ADDON_DIR
#
# Environment overrides:
#   NATIVE_ROOT           default /var/tmp/deepseek-harmony-native
#   ADDON_STAGE           default $NATIVE_ROOT/addon-stage
#   HOST_IMAGE_ADDON_DIR  default $NATIVE_ROOT/image-addon-host
#   IEC_SOURCE_CACHE      tarball cache (default: $NATIVE_ROOT/iec/thirdparty or $IEC_ROOT/thirdparty)
#   JOBS                  parallel build jobs (default: nproc)
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PROJECT="$(cd "$SCRIPT_DIR/../.." && pwd)"
IEC_ROOT="${IEC_ROOT:-$PROJECT/native/iec}"

NATIVE_ROOT="${NATIVE_ROOT:-/var/tmp/deepseek-harmony-native}"
if [ -z "${IEC_SOURCE_CACHE:-}" ] && [ -d "$NATIVE_ROOT/iec/thirdparty" ]; then
  export IEC_SOURCE_CACHE="$NATIVE_ROOT/iec/thirdparty"
fi

ENV_FILE="$IEC_ROOT/scripts/env.sh"
[ -f "$ENV_FILE" ] || ENV_FILE="$IEC_ROOT/scripts/env.sh.example"
# shellcheck disable=SC1090
source "$ENV_FILE"
# shellcheck disable=SC1091
source "$IEC_ROOT/scripts/lib/common.sh"
source "$IEC_ROOT/scripts/lib/node-version.sh"

MODE="ohos"
if [ "${1:-}" = "--host" ]; then
  MODE="host"
elif [ -n "${1:-}" ]; then
  iec_err "未知参数: $1（支持 --host 或无参数）"
fi

SOURCE_CACHE="${IEC_SOURCE_CACHE:-$IEC_ROOT/thirdparty}"
JOBS="${JOBS:-$(nproc 2>/dev/null || sysctl -n hw.ncpu || echo 4)}"

# ── Pinned upstream sources ────────────────────────────────────────────────
ZLIB_VER="1.4"
ZLIB_SHA256="$(iec_sha_or IEC_ZLIB_SHA256 02dd159783677a749c04adbdd02b55b8a2bcc7e054f51b76b549199a916ad584)"
ZLIB_URL="https://github.com/madler/zlib/releases/download/v${ZLIB_VER}/zlib-${ZLIB_VER}.tar.gz"

LIBJPEG_VER="3.2.2"
LIBJPEG_SHA256="$(iec_sha_or PH_LIBJPEG_SHA256 6d47c2b56790451c118a7a5d6a905c7a0f0ca51ba7adeaf5321f576d95ed385a)"
LIBJPEG_URL="https://github.com/libjpeg-turbo/libjpeg-turbo/releases/download/${LIBJPEG_VER}/libjpeg-turbo-${LIBJPEG_VER}.tar.gz"

LIBPNG_VER="1.6.59"
LIBPNG_SHA256="$(iec_sha_or PH_LIBPNG_SHA256 d80dd2a38a37f803cb9b6ac7b14bd6e74ddc3b654780a8380bdf93523fdb4389)"
LIBPNG_URL="https://downloads.sourceforge.net/project/libpng/libpng16/${LIBPNG_VER}/libpng-${LIBPNG_VER}.tar.xz"

LIBWEBP_VER="1.6.0"
LIBWEBP_SHA256="$(iec_sha_or PH_LIBWEBP_SHA256 e4ab7009bf0629fd11982d4c2aa83964cf244cffba7347ecd39019a9e38c4564)"
LIBWEBP_URL="https://storage.googleapis.com/downloads.webmproject.org/releases/webp/libwebp-${LIBWEBP_VER}.tar.gz"

STB_COMMIT="6b5799bae8a1fe3792691ef4b72ae26434c3e799"
STB_IMAGE_SHA256="$(iec_sha_or PH_STB_IMAGE_SHA256 dfc2aadda6295f67f677587773f25e5bf8c8ad427ed0db7c518525c91e72e020)"
STB_RESIZE_SHA256="$(iec_sha_or PH_STB_RESIZE_SHA256 771c1eb7193fe0682f7cadd6040e906ce625d32cba311e2274c6b09a2875179e)"
STB_IMAGE_URL="https://raw.githubusercontent.com/nothings/stb/${STB_COMMIT}/stb_image.h"
STB_RESIZE_URL="https://raw.githubusercontent.com/nothings/stb/${STB_COMMIT}/deprecated/stb_image_resize2.h"

# ── Fetch and verify ───────────────────────────────────────────────────────
ZLIB_TGZ="$SOURCE_CACHE/zlib-${ZLIB_VER}.tar.gz"
LIBJPEG_TGZ="$SOURCE_CACHE/libjpeg-turbo-${LIBJPEG_VER}.tar.gz"
LIBPNG_TXZ="$SOURCE_CACHE/libpng-${LIBPNG_VER}.tar.xz"
LIBWEBP_TGZ="$SOURCE_CACHE/libwebp-${LIBWEBP_VER}.tar.gz"
STB_DIR="$SOURCE_CACHE/stb-${STB_COMMIT}"

iec_fetch_verified "$ZLIB_URL" "$ZLIB_TGZ" "$ZLIB_SHA256" "zlib-$ZLIB_VER"
iec_fetch_verified "$LIBJPEG_URL" "$LIBJPEG_TGZ" "$LIBJPEG_SHA256" "libjpeg-turbo-$LIBJPEG_VER"
iec_fetch_verified "$LIBPNG_URL" "$LIBPNG_TXZ" "$LIBPNG_SHA256" "libpng-$LIBPNG_VER"
iec_fetch_verified "$LIBWEBP_URL" "$LIBWEBP_TGZ" "$LIBWEBP_SHA256" "libwebp-$LIBWEBP_VER"
iec_fetch_verified "$STB_IMAGE_URL" "$STB_DIR/stb_image.h" "$STB_IMAGE_SHA256" "stb_image.h"
iec_fetch_verified "$STB_RESIZE_URL" "$STB_DIR/stb_image_resize2.h" "$STB_RESIZE_SHA256" "stb_image_resize2.h"

# ── Configure toolchain & directories ──────────────────────────────────────
BUILD_BASE="${PH_IMAGE_BUILD_BASE:-$NATIVE_ROOT/build/image-addon-$MODE}"
SRC_DIR="$BUILD_BASE/src"
PREFIX="$BUILD_BASE/prefix"
mkdir -p "$SRC_DIR" "$PREFIX"

CMAKE_GEN="Unix Makefiles"
if command -v ninja >/dev/null 2>&1; then
  CMAKE_GEN="Ninja"
fi

if [ "$MODE" = "host" ]; then
  CC_BIN="${HOST_CC:-gcc}"
  AR_BIN="${HOST_AR:-ar}"
  RANLIB_BIN="${HOST_RANLIB:-ranlib}"
  STRIP_BIN="${HOST_STRIP:-strip}"
  READELF_BIN="${HOST_READELF:-readelf}"
  TARGET_FLAGS=""
  if [ -n "${HOST_NODE_INC:-}" ]; then
    NODE_INC="$HOST_NODE_INC"
  elif [ -d "$NATIVE_ROOT/host-node/include/node" ]; then
    NODE_INC="$NATIVE_ROOT/host-node/include/node"
  else
    NODE_INC="$(node -e "console.log(require('path').join(process.execPath,'..','..','include','node'))")"
  fi
  [ -f "$NODE_INC/node_api.h" ] || iec_err "找不到宿主 node_api.h: $NODE_INC"
  OUT_PKG_DIR="${HOST_IMAGE_ADDON_DIR:-$NATIVE_ROOT/image-addon-host}"
  JPEG_SIMD="OFF"
  CMAKE_CROSS_ARGS=()
else
  if [ -x "$NATIVE_ROOT/compiler/bin/clang" ]; then
    CC_BIN="$NATIVE_ROOT/compiler/bin/clang"
  else
    CC_BIN="$CLANG"
  fi
  if [ -d "$NATIVE_ROOT/sdk/native/sysroot" ]; then
    SYSROOT_DIR="$NATIVE_ROOT/sdk/native/sysroot"
    LLVM_BIN="$NATIVE_ROOT/sdk/native/llvm/bin"
  else
    SYSROOT_DIR="$SYSROOT"
    LLVM_BIN="$CLANG_DIR"
  fi
  AR_BIN="$LLVM_BIN/llvm-ar"
  RANLIB_BIN="$LLVM_BIN/llvm-ranlib"
  STRIP_BIN="$LLVM_BIN/llvm-strip"
  READELF_BIN="$LLVM_BIN/llvm-readelf"
  TARGET_TRIPLE="${TARGET:-aarch64-linux-ohos}"
  TARGET_FLAGS="--target=$TARGET_TRIPLE --sysroot=$SYSROOT_DIR"
  NODE_INC="${NODE_INC:-${IEC_NODE_SRC:-$NATIVE_ROOT/node-v$NODE_VERSION}/src}"
  [ -f "$NODE_INC/node_api.h" ] || iec_err "找不到 Node node_api.h: $NODE_INC"
  if [ -f "$NODE_INC/node_version.h" ]; then
    FOUND_NODE_VER="$(awk '/^#define NODE_(MAJOR|MINOR|PATCH)_VERSION /{v[$2]=$3} END{printf "%s.%s.%s", v["NODE_MAJOR_VERSION"], v["NODE_MINOR_VERSION"], v["NODE_PATCH_VERSION"]}' "$NODE_INC/node_version.h")"
    if [ "$FOUND_NODE_VER" != "$NODE_VERSION" ]; then
      iec_err "Node 头文件版本不匹配：期望 $NODE_VERSION（见 node-version.sh），实际为 $FOUND_NODE_VER（$NODE_INC）"
    fi
  fi
  ADDON_STAGE="${ADDON_STAGE:-$NATIVE_ROOT/addon-stage}"
  OUT_PKG_DIR="$ADDON_STAGE/node_modules/@pocket-harness/harmony-image"
  JPEG_SIMD="ON"

  OHOS_CC_WRAPPER="$BUILD_BASE/ohos-cc"
  cat > "$OHOS_CC_WRAPPER" <<EOF
#!/bin/sh
exec "$CC_BIN" --target=$TARGET_TRIPLE --sysroot="$SYSROOT_DIR" "\$@"
EOF
  chmod +x "$OHOS_CC_WRAPPER"

  TOOLCHAIN_FILE="$BUILD_BASE/ohos.toolchain.cmake"
  cat > "$TOOLCHAIN_FILE" <<EOF
set(CMAKE_SYSTEM_NAME Linux)
set(CMAKE_SYSTEM_PROCESSOR aarch64)
set(CMAKE_C_COMPILER "$OHOS_CC_WRAPPER")
set(CMAKE_AR "$AR_BIN")
set(CMAKE_RANLIB "$RANLIB_BIN")
set(CMAKE_FIND_ROOT_PATH "$PREFIX")
set(CMAKE_FIND_ROOT_PATH_MODE_PROGRAM NEVER)
set(CMAKE_FIND_ROOT_PATH_MODE_LIBRARY ONLY)
set(CMAKE_FIND_ROOT_PATH_MODE_INCLUDE ONLY)
EOF
  CMAKE_CROSS_ARGS=(-DCMAKE_TOOLCHAIN_FILE="$TOOLCHAIN_FILE")
fi

COMMON_CFLAGS="-O2 -fPIC -fstack-protector-strong -D_FORTIFY_SOURCE=2 -ffile-prefix-map=$SOURCE_CACHE=/build/thirdparty -ffile-prefix-map=$NATIVE_ROOT=/build/native -ffile-prefix-map=$PROJECT=/build/pocket-harness -ffile-prefix-map=$HOME=/build/home"

# ── Extract tarballs ───────────────────────────────────────────────────────
extract_if_needed() {
  local archive="$1" dir="$2"
  if [ ! -d "$dir" ]; then
    iec_log "extract $(basename "$archive")"
    tar -xf "$archive" -C "$SRC_DIR"
  fi
}

extract_if_needed "$ZLIB_TGZ" "$SRC_DIR/zlib-${ZLIB_VER}"
extract_if_needed "$LIBJPEG_TGZ" "$SRC_DIR/libjpeg-turbo-${LIBJPEG_VER}"
extract_if_needed "$LIBPNG_TXZ" "$SRC_DIR/libpng-${LIBPNG_VER}"
extract_if_needed "$LIBWEBP_TGZ" "$SRC_DIR/libwebp-${LIBWEBP_VER}"

# ── 1. zlib ────────────────────────────────────────────────────────────────
if [ ! -f "$PREFIX/lib/libz.a" ]; then
  iec_log "build zlib $ZLIB_VER ($MODE)"
  ZBUILD="$BUILD_BASE/zlib"
  rm -rf "$ZBUILD"
  mkdir -p "$ZBUILD"
  cp -a "$SRC_DIR/zlib-${ZLIB_VER}/." "$ZBUILD/"
  (
    cd "$ZBUILD"
    CC="$CC_BIN $TARGET_FLAGS" AR="$AR_BIN" RANLIB="$RANLIB_BIN" \
      CFLAGS="$COMMON_CFLAGS" \
      ./configure --static --prefix="$PREFIX"
    make -j"$JOBS" libz.a
    make install
  )
fi

# ── 2. libjpeg-turbo ──────────────────────────────────────────────────────
if [ ! -f "$PREFIX/lib/libjpeg.a" ] || [ ! -f "$PREFIX/include/jpeglib.h" ] ||
  ! grep -Fqx "#define LIBJPEG_TURBO_VERSION  $LIBJPEG_VER" "$PREFIX/include/jconfig.h"; then
  iec_log "build libjpeg-turbo $LIBJPEG_VER ($MODE)"
  JBUILD="$BUILD_BASE/libjpeg-turbo"
  rm -rf "$JBUILD"
  cmake -S "$SRC_DIR/libjpeg-turbo-${LIBJPEG_VER}" -B "$JBUILD" -G "$CMAKE_GEN" \
    "${CMAKE_CROSS_ARGS[@]}" \
    -DCMAKE_BUILD_TYPE=Release \
    -DCMAKE_INSTALL_PREFIX="$PREFIX" \
    -DCMAKE_INSTALL_LIBDIR=lib \
    -DCMAKE_POSITION_INDEPENDENT_CODE=ON \
    -DCMAKE_C_FLAGS="$COMMON_CFLAGS" \
    -DENABLE_SHARED=OFF \
    -DENABLE_STATIC=ON \
    -DWITH_TURBOJPEG=OFF \
    -DWITH_SIMD="$JPEG_SIMD"
  cmake --build "$JBUILD" -j"$JOBS"
  cmake --install "$JBUILD"
fi

# ── 3. libpng ──────────────────────────────────────────────────────────────
if [ ! -f "$PREFIX/lib/libpng16.a" ] && [ ! -f "$PREFIX/lib/libpng.a" ]; then
  iec_log "build libpng $LIBPNG_VER ($MODE)"
  PBUILD="$BUILD_BASE/libpng"
  rm -rf "$PBUILD"
  PNG_EXTRA_ARGS=()
  if [ "$MODE" = "ohos" ]; then
    PNG_EXTRA_ARGS=(-DPNG_ARM_NEON=on)
  fi
  cmake -S "$SRC_DIR/libpng-${LIBPNG_VER}" -B "$PBUILD" -G "$CMAKE_GEN" \
    "${CMAKE_CROSS_ARGS[@]}" \
    -DCMAKE_BUILD_TYPE=Release \
    -DCMAKE_INSTALL_PREFIX="$PREFIX" \
    -DCMAKE_INSTALL_LIBDIR=lib \
    -DCMAKE_POSITION_INDEPENDENT_CODE=ON \
    -DCMAKE_C_FLAGS="$COMMON_CFLAGS" \
    -DPNG_SHARED=OFF \
    -DPNG_STATIC=ON \
    -DPNG_TESTS=OFF \
    -DPNG_TOOLS=OFF \
    -DZLIB_LIBRARY="$PREFIX/lib/libz.a" \
    -DZLIB_INCLUDE_DIR="$PREFIX/include" \
    "${PNG_EXTRA_ARGS[@]}"
  cmake --build "$PBUILD" -j"$JOBS"
  cmake --install "$PBUILD"
fi

# ── 4. libwebp ─────────────────────────────────────────────────────────────
if [ ! -f "$PREFIX/lib/libwebp.a" ] || [ ! -f "$PREFIX/lib/libwebpdemux.a" ]; then
  iec_log "build libwebp $LIBWEBP_VER ($MODE)"
  WBUILD="$BUILD_BASE/libwebp"
  rm -rf "$WBUILD"
  cmake -S "$SRC_DIR/libwebp-${LIBWEBP_VER}" -B "$WBUILD" -G "$CMAKE_GEN" \
    "${CMAKE_CROSS_ARGS[@]}" \
    -DCMAKE_BUILD_TYPE=Release \
    -DCMAKE_INSTALL_PREFIX="$PREFIX" \
    -DCMAKE_INSTALL_LIBDIR=lib \
    -DCMAKE_POSITION_INDEPENDENT_CODE=ON \
    -DCMAKE_C_FLAGS="$COMMON_CFLAGS" \
    -DBUILD_SHARED_LIBS=OFF \
    -DWEBP_BUILD_ANIM_UTILS=OFF \
    -DWEBP_BUILD_CWEBP=OFF \
    -DWEBP_BUILD_DWEBP=OFF \
    -DWEBP_BUILD_GIF2WEBP=OFF \
    -DWEBP_BUILD_IMG2WEBP=OFF \
    -DWEBP_BUILD_VWEBP=OFF \
    -DWEBP_BUILD_WEBPINFO=OFF \
    -DWEBP_BUILD_LIBWEBPMUX=ON \
    -DWEBP_BUILD_WEBP_JS=OFF \
    -DWEBP_BUILD_EXTRAS=OFF
  cmake --build "$WBUILD" -j"$JOBS"
  cmake --install "$WBUILD"
fi

# ── 5. Link harmony_image.node ─────────────────────────────────────────────
iec_log "build harmony_image.node ($MODE)"
mkdir -p "$OUT_PKG_DIR"
OUT_NODE="$OUT_PKG_DIR/harmony_image.node"

PNG_LIB="$PREFIX/lib/libpng16.a"
[ -f "$PNG_LIB" ] || PNG_LIB="$PREFIX/lib/libpng.a"

EXTRA_WEBP_LIBS=()
[ -f "$PREFIX/lib/libsharpyuv.a" ] && EXTRA_WEBP_LIBS+=("$PREFIX/lib/libsharpyuv.a")

"$CC_BIN" $TARGET_FLAGS -std=c11 $COMMON_CFLAGS -shared \
  -Wall -Wextra -Wno-unused-function \
  -I "$SCRIPT_DIR" \
  -I "$STB_DIR" \
  -I "$PREFIX/include" \
  -I "$NODE_INC" \
  "$SCRIPT_DIR/harmony_image.c" \
  "$PREFIX/lib/libwebpdemux.a" \
  "$PREFIX/lib/libwebp.a" \
  "${EXTRA_WEBP_LIBS[@]}" \
  "$PNG_LIB" \
  "$PREFIX/lib/libjpeg.a" \
  "$PREFIX/lib/libz.a" \
  -lm \
  -Wl,-z,relro,-z,now \
  -Wl,-Bsymbolic \
  -Wl,--exclude-libs,ALL \
  -o "$OUT_NODE"

"$STRIP_BIN" --strip-unneeded "$OUT_NODE"
cp -f "$SCRIPT_DIR/package.json" "$OUT_PKG_DIR/package.json"
cp -f "$SCRIPT_DIR/index.cjs" "$OUT_PKG_DIR/index.cjs"

if [ "$MODE" = "ohos" ] && command -v "$READELF_BIN" >/dev/null 2>&1; then
  bad_cpp="$("$READELF_BIN" --dyn-syms -W "$OUT_NODE" 2>/dev/null | grep -cE 'UND.*_ZNSt(3__1|4__n1)' || true)"
  [ "${bad_cpp:-0}" -eq 0 ] || iec_err "harmony_image.node 不应依赖 C++ 标准库"
  "$READELF_BIN" -d -W "$OUT_NODE" | grep -E 'NEEDED' || true
fi

iec_log "harmony_image.node ready: $OUT_NODE ($(stat -c%s "$OUT_NODE") bytes)"
