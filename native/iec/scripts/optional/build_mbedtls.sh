#!/bin/bash
# build_mbedtls.sh — static mbedTLS 3.6 LTS for the IEC libcurl / Git build.
#
# mbedTLS 3.6.x is dual-licensed under Apache-2.0 OR GPL-2.0-or-later.
# Electing GPL-2.0-or-later makes static linking into libgit-remote-http.so
# (GNU Git, GPL-2.0) license-compatible, replacing OpenSSL (Apache-2.0 only).
#
# Installs libmbedtls.a, libmbedx509.a, libmbedcrypto.a and headers under
# IEC_MBEDTLS_DIR. The source tarball is downloaded into IEC_THIRDPARTY and
# ignored by git.
set -euo pipefail

IEC_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
ENV_FILE="$IEC_ROOT/scripts/env.sh"
[ -f "$ENV_FILE" ] || ENV_FILE="$IEC_ROOT/scripts/env.sh.example"
# shellcheck disable=SC1090
source "$ENV_FILE"
# shellcheck disable=SC1091
source "$IEC_ROOT/scripts/lib/common.sh"

VER="${IEC_MBEDTLS_VER:-3.6.6}"
URL="${IEC_MBEDTLS_URL:-https://github.com/Mbed-TLS/mbedtls/releases/download/mbedtls-$VER/mbedtls-$VER.tar.bz2}"
# Official SHA-256 from https://github.com/Mbed-TLS/mbedtls/releases (mbedtls-3.6.6.tar.bz2).
SHA256="$(iec_sha_or IEC_MBEDTLS_SHA256 8fb65fae8dcae5840f793c0a334860a411f884cc537ea290ce1c52bb64ca007a)"
TAR="$IEC_THIRDPARTY/mbedtls-$VER.tar.bz2"
SRC="$IEC_THIRDPARTY/mbedtls-$VER"
OUT="${IEC_MBEDTLS_DIR:-$IEC_ROOT/build/mbedtls}"
BLD="$IEC_ROOT/build/mbedtls-build"

if [ -f "$OUT/lib/libmbedtls.a" ] && [ -f "$OUT/lib/libmbedx509.a" ] && [ -f "$OUT/lib/libmbedcrypto.a" ] && [ -f "$OUT/include/mbedtls/ssl.h" ]; then
	iec_log "mbedtls already built: $OUT"
	exit 0
fi

command -v cmake >/dev/null 2>&1 || iec_err "cmake is required to build mbedTLS"
command -v python3 >/dev/null 2>&1 || iec_err "python3 is required for mbedTLS scripts/config.py"

if [ ! -f "$SRC/CMakeLists.txt" ]; then
	iec_fetch_verified "$URL" "$TAR" "$SHA256" "mbedtls $VER"
	mkdir -p "$IEC_THIRDPARTY"
	tar xjf "$TAR" -C "$IEC_THIRDPARTY"
fi
[ -f "$SRC/CMakeLists.txt" ] || iec_err "unexpected mbedtls source layout: $SRC"

case "$NATIVE_ARCH" in
	arm64-v8a) CMAKE_PROC="aarch64" ;;
	x86_64)    CMAKE_PROC="x86_64" ;;
	*) iec_err "unsupported NATIVE_ARCH=$NATIVE_ARCH" ;;
esac

# OHOS sysroot 的 musl + clang 支持 _FORTIFY_SOURCE=2，默认打开；只有确实不支持
# 的精简 sysroot 才允许通过 IEC_NO_FORTIFY=1 显式降级（原因会写进构建日志）。
if [ "${IEC_NO_FORTIFY:-0}" = "1" ]; then
	NO_FORTIFY="-U_FORTIFY_SOURCE -D_FORTIFY_SOURCE=0"
	iec_log "warning: FORTIFY 按 IEC_NO_FORTIFY=1 显式关闭（仅在 sysroot 缺少 fortified 头时使用）"
else
	NO_FORTIFY="-U_FORTIFY_SOURCE -D_FORTIFY_SOURCE=2 -fstack-protector-strong"
fi

# Enable TLS 1.3 + full HTTPS client feature parity (SNI, ALPN, TLS 1.2/1.3,
# session tickets, X.509 parsing, system time validation) for libcurl / Git.
[ -f "$SRC/scripts/config.py" ] || iec_err "missing mbedtls scripts/config.py in $SRC"
iec_log "configure mbedtls features (TLS 1.2 + TLS 1.3 + SNI + ALPN)"
REQUIRED_MBEDTLS_OPTS=(
	MBEDTLS_PSA_CRYPTO_C
	MBEDTLS_HAVE_TIME_DATE
	MBEDTLS_FS_IO
	MBEDTLS_X509_CRT_PARSE_C
	MBEDTLS_SSL_CLI_C
	MBEDTLS_SSL_PROTO_TLS1_2
	MBEDTLS_SSL_PROTO_TLS1_3
	MBEDTLS_SSL_TLS1_3_COMPATIBILITY_MODE
	MBEDTLS_SSL_TLS1_3_KEY_EXCHANGE_MODE_EPHEMERAL_ENABLED
	MBEDTLS_SSL_ALPN
	MBEDTLS_SSL_SERVER_NAME_INDICATION
	MBEDTLS_SSL_SESSION_TICKETS
)
( cd "$SRC" && for opt in "${REQUIRED_MBEDTLS_OPTS[@]}"; do
	python3 scripts/config.py set "$opt" || exit 1
	python3 scripts/config.py get "$opt" >/dev/null || { echo "ERROR: failed to enable $opt" >&2; exit 1; }
done ) || iec_err "mbedtls feature configuration failed"

rm -rf "$BLD"
mkdir -p "$BLD"

iec_log "configure mbedtls $VER ($CMAKE_PROC, static, -fPIC)"
cmake -S "$SRC" -B "$BLD" \
	-DCMAKE_SYSTEM_NAME=Linux \
	-DCMAKE_SYSTEM_PROCESSOR="$CMAKE_PROC" \
	-DCMAKE_C_COMPILER="$CLANG" \
	-DCMAKE_C_COMPILER_TARGET="$TARGET" \
	-DCMAKE_SYSROOT="$SYSROOT" \
	-DCMAKE_AR="$CLANG_DIR/llvm-ar" \
	-DCMAKE_RANLIB="$CLANG_DIR/llvm-ranlib" \
	-DCMAKE_TRY_COMPILE_TARGET_TYPE=STATIC_LIBRARY \
	-DCMAKE_BUILD_TYPE=Release \
	-DCMAKE_INSTALL_PREFIX="$OUT" \
	-DCMAKE_INSTALL_LIBDIR=lib \
	-DCMAKE_POSITION_INDEPENDENT_CODE=ON \
	-DCMAKE_C_FLAGS="-O2 -fPIC $NO_FORTIFY" \
	-DENABLE_TESTING=OFF \
	-DENABLE_PROGRAMS=OFF \
	-DUSE_STATIC_MBEDTLS_LIBRARY=ON \
	-DUSE_SHARED_MBEDTLS_LIBRARY=OFF \
	> "$BLD/configure.log" 2>&1 \
	|| { tail -40 "$BLD/configure.log" >&2; iec_err "mbedtls cmake configure failed"; }

iec_log "build mbedtls"
cmake --build "$BLD" -j"$JOBS" > "$BLD/make.log" 2>&1 \
	|| { tail -40 "$BLD/make.log" >&2; iec_err "mbedtls build failed"; }

iec_log "install mbedtls"
cmake --install "$BLD" > "$BLD/install.log" 2>&1 \
	|| { tail -30 "$BLD/install.log" >&2; iec_err "mbedtls install failed"; }

for f in lib/libmbedtls.a lib/libmbedx509.a lib/libmbedcrypto.a include/mbedtls/ssl.h; do
	[ -e "$OUT/$f" ] || iec_err "missing $OUT/$f"
done

iec_log "mbedtls ready: $OUT"
