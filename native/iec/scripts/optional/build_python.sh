#!/bin/bash
# build_python.sh — build CPython 3.12 as an IEC command object (libpython.so).
#
# Shape:
#   * the launchers python/python3 call Py_BytesMain in libpython.so;
#   * all extension modules are static (MODULE_BUILDTYPE=static), because a
#     command object is dlopen()ed locally and dynamic modules would not see
#     the Py* symbols;
#   * tty/shim.c makes isatty/tcgetattr/ioctl answer for the fake pty, so an
#     interactive python still enters the REPL and readline can get the size;
#   * the stdlib is packed as <resource-dir>/python-stdlib.tar (top-level
#     python/), and PYTHONHOME points at the unpacked directory at runtime;
#   * a python-headers package is produced separately for on-device extension
#     builds.
#
# Dependencies:
#   * a host python3.12 (CPython's --with-build-python requires the same
#     major.minor), with python-ohos/build-requirements.txt in an active venv;
#   * Rust with aarch64-unknown-linux-ohos, Clang/LLD 22, libc++ 22 (__n1)
#     headers via LIBCXX22_INCLUDE, Ninja and pkg-config (see docs/SOURCES.md);
#   * ncurses source (default: $PARENT/thirdparty/ncurses, otherwise cloned);
#   * static zlib, OpenSSL and libffi;
#   * the OHOS SDK clang/sysroot from scripts/env.sh.
#
# Usage:
#   scripts/optional/build_python.sh
#
# Environment:
#   IEC_PYTHON_BUILD  build tree (default: $IEC_ROOT/build/python)
#   IEC_PYTHON_SRC    source tree (default: <source cache>/Python-$PY_VER)
#   IEC_SOURCE_CACHE  source/tarball cache (default: $IEC_ROOT/thirdparty)
#   IEC_PYTHON_PREFIX install prefix compiled into the interpreter
#                     (default: /data/storage/el2/base/files/python)
#   RESDIR            rawfile output directory
#   PYHDR_PKG         python-headers package output
#   PY_RECONFIGURE=1  discard the CPython build directory and configure again
#
# Output:
#   platform/ohos/har/libs/arm64-v8a/libpython.so
#   platform/ohos/har/src/main/resources/rawfile/tools/python-stdlib.tar
#   dist/pkgs/python-headers.tar.zst
set -euo pipefail

IEC_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
ENV_FILE="$IEC_ROOT/scripts/env.sh"
[ -f "$ENV_FILE" ] || ENV_FILE="$IEC_ROOT/scripts/env.sh.example"
# shellcheck disable=SC1090
source "$ENV_FILE"
# shellcheck disable=SC1091
source "$IEC_ROOT/scripts/lib/common.sh"

PY_VER="${PY_VER:-3.12.16}"
PY_SERIES="${PY_VER%.*}"
RL_VER="${RL_VER:-8.2}"
LXML_VER="${LXML_VER:-6.2.1}"
DOCX_VER="${DOCX_VER:-1.2.0}"
TYPING_EXT_VER="${TYPING_EXT_VER:-4.16.0}"
PILLOW_VER="${PILLOW_VER:-13.0.0}"
OPENPYXL_VER="${OPENPYXL_VER:-3.1.5}"
ET_XMLFILE_VER="${ET_XMLFILE_VER:-2.0.0}"
XLSXWRITER_VER="${XLSXWRITER_VER:-3.3.8}"
PPTX_VER="${PPTX_VER:-1.0.2}"
PYPDF_VER="${PYPDF_VER:-7.4.2}"
PY_URL="https://www.python.org/ftp/python/$PY_VER/Python-$PY_VER.tar.xz"
# 官方 SHA-256：https://www.python.org/downloads/release/python-31216/
PY_SHA256="$(iec_sha_or IEC_PYTHON_SHA256 b5796915dc45ff745cfb4e990a7e7c93d6f546328a102ce31448d69ebc37575c)"
# GNU ftp 只提供 .sig；这里固定脚本实际使用的官方 tarball 的 SHA-256。
RL_SHA256="$(iec_sha_or IEC_READLINE_SHA256 3feb7171f16a84ee82ca18a36d7b9be109a52c04f492a053331d7d1095007c35)"
RL_URLS=(
	"https://ftp.gnu.org/gnu/readline/readline-$RL_VER.tar.gz"
	"https://mirrors.tuna.tsinghua.edu.cn/gnu/readline/readline-$RL_VER.tar.gz"
)
LXML_URL="${LXML_URL:-https://files.pythonhosted.org/packages/7c/b6/bf9f4746ced527642368ca56a9afe7f8c640fbf672c0f3d64d90f3d4a11f/lxml-$LXML_VER.tar.gz}"
LXML_SHA256="$(iec_sha_or IEC_LXML_SHA256 6cb01e7459e7a99d0e446ef323ec4e2c50549407d606756d1ed5f3e0dc82b8c6)"
DOCX_URL="${DOCX_URL:-https://files.pythonhosted.org/packages/d0/00/1e03a4989fa5795da308cd774f05b704ace555a70f9bf9d3be057b680bcf/python_docx-$DOCX_VER-py3-none-any.whl}"
DOCX_SHA256="$(iec_sha_or IEC_DOCX_SHA256 3fd478f3250fbbbfd3b94fe1e985955737c145627498896a8a6bf81f4baf66c7)"
TYPING_EXT_URL="${TYPING_EXT_URL:-https://files.pythonhosted.org/packages/49/d3/b8441a820a491ddfc024b0b0cf0393375b75ea13866d9c66727e54c2fc80/typing_extensions-$TYPING_EXT_VER-py3-none-any.whl}"
TYPING_EXT_SHA256="$(iec_sha_or IEC_TYPING_EXT_SHA256 481caa481374e813c1b176ada14e97f1f67a4539ce9cfeb3f350d78d6370c2e8)"
PILLOW_URL="${PILLOW_URL:-https://files.pythonhosted.org/packages/ce/a4/9cc30690a394a8305e8be4c9036aa16d0dfddadd09079860b582f562496d/pillow-$PILLOW_VER.tar.gz}"
PILLOW_SHA256="$(iec_sha_or IEC_PILLOW_SHA256 cdcd1ba258178f7356d74170c9a81ba4eab6a5d55748bc402a5a2a6fe6be3510)"
OPENPYXL_URL="${OPENPYXL_URL:-https://files.pythonhosted.org/packages/c0/da/977ded879c29cbd04de313843e76868e6e13408a94ed6b987245dc7c8506/openpyxl-$OPENPYXL_VER-py2.py3-none-any.whl}"
OPENPYXL_SHA256="$(iec_sha_or IEC_OPENPYXL_SHA256 5282c12b107bffeef825f4617dc029afaf41d0ea60823bbb665ef3079dc79de2)"
ET_XMLFILE_URL="${ET_XMLFILE_URL:-https://files.pythonhosted.org/packages/c1/8b/5fe2cc11fee489817272089c4203e679c63b570a5aaeb18d852ae3cbba6a/et_xmlfile-$ET_XMLFILE_VER-py3-none-any.whl}"
ET_XMLFILE_SHA256="$(iec_sha_or IEC_ET_XMLFILE_SHA256 7a91720bc756843502c3b7504c77b8fe44217c85c537d85037f0f536151b2caa)"
XLSXWRITER_URL="${XLSXWRITER_URL:-https://files.pythonhosted.org/packages/d9/b8/7ae87685d9c3844617878747bff363874b2ab695baebd4ec3cc8c89c8e74/xlsxwriter-$XLSXWRITER_VER-py3-none-any.whl}"
XLSXWRITER_SHA256="$(iec_sha_or IEC_XLSXWRITER_SHA256 a7c8cf88c9037346e01d669fafed2af75b9def42d562b51cefa58eff39921475)"
PPTX_URL="${PPTX_URL:-https://files.pythonhosted.org/packages/d9/4f/00be2196329ebbff56ce564aa94efb0fbc828d00de250b1980de1a34ab49/python_pptx-$PPTX_VER-py3-none-any.whl}"
PPTX_SHA256="$(iec_sha_or IEC_PPTX_SHA256 160838e0b8565a8b1f67947675886e9fea18aa5e795db7ae531606d68e785cba)"
PYPDF_URL="${PYPDF_URL:-https://files.pythonhosted.org/packages/22/9e/d1dfa9f3fe72390050fff365c34137aab93f9d46771046fdd33ba0281ada/pypdf-$PYPDF_VER-py3-none-any.whl}"
PYPDF_SHA256="$(iec_sha_or IEC_PYPDF_SHA256 50c057d2928b337757944aff50d9da4f72666381f9f94f3684f490f1380bd3f7)"

SOURCE_CACHE="${IEC_SOURCE_CACHE:-$IEC_ROOT/thirdparty}"
BUILD="${IEC_PYTHON_BUILD:-$IEC_ROOT/build/python}"
PY_TARBALL="${IEC_PYTHON_TARBALL:-$SOURCE_CACHE/Python-$PY_VER.tar.xz}"
PY_SRC="${IEC_PYTHON_SRC:-$SOURCE_CACHE/Python-$PY_VER}"
PY_DEPS="$BUILD/deps"
STAGE="$BUILD/stage"
RT_ROOT="$BUILD/rt"
OUTDIR="${OUTDIR:-$IEC_ROOT/platform/ohos/har/libs/arm64-v8a}"
OUT="$OUTDIR/libpython.so"
RESDIR="${RESDIR:-$IEC_ROOT/platform/ohos/har/src/main/resources/rawfile/tools}"
RTAR="$RESDIR/python-stdlib.tar"
PYHDR_PKG="${PYHDR_PKG:-$IEC_ROOT/dist/pkgs/python-headers.tar.zst}"
PREFIX="${IEC_PYTHON_PREFIX:-/data/storage/el2/base/files/python}"

CLANGXX="${CLANGXX:-$CLANG_DIR/clang++}"
CC_TARGET="$CLANG --target=$TARGET --sysroot=$SYSROOT"
CXX_TARGET="$CLANGXX --target=$TARGET --sysroot=$SYSROOT"
AR="${AR:-$CLANG_DIR/llvm-ar}"
RANLIB="${RANLIB:-$CLANG_DIR/llvm-ranlib}"
NM="${NM:-$CLANG_DIR/llvm-nm}"
READELF="${READELF:-$CLANG_DIR/llvm-readelf}"
STRIP="${STRIP:-$CLANG_DIR/llvm-strip}"
AT_HOST="aarch64-linux-musl"

TIC_BIN="${TIC_BIN:-$(command -v tic 2>/dev/null || true)}"
INFO_CMP="${INFO_CMP:-$(command -v infocmp 2>/dev/null || true)}"
[ -n "$TIC_BIN" ] || iec_err "host tic is required to generate ncurses fallbacks"
[ -n "$INFO_CMP" ] || iec_err "host infocmp is required to generate ncurses fallbacks"

NC_SRC="${IEC_NCURSES_SRC:-}"
if [ -z "$NC_SRC" ]; then
	if [ -f "$PARENT/thirdparty/ncurses/configure" ]; then
		NC_SRC="$PARENT/thirdparty/ncurses"
	else
		# 固定到审查基线时的 mirror/ncurses master commit。
		iec_clone_if_missing "$IEC_THIRDPARTY/ncurses" "https://github.com/mirror/ncurses.git" "" \
			"$(iec_sha_or IEC_NCURSES_COMMIT 87c2c84cbd2332d6d94b12a1dcaf12ad1a51a938)"
		NC_SRC="$IEC_THIRDPARTY/ncurses"
	fi
fi
RL_SRC="$BUILD/readline-src"
RL_BUILD="$BUILD/readline"
NC_BUILD="$BUILD/ncurses"

mkdir -p "$BUILD" "$PY_DEPS" "$OUTDIR" "$RESDIR" "$(dirname "$PYHDR_PKG")"

fetch() {
	local out="$1"; shift
	[ -s "$out" ] && return 0
	local tmp="$out.tmp"
	local u
	for u in "$@"; do
		iec_log "download $u"
		rm -f "$tmp"
		if curl -fsSL --retry 2 -m 900 -o "$tmp" "$u" && [ -s "$tmp" ]; then
			mv "$tmp" "$out"
			return 0
		fi
		rm -f "$tmp"
	done
	iec_err "download failed: $*"
}

# ── 0. host python ─────────────────────────────────────────────────────────
HOST_PY="${HOST_PYTHON:-}"
if [ -z "$HOST_PY" ]; then
	for cand in "python$PY_SERIES" python3; do
		command -v "$cand" >/dev/null 2>&1 || continue
		v="$("$cand" -c 'import sys;print("%d.%d"%sys.version_info[:2])' 2>/dev/null || true)"
		if [ "$v" = "$PY_SERIES" ]; then
			HOST_PY="$(command -v "$cand")"
			break
		fi
	done
fi
[ -n "$HOST_PY" ] || iec_err "host python$PY_SERIES is required by --with-build-python"
iec_log "host python = $HOST_PY ($("$HOST_PY" -V 2>&1))"

if [[ ${1:-} != --ncurses-only ]]; then  # CI selection
# ── 1. static dependencies ────────────────────────────────────────────────
[ -f "$IEC_DEPS_LIB/libz.a" ] || bash "$IEC_ROOT/scripts/optional/build_zlib.sh"
# _bz2 and the static extension build both need libbz2.a + bzlib.h in the
# dependency prefix. Without it CPython silently drops _bz2 and `import bz2`
# fails on the device.
[ -f "$IEC_DEPS_LIB/libbz2.a" ] && [ -f "$IEC_DEPS_INC/bzlib.h" ] \
	|| bash "$IEC_ROOT/scripts/optional/build_bzip2.sh"
[ -f "$IEC_DEPS_LIB/liblzma.a" ] && [ -f "$IEC_DEPS_INC/lzma.h" ] \
	|| bash "$IEC_ROOT/scripts/optional/build_xz.sh"
[ -f "$IEC_DEPS_LIB/libsqlite3.a" ] && [ -f "$IEC_DEPS_INC/sqlite3.h" ] \
	|| bash "$IEC_ROOT/scripts/optional/build_sqlite3.sh"
OPENSSL_DIR="${OPENSSL_DIR:-$IEC_OPENSSL_DIR}"
[ -f "$OPENSSL_DIR/lib/libssl.a" ] || bash "$IEC_ROOT/scripts/optional/build_openssl.sh"
bash "$IEC_ROOT/scripts/optional/build_libxslt.sh"
# Let the dependency recipe check the installed libjpeg-turbo version too.
bash "$IEC_ROOT/scripts/optional/build_pillow_deps.sh"

FFI_LIB_DIR="$IEC_DEPS_LIB"
FFI_INC_DIR="$IEC_DEPS_INC"
ensure_libffi() {
	[ -f "$FFI_LIB_DIR/libffi.a" ] && return 0

	# Reuse the static libffi the parent tree already built, if present.
	local parent_ext="$PARENT/build/sysroot-ext-$NATIVE_ARCH/usr/lib/$TARGET"
	local parent_inc="$PARENT/build/sysroot-ext-$NATIVE_ARCH/usr/include"
	if [ -f "$parent_ext/libffi.a" ]; then
		mkdir -p "$FFI_LIB_DIR" "$FFI_INC_DIR"
		cp -f "$parent_ext/libffi.a" "$FFI_LIB_DIR/"
		cp -f "$parent_inc/ffi.h" "$parent_inc/ffitarget.h" "$FFI_INC_DIR/" 2>/dev/null || true
		return 0
	fi

	local src="${IEC_LIBFFI_SRC:-$PARENT/thirdparty/libffi}"
	[ -f "$src/configure" ] || src="$IEC_THIRDPARTY/libffi"
	if [ ! -f "$src/configure" ]; then
		# 固定到审查基线时的 libffi master commit。
		iec_clone_if_missing "$IEC_THIRDPARTY/libffi" "https://github.com/libffi/libffi.git" "" \
			"$(iec_sha_or IEC_LIBFFI_COMMIT de7afe7aa9e8ab7ac36429428a7222caae1e7988)"
		src="$IEC_THIRDPARTY/libffi"
		( cd "$src" && ./autogen.sh >/dev/null 2>&1 ) \
			|| iec_err "libffi autogen.sh failed"
	fi
	[ -f "$src/configure" ] || iec_err "libffi source not found: $src"

	local bld="$BUILD/libffi"
	rm -rf "$bld"
	mkdir -p "$bld" "$FFI_LIB_DIR" "$FFI_INC_DIR"
	( cd "$bld" && \
		"$src/configure" --host="$AT_HOST" --build=x86_64-pc-linux-gnu \
			--prefix="$IEC_DEPS_DIR/usr" --libdir="$FFI_LIB_DIR" \
			--includedir="$FFI_INC_DIR" --enable-static --disable-shared \
			CC="$CC_TARGET" AR="$AR" RANLIB="$RANLIB" CFLAGS="-O2 -fPIC" \
			> configure.log 2>&1 ) \
		|| iec_err "libffi configure failed"
	make -C "$bld" -j"$JOBS" MAKEINFO=true > "$BUILD/libffi-make.log" 2>&1 \
		|| iec_err "libffi make failed"
	make -C "$bld" install MAKEINFO=true > "$BUILD/libffi-install.log" 2>&1 \
		|| iec_err "libffi install failed"
}
if ! ensure_libffi; then
	iec_err "libffi is required: $FFI_LIB_DIR/libffi.a and $FFI_INC_DIR/ffi.h"
fi
[ -f "$FFI_LIB_DIR/libffi.a" ] && [ -f "$FFI_INC_DIR/ffi.h" ] \
	|| iec_err "libffi is incomplete: $FFI_LIB_DIR/libffi.a / $FFI_INC_DIR/ffi.h"

fi  # CI selection
[ -f "$NC_SRC/configure" ] || iec_err "ncurses source not found: $NC_SRC"

# ── 2. ncurses and readline (static) ──────────────────────────────────────
if [ ! -f "$PY_DEPS/lib/libncursesw.a" ]; then
	iec_log "build ncursesw -> $PY_DEPS"
	if [ ! -f "$NC_BUILD/config.status" ]; then
		mkdir -p "$NC_BUILD"
		( cd "$NC_BUILD" && PATH="/usr/bin:$PATH" CC="$CC_TARGET" AR="$AR" RANLIB="$RANLIB" \
			CFLAGS="-O2 -fPIC $IEC_PREFIX_MAP_FLAGS" CPPFLAGS="-P" "$NC_SRC/configure" \
			--host="$AT_HOST" --build=x86_64-pc-linux-gnu \
			--prefix="$PY_DEPS" --with-build-cc=/usr/bin/gcc \
			--with-default-terminfo-dir=/usr/share/terminfo \
			--with-terminfo-dirs=/usr/share/terminfo:/lib/terminfo:/etc/terminfo \
			--without-shared --with-normal --without-debug \
			--without-cxx --without-cxx-binding --without-ada \
			--without-manpages --without-progs --without-tests \
			--with-panel --with-menu --with-form --enable-widec \
			--enable-pc-files --with-pkg-config-libdir="$PY_DEPS/lib/pkgconfig" \
			--with-fallbacks=xterm-256color --with-tic-path="$TIC_BIN" --with-infocmp-path="$INFO_CMP" --disable-stripping \
			> configure.log 2>&1 ) || iec_err "ncurses configure failed"
	fi
	PATH="/usr/bin:$PATH" make -C "$NC_BUILD" -j"$JOBS" > "$BUILD/ncurses-make.log" 2>&1 \
		|| iec_err "ncurses make failed"
	# 编译期默认数据库用设备标准路径 /usr/share/terminfo；仅安装时写回构建暂存目录。
	make -C "$NC_BUILD" install ticdir="$PY_DEPS/share/terminfo" > "$BUILD/ncurses-install.log" 2>&1 \
		|| iec_err "ncurses install failed"
	ln -sf ncursesw "$PY_DEPS/include/ncurses" 2>/dev/null || true
	for h in curses.h ncurses.h term.h termcap.h unctrl.h; do
		[ -f "$PY_DEPS/include/ncursesw/$h" ] && \
			ln -sf "ncursesw/$h" "$PY_DEPS/include/$h" || true
	done
fi
[ -f "$PY_DEPS/lib/libncursesw.a" ] || iec_err "missing $PY_DEPS/lib/libncursesw.a"
if [[ ${1:-} == --ncurses-only ]]; then exit 0; fi  # CI selection

if [ ! -f "$PY_DEPS/lib/libreadline.a" ]; then
	iec_log "build readline $RL_VER -> $PY_DEPS"
	if [ "$RL_SHA256" = "UNPINNED" ]; then
		iec_unpinned "readline $RL_VER" "docs/SOURCES.md"
	fi
	fetch "$BUILD/readline-$RL_VER.tar.gz" "${RL_URLS[@]}"
	if [ "$RL_SHA256" != "UNPINNED" ]; then
		iec_verify_sha256 "$BUILD/readline-$RL_VER.tar.gz" "$RL_SHA256" "readline $RL_VER"
	fi
	rm -rf "$RL_SRC" "$RL_BUILD"
	mkdir -p "$RL_SRC" "$RL_BUILD"
	tar -xzf "$BUILD/readline-$RL_VER.tar.gz" -C "$RL_SRC" --strip-components=1
	( cd "$RL_BUILD" && PATH="/usr/bin:$PATH" "$RL_SRC/configure" \
		--host="$AT_HOST" --build=x86_64-pc-linux-gnu --prefix="$PY_DEPS" \
		--disable-shared --enable-static --with-curses \
		CC="$CC_TARGET" AR="$AR" RANLIB="$RANLIB" \
		CFLAGS="-O2 -fPIC $IEC_PREFIX_MAP_FLAGS -I$PY_DEPS/include" LDFLAGS="-L$PY_DEPS/lib" \
		bash_cv_wcwidth_broken=no bash_cv_func_sigsetjmp=present \
		> configure.log 2>&1 ) || iec_err "readline configure failed"
	make -C "$RL_BUILD" -j1 > "$BUILD/readline-make.log" 2>&1 || true
	make -C "$RL_BUILD" -j"$JOBS" >> "$BUILD/readline-make.log" 2>&1 \
		|| iec_err "readline make failed"
	make -C "$RL_BUILD" install > "$BUILD/readline-install.log" 2>&1 \
		|| iec_err "readline install failed"
fi
[ -f "$PY_DEPS/lib/libreadline.a" ] || iec_err "missing $PY_DEPS/lib/libreadline.a"

# ── 3. CPython source, configure, build ───────────────────────────────────
if [ ! -f "$PY_SRC/configure" ]; then
	iec_log "extract CPython $PY_VER"
	iec_fetch_verified "$PY_URL" "$PY_TARBALL" "$PY_SHA256" "CPython $PY_VER"
	mkdir -p "$SOURCE_CACHE"
	tar -xJf "$PY_TARBALL" -C "$SOURCE_CACHE"
fi

# Apply the runtime portions of upstream security backports in order. Keep
# the source cache pristine and invalidate the patched copy when pins change.
PATCH_LOCK="$IEC_ROOT/scripts/optional/python-ohos/cpython-security.lock"
PATCH_ID=$(sha256sum "$PATCH_LOCK" | cut -d' ' -f1)
PATCHED_SRC="$BUILD/Python-$PY_VER-$PATCH_ID"
if [ ! -f "$PATCHED_SRC/.security-applied" ]; then
	[ "$PY_VER" = 3.12.16 ] || iec_err "review CPython security patches for $PY_VER"
	tmp_src=$(mktemp -d "$BUILD/cpython-patch.XXXXXX")
	cp -a "$PY_SRC/." "$tmp_src/"
	while read -r commit digest; do
		diff_file="$SOURCE_CACHE/cpython-$commit.diff"
		iec_fetch_verified "https://github.com/python/cpython/commit/$commit.diff" \
			"$diff_file" "$digest" "CPython $commit"
		GIT_CEILING_DIRECTORIES="$BUILD" git -C "$tmp_src" apply \
			--exclude='Lib/test/*' --include='Lib/*' --include='Modules/*' --include='Python/*' \
			"$diff_file" || iec_err "CPython security patch failed: $commit"
	done < "$PATCH_LOCK"
	touch "$tmp_src/.security-applied"
	mv "$tmp_src" "$PATCHED_SRC"
fi
PY_SRC="$PATCHED_SRC"
BLD="$BUILD/cpython-build-$PY_VER-$PATCH_ID"
mkdir -p "$BLD"
# A reused build tree was configured with its own --prefix. make install will
# write there, so use that value when copying the stdlib out of DESTDIR.
if [ -f "$BLD/Makefile" ]; then
	configured_prefix="$(sed -n 's/^prefix[[:space:]]*=[[:space:]]*//p' "$BLD/Makefile" | head -1)"
	[ -n "$configured_prefix" ] && PREFIX="$configured_prefix"
fi
PY_CFLAGS="-fPIC -D__MUSL__=1 -O2 $IEC_PREFIX_MAP_FLAGS -Wno-unknown-warning-option \
-Wno-unused-result -Wno-deprecated-declarations -Wno-sign-compare \
-Wno-int-conversion -Wno-incompatible-pointer-types -Wno-unreachable-code \
-Wno-implicit-function-declaration -Wno-error=implicit-function-declaration"
PY_CPPFLAGS="-I$PY_DEPS/include -I$PY_DEPS/include/ncursesw -I$IEC_DEPS_INC -I$FFI_INC_DIR"
PY_LDFLAGS="-L$PY_DEPS/lib -L$IEC_DEPS_LIB -L$FFI_LIB_DIR"

CC_WRAP="$BUILD/cc-wrap.sh"
cat > "$CC_WRAP" <<EOF
#!/bin/sh
for a in "\$@"; do
    [ "\$a" = "--print-multiarch" ] && { echo aarch64-linux-gnu; exit 0; }
done
exec $CC_TARGET "\$@"
EOF
chmod +x "$CC_WRAP"

if [ -n "${PY_RECONFIGURE:-}" ]; then
	iec_log "PY_RECONFIGURE=1: recreating $BLD"
	rm -rf "$BLD" "$BUILD/config.c.orig"
	mkdir -p "$BLD"
fi

if [ ! -f "$BLD/Makefile" ]; then
	iec_log "configure CPython (static modules)"
	( cd "$BLD" && \
		PATH="/usr/bin:$PATH" \
		PKG_CONFIG_LIBDIR="$PY_DEPS/lib/pkgconfig:$IEC_DEPS_LIB/pkgconfig:$IEC_DEPS_DIR/usr/lib/pkgconfig" \
		PKG_CONFIG_PATH="" \
		PY_UNSUPPORTED_OPENSSL_BUILD=static \
		LIBS="-lbz2" \
		"$PY_SRC/configure" \
		MODULE_BUILDTYPE=static \
		--host="$AT_HOST" --build=x86_64-pc-linux-gnu --prefix="$PREFIX" \
		--with-build-python="$HOST_PY" \
		--disable-ipv6 --without-ensurepip --disable-test-modules \
		--with-system-ffi --with-readline \
		--with-openssl="$OPENSSL_DIR" \
		ac_cv_file__dev_ptmx=no ac_cv_file__dev_ptc=no \
		ac_cv_header_linux_qrtr_h=no \
		ac_cv_header_libintl_h=no \
		CC="$CC_WRAP" CXX="$CXX_TARGET" AR="$AR" RANLIB="$RANLIB" \
		CFLAGS="$PY_CFLAGS" CPPFLAGS="$PY_CPPFLAGS" LDFLAGS="$PY_LDFLAGS" \
		LIBFFI_CFLAGS="-I$FFI_INC_DIR" \
		LIBFFI_LIBS="-L$FFI_LIB_DIR -lffi" \
		LIBSQLITE3_CFLAGS="-I$IEC_DEPS_INC" \
		LIBSQLITE3_LIBS="-L$IEC_DEPS_LIB -lsqlite3" \
		LIBREADLINE_CFLAGS="-I$PY_DEPS/include" \
		LIBREADLINE_LIBS="-L$PY_DEPS/lib -lreadline -lncursesw" \
		CURSES_CFLAGS="-I$PY_DEPS/include -I$PY_DEPS/include/ncursesw" \
		CURSES_LIBS="-L$PY_DEPS/lib -lncursesw" \
		> configure.log 2>&1 ) || {
			tail -30 "$BLD/config.log" >&2 || true
			iec_err "CPython configure failed"
		}
	iec_log "static module count: $(grep -c '^[a-zA-Z_]' "$BLD/Modules/Setup.stdlib" 2>/dev/null || echo '?')"
	for m in readline _curses _ctypes pyexpat zlib _bz2 _lzma _sqlite3 _decimal _ssl _hashlib; do
		if grep -qE "^$m " "$BLD/Modules/Setup.stdlib"; then
			iec_log "  $m"
		else
			iec_log "  warning: $m was not detected"
		fi
	done
fi

# CPython 把 configure 时的 VPATH 绝对路径写成 Modules/getpath.o 的字符串常量。
# 改成从构建目录出发的相对路径；abs_srcdir 等其他 Makefile 变量仍可用于构建。
if [ -f "$BLD/Makefile" ]; then
	"$HOST_PY" - "$BLD/Makefile" "$PY_SRC" "$BLD" <<'PY'
import os
import re
import sys
from pathlib import Path

makefile, src, build = sys.argv[1:]
path = Path(makefile)
text = path.read_text()
relative_src = os.path.relpath(os.path.abspath(src), os.path.abspath(build))
updated, count = re.subn(r"^VPATH\s*=.*$", "VPATH=\t\t" + relative_src, text, count=1, flags=re.M)
if count != 1:
    raise SystemExit("cannot locate VPATH in " + makefile)
if updated != text:
    path.write_text(updated)
PY
fi

# _bz2 is a tested runtime requirement (`import bz2`); a configure/build that drops
# it must not produce a package we then ship. See docs/BINARY-FIX-REMAINING.md.
grep -qE '^_bz2 ' "$BLD/Modules/Setup.stdlib" \
	|| iec_err "_bz2 was not detected; check $IEC_DEPS_INC/bzlib.h and $IEC_DEPS_LIB/libbz2.a"
grep -qE '^_lzma ' "$BLD/Modules/Setup.stdlib" \
	|| iec_err "_lzma was not detected; check liblzma and rerun with PY_RECONFIGURE=1"
grep -qE '^_sqlite3 ' "$BLD/Modules/Setup.stdlib" \
	|| iec_err "_sqlite3 was not detected; check $IEC_DEPS_INC/sqlite3.h and $IEC_DEPS_LIB/libsqlite3.a"

grep -q '^\*static\*' "$BLD/Modules/Setup.stdlib" \
	|| iec_err "Setup.stdlib is not *static*; rerun with PY_RECONFIGURE=1"
iec_log "build CPython"
make -C "$BLD" -j1 Makefile > "$BUILD/py-makefile.log" 2>&1 || true
make -C "$BLD" -j"$JOBS" > "$BUILD/py-make.log" 2>&1 \
	|| { tail -30 "$BUILD/py-make.log" >&2; iec_err "CPython make failed"; }
# Force the link line to reappear in the log; step 4 parses it.
# On macOS the case-insensitive filesystem makes a bare "python" output
# collide with the Python/ object directory; CPython then names the binary
# python.exe. Pick whichever the build produced.
if [ -f "$BLD/python" ] && [ ! -d "$BLD/python" ]; then
	rm -f "$BLD/python"
elif [ -f "$BLD/python.exe" ]; then
	rm -f "$BLD/python.exe"
fi
if make -C "$BLD" -n python.exe >/dev/null 2>&1; then
	PY_TARGET=python.exe
else
	PY_TARGET=python
fi
make -C "$BLD" -j"$JOBS" "$PY_TARGET" >> "$BUILD/py-make.log" 2>&1 \
	|| iec_err "CPython re-link failed"
if [ -x "$BLD/python" ] && [ ! -d "$BLD/python" ]; then
	PY_EXE="$BLD/python"
elif [ -x "$BLD/python.exe" ]; then
	PY_EXE="$BLD/python.exe"
else
	iec_err "missing $BLD/python or $BLD/python.exe"
fi

# ── 4. assemble libpython.so ──────────────────────────────────────────────
iec_log "assemble $OUT"
LINK_CMD="$(awk '
    { while (sub(/\\$/, "")) { if ((getline nxt) > 0) $0 = $0 " " nxt; else break }
      if ($0 ~ /-o (\.\/)?python(\.exe)?( |$)/) last = $0 }
    END { print last }' "$BUILD/py-make.log")"
[ -n "$LINK_CMD" ] || iec_err "no python link command in $BUILD/py-make.log"
case "$LINK_CMD" in
	*"-o python"*|*"-o ./python"*|*"-o python.exe"*) ;;
	*) iec_err "link command does not use -o python" ;;
esac
LINK_CMD="$(printf '%s' "$LINK_CMD" | sed -E "s#-o (\./)?python(\.exe)?#-shared -o \"$OUT\"#")"

SHIM_CFLAGS=(-O2 -fPIC -ffile-prefix-map="$IEC_ROOT=." -DINT_WARP -D_GNU_SOURCE
	-I "$IEC_ROOT" -I "$IEC_ROOT/common")
$CC_TARGET "${SHIM_CFLAGS[@]}" -DIEC_TTY_READ -c "$IEC_ROOT/tty/shim.c" -o "$BUILD/iec_tty_shim.o"
$CC_TARGET "${SHIM_CFLAGS[@]}" -DIEC_SHIM_MERGED_OPEN \
	-c "$IEC_ROOT/fs/shim.c" -o "$BUILD/iec_fs_shim.o"
$CC_TARGET "${SHIM_CFLAGS[@]}" -DIEC_KILL_STANDIN -c "$IEC_ROOT/exec/shim.c" -o "$BUILD/iec_exec_shim.o"
$CC_TARGET "${SHIM_CFLAGS[@]}" -c "$IEC_ROOT/common/rpc.c" -o "$BUILD/iec_rpc.o"
$CC_TARGET "${SHIM_CFLAGS[@]}" -c "$IEC_ROOT/common/sock_client.c" -o "$BUILD/iec_sock_client.o"
$CC_TARGET "${SHIM_CFLAGS[@]}" -c "$IEC_ROOT/compat/exit_wrap.c" -o "$BUILD/iec_exit_wrap.o"
$CC_TARGET "${SHIM_CFLAGS[@]}" -c "$IEC_ROOT/scripts/optional/python-ohos/iec_pip_entry.c" \
	-o "$BUILD/iec_pip_entry.o"

LOADER_CXXFLAGS=(-O2 -fPIC -ffile-prefix-map="$IEC_ROOT=." -fno-exceptions -fno-rtti -fno-threadsafe-statics
	-I "$IEC_ROOT" -I "$IEC_ROOT/loader")
$CXX_TARGET "${LOADER_CXXFLAGS[@]}" -c "$IEC_ROOT/loader/elf_dl.cpp" -o "$BUILD/iec_elf_dl.o"
$CXX_TARGET "${LOADER_CXXFLAGS[@]}" -c "$IEC_ROOT/loader/loader.cpp" -o "$BUILD/iec_loader.o"
$CC_TARGET -c "$IEC_ROOT/loader/guest_switch_aarch64.S" -o "$BUILD/iec_guest_switch.o"
$CC_TARGET -c "$IEC_ROOT/loader/tlsdesc.S" -o "$BUILD/iec_tlsdesc.o"
$CC_TARGET -O2 -fPIC -I "$IEC_ROOT/loader" -I "$IEC_ROOT" \
	-c "$IEC_ROOT/loader/wrap.c" -o "$BUILD/iec_dlopen_wrap.o"

WRAPS=(symlink symlinkat readlink readlinkat lstat stat fstatat fstat
	chmod fchmod fchmodat
	open openat unlink unlinkat rename renameat access faccessat realpath
	link linkat opendir readdir scandir fopen freopen utimensat syscall
	close dup dup2 dup3 fcntl ioctl isatty ttyname ttyname_r
	tcgetattr tcsetattr tcgetpgrp tcsetpgrp getpt grantpt unlockpt ptsname
	openpty login_tty forkpty
	execve execv execvp execvpe execl execlp execle kill
	exit read __read_chk)
WRAP_FLAGS=()
for name in "${WRAPS[@]}"; do
	WRAP_FLAGS+=("-Wl,--wrap=$name")
done

# ── 4.5 static lxml extensions ────────────────────────────────────────────
LXML_TAR="$SOURCE_CACHE/lxml-$LXML_VER.tar.gz"
LXML_SRC="$SOURCE_CACHE/lxml-$LXML_VER"
if [ ! -f "$LXML_SRC/src/lxml/etree.c" ]; then
	iec_fetch_verified "$LXML_URL" "$LXML_TAR" "$LXML_SHA256" "lxml $LXML_VER"
	rm -rf "$LXML_SRC"
	mkdir -p "$LXML_SRC"
	tar -xzf "$LXML_TAR" -C "$LXML_SRC" --strip-components=1
fi
[ -f "$LXML_SRC/src/lxml/etree.c" ] || iec_err "lxml etree.c not found in $LXML_SRC"

LXML_CFLAGS=($PY_CFLAGS -I"$PY_SRC/Include" -I"$BLD"
	-I"$LXML_SRC/src" -I"$LXML_SRC/src/lxml" -I"$LXML_SRC/src/lxml/includes"
	-I"$IEC_DEPS_INC/libxml2" -I"$IEC_DEPS_INC")
LXML_OBJS=()
LXML_MODS=(etree _elementpath builder objectify sax)
for mod in "${LXML_MODS[@]}"; do
	iec_log "compile lxml.$mod"
	$CC_TARGET "${LXML_CFLAGS[@]}" -c "$LXML_SRC/src/lxml/$mod.c" -o "$BUILD/lxml_$mod.o"
	LXML_OBJS+=("$BUILD/lxml_$mod.o")
done

# ── 4.6 static Pillow extensions ──────────────────────────────────────────
PILLOW_TAR="$SOURCE_CACHE/pillow-$PILLOW_VER.tar.gz"
PILLOW_SRC="$SOURCE_CACHE/pillow-$PILLOW_VER"
if [ ! -f "$PILLOW_SRC/src/_imaging.c" ]; then
	iec_fetch_verified "$PILLOW_URL" "$PILLOW_TAR" "$PILLOW_SHA256" "pillow $PILLOW_VER"
	rm -rf "$PILLOW_SRC"
	mkdir -p "$PILLOW_SRC"
	tar -xzf "$PILLOW_TAR" -C "$PILLOW_SRC" --strip-components=1
fi
[ -f "$PILLOW_SRC/src/_imaging.c" ] || iec_err "pillow _imaging.c not found in $PILLOW_SRC"

PIL_CFLAGS=($PY_CFLAGS -I"$PY_SRC/Include" -I"$BLD"
	-I"$PILLOW_SRC/src" -I"$PILLOW_SRC/src/libImaging"
	-I"$IEC_DEPS_INC" -I"$IEC_DEPS_INC/freetype2"
	-DHAVE_LIBJPEG -DHAVE_LIBZ -DPILLOW_VERSION="\"$PILLOW_VER\"")
PIL_OBJS=()
PIL_IMAGING_SRCS=(_imaging decode encode map display outline path
	libImaging/Access libImaging/AlphaComposite libImaging/Arrow libImaging/Resample
	libImaging/Reduce libImaging/Bands libImaging/BcnDecode libImaging/BcnEncode
	libImaging/BitDecode libImaging/Blend libImaging/Chops libImaging/ColorLUT
	libImaging/Convert libImaging/ConvertYCbCr libImaging/Copy libImaging/Crop
	libImaging/Dib libImaging/Draw libImaging/Effects libImaging/EpsEncode
	libImaging/Fill libImaging/Filter libImaging/FliDecode libImaging/Geometry
	libImaging/GetBBox libImaging/GifDecode libImaging/GifEncode libImaging/HexDecode
	libImaging/Histo libImaging/JpegDecode libImaging/JpegEncode libImaging/Matrix
	libImaging/Mode libImaging/ModeFilter libImaging/Negative libImaging/Offset
	libImaging/Pack libImaging/PackDecode libImaging/Palette libImaging/Paste
	libImaging/Quant libImaging/QuantOctree libImaging/QuantHash libImaging/QuantHeap
	libImaging/PcdDecode libImaging/PcxDecode libImaging/PcxEncode libImaging/Point
	libImaging/RankFilter libImaging/RawDecode libImaging/RawEncode libImaging/Storage
	libImaging/SgiRleDecode libImaging/SunRleDecode libImaging/TgaRleDecode
	libImaging/TgaRleEncode libImaging/Unpack libImaging/UnpackYCC
	libImaging/UnsharpMask libImaging/XbmDecode libImaging/XbmEncode
	libImaging/ZipDecode libImaging/ZipEncode libImaging/TiffDecode
	libImaging/Jpeg2KDecode libImaging/Jpeg2KEncode libImaging/BoxBlur
	libImaging/QuantPngQuant libImaging/codec_fd)
iec_log "compile PIL._imaging"
for src in "${PIL_IMAGING_SRCS[@]}"; do
	obj="$BUILD/pil_${src//\//_}.o"
	$CC_TARGET "${PIL_CFLAGS[@]}" -c "$PILLOW_SRC/src/$src.c" -o "$obj"
	PIL_OBJS+=("$obj")
done
PIL_SINGLE_MODS=(_imagingft _imagingmath _imagingmorph _webp)
for mod in "${PIL_SINGLE_MODS[@]}"; do
	iec_log "compile PIL.$mod"
	EXTRA_PIL_FLAGS=()
	if [ "$mod" = "_webp" ]; then
		EXTRA_PIL_FLAGS+=(-DImagingSectionEnter=PillowWebp_ImagingSectionEnter -DImagingSectionLeave=PillowWebp_ImagingSectionLeave)
	fi
	$CC_TARGET "${PIL_CFLAGS[@]}" "${EXTRA_PIL_FLAGS[@]}" -c "$PILLOW_SRC/src/$mod.c" -o "$BUILD/pil_$mod.o"
	PIL_OBJS+=("$BUILD/pil_$mod.o")
done

# ── 4.7 additional native packages and their Python bindings ────────────────
source "$IEC_ROOT/scripts/optional/python-ohos/extensions.sh"
build_python_extensions
BUILTINS=("${LXML_MODS[@]/#/lxml.}" PIL._imaging "${PIL_SINGLE_MODS[@]/#/PIL.}" "${PY_EXT_MODULES[@]}")

"$HOST_PY" - "$BLD/Modules/config.c" "$BUILD/config.c.orig" "${BUILTINS[@]}" <<'PY'
from pathlib import Path
import shutil
import sys

p = Path(sys.argv[1])
orig = Path(sys.argv[2])
cur = p.read_text()
if '"lxml.etree"' not in cur:
    shutil.copy2(p, orig)
text = orig.read_text()
for req in ("_bz2", "_sqlite3"):
    assert f'{{"{req}", PyInit_{req}}}' in text, f"missing {req} in _PyImport_Inittab ({p})"
modules = {name: "PyInit_" + name.rsplit(".", 1)[-1] for name in sys.argv[3:]}
decls = "\n".join(f"extern PyObject* {symbol}(void);" for symbol in modules.values())
entries = "\n".join(f'    {{"{name}", {symbol}}},' for name, symbol in modules.items())
anchor = "struct _inittab _PyImport_Inittab[] = {"
assert anchor in text, f"missing {anchor} in {p}"
text = text.replace(anchor, decls + "\n\n" + anchor, 1)
end_anchor = "    {0, 0}"
assert end_anchor in text, f"missing {end_anchor} in {p}"
text = text.replace(end_anchor, entries + "\n" + end_anchor, 1)
p.write_text(text)
PY
make -C "$BLD" Modules/config.o > "$BUILD/py-config-o.log" 2>&1 \
	|| { tail -20 "$BUILD/py-config-o.log" >&2; iec_err "Modules/config.o rebuild failed"; }

( cd "$BLD" && eval "$LINK_CMD \
	\"$BUILD/iec_tty_shim.o\" \"$BUILD/iec_fs_shim.o\" \
	\"$BUILD/iec_exec_shim.o\" \"$BUILD/iec_rpc.o\" \"$BUILD/iec_sock_client.o\" \
	\"$BUILD/iec_exit_wrap.o\" \"$BUILD/iec_pip_entry.o\" \
	\"$BUILD/iec_elf_dl.o\" \"$BUILD/iec_loader.o\" \
	\"$BUILD/iec_guest_switch.o\" \"$BUILD/iec_tlsdesc.o\" \"$BUILD/iec_dlopen_wrap.o\" \
	${LXML_OBJS[*]} ${PIL_OBJS[*]} ${PY_EXT_OBJS[*]} \
	-L\"$IEC_DEPS_LIB\" -lxslt -lexslt -lxml2 -Wl,--exclude-libs,libxml2.a \
	-L\"$OHOS_SDK/native/llvm/lib/$TARGET\" -lc++_shared -lunwind \
	--ld-path=/usr/bin/ld.lld-22 -Wl,--gc-sections \
	-lfreetype -lwebpmux -lwebpdemux -lwebp -lsharpyuv -ljpeg -lz -lm \
	-Wl,-soname,libpython.so -Wl,-Bsymbolic-functions -Wl,-z,now \
	-Wl,--wrap=dlopen -Wl,--wrap=dlsym -Wl,--wrap=dlclose \
	${WRAP_FLAGS[*]}" ) || iec_err "libpython.so link failed"

cp -f "$BUILD/config.c.orig" "$BLD/Modules/config.c"
rm -f "$BUILD/config.c.orig"
make -C "$BLD" Modules/config.o > "$BUILD/py-config-o-restore.log" 2>&1 \
	|| { tail -20 "$BUILD/py-config-o-restore.log" >&2; iec_err "Modules/config.o restore failed"; }
[ -f "$OUT" ] || iec_err "no output at $OUT"

"$NM" -D "$OUT" | grep -E ' (T|W) Py_BytesMain$' >/dev/null \
	|| iec_err "Py_BytesMain is not exported"
if "$NM" -D -u "$OUT" | grep -E ' U (__wrap_|__real_)[A-Za-z0-9_]+$' >/dev/null; then
	iec_err "unresolved __wrap_/__real_ symbols"
fi
"$READELF" -d "$OUT" | grep -E 'NEEDED|SONAME' >&2 || true
# The symbol table is build-time information; the shipped object only needs its
# dynamic symbols (dlopen/resolve of Py_BytesMain and the pip entry).
if [ -x "$STRIP" ]; then
	"$STRIP" --strip-unneeded "$OUT"
	iec_log "stripped $OUT"
fi

# ── 5. stdlib tar ──────────────────────────────────────────────────────────
iec_log "pack python-stdlib.tar"
rm -rf "$STAGE" "$RT_ROOT"
mkdir -p "$STAGE" "$RT_ROOT"
make -C "$BLD" install DESTDIR="$STAGE" > "$BUILD/py-install.log" 2>&1 \
	|| iec_err "make install failed"

SLIB="$STAGE$PREFIX/lib/python$PY_SERIES"
[ -f "$SLIB/os.py" ] || iec_err "install tree has no os.py: $SLIB"
PIP_VER="${PIP_VER:-26.3.1}"
SETUPTOOLS_VER=$(sed -n 's/\r$//;s/^setuptools==//p' "$IEC_ROOT/scripts/optional/python-ohos/build-requirements.txt")
[[ "$SETUPTOOLS_VER" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || iec_err "missing or invalid setuptools pin"
WHEEL_VER="${WHEEL_VER:-0.48.0}"
mkdir -p "$RT_ROOT/python/lib"
cp -a "$SLIB" "$RT_ROOT/python/lib/"
# Keep the pure Python binding visible inside venv as well. WAMR itself is
# already in the ARM64 command library, never in the stdlib archive.
if [ "$NATIVE_ARCH" = arm64-v8a ]; then
	grep -qE '^_ctypes ' "$BLD/Modules/Setup.stdlib" || iec_err "pocket_wasm requires static _ctypes"
	install -m 0644 "$IEC_ROOT/../wasm/python/pocket_wasm.py" "$RT_ROOT/python/lib/python$PY_SERIES/"
fi
# sysconfigdata 保存的是构建时的配置字符串，含 SDK/构建目录的绝对路径。
# 应用不运行构建期编译器；替换为与 -ffile-prefix-map 一致的占位目录。
shopt -s nullglob
sysconfig_files=("$RT_ROOT/python/lib/python$PY_SERIES"/_sysconfigdata*.py)
shopt -u nullglob
[ "${#sysconfig_files[@]}" -gt 0 ] || iec_err "installed stdlib has no _sysconfigdata"
iec_sanitize_build_paths "${sysconfig_files[@]}"
# CPython's venv subprocess deliberately removes PYTHONHOME. With our stdlib
# rooted at <sysroot>/python/lib, a fresh venv then looks for the base stdlib at
# <sysroot>/lib/pythonX.Y and fails before ensurepip can run. Mirror the stdlib
# at that conventional location; the runtime fs shim resolves this packaged
# symlink transparently.
mkdir -p "$RT_ROOT/lib"
ln -sfn "../python/lib/python$PY_SERIES" "$RT_ROOT/lib/python$PY_SERIES"
# CPython is configured --without-ensurepip: `make install` cannot run the
# cross-built interpreter, so ensurepip must not be invoked at build time. The
# module itself is still installed, and the loop below makes sure its
# `_bundled` pip wheel exists, so on-device `python3 -m venv` can bootstrap pip
# offline. Without that wheel venv reports "No module named ensurepip".
( cd "$RT_ROOT/python/lib/python$PY_SERIES" && \
	rm -rf test idlelib tkinter lib2to3/tests config-* ) || true
# venv's CLI decides the strategy, not EnvBuilder's default: on POSIX `python -m
# venv` passes symlinks=True. A symlink to a #IECSOv2 text launcher cannot be
# executed by the kernel, so both defaults are forced to copying here.
VENV_INIT="$RT_ROOT/python/lib/python$PY_SERIES/venv/__init__.py"
[ -f "$VENV_INIT" ] || iec_err "venv package is missing from the stdlib"
"$HOST_PY" - "$VENV_INIT" <<'PY'
from pathlib import Path
import re
import sys

path = Path(sys.argv[1])
text = path.read_text()
changed = False

# EnvBuilder's own default.
pattern = r"(\bsymlinks\s*=\s*)(?:os\.name\s*==\s*['\"]nt['\"]|True|False)"
updated, count = re.subn(pattern, r"\1False", text, count=1)
if count:
    text = updated
    changed = True

# main()'s --symlinks default on POSIX. Replaced as a whole block rather than by
# regex: both lines have to go, and the result must still define use_symlinks.
CLI_BLOCK = """    if os.name == 'nt':
        use_symlinks = False
    else:
        use_symlinks = True"""
if CLI_BLOCK in text:
    text = text.replace(CLI_BLOCK, "    use_symlinks = False")
    changed = True

if not changed and not re.search(r"\buse_symlinks = False\b", text):
    raise SystemExit("cannot locate venv symlink defaults to patch")
path.write_text(text)
PY
# macOS checkouts/tarballs carry AppleDouble resource forks (`._venv`), which show
# up as bogus files in the installed venv. They are not part of any Python tree.
find "$RT_ROOT" -name '._*' -type f -delete 2>/dev/null || true
[ -f "$RT_ROOT/python/lib/python$PY_SERIES/ensurepip/__init__.py" ] \
	|| iec_err "ensurepip is missing from the stdlib (py3 -m venv would fail)"
# New venvs must install the same pip as the base environment.
ENSUREPIP="$RT_ROOT/python/lib/python$PY_SERIES/ensurepip"
sed -i -E "s/^_PIP_VERSION = .*/_PIP_VERSION = \"$PIP_VER\"/" "$ENSUREPIP/__init__.py"
grep -Fxq "_PIP_VERSION = \"$PIP_VER\"" "$ENSUREPIP/__init__.py" || iec_err "unexpected ensurepip version definition"
mkdir -p "$ENSUREPIP/_bundled"
rm -f "$ENSUREPIP"/_bundled/pip-*.whl
iec_log "stage ensurepip wheel $PIP_VER"
mkdir -p "$BUILD/pip-download"
[ -n "${PIP_WHEEL:-}" ] || \
	"$HOST_PY" -m pip download --no-deps --only-binary=:all: \
		--dest "$BUILD/pip-download" "pip==$PIP_VER" \
		> "$BUILD/pip-wheel.log" 2>&1 \
		|| { tail -20 "$BUILD/pip-wheel.log" >&2; iec_err "ensurepip pip wheel download failed"; }
cp -f "${PIP_WHEEL:-$BUILD/pip-download/pip-$PIP_VER-py3-none-any.whl}" \
	"$ENSUREPIP/_bundled/pip-$PIP_VER-py3-none-any.whl" \
	|| iec_err "cannot stage the ensurepip wheel"
unzip -p "$ENSUREPIP/_bundled/pip-$PIP_VER-py3-none-any.whl" "pip-$PIP_VER.dist-info/METADATA" \
	| grep -Fx "Version: $PIP_VER" >/dev/null || iec_err "unexpected ensurepip wheel version"

DYN_OTHER="$(find "$RT_ROOT/python/lib/python$PY_SERIES/lib-dynload" \
	-name '*.so' 2>/dev/null | awk '/xxlimited/{next} {n++} END{print n+0}')"
[ "$DYN_OTHER" = "0" ] \
	|| iec_err "lib-dynload contains $DYN_OTHER non-xxlimited modules"
rm -rf "$RT_ROOT/python/lib/python$PY_SERIES/lib-dynload"
# Keep the empty exec_prefix landmark. In isolated mode (wasm-cc, wasm-c++)
# CPython ignores PYTHONHOME and probes lib/pythonX.Y/lib-dynload via the
# compatibility link above. Extensions themselves remain statically linked.
mkdir -m 0755 "$RT_ROOT/python/lib/python$PY_SERIES/lib-dynload"
mkdir -p "$RT_ROOT/python/lib/python$PY_SERIES/site-packages"

# Bundle pip, setuptools and wheel into site-packages so `python -m pip` works
# even before a venv is created. ensurepip (kept in the stdlib) is what makes
# `python3 -m venv` install pip into the new environment.
PIP_SITE="$RT_ROOT/python/lib/python$PY_SERIES/site-packages"
if [ ! -d "$PIP_SITE/pip" ]; then
	mkdir -p "$BUILD/pip-download"
	"$HOST_PY" -m pip download --no-deps --only-binary=:all: 		--dest "$BUILD/pip-download" 		"pip==$PIP_VER" "setuptools==$SETUPTOOLS_VER" "wheel==$WHEEL_VER" 		> "$BUILD/pip-download.log" 2>&1 		|| { tail -20 "$BUILD/pip-download.log" >&2; iec_err "pip wheel download failed"; }
	# Cached wheels from earlier builds must not leak into the runtime.
	for whl in "$BUILD/pip-download"/{pip-"$PIP_VER",setuptools-"$SETUPTOOLS_VER",wheel-"$WHEEL_VER"}-py3-none-any.whl; do
		unzip -q "$whl" -d "$PIP_SITE" || iec_err "failed to unpack $whl"
	done
fi
[ -d "$PIP_SITE/pip" ] || iec_err "pip is not present in site-packages"
# wheel 0.48 moved the legacy helpers into wheelfile. Keep its CLI and codecs.
if [ ! -f "$PIP_SITE/wheel/util.py" ]; then
	cp "$IEC_ROOT/scripts/optional/python-ohos/wheel_util.py" "$PIP_SITE/wheel/util.py"
fi
[ -f "$PIP_SITE/setuptools-$SETUPTOOLS_VER.dist-info/METADATA" ] || iec_err "incorrect setuptools in site-packages"

# Bundle lxml (pure-Python tree + static builtin shims), typing_extensions and python-docx.
iec_log "stage lxml $LXML_VER, typing_extensions $TYPING_EXT_VER, python-docx $DOCX_VER"
rm -rf "$PIP_SITE/lxml" "$PIP_SITE"/lxml-*.dist-info
mkdir -p "$PIP_SITE/lxml" "$PIP_SITE/lxml-$LXML_VER.dist-info"
( cd "$LXML_SRC/src/lxml" && find . -type f -name '*.py' -o -type f -name '*.xsl' -o -type f -name '*.rng' -o -type f -name '*.dtd' | \
	while IFS= read -r rel; do
		mkdir -p "$PIP_SITE/lxml/$(dirname "$rel")"
		cp -f "$rel" "$PIP_SITE/lxml/$rel"
	done )
cat > "$PIP_SITE/lxml-$LXML_VER.dist-info/METADATA" <<EOF
Metadata-Version: 2.1
Name: lxml
Version: $LXML_VER
EOF

TYPING_EXT_WHL="$SOURCE_CACHE/typing_extensions-$TYPING_EXT_VER-py3-none-any.whl"
DOCX_WHL="$SOURCE_CACHE/python_docx-$DOCX_VER-py3-none-any.whl"
iec_fetch_verified "$TYPING_EXT_URL" "$TYPING_EXT_WHL" "$TYPING_EXT_SHA256" "typing_extensions $TYPING_EXT_VER"
iec_fetch_verified "$DOCX_URL" "$DOCX_WHL" "$DOCX_SHA256" "python-docx $DOCX_VER"
unzip -qo "$TYPING_EXT_WHL" -d "$PIP_SITE" || iec_err "failed to unpack $TYPING_EXT_WHL"
unzip -qo "$DOCX_WHL" -d "$PIP_SITE" || iec_err "failed to unpack $DOCX_WHL"
[ -d "$PIP_SITE/docx" ] || iec_err "docx is not present in site-packages"

# Bundle Pillow (pure-Python PIL tree + static builtin shims) and pure-Python office/PDF packages.
iec_log "stage pillow $PILLOW_VER, openpyxl $OPENPYXL_VER, XlsxWriter $XLSXWRITER_VER, python-pptx $PPTX_VER, pypdf $PYPDF_VER"
rm -rf "$PIP_SITE/PIL" "$PIP_SITE"/pillow-*.dist-info
mkdir -p "$PIP_SITE/PIL" "$PIP_SITE/pillow-$PILLOW_VER.dist-info"
( cd "$PILLOW_SRC/src/PIL" && find . -type f -name '*.py' | \
	while IFS= read -r rel; do
		mkdir -p "$PIP_SITE/PIL/$(dirname "$rel")"
		cp -f "$rel" "$PIP_SITE/PIL/$rel"
	done )
cp -a "$PY_EXT_SITE/." "$PIP_SITE/"
# Top-level builtins import directly. Packages need a Python file to route
# dotted names through BuiltinImporter instead of the dynamic loader.
for mod in "${BUILTINS[@]}"; do
	[[ "$mod" == *.* ]] || continue
	cat > "$PIP_SITE/${mod//.//}.py" <<'PYSHIM'
import _imp
import importlib.machinery
import sys

_spec = importlib.machinery.ModuleSpec(__name__, importlib.machinery.BuiltinImporter)
_mod = _imp.create_builtin(_spec)
if _mod is None:
    raise ImportError(f"builtin module {__name__!r} not found")
_mod.__file__ = __file__
_mod.__package__ = __package__
sys.modules[__name__] = _mod
_imp.exec_builtin(_mod)
PYSHIM
done
cat > "$PIP_SITE/pillow-$PILLOW_VER.dist-info/METADATA" <<EOF
Metadata-Version: 2.1
Name: pillow
Version: $PILLOW_VER
EOF

ET_XMLFILE_WHL="$SOURCE_CACHE/et_xmlfile-$ET_XMLFILE_VER-py3-none-any.whl"
OPENPYXL_WHL="$SOURCE_CACHE/openpyxl-$OPENPYXL_VER-py2.py3-none-any.whl"
XLSXWRITER_WHL="$SOURCE_CACHE/xlsxwriter-$XLSXWRITER_VER-py3-none-any.whl"
PPTX_WHL="$SOURCE_CACHE/python_pptx-$PPTX_VER-py3-none-any.whl"
PYPDF_WHL="$SOURCE_CACHE/pypdf-$PYPDF_VER-py3-none-any.whl"
iec_fetch_verified "$ET_XMLFILE_URL" "$ET_XMLFILE_WHL" "$ET_XMLFILE_SHA256" "et_xmlfile $ET_XMLFILE_VER"
iec_fetch_verified "$OPENPYXL_URL" "$OPENPYXL_WHL" "$OPENPYXL_SHA256" "openpyxl $OPENPYXL_VER"
iec_fetch_verified "$XLSXWRITER_URL" "$XLSXWRITER_WHL" "$XLSXWRITER_SHA256" "XlsxWriter $XLSXWRITER_VER"
iec_fetch_verified "$PPTX_URL" "$PPTX_WHL" "$PPTX_SHA256" "python-pptx $PPTX_VER"
iec_fetch_verified "$PYPDF_URL" "$PYPDF_WHL" "$PYPDF_SHA256" "pypdf $PYPDF_VER"
for whl in "$ET_XMLFILE_WHL" "$OPENPYXL_WHL" "$XLSXWRITER_WHL" "$PPTX_WHL" "$PYPDF_WHL"; do
	unzip -qo "$whl" -d "$PIP_SITE" || iec_err "failed to unpack $whl"
done
[ -f "$PIP_SITE/xlsxwriter/__init__.py" ] && [ -d "$PIP_SITE/openpyxl" ] && [ -d "$PIP_SITE/pptx" ] && [ -d "$PIP_SITE/pypdf" ] \
	|| iec_err "xlsxwriter / openpyxl / pptx / pypdf missing in site-packages"

find "$RT_ROOT" -name '__pycache__' -type d -prune -exec rm -rf {} + 2>/dev/null || true
# `lib` carries the <sysroot>/lib/pythonX.Y compatibility link created above. It has
# to be in the archive or a venv (which removes PYTHONHOME) cannot find the stdlib.
[ -e "$RT_ROOT/lib/python$PY_SERIES" ] || iec_err "missing $RT_ROOT/lib/python$PY_SERIES"
tar --sort=name --mtime='2026-01-01 00:00:00' --owner=0 --group=0 --numeric-owner \
	-C "$RT_ROOT" -cf "$RTAR" python lib
[ -f "$RT_ROOT/python/lib/python$PY_SERIES/encodings/__init__.py" ] \
	|| iec_err "stdlib has no encodings package"

# ── 5.5 python-headers package ────────────────────────────────────────────
iec_log "pack python-headers"
HRT="$BUILD/pyheaders-rt"
rm -rf "$HRT"
mkdir -p "$HRT/python-headers"
cp -a "$PY_SRC/Include/." "$HRT/python-headers/"
cp -f "$BLD/pyconfig.h" "$HRT/python-headers/"
[ -f "$HRT/python-headers/Python.h" ] || iec_err "python-headers has no Python.h"
if command -v zstd >/dev/null 2>&1; then
	mkdir -p "$(dirname "$PYHDR_PKG")"
	tar --sort=name --mtime='2026-01-01 00:00:00' --owner=0 --group=0 --numeric-owner \
		-C "$HRT" -cf - python-headers \
		| zstd -q -f -19 -T"$JOBS" -o "$PYHDR_PKG"
else
	iec_log "warning: zstd not found; skipping $PYHDR_PKG"
fi

iec_log "done:"
iec_log "  $OUT ($(du -h "$OUT" | cut -f1))"
iec_log "  $RTAR ($(du -h "$RTAR" | cut -f1), $(tar -tf "$RTAR" | wc -l) entries)"
if [ -f "$PYHDR_PKG" ]; then
	iec_log "  $PYHDR_PKG"
fi
cat >&2 <<EOF

Launchers the application bootstrap should write:
  python, python3 -> libpython.so:Py_BytesMain
  pip             -> libpython.so:iec_pip_main

Runtime environment:
  PYTHONHOME=<sysroot>/python
  (configured prefix: $PREFIX)
EOF
