#!/bin/bash
# build_make.sh — GNU Make as an IEC command object.
#
# GNU Make is a C project that needs fork+exec for job execution. The IEC exec
# shim intercepts execve/execvp and routes them through the IEC exec service,
# so make can spawn child commands without execve'ing raw ELF files.
#
# Output: platform/ohos/har/libs/arm64-v8a/libmakecmd.so
set -euo pipefail

IEC_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
ENV_FILE="$IEC_ROOT/scripts/env.sh"
[ -f "$ENV_FILE" ] || ENV_FILE="$IEC_ROOT/scripts/env.sh.example"
# shellcheck disable=SC1090
source "$ENV_FILE"
# shellcheck disable=SC1091
source "$IEC_ROOT/scripts/lib/common.sh"

MAKE_VER="${MAKE_VER:-4.4.1}"
TAR="$IEC_THIRDPARTY/make-$MAKE_VER.tar.gz"
SHA256="$(iec_sha_or IEC_MAKE_SHA256 dd16fb1d67bfab79a72f5e8390735c49e3e8e70b4945a15ab1f81ddb78658fb3)"
BLD="$IEC_ROOT/build/make-build"
WORK="$IEC_ROOT/build/make"
# Build from the verified archive so a Windows checkout's line endings cannot
# alter configure or its auxiliary scripts.
SRC="$WORK/source"
OUT_DIR="$IEC_ROOT/platform/ohos/har/libs/arm64-v8a"
SHIM_B="$IEC_ROOT/build/extra-cmds"
CC_TARGET="$CLANG --target=$TARGET --sysroot=$SYSROOT -fuse-ld=lld"

mkdir -p "$WORK" "$OUT_DIR" "$IEC_THIRDPARTY"
iec_fetch_verified "https://ftp.gnu.org/gnu/make/make-$MAKE_VER.tar.gz" \
	"$TAR" "$SHA256" "make $MAKE_VER"
if [ ! -f "$SRC/configure" ]; then
	rm -rf "$SRC"
	mkdir -p "$SRC"
	tar xzf "$TAR" -C "$SRC" --strip-components=1
fi

if [ ! -f "$BLD/Makefile" ]; then
	rm -rf "$BLD"
	mkdir -p "$BLD"
	( cd "$BLD" && "$SRC/configure" \
		--host=aarch64-linux-gnu --build=x86_64-pc-linux-gnu \
		--disable-nls --disable-dependency-tracking \
		--without-guile \
		--program-prefix= \
		CC="$CLANG --target=$TARGET --sysroot=$SYSROOT" \
		CFLAGS="-O2 -fPIC -D__MUSL__ -DOHOS_NDK" \
		LDFLAGS="-fuse-ld=lld" \
		ac_cv_func_posix_spawnp=no ac_cv_func_vfork=no \
		ac_cv_func_fork=yes ac_cv_func_pipe=yes \
		ac_cv_func_waitpid=yes \
		> "$WORK/configure.log" 2>&1 ) \
		|| { tail -30 "$WORK/configure.log" >&2; iec_err "make configure failed"; }
fi

iec_log "build GNU Make $MAKE_VER"
make -C "$BLD" -j"$JOBS" > "$WORK/make.log" 2>&1 \
	|| { tail -30 "$WORK/make.log" >&2; iec_err "make build failed"; }

# Recompile main.c with default visibility: make's objects are normally compiled
# with -fvisibility=hidden.
$CC_TARGET -O2 -fPIC -DHAVE_CONFIG_H -I"$BLD" -I"$BLD/src" -I"$SRC" -I"$SRC/src" \
	-DLOCALEDIR='""' -DLIBDIR='""' \
	-Dmain=iec_make_main -fvisibility=default \
	-c "$SRC/src/main.c" -o "$WORK/make_main.o"

[ -f "$SHIM_B/iec_fs_shim.o" ] || "$IEC_ROOT/scripts/build_extra_commands.sh"

# Collect all src/ objects except the original main.o.
declare -a OBJS=()
for obj in "$BLD/src"/*.o; do
	[ "$(basename "$obj")" = "main.o" ] && continue
	OBJS+=("$obj")
done

# Use the pre-built libgnu.a for lib/ objects (getopt, glob, fnmatch, etc.).
[ -f "$BLD/lib/libgnu.a" ] || iec_err "libgnu.a not found in $BLD/lib"

WRAPS=(symlink symlinkat readlink readlinkat lstat stat fstatat fstat
       chmod fchmod fchmodat
       open openat unlink unlinkat rename renameat access faccessat realpath
       link linkat opendir readdir scandir fopen freopen utimensat syscall
       close dup dup2 dup3 fcntl ioctl isatty ttyname ttyname_r
       tcgetattr tcsetattr tcgetpgrp tcsetpgrp getpt grantpt unlockpt ptsname
       openpty login_tty forkpty
       execve execv execvp execvpe execl execlp execle exit
       fork vfork pipe waitpid wait)
WF=()
for n in "${WRAPS[@]}"; do WF+=("-Wl,--wrap=$n"); done

$CC_TARGET -shared -o "$OUT_DIR/libmakecmd.so" "$WORK/make_main.o" "${OBJS[@]}" \
	"$BLD/lib/libgnu.a" \
	"$SHIM_B"/iec_tty_shim.o "$SHIM_B"/iec_fs_shim.o "$SHIM_B"/iec_exec_shim.o \
	"$SHIM_B"/iec_rpc.o "$SHIM_B"/iec_sock_client.o "$SHIM_B"/exit_wrap.o \
	-Wl,-soname,libmakecmd.so -Wl,-Bsymbolic-functions "${WF[@]}" -lpthread -ldl -lm

"$CLANG_DIR/llvm-nm" -D --defined-only "$OUT_DIR/libmakecmd.so" \
	| grep ' iec_make_main$' >/dev/null \
	|| iec_err "make: entry iec_make_main is not exported"
iec_log "done: $OUT_DIR/libmakecmd.so ($(du -h "$OUT_DIR/libmakecmd.so" | cut -f1))"
