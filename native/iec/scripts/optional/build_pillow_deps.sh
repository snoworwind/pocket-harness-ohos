#!/bin/bash
# build_pillow_deps.sh — static libjpeg-turbo, libwebp, and freetype for Pillow in libpython.so.
#
# Output:
#   $IEC_DEPS_LIB/libjpeg.a
#   $IEC_DEPS_LIB/libwebp.a, libwebpmux.a, libwebpdemux.a, libsharpyuv.a (if built)
#   $IEC_DEPS_LIB/libfreetype.a
set -euo pipefail

IEC_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
ENV_FILE="$IEC_ROOT/scripts/env.sh"
[ -f "$ENV_FILE" ] || ENV_FILE="$IEC_ROOT/scripts/env.sh.example"
# shellcheck disable=SC1090
source "$ENV_FILE"
# shellcheck disable=SC1091
source "$IEC_ROOT/scripts/lib/common.sh"

SOURCE_CACHE="${IEC_SOURCE_CACHE:-$IEC_ROOT/thirdparty}"
[ -d "$SOURCE_CACHE" ] || SOURCE_CACHE="$IEC_THIRDPARTY"
AR="${AR:-$CLANG_DIR/llvm-ar}"
RANLIB="${RANLIB:-$CLANG_DIR/llvm-ranlib}"
AT_HOST="${AT_HOST:-aarch64-linux-musl}"
CC_TARGET="$CLANG --target=$TARGET --sysroot=$SYSROOT"
JOBS="${JOBS:-$(nproc 2>/dev/null || sysctl -n hw.ncpu || echo 4)}"

[ -f "$IEC_DEPS_LIB/libz.a" ] || bash "$IEC_ROOT/scripts/optional/build_zlib.sh"
mkdir -p "$SOURCE_CACHE" "$IEC_DEPS_LIB" "$IEC_DEPS_INC"

CMAKE_GEN="Unix Makefiles"
if command -v ninja >/dev/null 2>&1; then
	CMAKE_GEN="Ninja"
fi

PIL_DEPS_BLD="$IEC_ROOT/build/pillow-deps"
mkdir -p "$PIL_DEPS_BLD"

CC_WRAP="$PIL_DEPS_BLD/ohos-cc"
cat > "$CC_WRAP" <<EOF
#!/bin/sh
exec $CC_TARGET "\$@"
EOF
chmod +x "$CC_WRAP"

TOOLCHAIN_FILE="$PIL_DEPS_BLD/ohos.toolchain.cmake"
cat > "$TOOLCHAIN_FILE" <<EOF
set(CMAKE_SYSTEM_NAME Linux)
set(CMAKE_SYSTEM_PROCESSOR aarch64)
set(CMAKE_C_COMPILER "$CC_WRAP")
set(CMAKE_AR "$AR")
set(CMAKE_RANLIB "$RANLIB")
set(CMAKE_FIND_ROOT_PATH "$IEC_DEPS_DIR")
set(CMAKE_FIND_ROOT_PATH_MODE_PROGRAM NEVER)
set(CMAKE_FIND_ROOT_PATH_MODE_LIBRARY ONLY)
set(CMAKE_FIND_ROOT_PATH_MODE_INCLUDE ONLY)
EOF

COMMON_CFLAGS="-O2 -fPIC -ffile-prefix-map=$IEC_ROOT=."

# ── 1. libjpeg-turbo 3.2.2 ─────────────────────────────────────────────────
LIBJPEG_VER="${LIBJPEG_VER:-3.2.2}"
LIBJPEG_SHA256="$(iec_sha_or PH_LIBJPEG_SHA256 6d47c2b56790451c118a7a5d6a905c7a0f0ca51ba7adeaf5321f576d95ed385a)"
LIBJPEG_URL="${LIBJPEG_URL:-https://github.com/libjpeg-turbo/libjpeg-turbo/releases/download/$LIBJPEG_VER/libjpeg-turbo-$LIBJPEG_VER.tar.gz}"
LIBJPEG_TAR="$SOURCE_CACHE/libjpeg-turbo-$LIBJPEG_VER.tar.gz"
LIBJPEG_SRC="$SOURCE_CACHE/libjpeg-turbo-$LIBJPEG_VER"

# A previous build may have installed a different release in the same sysroot.
if [ ! -f "$IEC_DEPS_LIB/libjpeg.a" ] || [ ! -f "$IEC_DEPS_INC/jpeglib.h" ] ||
	! grep -Fqx "#define LIBJPEG_TURBO_VERSION  $LIBJPEG_VER" "$IEC_DEPS_INC/jconfig.h"; then
	if [ ! -f "$LIBJPEG_SRC/CMakeLists.txt" ]; then
		iec_fetch_verified "$LIBJPEG_URL" "$LIBJPEG_TAR" "$LIBJPEG_SHA256" "libjpeg-turbo $LIBJPEG_VER"
		rm -rf "$LIBJPEG_SRC"
		mkdir -p "$LIBJPEG_SRC"
		tar -xzf "$LIBJPEG_TAR" -C "$LIBJPEG_SRC" --strip-components=1
	fi
	iec_log "build libjpeg-turbo $LIBJPEG_VER"
	JBLD="$PIL_DEPS_BLD/libjpeg-turbo"
	rm -rf "$JBLD"
	cmake -S "$LIBJPEG_SRC" -B "$JBLD" -G "$CMAKE_GEN" \
		-DCMAKE_TOOLCHAIN_FILE="$TOOLCHAIN_FILE" \
		-DCMAKE_BUILD_TYPE=Release \
		-DCMAKE_INSTALL_PREFIX="$IEC_DEPS_DIR/usr" \
		-DCMAKE_INSTALL_LIBDIR="$IEC_DEPS_LIB" \
		-DCMAKE_INSTALL_INCLUDEDIR="$IEC_DEPS_INC" \
		-DCMAKE_POSITION_INDEPENDENT_CODE=ON \
		-DCMAKE_C_FLAGS="$COMMON_CFLAGS" \
		-DENABLE_SHARED=OFF -DENABLE_STATIC=ON -DWITH_TURBOJPEG=OFF -DWITH_SIMD=ON \
		> "$PIL_DEPS_BLD/libjpeg.log" 2>&1 \
		|| { tail -30 "$PIL_DEPS_BLD/libjpeg.log" >&2; iec_err "libjpeg-turbo build failed"; }
	cmake --build "$JBLD" -j"$JOBS" >> "$PIL_DEPS_BLD/libjpeg.log" 2>&1 \
		|| { tail -30 "$PIL_DEPS_BLD/libjpeg.log" >&2; iec_err "libjpeg-turbo build failed"; }
	cmake --install "$JBLD" >> "$PIL_DEPS_BLD/libjpeg.log" 2>&1 \
		|| { tail -30 "$PIL_DEPS_BLD/libjpeg.log" >&2; iec_err "libjpeg-turbo install failed"; }
fi
[ -f "$IEC_DEPS_LIB/libjpeg.a" ] || iec_err "missing $IEC_DEPS_LIB/libjpeg.a"

# ── 2. libwebp 1.6.0 ───────────────────────────────────────────────────────
LIBWEBP_VER="${LIBWEBP_VER:-1.6.0}"
LIBWEBP_SHA256="$(iec_sha_or PH_LIBWEBP_SHA256 e4ab7009bf0629fd11982d4c2aa83964cf244cffba7347ecd39019a9e38c4564)"
LIBWEBP_URL="${LIBWEBP_URL:-https://storage.googleapis.com/downloads.webmproject.org/releases/webp/libwebp-$LIBWEBP_VER.tar.gz}"
LIBWEBP_TAR="$SOURCE_CACHE/libwebp-$LIBWEBP_VER.tar.gz"
LIBWEBP_SRC="$SOURCE_CACHE/libwebp-$LIBWEBP_VER"

if [ ! -f "$IEC_DEPS_LIB/libwebp.a" ] || [ ! -f "$IEC_DEPS_LIB/libwebpmux.a" ] || [ ! -f "$IEC_DEPS_LIB/libwebpdemux.a" ]; then
	if [ ! -f "$LIBWEBP_SRC/CMakeLists.txt" ]; then
		iec_fetch_verified "$LIBWEBP_URL" "$LIBWEBP_TAR" "$LIBWEBP_SHA256" "libwebp $LIBWEBP_VER"
		rm -rf "$LIBWEBP_SRC"
		mkdir -p "$LIBWEBP_SRC"
		tar -xzf "$LIBWEBP_TAR" -C "$LIBWEBP_SRC" --strip-components=1
	fi
	iec_log "build libwebp $LIBWEBP_VER"
	WBLD="$PIL_DEPS_BLD/libwebp"
	rm -rf "$WBLD"
	cmake -S "$LIBWEBP_SRC" -B "$WBLD" -G "$CMAKE_GEN" \
		-DCMAKE_TOOLCHAIN_FILE="$TOOLCHAIN_FILE" \
		-DCMAKE_BUILD_TYPE=Release \
		-DCMAKE_INSTALL_PREFIX="$IEC_DEPS_DIR/usr" \
		-DCMAKE_INSTALL_LIBDIR="$IEC_DEPS_LIB" \
		-DCMAKE_INSTALL_INCLUDEDIR="$IEC_DEPS_INC" \
		-DCMAKE_POSITION_INDEPENDENT_CODE=ON \
		-DCMAKE_C_FLAGS="$COMMON_CFLAGS" \
		-DBUILD_SHARED_LIBS=OFF \
		-DWEBP_BUILD_ANIM_UTILS=OFF -DWEBP_BUILD_CWEBP=OFF -DWEBP_BUILD_DWEBP=OFF \
		-DWEBP_BUILD_GIF2WEBP=OFF -DWEBP_BUILD_IMG2WEBP=OFF -DWEBP_BUILD_VWEBP=OFF \
		-DWEBP_BUILD_WEBPINFO=OFF -DWEBP_BUILD_LIBWEBPMUX=ON -DWEBP_BUILD_WEBP_JS=OFF \
		-DWEBP_BUILD_EXTRAS=OFF \
		> "$PIL_DEPS_BLD/libwebp.log" 2>&1 \
		|| { tail -30 "$PIL_DEPS_BLD/libwebp.log" >&2; iec_err "libwebp build failed"; }
	cmake --build "$WBLD" -j"$JOBS" >> "$PIL_DEPS_BLD/libwebp.log" 2>&1 \
		|| { tail -30 "$PIL_DEPS_BLD/libwebp.log" >&2; iec_err "libwebp build failed"; }
	cmake --install "$WBLD" >> "$PIL_DEPS_BLD/libwebp.log" 2>&1 \
		|| { tail -30 "$PIL_DEPS_BLD/libwebp.log" >&2; iec_err "libwebp install failed"; }
fi
[ -f "$IEC_DEPS_LIB/libwebp.a" ] && [ -f "$IEC_DEPS_LIB/libwebpmux.a" ] && [ -f "$IEC_DEPS_LIB/libwebpdemux.a" ] \
	|| iec_err "missing static libwebp libraries in $IEC_DEPS_LIB"

# ── 3. freetype 2.14.3 ─────────────────────────────────────────────────────
FREETYPE_VER="${FREETYPE_VER:-2.14.3}"
FREETYPE_SHA256="$(iec_sha_or IEC_FREETYPE_SHA256 36bc4f1cc413335368ee656c42afca65c5a3987e8768cc28cf11ba775e785a5f)"
FREETYPE_URL="${FREETYPE_URL:-https://downloads.sourceforge.net/project/freetype/freetype2/$FREETYPE_VER/freetype-$FREETYPE_VER.tar.xz}"
FREETYPE_TAR="$SOURCE_CACHE/freetype-$FREETYPE_VER.tar.xz"
FREETYPE_SRC="$SOURCE_CACHE/freetype-$FREETYPE_VER"

if [ ! -f "$IEC_DEPS_LIB/libfreetype.a" ] || [ ! -f "$IEC_DEPS_INC/freetype2/ft2build.h" ]; then
	if [ ! -f "$FREETYPE_SRC/configure" ]; then
		iec_fetch_verified "$FREETYPE_URL" "$FREETYPE_TAR" "$FREETYPE_SHA256" "freetype $FREETYPE_VER"
		rm -rf "$FREETYPE_SRC"
		mkdir -p "$FREETYPE_SRC"
		tar -xJf "$FREETYPE_TAR" -C "$FREETYPE_SRC" --strip-components=1
	fi
	iec_log "build freetype $FREETYPE_VER"
	FBLD="$PIL_DEPS_BLD/freetype"
	rm -rf "$FBLD"
	mkdir -p "$FBLD"
	( cd "$FBLD" && \
		PATH="/usr/bin:$PATH" \
		"$FREETYPE_SRC/configure" \
			--host="$AT_HOST" --build=x86_64-pc-linux-gnu \
			--prefix="$IEC_DEPS_DIR/usr" \
			--libdir="$IEC_DEPS_LIB" \
			--includedir="$IEC_DEPS_INC" \
			--enable-static --disable-shared \
			--with-zlib=yes --with-png=no --with-bzip2=no --with-harfbuzz=no --with-brotli=no \
			CC="$CC_TARGET" AR="$AR" RANLIB="$RANLIB" \
			CFLAGS="$COMMON_CFLAGS -I$IEC_DEPS_INC" \
			LDFLAGS="-L$IEC_DEPS_LIB" \
			ZLIB_CFLAGS="-I$IEC_DEPS_INC" \
			ZLIB_LIBS="-L$IEC_DEPS_LIB -lz" \
			> "$PIL_DEPS_BLD/freetype.log" 2>&1 ) \
		|| { tail -30 "$PIL_DEPS_BLD/freetype.log" >&2; iec_err "freetype configure failed"; }
	make -C "$FBLD" -j"$JOBS" >> "$PIL_DEPS_BLD/freetype.log" 2>&1 \
		|| { tail -30 "$PIL_DEPS_BLD/freetype.log" >&2; iec_err "freetype make failed"; }
	make -C "$FBLD" install >> "$PIL_DEPS_BLD/freetype.log" 2>&1 \
		|| { tail -30 "$PIL_DEPS_BLD/freetype.log" >&2; iec_err "freetype install failed"; }
fi
[ -f "$IEC_DEPS_LIB/libfreetype.a" ] || iec_err "missing $IEC_DEPS_LIB/libfreetype.a"
iec_log "pillow deps ready: libjpeg.a, libwebp.a, libfreetype.a"
