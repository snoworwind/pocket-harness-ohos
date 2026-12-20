#!/bin/bash
# build_libxslt.sh — static libxslt/libexslt for lxml in libpython.so.
#
# Output:
#   $IEC_DEPS_LIB/libxslt.a
#   $IEC_DEPS_LIB/libexslt.a
#   $IEC_DEPS_INC/libxslt/*.h
#   $IEC_DEPS_INC/libexslt/*.h
set -euo pipefail

IEC_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
ENV_FILE="$IEC_ROOT/scripts/env.sh"
[ -f "$ENV_FILE" ] || ENV_FILE="$IEC_ROOT/scripts/env.sh.example"
# shellcheck disable=SC1090
source "$ENV_FILE"
# shellcheck disable=SC1091
source "$IEC_ROOT/scripts/lib/common.sh"

LIBXSLT_VER="${LIBXSLT_VER:-1.1.45}"
LIBXSLT_SERIES="${LIBXSLT_VER%.*}"
URL="${LIBXSLT_URL:-https://download.gnome.org/sources/libxslt/$LIBXSLT_SERIES/libxslt-$LIBXSLT_VER.tar.xz}"
SHA256="$(iec_sha_or IEC_LIBXSLT_SHA256 9acfe68419c4d06a45c550321b3212762d92f41465062ca4ea19e632ee5d216e)"
SOURCE_CACHE="${IEC_SOURCE_CACHE:-$IEC_ROOT/thirdparty}"
[ -d "$SOURCE_CACHE" ] || SOURCE_CACHE="$IEC_THIRDPARTY"
TAR="$SOURCE_CACHE/libxslt-$LIBXSLT_VER.tar.xz"
SRC="${LIBXSLT_SRC:-$SOURCE_CACHE/libxslt-$LIBXSLT_VER}"
BLD="${LIBXSLT_BUILD:-$IEC_ROOT/build/libxslt}"
AR="${AR:-$CLANG_DIR/llvm-ar}"
RANLIB="${RANLIB:-$CLANG_DIR/llvm-ranlib}"
AT_HOST="${AT_HOST:-aarch64-linux-musl}"
CC_TARGET="$CLANG --target=$TARGET --sysroot=$SYSROOT"

bash "$IEC_ROOT/scripts/optional/build_libxml2.sh"
STAMP="$IEC_DEPS_LIB/.xslt-build"
CONFIG="$LIBXSLT_VER-mr77-$(cat "$IEC_DEPS_LIB/.xml2-build")"
if [ "$(cat "$STAMP" 2>/dev/null)" = "$CONFIG" ] && [ -f "$IEC_DEPS_LIB/libxslt.a" ] && [ -f "$IEC_DEPS_LIB/libexslt.a" ] && [ -f "$IEC_DEPS_INC/libxslt/xslt.h" ]; then
	iec_log "libxslt already built: $IEC_DEPS_LIB/libxslt.a"
	exit 0
fi


if [ ! -f "$SRC/configure" ]; then
	mkdir -p "$SOURCE_CACHE"
	iec_fetch_verified "$URL" "$TAR" "$SHA256" "libxslt $LIBXSLT_VER"
	iec_log "extract libxslt $LIBXSLT_VER -> $SOURCE_CACHE"
	rm -rf "$SRC"
	mkdir -p "$SRC"
	tar -xJf "$TAR" -C "$SRC" --strip-components=1
fi
[ -f "$SRC/configure" ] || iec_err "unexpected libxslt source layout: $SRC"

rm -rf "$BLD"
mkdir -p "$BLD" "$IEC_DEPS_LIB" "$IEC_DEPS_INC"
# CVE-2025-10911. Same upstream patch as Debian libxslt 1.1.45-0.1.
PATCH="$SOURCE_CACHE/libxslt-mr77.diff"
iec_fetch_verified "https://gitlab.gnome.org/GNOME/libxslt/-/merge_requests/77.diff" \
    "$PATCH" 013cdd55ce00d5e2e0802c4b58f8b4cdb2618e0564f1aaa752269c24b31fbce3 "libxslt MR 77"
cp -a "$SRC" "$BLD/patched"
SRC="$BLD/patched"
GIT_CEILING_DIRECTORIES="$BLD" git -C "$SRC" apply "$PATCH"

iec_log "configure libxslt $LIBXSLT_VER"
( cd "$BLD" && \
	PATH="/usr/bin:$PATH" \
	PKG_CONFIG_LIBDIR="$IEC_DEPS_LIB/pkgconfig" \
	PKG_CONFIG_PATH="" \
	"$SRC/configure" \
		--host="$AT_HOST" --build=x86_64-pc-linux-gnu \
		--prefix="$IEC_DEPS_DIR/usr" \
		--libdir="$IEC_DEPS_LIB" \
		--includedir="$IEC_DEPS_INC" \
		--enable-static --disable-shared \
		--without-python --without-crypto \
		--with-libxml-prefix="$IEC_DEPS_DIR/usr" \
		CC="$CC_TARGET" AR="$AR" RANLIB="$RANLIB" \
		CFLAGS="-O2 -fPIC -ffile-prefix-map=$IEC_ROOT=. -I$IEC_DEPS_INC -I$IEC_DEPS_INC/libxml2" \
		LDFLAGS="-L$IEC_DEPS_LIB" \
		LIBXML_CFLAGS="-I$IEC_DEPS_INC/libxml2" \
		LIBXML_LIBS="-L$IEC_DEPS_LIB -lxml2 -lz -lm" \
		> configure.log 2>&1 ) || { tail -30 "$BLD/configure.log" >&2; iec_err "libxslt configure failed"; }

iec_log "build libxslt"
make -C "$BLD" -j"$JOBS" > "$BLD/make.log" 2>&1 \
	|| { tail -30 "$BLD/make.log" >&2; iec_err "libxslt make failed"; }
make -C "$BLD" install > "$BLD/install.log" 2>&1 \
	|| { tail -30 "$BLD/install.log" >&2; iec_err "libxslt install failed"; }

[ -f "$IEC_DEPS_LIB/libxslt.a" ] || iec_err "libxslt.a was not built"
[ -f "$IEC_DEPS_LIB/libexslt.a" ] || iec_err "libexslt.a was not built"
echo "$CONFIG" > "$STAMP"
iec_log "libxslt ready: $IEC_DEPS_LIB/libxslt.a"
