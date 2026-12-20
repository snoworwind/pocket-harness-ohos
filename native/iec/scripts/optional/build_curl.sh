#!/bin/bash
# build_curl.sh — static libcurl for the IEC git / curl CLI build.
#
# Defaults to GnuTLS 3.8.14 (LGPL-2.1-or-later; Nettle/GMP elected as
# GPL-2.0-or-later for full GPL-2.0 Git compatibility, plus PQC hybrid
# TLS 1.3 via leancrypto). Supports CURL_TLS_BACKEND=gnutls|mbedtls|openssl.
#
# Installs libcurl.a and a curl-config stub under IEC_CURL_DIR; the source
# tarball lives in IEC_THIRDPARTY and is ignored by git.
set -euo pipefail

IEC_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
ENV_FILE="$IEC_ROOT/scripts/env.sh"
[ -f "$ENV_FILE" ] || ENV_FILE="$IEC_ROOT/scripts/env.sh.example"
# shellcheck disable=SC1090
source "$ENV_FILE"
# shellcheck disable=SC1091
source "$IEC_ROOT/scripts/lib/common.sh"

VER="$IEC_CURL_VER"
TAR="$IEC_THIRDPARTY/curl-$VER.tar.gz"
# curl 官方下载页只提供 PGP 签名（.asc），没有 SHA-256 文件；这里固定脚本
# 实际使用的官方 tarball 的 SHA-256，作为可复现基线。
SHA256="$(iec_sha_or IEC_CURL_SHA256 879678355aba249bff88332d297dae28c606dbd435720faa52d166c2abf15ef4)"
SRC="$IEC_THIRDPARTY/curl-$VER"
BLD="$IEC_ROOT/build/curl-build"
PREFIX="$IEC_CURL_DIR"
GNUTLS_DIR="${IEC_GNUTLS_DIR:-$IEC_ROOT/build/gnutls}"
MBEDTLS_DIR="${IEC_MBEDTLS_DIR:-$IEC_ROOT/build/mbedtls}"
CURL_TLS_BACKEND="${CURL_TLS_BACKEND:-gnutls}"

case "$CURL_TLS_BACKEND" in
	gnutls)
		TLS_CONFIGURE_FLAG="--with-gnutls=$GNUTLS_DIR"
		TLS_LIBS_STR="-L$GNUTLS_DIR/lib -lgnutls -ltasn1 -lleancrypto -lhogweed -lnettle -lgmp"
		TLS_BACKEND_NAME="GnuTLS"
		TLS_EXTRA_ENV="PKG_CONFIG_LIBDIR=$GNUTLS_DIR/lib/pkgconfig"
		TLS_CONFIG_LIBS="$TLS_LIBS_STR"
		;;
	mbedtls)
		TLS_CONFIGURE_FLAG="--with-mbedtls=$MBEDTLS_DIR"
		TLS_LIBS_STR="-L$MBEDTLS_DIR/lib -lmbedtls -lmbedx509 -lmbedcrypto"
		TLS_BACKEND_NAME="mbedTLS"
		TLS_EXTRA_ENV=""
		;;
	openssl)
		TLS_CONFIGURE_FLAG="--with-openssl=$IEC_OPENSSL_DIR"
		TLS_LIBS_STR="-L$IEC_OPENSSL_DIR/lib -lssl -lcrypto"
		TLS_BACKEND_NAME="OpenSSL"
		TLS_EXTRA_ENV=""
		;;
	*)
		iec_err "unsupported CURL_TLS_BACKEND=$CURL_TLS_BACKEND (expected: gnutls|mbedtls|openssl)"
		;;
esac

if [ -f "$PREFIX/lib/libcurl.a" ]; then
	BUILT_BACKEND=""
	if [ -f "$PREFIX/.tls-backend" ]; then
		BUILT_BACKEND="$(cat "$PREFIX/.tls-backend")"
	elif [ -x "$PREFIX/bin/curl-config" ]; then
		raw_b="$("$PREFIX/bin/curl-config" --ssl-backends 2>/dev/null || true)"
		case "$raw_b" in
			GnuTLS)  BUILT_BACKEND="gnutls" ;;
			mbedTLS) BUILT_BACKEND="mbedtls" ;;
			OpenSSL) BUILT_BACKEND="openssl" ;;
		esac
	fi
	if [ "$BUILT_BACKEND" = "$CURL_TLS_BACKEND" ]; then
		iec_log "curl already built ($TLS_BACKEND_NAME): $PREFIX"
		exit 0
	fi
	iec_log "rebuilding curl: existing backend '${BUILT_BACKEND:-unknown}' != requested '$CURL_TLS_BACKEND'"
	rm -f "$PREFIX/lib/libcurl.a" "$PREFIX/.tls-backend" "$PREFIX/bin/curl-config" "$PREFIX/lib/pkgconfig/libcurl.pc"
fi

[ -f "$IEC_DEPS_LIB/libz.a" ] || iec_err "zlib is missing (run build_zlib.sh first)"
if [ "$CURL_TLS_BACKEND" = "gnutls" ]; then
	if [ ! -f "$GNUTLS_DIR/lib/libgnutls.a" ] || [ ! -f "$GNUTLS_DIR/lib/libtasn1.a" ] || [ ! -f "$GNUTLS_DIR/lib/libleancrypto.a" ] || [ ! -f "$GNUTLS_DIR/lib/libhogweed.a" ] || [ ! -f "$GNUTLS_DIR/lib/libnettle.a" ] || [ ! -f "$GNUTLS_DIR/lib/libgmp.a" ]; then
		bash "$IEC_ROOT/scripts/optional/build_gnutls.sh"
	fi
	for f in libgnutls.a libtasn1.a libleancrypto.a libhogweed.a libnettle.a libgmp.a; do
		[ -f "$GNUTLS_DIR/lib/$f" ] || iec_err "gnutls is missing $GNUTLS_DIR/lib/$f (run build_gnutls.sh first)"
	done
elif [ "$CURL_TLS_BACKEND" = "mbedtls" ]; then
	if [ ! -f "$MBEDTLS_DIR/lib/libmbedtls.a" ] || [ ! -f "$MBEDTLS_DIR/lib/libmbedx509.a" ] || [ ! -f "$MBEDTLS_DIR/lib/libmbedcrypto.a" ]; then
		bash "$IEC_ROOT/scripts/optional/build_mbedtls.sh"
	fi
	for f in libmbedtls.a libmbedx509.a libmbedcrypto.a; do
		[ -f "$MBEDTLS_DIR/lib/$f" ] || iec_err "mbedtls is missing $MBEDTLS_DIR/lib/$f (run build_mbedtls.sh first)"
	done
else
	[ -f "$IEC_OPENSSL_DIR/lib/libssl.a" ] || iec_err "openssl is missing (run build_openssl.sh first)"
fi

if [ ! -f "$SRC/configure" ]; then
	iec_fetch_verified "$IEC_CURL_URL" "$TAR" "$SHA256" "curl $VER"
	mkdir -p "$IEC_THIRDPARTY"
	tar xzf "$TAR" -C "$IEC_THIRDPARTY"
fi
[ -f "$SRC/configure" ] || iec_err "unexpected curl source layout: $SRC"

# OHOS sysroot 的 musl + clang 支持 _FORTIFY_SOURCE=2，默认打开；只有确实不支持
# 的精简 sysroot 才允许通过 IEC_NO_FORTIFY=1 显式降级（原因会写进构建日志）。
if [ "${IEC_NO_FORTIFY:-0}" = "1" ]; then
	NO_FORTIFY="-U_FORTIFY_SOURCE -D_FORTIFY_SOURCE=0"
	iec_log "warning: FORTIFY 按 IEC_NO_FORTIFY=1 显式关闭（仅在 sysroot 缺少 fortified 头时使用）"
else
	NO_FORTIFY="-U_FORTIFY_SOURCE -D_FORTIFY_SOURCE=2 -fstack-protector-strong"
fi
rm -rf "$BLD"
mkdir -p "$BLD"

iec_log "configure curl (static, $TLS_BACKEND_NAME + zlib)"
( cd "$BLD" && \
  env ${TLS_EXTRA_ENV:+"$TLS_EXTRA_ENV"} ${TLS_CONFIG_LIBS:+"LIBS=$TLS_CONFIG_LIBS"} ac_cv_func_memset_explicit=no \
  "$SRC/configure" \
	--host=aarch64-unknown-linux-musl --build=x86_64-pc-linux-gnu \
	--prefix="$PREFIX" --libdir="$PREFIX/lib" \
	--disable-shared --enable-static \
	"$TLS_CONFIGURE_FLAG" \
	--with-zlib="$IEC_DEPS_DIR/usr" \
	--without-libpsl --without-libidn2 --without-brotli --without-zstd \
	--without-nghttp2 --without-nghttp3 --without-ngtcp2 --without-quiche \
	--without-librtmp --without-libssh2 \
	--disable-ldap --disable-ldaps --disable-rtsp --disable-dict --disable-telnet \
	--disable-tftp --disable-pop3 --disable-imap --disable-smtp --disable-gopher \
	--disable-mqtt --disable-smb --disable-ftp --disable-file --disable-docs \
	--disable-manual --disable-libcurl-option --disable-versioned-symbols \
	CC="$CLANG --target=$TARGET --sysroot=$SYSROOT -fuse-ld=lld $NO_FORTIFY" \
	AR="$CLANG_DIR/llvm-ar" RANLIB="$CLANG_DIR/llvm-ranlib" \
	CFLAGS="-O2 -fPIC $IEC_PREFIX_MAP_FLAGS" \
	LDFLAGS="-fuse-ld=lld --target=$TARGET --sysroot=$SYSROOT" \
	> "$BLD/configure.log" 2>&1 ) \
	|| { tail -30 "$BLD/configure.log" >&2; iec_err "curl configure failed"; }

iec_log "build curl"
make -C "$BLD" -j"$JOBS" > "$BLD/make.log" 2>&1 \
	|| { tail -30 "$BLD/make.log" >&2; iec_err "curl make failed"; }
make -C "$BLD" install-exec install-data install-pkgconfigDATA \
	> "$BLD/install.log" 2>&1 || true
rm -f "$PREFIX/bin/curl"

[ -f "$PREFIX/lib/libcurl.a" ] || {
	tail -30 "$BLD/install.log" >&2
	iec_err "libcurl.a was not installed"
}

# git's Makefile asks curl-config only for --vernum; the real flags are given
# on the make command line.
major="${VER%%.*}"
rest="${VER#*.}"
minor="${rest%%.*}"
patch="${rest#*.}"
mkdir -p "$PREFIX/bin"
cat > "$PREFIX/bin/curl-config" <<EOF
#!/bin/sh
case "\$1" in
  --vernum) printf '%02d%02d%02d\n' "$major" "$minor" "${patch%%[!0-9]*}" ;;
  --version) echo "$VER" ;;
  --cflags) echo "-I$PREFIX/include" ;;
  --libs)   echo "-L$PREFIX/lib -lcurl $TLS_LIBS_STR -lz" ;;
  --static-libs) echo "-L$PREFIX/lib -lcurl $TLS_LIBS_STR -lz" ;;
  --ssl-backends) echo "$TLS_BACKEND_NAME" ;;
  --protocols) echo "http https" ;;
  *) ;;
esac
EOF
chmod 0755 "$PREFIX/bin/curl-config"
printf '%s\n' "$CURL_TLS_BACKEND" > "$PREFIX/.tls-backend"

iec_log "curl ready ($TLS_BACKEND_NAME): $PREFIX/lib/libcurl.a"
