#!/bin/bash
# build_libxml2.sh — static libxml2 for lxml in libpython.so.
#
# Output:
#   $IEC_DEPS_LIB/libxml2.a
#   $IEC_DEPS_INC/libxml2/libxml/*.h
set -euo pipefail

IEC_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
ENV_FILE="$IEC_ROOT/scripts/env.sh"
[ -f "$ENV_FILE" ] || ENV_FILE="$IEC_ROOT/scripts/env.sh.example"
# shellcheck disable=SC1090
source "$ENV_FILE"
# shellcheck disable=SC1091
source "$IEC_ROOT/scripts/lib/common.sh"

LIBXML2_VER="${LIBXML2_VER:-2.15.4}"
LIBXML2_SERIES="${LIBXML2_VER%.*}"
URL="${LIBXML2_URL:-https://download.gnome.org/sources/libxml2/$LIBXML2_SERIES/libxml2-$LIBXML2_VER.tar.xz}"
SHA256="$(iec_sha_or IEC_LIBXML2_SHA256 98087fd181d9070724f3fbc65c7377db03038eb92bd882374daff44940138821)"
SOURCE_CACHE="${IEC_SOURCE_CACHE:-$IEC_ROOT/thirdparty}"
[ -d "$SOURCE_CACHE" ] || SOURCE_CACHE="$IEC_THIRDPARTY"
TAR="$SOURCE_CACHE/libxml2-$LIBXML2_VER.tar.xz"
SRC="${LIBXML2_SRC:-$SOURCE_CACHE/libxml2-$LIBXML2_VER}"
BLD="${LIBXML2_BUILD:-$IEC_ROOT/build/libxml2}"
AR="${AR:-$CLANG_DIR/llvm-ar}"
RANLIB="${RANLIB:-$CLANG_DIR/llvm-ranlib}"
AT_HOST="${AT_HOST:-aarch64-linux-musl}"
CC_TARGET="$CLANG --target=$TARGET --sysroot=$SYSROOT"

STAMP="$IEC_DEPS_LIB/.xml2-build"
if [ "$(cat "$STAMP" 2>/dev/null)" = "$LIBXML2_VER-no-reader" ] && [ -f "$IEC_DEPS_LIB/libxml2.a" ] && [ -f "$IEC_DEPS_INC/libxml2/libxml/parser.h" ]; then
	iec_log "libxml2 already built: $IEC_DEPS_LIB/libxml2.a"
	exit 0
fi

[ -f "$IEC_DEPS_LIB/libz.a" ] || bash "$IEC_ROOT/scripts/optional/build_zlib.sh"

if [ ! -f "$SRC/configure" ]; then
	mkdir -p "$SOURCE_CACHE"
	iec_fetch_verified "$URL" "$TAR" "$SHA256" "libxml2 $LIBXML2_VER"
	iec_log "extract libxml2 $LIBXML2_VER -> $SOURCE_CACHE"
	rm -rf "$SRC"
	mkdir -p "$SRC"
	tar -xJf "$TAR" -C "$SRC" --strip-components=1
fi
[ -f "$SRC/configure" ] || iec_err "unexpected libxml2 source layout: $SRC"

rm -rf "$BLD"
mkdir -p "$BLD" "$IEC_DEPS_LIB" "$IEC_DEPS_INC"

iec_log "configure libxml2 $LIBXML2_VER"
( cd "$BLD" && \
	PATH="/usr/bin:$PATH" \
	PKG_CONFIG_LIBDIR="$IEC_DEPS_LIB/pkgconfig" \
	PKG_CONFIG_PATH="" \
	"$SRC/configure" \
		--host="$AT_HOST" --build=x86_64-pc-linux-gnu \
		--prefix="$IEC_DEPS_DIR/usr" \
		--sysconfdir=/etc \
		--libdir="$IEC_DEPS_LIB" \
		--includedir="$IEC_DEPS_INC" \
		--enable-static --disable-shared \
		--without-python --without-reader --without-lzma --without-iconv --without-icu \
		--with-zlib="$IEC_DEPS_DIR/usr" \
		CC="$CC_TARGET" AR="$AR" RANLIB="$RANLIB" \
		CFLAGS="-O2 -ffunction-sections -fdata-sections -fPIC -ffile-prefix-map=$IEC_ROOT=. -I$IEC_DEPS_INC" \
		LDFLAGS="-L$IEC_DEPS_LIB" \
		Z_CFLAGS="-I$IEC_DEPS_INC" \
		Z_LIBS="-L$IEC_DEPS_LIB -lz" \
		> configure.log 2>&1 ) || { tail -30 "$BLD/configure.log" >&2; iec_err "libxml2 configure failed"; }

iec_log "build libxml2"
make -C "$BLD" -j"$JOBS" > "$BLD/make.log" 2>&1 \
	|| { tail -30 "$BLD/make.log" >&2; iec_err "libxml2 make failed"; }
make -C "$BLD" install > "$BLD/install.log" 2>&1 \
	|| { tail -30 "$BLD/install.log" >&2; iec_err "libxml2 install failed"; }

[ -f "$IEC_DEPS_LIB/libxml2.a" ] || iec_err "libxml2.a was not built"
echo "$LIBXML2_VER-no-reader" > "$STAMP"
iec_log "libxml2 ready: $IEC_DEPS_LIB/libxml2.a"
