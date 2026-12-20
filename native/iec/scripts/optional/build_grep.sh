#!/bin/bash
# build_grep.sh — GNU grep 3.12 编成 IEC 命令 so（libgrepcmd.so）。
#
# 导出三个入口：
#   iec_grep_main  — GNU grep（含 BRE \|/\+/\?、ERE、固定串与 PCRE2 -P）
#   iec_egrep_main — 等价 grep -E（不走上游 shell wrapper）
#   iec_fgrep_main — 等价 grep -F
#
# 依赖 build_pcre2.sh 产出的静态 libpcre2-8.a，使 `grep -P` 同步可用。
#
# Output: platform/ohos/har/libs/arm64-v8a/libgrepcmd.so
set -euo pipefail

IEC_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
ENV_FILE="$IEC_ROOT/scripts/env.sh"
[ -f "$ENV_FILE" ] || ENV_FILE="$IEC_ROOT/scripts/env.sh.example"
# shellcheck disable=SC1090
source "$ENV_FILE"
# shellcheck disable=SC1091
source "$IEC_ROOT/scripts/lib/common.sh"

[ -x "$CLANG" ] || command -v "$CLANG" >/dev/null 2>&1 \
	|| iec_err "clang not found: $CLANG（检查 scripts/env.sh 的 OHOS_SDK）"
[ -d "$SYSROOT" ] || iec_err "OHOS sysroot not found: $SYSROOT（检查 scripts/env.sh 的 OHOS_SDK）"

VER="3.12"
TAR="$IEC_THIRDPARTY/grep-$VER.tar.xz"
SHA256="$(iec_sha_or IEC_GREP_SHA256 2649b27c0e90e632eadcd757be06c6e9a4f48d941de51e7c0f83ff76408a07b9)"
SRC="$IEC_THIRDPARTY/grep-$VER"
WORK="$IEC_ROOT/build/grep"
OUT_DIR="$IEC_ROOT/platform/ohos/har/libs/$NATIVE_ARCH"
SHIM_B="$IEC_ROOT/build/extra-cmds"
ENTRY_SRC="$IEC_ROOT/scripts/optional/grep_entry.c"
CC_TARGET="$CLANG --target=$TARGET --sysroot=$SYSROOT -fuse-ld=lld"

mkdir -p "$WORK" "$OUT_DIR"

# 确保静态 PCRE2 就绪，使 GNU grep 启用 -P（Perl 正则）。
if [ ! -f "$IEC_DEPS_LIB/libpcre2-8.a" ]; then
	bash "$IEC_ROOT/scripts/optional/build_pcre2.sh"
fi
[ -f "$IEC_DEPS_LIB/libpcre2-8.a" ] || iec_err "libpcre2-8.a not found"

iec_fetch_verified "https://ftp.gnu.org/gnu/grep/grep-$VER.tar.xz" "$TAR" "$SHA256" "GNU grep $VER"
[ -d "$SRC" ] || tar xJf "$TAR" -C "$IEC_THIRDPARTY"

# 1) configure & build lib/ + src/
cd "$SRC"
if [ ! -f Makefile ]; then
	iec_log "configure GNU grep $VER"
	./configure --host="$TARGET" --build=x86_64-pc-linux-gnu \
		--prefix=/usr --disable-nls --disable-rpath --enable-perl-regexp \
		CC="$CC_TARGET" \
		CFLAGS="-O2 -fPIC -ffile-prefix-map=$SRC=. -ffile-prefix-map=$IEC_ROOT=. -ffile-prefix-map=$HOME=/build -I$IEC_DEPS_INC -DPCRE2_STATIC" \
		LDFLAGS="-fuse-ld=lld -L$IEC_DEPS_LIB" \
		PCRE2_CFLAGS="-I$IEC_DEPS_INC -DPCRE2_STATIC" \
		PCRE2_LIBS="$IEC_DEPS_LIB/libpcre2-8.a" \
		> "$WORK/configure.log" 2>&1 \
		|| { tail -40 "$WORK/configure.log" >&2; iec_err "grep configure failed"; }
fi

iec_log "build GNU grep $VER"
make -j"$JOBS" -C lib > "$WORK/lib.log" 2>&1 \
	|| { tail -30 "$WORK/lib.log" >&2; iec_err "grep lib build failed"; }
make -j"$JOBS" -C src grep > "$WORK/src.log" 2>&1 \
	|| { tail -30 "$WORK/src.log" >&2; iec_err "grep src build failed"; }

# 2) 重命名入口并编译薄封装
[ -f "$SHIM_B/iec_fs_shim.o" ] || bash "$IEC_ROOT/scripts/build_extra_commands.sh"
"$CLANG_DIR/llvm-objcopy" --redefine-sym main=gnu_grep_main src/grep.o "$WORK/gnu_grep_main.o"
$CC_TARGET -O2 -fPIC -ffile-prefix-map="$IEC_ROOT=." -ffile-prefix-map="$HOME=/build" -c "$ENTRY_SRC" -o "$WORK/grep_entry.o"

# 3) 链接成 IEC 命令共享库
WRAPS=(symlink symlinkat readlink readlinkat lstat stat fstatat fstat
       chmod fchmod fchmodat
       open openat unlink unlinkat rename renameat access faccessat realpath
       link linkat opendir readdir scandir fopen freopen utimensat syscall
       close dup dup2 dup3 fcntl ioctl isatty ttyname ttyname_r
       tcgetattr tcsetattr tcgetpgrp tcsetpgrp getpt grantpt unlockpt ptsname
       openpty login_tty forkpty execve execv execvp execvpe execl execlp execle
       popen pclose system exit)
WF=()
for n in "${WRAPS[@]}"; do WF+=("-Wl,--wrap=$n"); done

mapfile -t OBJS < <(ls src/*.o | grep -v '/grep\.o$')
$CC_TARGET -shared -o "$OUT_DIR/libgrepcmd.so" \
	"$WORK/grep_entry.o" "$WORK/gnu_grep_main.o" "${OBJS[@]}" \
	lib/libgreputils.a "$IEC_DEPS_LIB/libpcre2-8.a" \
	"$SHIM_B"/iec_tty_shim.o "$SHIM_B"/iec_fs_shim.o "$SHIM_B"/iec_exec_shim.o \
	"$SHIM_B"/iec_rpc.o "$SHIM_B"/iec_sock_client.o "$SHIM_B"/exit_wrap.o \
	-Wl,-soname,libgrepcmd.so -Wl,-Bsymbolic-functions "${WF[@]}" -lpthread -ldl -lm

for sym in iec_grep_main iec_egrep_main iec_fgrep_main; do
	"$CLANG_DIR/llvm-nm" -D --defined-only "$OUT_DIR/libgrepcmd.so" \
		| grep " ${sym}\$" >/dev/null || iec_err "grep: entry $sym is not exported"
done
if "$CLANG_DIR/llvm-nm" -D -u "$OUT_DIR/libgrepcmd.so" | grep -E '__wrap_|__real_' >/dev/null; then
	iec_err "grep: unresolved __wrap_/__real_ symbols"
fi
"$CLANG_DIR/llvm-strip" --strip-unneeded "$OUT_DIR/libgrepcmd.so"
"$CLANG_DIR/llvm-readelf" -d "$OUT_DIR/libgrepcmd.so" | grep -E 'NEEDED|SONAME' >&2
iec_log "done: $OUT_DIR/libgrepcmd.so ($(du -h "$OUT_DIR/libgrepcmd.so" | cut -f1))"
