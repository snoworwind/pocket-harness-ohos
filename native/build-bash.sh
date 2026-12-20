#!/usr/bin/env bash
# 将 GNU Bash 编译为 IEC 可装载的鸿蒙原生命令对象。
set -euo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
IEC_ROOT=${IEC_ROOT:-$HERE/iec}
: "${OHOS_SDK:?Set OHOS_SDK to the Linux OpenHarmony SDK root}"
CLANG="$OHOS_SDK/native/llvm/bin/clang"
SYSROOT="$OHOS_SDK/native/sysroot"
BUILD_ROOT=${BUILD_ROOT:-$IEC_ROOT/build/bash}
OUTDIR=${OUTDIR:-$IEC_ROOT/platform/ohos/har/libs/arm64-v8a}
JOBS=${JOBS:-6}
TARGET=${TARGET:-aarch64-linux-ohos}
BASH_TARBALL_SHA256=${BASH_TARBALL_SHA256:-0d5cd86965f869a26cf64f4b71be7b96f90a3ba8b3d74e27e8e9d9d5550f31ba}
HARDEN_CFLAGS="-fstack-protector-strong -D_FORTIFY_SOURCE=2"
HARDEN_LDFLAGS="-Wl,-z,relro,-z,now"
mkdir -p "$BUILD_ROOT" "$OUTDIR"
cd "$BUILD_ROOT"
if [ ! -f bash-5.3.tar.gz ]; then
  rm -f bash-5.3.tar.gz.part
  curl -fL --retry 3 https://ftp.gnu.org/gnu/bash/bash-5.3.tar.gz -o bash-5.3.tar.gz.part
  mv -f bash-5.3.tar.gz.part bash-5.3.tar.gz
fi
actual_sha256=$(sha256sum bash-5.3.tar.gz | awk '{print $1}')
if [ "$actual_sha256" != "$BASH_TARBALL_SHA256" ]; then
  echo "error: bash-5.3.tar.gz sha256 mismatch: got $actual_sha256, expected $BASH_TARBALL_SHA256" >&2
  exit 1
fi
printf '%s  bash-5.3.tar.gz\n' "$actual_sha256" > source.sha256
if [ ! -f bash-5.3/configure ]; then tar -xzf bash-5.3.tar.gz; fi
for PATCH in "$HERE/patches/bash-5.3-fifo-enoent.patch" "$HERE/patches/bash-5.3-tty-read.patch"; do
  if patch -p1 -N -d bash-5.3 --dry-run --silent < "$PATCH" >/dev/null 2>&1; then
    patch -p1 -d bash-5.3 < "$PATCH" >/dev/null
  elif ! patch -p1 -R -d bash-5.3 --dry-run --silent < "$PATCH" >/dev/null 2>&1; then
    echo "error: cannot apply or reverse $PATCH" >&2
    exit 1
  fi
done
cat > cc <<EOF
#!/bin/sh
exec "$CLANG" --target=$TARGET --sysroot="$SYSROOT" -fuse-ld=lld "\$@"
EOF
chmod +x cc
export CC="$BUILD_ROOT/cc" CC_FOR_BUILD=gcc CFLAGS_FOR_BUILD=-O2
cd bash-5.3
if [ -f config.h ] && grep -qE '^#define (HAVE_DEV_FD|NAMED_PIPES_MISSING) ' config.h; then
  make distclean >/dev/null 2>&1 || rm -f Makefile config.h config.cache
fi
if [ ! -f Makefile ]; then
  # 鸿蒙沙箱 / IEC 下禁止按 /dev/fd/N 跨进程打开父进程 fd；禁用 HAVE_DEV_FD 并
  # 显式启用 named pipes，让 Bash 用 $TMPDIR 下的命名管道（FIFO）实现 <(...) / >(...)。
  CFLAGS="-O2 -fPIC $HARDEN_CFLAGS -ffile-prefix-map=$BUILD_ROOT=. -ffile-prefix-map=$IEC_ROOT=. -ffile-prefix-map=$HOME=/build" \
    bash_cv_dev_fd=absent bash_cv_sys_named_pipes=present \
    ./configure --host="$TARGET" --build=x86_64-pc-linux-gnu \
    --prefix=/usr --without-bash-malloc --disable-nls --disable-rpath > "$BUILD_ROOT/configure.log" 2>&1
fi
rm -f shell.o bash
make -j"$JOBS" CC_FOR_BUILD='gcc -std=gnu17' > "$BUILD_ROOT/make.log" 2>&1
SHIM="$BUILD_ROOT/shims"
mkdir -p "$SHIM"
for unit in tty/shim fs/shim exec/shim common/rpc common/sock_client compat/exit_wrap; do
  object=${unit//\//_}
  "$CC" -O2 -fPIC $HARDEN_CFLAGS -ffile-prefix-map="$IEC_ROOT=." -ffile-prefix-map="$HOME=/build" -D_GNU_SOURCE -DINT_WARP -DIEC_SHIM_MERGED_OPEN -I"$IEC_ROOT" -I"$IEC_ROOT/common" \
    -DIEC_TTY_READ -c "$IEC_ROOT/$unit.c" -o "$SHIM/$object.o"
done
# 只重编入口对象，构建机工具保留其真正的 main。
rm -f shell.o bash
make shell.o CC_FOR_BUILD='gcc -std=gnu17' CFLAGS="-O2 -fPIC $HARDEN_CFLAGS -ffile-prefix-map=$BUILD_ROOT=. -ffile-prefix-map=$IEC_ROOT=. -ffile-prefix-map=$HOME=/build -Dmain=iec_bash_main" >> "$BUILD_ROOT/make.log" 2>&1
WRAPS=(symlink symlinkat readlink readlinkat lstat stat fstatat fstat chmod fchmod fchmodat
  open openat unlink unlinkat rename renameat access faccessat realpath link linkat
  opendir readdir scandir fopen freopen utimensat syscall close dup dup2 dup3 fcntl
  ioctl isatty ttyname ttyname_r tcgetattr tcsetattr tcgetpgrp tcsetpgrp getpt grantpt
  unlockpt ptsname openpty login_tty forkpty execve execv execvp execvpe execl execlp execle
  popen pclose system exit read __read_chk)
LINK_FLAGS="-shared -Wl,-soname,libbash.so $HARDEN_LDFLAGS"
for name in "${WRAPS[@]}"; do LINK_FLAGS+=" -Wl,--wrap=$name"; done
for object in "$SHIM"/*.o; do LINK_FLAGS+=" $object"; done
make bash CC_FOR_BUILD='gcc -std=gnu17' LDFLAGS="$LINK_FLAGS" >> "$BUILD_ROOT/make.log" 2>&1
cp bash "$OUTDIR/libbash.so"
"$OHOS_SDK/native/llvm/bin/llvm-strip" --strip-unneeded "$OUTDIR/libbash.so"
"$OHOS_SDK/native/llvm/bin/llvm-nm" -D "$OUTDIR/libbash.so" | grep ' iec_bash_main$'
"$OHOS_SDK/native/llvm/bin/llvm-readelf" -d "$OUTDIR/libbash.so" > "$BUILD_ROOT/dynamic.txt"
echo "BASH_NATIVE_READY $OUTDIR/libbash.so"
