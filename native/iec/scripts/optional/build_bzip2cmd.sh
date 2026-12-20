#!/bin/bash
# build_bzip2cmd.sh — bzip2 CLI as an IEC command object.
#
# The library (libbz2.a) is already built by build_bzip2.sh for libarchive and
# CPython. This script builds just the CLI front end (bzip2.c) and links it
# with the IEC shims so that `bzip2`, `bunzip2`, `bzcat` work as commands.
#
# Output: platform/ohos/har/libs/arm64-v8a/libbzip2cmd.so
set -euo pipefail

IEC_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
ENV_FILE="$IEC_ROOT/scripts/env.sh"
[ -f "$ENV_FILE" ] || ENV_FILE="$IEC_ROOT/scripts/env.sh.example"
# shellcheck disable=SC1090
source "$ENV_FILE"
# shellcheck disable=SC1091
source "$IEC_ROOT/scripts/lib/common.sh"

BZ2_VER="${BZ2_VER:-1.0.8}"
SRC="${BZ2_SRC:-$IEC_THIRDPARTY/bzip2-$BZ2_VER}"
WORK="$IEC_ROOT/build/bzip2cmd"
OUT_DIR="$IEC_ROOT/platform/ohos/har/libs/arm64-v8a"
SHIM_B="$IEC_ROOT/build/extra-cmds"
CC_TARGET="$CLANG --target=$TARGET --sysroot=$SYSROOT -fuse-ld=lld"

# Ensure the library and source are available.
[ -f "$IEC_DEPS_LIB/libbz2.a" ] && [ -f "$IEC_DEPS_INC/bzlib.h" ] \
	|| bash "$IEC_ROOT/scripts/optional/build_bzip2.sh"
[ -f "$SRC/bzip2.c" ] || iec_err "bzip2 source not found: $SRC (run build_bzip2.sh first)"

mkdir -p "$WORK" "$OUT_DIR"

# bzip2's Makefile compiles bzip2.c with -D_FILE_OFFSET_BITS=64. We recompile
# with main renamed and default visibility so the IEC loader can find the entry.
$CC_TARGET -O2 -fPIC -D_FILE_OFFSET_BITS=64 \
	-Dmain=iec_bzip2_main -fvisibility=default \
	-c "$SRC/bzip2.c" -o "$WORK/bzip2_main.o"

# recover.c is a standalone utility (bzip2recover), not needed for the CLI.
# We only need the main bzip2 object plus libbz2.a.

[ -f "$SHIM_B/iec_fs_shim.o" ] || bash "$IEC_ROOT/scripts/build_extra_commands.sh"

WRAPS=(symlink symlinkat readlink readlinkat lstat stat fstatat fstat
       chmod fchmod fchmodat
       open openat unlink unlinkat rename renameat access faccessat realpath
       link linkat opendir readdir scandir fopen freopen utimensat syscall
       close dup dup2 dup3 fcntl ioctl isatty ttyname ttyname_r
       tcgetattr tcsetattr tcgetpgrp tcsetpgrp getpt grantpt unlockpt ptsname
       openpty login_tty forkpty
       execve execv execvp execvpe execl execlp execle exit)
WF=()
for n in "${WRAPS[@]}"; do WF+=("-Wl,--wrap=$n"); done

$CC_TARGET -shared -o "$OUT_DIR/libbzip2cmd.so" "$WORK/bzip2_main.o" \
	"$IEC_DEPS_LIB/libbz2.a" \
	"$SHIM_B"/iec_tty_shim.o "$SHIM_B"/iec_fs_shim.o "$SHIM_B"/iec_exec_shim.o \
	"$SHIM_B"/iec_rpc.o "$SHIM_B"/iec_sock_client.o "$SHIM_B"/exit_wrap.o \
	-Wl,-soname,libbzip2cmd.so -Wl,-Bsymbolic-functions "${WF[@]}" -lpthread -ldl -lm

"$CLANG_DIR/llvm-nm" -D --defined-only "$OUT_DIR/libbzip2cmd.so" \
	| grep ' iec_bzip2_main$' >/dev/null \
	|| iec_err "bzip2: entry iec_bzip2_main is not exported"
iec_log "done: $OUT_DIR/libbzip2cmd.so ($(du -h "$OUT_DIR/libbzip2cmd.so" | cut -f1))"
