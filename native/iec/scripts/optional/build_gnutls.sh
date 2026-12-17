#!/bin/bash
# build_gnutls.sh — static GnuTLS 3.8.14 (+ GMP 6.3.0 & Nettle 3.10.2) for IEC libcurl / Git.
#
# License compatibility with GNU Git (GPL-2.0-only):
#   - GnuTLS 3.8.14: LGPL-2.1-or-later (compatible with GPL-2.0)
#   - Nettle 3.10.2: LGPL-3.0-or-later OR GPL-2.0-or-later (elected GPL-2.0-or-later)
#   - GMP 6.3.0:     LGPL-3.0-or-later OR GPL-2.0-or-later (elected GPL-2.0-or-later)
#   - leancrypto 1.9.1 (PQC hybrid TLS 1.3): GPL-2.0 OR BSD-3-Clause
#
# Installs libgnutls.a, libtasn1.a, libleancrypto.a, libhogweed.a, libnettle.a, libgmp.a and headers under
# IEC_GNUTLS_DIR. Source tarballs are downloaded into IEC_THIRDPARTY and ignored by git.
set -euo pipefail

IEC_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
ENV_FILE="$IEC_ROOT/scripts/env.sh"
[ -f "$ENV_FILE" ] || ENV_FILE="$IEC_ROOT/scripts/env.sh.example"
# shellcheck disable=SC1090
source "$ENV_FILE"
# shellcheck disable=SC1091
source "$IEC_ROOT/scripts/lib/common.sh"

GMP_VER="${IEC_GMP_VER:-6.3.0}"
GMP_URL="${IEC_GMP_URL:-https://ftp.gnu.org/gnu/gmp/gmp-$GMP_VER.tar.xz}"
GMP_SHA256="$(iec_sha_or IEC_GMP_SHA256 a3c2b80201b89e68616f4ad30bc66aee4927c3ce50e33929ca819d5c43538898)"

NETTLE_VER="${IEC_NETTLE_VER:-3.10.2}"
NETTLE_URL="${IEC_NETTLE_URL:-https://ftp.gnu.org/gnu/nettle/nettle-$NETTLE_VER.tar.gz}"
NETTLE_SHA256="$(iec_sha_or IEC_NETTLE_SHA256 fe9ff51cb1f2abb5e65a6b8c10a92da0ab5ab6eaf26e7fc2b675c45f1fb519b5)"

GNUTLS_VER="${IEC_GNUTLS_VER:-3.8.14}"
GNUTLS_URL="${IEC_GNUTLS_URL:-https://www.gnupg.org/ftp/gcrypt/gnutls/v3.8/gnutls-$GNUTLS_VER.tar.xz}"
GNUTLS_SHA256="$(iec_sha_or IEC_GNUTLS_SHA256 7e2d258071f5db9620aa7ff34259331d004f7beafa3eb18560cfaf60acfbf02a)"

OUT="${IEC_GNUTLS_DIR:-$IEC_ROOT/build/gnutls}"
BLD_ROOT="$IEC_ROOT/build/gnutls-build"
CA_DEFAULT="${IEC_GNUTLS_CA_FILE:-/etc/ssl/certs/ca-certificates.crt}"

if [ -f "$OUT/lib/libgnutls.a" ] && [ -f "$OUT/lib/libhogweed.a" ] && [ -f "$OUT/lib/libnettle.a" ] && [ -f "$OUT/lib/libgmp.a" ] && [ -f "$OUT/lib/libtasn1.a" ] && [ -f "$OUT/lib/libleancrypto.a" ] && [ -f "$OUT/include/gnutls/gnutls.h" ]; then
	iec_log "gnutls already built: $OUT"
	exit 0
fi

# OHOS sysroot 的 musl + clang 支持 _FORTIFY_SOURCE=2，默认打开；只有确实不支持
# 的精简 sysroot 才允许通过 IEC_NO_FORTIFY=1 显式降级（原因会写进构建日志）。
if [ "${IEC_NO_FORTIFY:-0}" = "1" ]; then
	NO_FORTIFY="-U_FORTIFY_SOURCE -D_FORTIFY_SOURCE=0"
	iec_log "warning: FORTIFY 按 IEC_NO_FORTIFY=1 显式关闭（仅在 sysroot 缺少 fortified 头时使用）"
else
	NO_FORTIFY="-U_FORTIFY_SOURCE -D_FORTIFY_SOURCE=2 -fstack-protector-strong"
fi

case "$NATIVE_ARCH" in
	arm64-v8a) HOST_TRIPLET="aarch64-unknown-linux-musl" ;;
	x86_64)    HOST_TRIPLET="x86_64-unknown-linux-musl" ;;
	*) iec_err "unsupported NATIVE_ARCH=$NATIVE_ARCH" ;;
esac

CC_TARGET="$CLANG $IEC_PREFIX_MAP_FLAGS --target=$TARGET --sysroot=$SYSROOT -fuse-ld=lld $NO_FORTIFY"
LD_TARGET="-fuse-ld=lld --target=$TARGET --sysroot=$SYSROOT"
AR_TARGET="$CLANG_DIR/llvm-ar"
RANLIB_TARGET="$CLANG_DIR/llvm-ranlib"

mkdir -p "$OUT" "$BLD_ROOT" "$IEC_THIRDPARTY"

# 1) GMP (static, -fPIC)
if [ ! -f "$OUT/lib/libgmp.a" ]; then
	GMP_TAR="$IEC_THIRDPARTY/gmp-$GMP_VER.tar.xz"
	GMP_SRC="$IEC_THIRDPARTY/gmp-$GMP_VER"
	GMP_BLD="$BLD_ROOT/gmp"
	if [ ! -f "$GMP_SRC/configure" ]; then
		iec_fetch_verified "$GMP_URL" "$GMP_TAR" "$GMP_SHA256" "gmp $GMP_VER"
		tar xJf "$GMP_TAR" -C "$IEC_THIRDPARTY"
	fi
	rm -rf "$GMP_BLD" && mkdir -p "$GMP_BLD"
	iec_log "configure gmp $GMP_VER (static, -fPIC)"
	( cd "$GMP_BLD" && \
	  "$GMP_SRC/configure" \
		--host="$HOST_TRIPLET" --build=x86_64-pc-linux-gnu \
		--prefix="$OUT" --libdir="$OUT/lib" \
		--disable-shared --enable-static --with-pic \
		--disable-assembly \
		CC="$CC_TARGET" AR="$AR_TARGET" RANLIB="$RANLIB_TARGET" \
		CFLAGS="-O2 -fPIC" LDFLAGS="$LD_TARGET" \
		> "$GMP_BLD/configure.log" 2>&1 ) \
		|| { tail -40 "$GMP_BLD/configure.log" >&2; iec_err "gmp configure failed"; }
	make -C "$GMP_BLD" -j"$JOBS" > "$GMP_BLD/make.log" 2>&1 \
		|| { tail -40 "$GMP_BLD/make.log" >&2; iec_err "gmp build failed"; }
	make -C "$GMP_BLD" install > "$GMP_BLD/install.log" 2>&1 \
		|| { tail -30 "$GMP_BLD/install.log" >&2; iec_err "gmp install failed"; }
fi

# 2) Nettle (static, -fPIC)
if [ ! -f "$OUT/lib/libnettle.a" ] || [ ! -f "$OUT/lib/libhogweed.a" ]; then
	NETTLE_TAR="$IEC_THIRDPARTY/nettle-$NETTLE_VER.tar.gz"
	NETTLE_SRC="$IEC_THIRDPARTY/nettle-$NETTLE_VER"
	NETTLE_BLD="$BLD_ROOT/nettle"
	if [ ! -f "$NETTLE_SRC/configure" ]; then
		iec_fetch_verified "$NETTLE_URL" "$NETTLE_TAR" "$NETTLE_SHA256" "nettle $NETTLE_VER"
		tar xzf "$NETTLE_TAR" -C "$IEC_THIRDPARTY"
	fi
	rm -rf "$NETTLE_BLD" && mkdir -p "$NETTLE_BLD"
	iec_log "configure nettle $NETTLE_VER (static, -fPIC)"
	( cd "$NETTLE_BLD" && \
	  "$NETTLE_SRC/configure" \
		--host="$HOST_TRIPLET" --build=x86_64-pc-linux-gnu \
		--prefix="$OUT" --libdir="$OUT/lib" \
		--disable-shared --enable-static --enable-pic \
		--disable-documentation --disable-openssl \
		--with-include-path="$OUT/include" --with-lib-path="$OUT/lib" \
		CC="$CC_TARGET" AR="$AR_TARGET" RANLIB="$RANLIB_TARGET" \
		CFLAGS="-O2 -fPIC -I$OUT/include" \
		LDFLAGS="$LD_TARGET -L$OUT/lib" \
		> "$NETTLE_BLD/configure.log" 2>&1 ) \
		|| { tail -40 "$NETTLE_BLD/configure.log" >&2; iec_err "nettle configure failed"; }
	make -C "$NETTLE_BLD" -j"$JOBS" > "$NETTLE_BLD/make.log" 2>&1 \
		|| { tail -40 "$NETTLE_BLD/make.log" >&2; iec_err "nettle build failed"; }
	make -C "$NETTLE_BLD" install > "$NETTLE_BLD/install.log" 2>&1 \
		|| { tail -30 "$NETTLE_BLD/install.log" >&2; iec_err "nettle install failed"; }
fi

# libtasn1 is external since GnuTLS 3.8.x. Only the library is needed.
if [ ! -f "$OUT/lib/libtasn1.a" ]; then
	TASN1=libtasn1-4.21.0
	iec_fetch_verified "https://ftp.gnu.org/gnu/libtasn1/$TASN1.tar.gz" "$IEC_THIRDPARTY/$TASN1.tar.gz" \
		1d8a444a223cc5464240777346e125de51d8e6abf0b8bac742ac84609167dc87 "$TASN1"
	tar xzf "$IEC_THIRDPARTY/$TASN1.tar.gz" -C "$IEC_THIRDPARTY"
	mkdir -p "$BLD_ROOT/libtasn1"
	( cd "$BLD_ROOT/libtasn1"
	  "$IEC_THIRDPARTY/$TASN1/configure" --host="$HOST_TRIPLET" --build=x86_64-pc-linux-gnu \
		--prefix="$OUT" --libdir="$OUT/lib" --disable-shared --enable-static --with-pic --disable-doc \
		CC="$CC_TARGET" AR="$AR_TARGET" RANLIB="$RANLIB_TARGET" CFLAGS="-O2 -fPIC" LDFLAGS="$LD_TARGET"
	  make -C lib -j"$JOBS"
	  make -C lib install )
fi

# GnuTLS uses external leancrypto for hybrid TLS 1.3 (X25519MLKEM768).
if [ ! -f "$OUT/lib/libleancrypto.a" ]; then
	LC_COMMIT=65eb4e7e84e3a5499460a66b1623ccf6c59628b1
	LC_TAR="$IEC_THIRDPARTY/leancrypto-1.9.1.tar.gz"
	iec_fetch_verified "https://codeload.github.com/smuellerDD/leancrypto/tar.gz/$LC_COMMIT" "$LC_TAR" \
		1b1d8af38dbcaac35b839773a25202990b93378568c31dab8799d8f10310d64b "leancrypto 1.9.1"
	tar xzf "$LC_TAR" -C "$IEC_THIRDPARTY"
	cat > "$BLD_ROOT/leancrypto.ini" <<EOF
[binaries]
c = '$CLANG'
ar = '$AR_TARGET'
strip = '$CLANG_DIR/llvm-strip'
[host_machine]
system = 'linux'
cpu_family = '${HOST_TRIPLET%%-*}'
cpu = '${HOST_TRIPLET%%-*}'
endian = 'little'
[properties]
needs_exe_wrapper = true
EOF
	CFLAGS="--target=$TARGET --sysroot=$SYSROOT $IEC_PREFIX_MAP_FLAGS $NO_FORTIFY" LDFLAGS="$LD_TARGET" \
		meson setup "$BLD_ROOT/leancrypto" "$IEC_THIRDPARTY/leancrypto-$LC_COMMIT" \
		--cross-file "$BLD_ROOT/leancrypto.ini" --prefix "$OUT" --libdir lib \
		--buildtype release --default-library static -Db_staticpic=true -Dapps=disabled -Dtests=disabled -Ddisable-asm=true
	meson compile -C "$BLD_ROOT/leancrypto" -j "$JOBS"
	meson install -C "$BLD_ROOT/leancrypto" --no-rebuild
fi

# GnuTLS (static, -fPIC, included libunistring, no p11-kit)
GNUTLS_TAR="$IEC_THIRDPARTY/gnutls-$GNUTLS_VER.tar.xz"
GNUTLS_SRC="$IEC_THIRDPARTY/gnutls-$GNUTLS_VER"
GNUTLS_BLD="$BLD_ROOT/gnutls"
if [ ! -f "$GNUTLS_SRC/configure" ]; then
	iec_fetch_verified "$GNUTLS_URL" "$GNUTLS_TAR" "$GNUTLS_SHA256" "gnutls $GNUTLS_VER"
	tar xJf "$GNUTLS_TAR" -C "$IEC_THIRDPARTY"
fi
rm -rf "$GNUTLS_BLD" && mkdir -p "$GNUTLS_BLD"

iec_log "configure gnutls $GNUTLS_VER (static, -fPIC, PQC hybrid TLS 1.3 via leancrypto 1.9.1)"
( cd "$GNUTLS_BLD" && \
  PKG_CONFIG_LIBDIR="$OUT/lib/pkgconfig" \
  PKG_CONFIG_PATH="$OUT/lib/pkgconfig" \
  "$GNUTLS_SRC/configure" \
	--host="$HOST_TRIPLET" --build=x86_64-pc-linux-gnu \
	--prefix="$OUT" --libdir="$OUT/lib" \
	--disable-shared --enable-static --with-pic \
	--with-leancrypto --with-system-priority-file= \
	--with-included-unistring \
	--without-p11-kit \
	--without-tpm --without-tpm2 --without-idn \
	--without-brotli --without-zstd \
	--disable-doc --disable-tests --disable-tools \
	--disable-cxx --disable-guile --disable-nls \
	--disable-ssl3-support \
	--with-default-trust-store-file="$CA_DEFAULT" \
	CC="$CC_TARGET" AR="$AR_TARGET" RANLIB="$RANLIB_TARGET" \
	CFLAGS="-O2 -fPIC -I$OUT/include" \
	LDFLAGS="$LD_TARGET -L$OUT/lib" \
	NETTLE_CFLAGS="-I$OUT/include" \
	NETTLE_LIBS="-L$OUT/lib -lnettle" \
	HOGWEED_CFLAGS="-I$OUT/include" \
	HOGWEED_LIBS="-L$OUT/lib -lhogweed -lnettle -lgmp" \
	GMP_CFLAGS="-I$OUT/include" \
	GMP_LIBS="-L$OUT/lib -lgmp" \
	> "$GNUTLS_BLD/configure.log" 2>&1 ) \
	|| { tail -40 "$GNUTLS_BLD/configure.log" >&2; iec_err "gnutls configure failed"; }

iec_log "build gnutls $GNUTLS_VER"
make -C "$GNUTLS_BLD" -j"$JOBS" > "$GNUTLS_BLD/make.log" 2>&1 \
	|| { tail -40 "$GNUTLS_BLD/make.log" >&2; iec_err "gnutls build failed"; }
make -C "$GNUTLS_BLD" install > "$GNUTLS_BLD/install.log" 2>&1 \
	|| { tail -30 "$GNUTLS_BLD/install.log" >&2; iec_err "gnutls install failed"; }

for f in lib/libgnutls.a lib/libtasn1.a lib/libleancrypto.a lib/libhogweed.a lib/libnettle.a lib/libgmp.a include/gnutls/gnutls.h; do
	[ -e "$OUT/$f" ] || iec_err "missing $OUT/$f"
done

iec_log "gnutls ready: $OUT"
