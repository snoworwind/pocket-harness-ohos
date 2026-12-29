#!/usr/bin/env bash
# OpenSSH Portable clients for IEC. Only libopenssh.so is installed.
set -euo pipefail
IEC_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
ENV_FILE="$IEC_ROOT/scripts/env.sh"
[[ -f "$ENV_FILE" ]] || ENV_FILE="$IEC_ROOT/scripts/env.sh.example"
source "$ENV_FILE"
source "$IEC_ROOT/scripts/lib/common.sh"

# Upstream's identical 10.7p1 and 10.7p2 archives both report 10.7p2.
VER="10.7p1"
SHA256="$(iec_sha_or IEC_OPENSSH_SHA256 16f91007ae0b9730bafaa2d5f2ecf085e03e815d2c4283c325b4bfbb20d12460)"
TAR="$IEC_THIRDPARTY/openssh-$VER.tar.gz"
SUPPORT="$IEC_ROOT/scripts/optional/openssh"
OUT_DIR="$IEC_ROOT/platform/ohos/har/libs/$NATIVE_ARCH"
WORK="$IEC_ROOT/build/openssh-$NATIVE_ARCH"
case "$NATIVE_ARCH" in
    arm64-v8a) host=aarch64-linux-gnu ;;
    x86_64) host=x86_64-linux-gnu ;;
    *) iec_err "unsupported NATIVE_ARCH=$NATIVE_ARCH" ;;
esac
[[ -x "$CLANG" && -d "$SYSROOT" ]] || iec_err "missing OHOS SDK (check OHOS_SDK)"
[[ -s "$IEC_OPENSSL_DIR/lib/libcrypto.a" ]] || iec_err "run build_openssl.sh first"
[[ -s "$IEC_DEPS_LIB/libz.a" ]] || iec_err "run build_zlib.sh first"
iec_fetch_verified "https://cdn.openbsd.org/pub/OpenBSD/OpenSSH/portable/openssh-$VER.tar.gz" \
    "$TAR" "$SHA256" "OpenSSH $VER"

# Never reuse the old sftp configure cache or previously patched sources.
mkdir -p "$WORK" "$OUT_DIR"
src=$(mktemp -d "$WORK/src.XXXXXXXX")
trap 'rm -rf -- "$src"' EXIT
tar -xzf "$TAR" --strip-components=1 -C "$src"
cd "$src"
patch --batch --fuzz=0 -p1 < "$SUPPORT/ohos.patch"
cc=("$CLANG" --target="$TARGET" --sysroot="$SYSROOT")
# config.sub needs a GNU host name. Use PIC instead of the upstream PIE
# executable flags, retain stack protection and harden the final .so below.
flags="-O2 -fPIC -ffunction-sections -fdata-sections -fstack-protector-strong $IEC_PREFIX_MAP_FLAGS"
CC="${cc[*]}" AR="$CLANG_DIR/llvm-ar" RANLIB="$CLANG_DIR/llvm-ranlib" \
    CFLAGS="$flags -I$IEC_OPENSSL_DIR/include -I$IEC_DEPS_INC" \
    LDFLAGS="-fuse-ld=lld -L$IEC_OPENSSL_DIR/lib -L$IEC_DEPS_LIB" \
    ./configure --host="$host" --build="$(./config.guess)" --prefix=/usr --sysconfdir=/etc/ssh \
        --with-ssl-dir="$IEC_OPENSSL_DIR" --with-zlib="$IEC_DEPS_DIR/usr" \
        --without-hardening --without-pam --without-shadow --without-selinux \
        --without-audit --disable-etc-default-login --disable-strip \
        --disable-pkcs11 --disable-security-key > "$WORK/configure.log" 2>&1 \
    || { tail -30 "$WORK/configure.log" >&2; iec_err "OpenSSH configure failed"; }

# OHOS linux/if.h conflicts with sys/socket.h. IEC supplies its own argv
# and environment, so libssh must not reuse the host's process title.
sed -i -E '/^#define (SSH_TUN_LINUX|SYS_RDOMAIN_LINUX|HAVE___PROGNAME|SPT_TYPE) /d' config.h
grep -qx '#define HAVE_SO_PEERCRED 1' config.h || iec_err "agent requires SO_PEERCRED"
bash "$SUPPORT/link-clients.sh" "$CLANG_DIR/ld.lld" "$CLANG_DIR/llvm-objcopy" \
    > "$WORK/make.log" 2>&1 || { tail -35 "$WORK/make.log" >&2; iec_err "OpenSSH client build failed"; }

# OpenSSH uses its own readpassphrase over /dev/tty. The account shim maps
# getpwuid(getuid()) to the stable HOME used by Git and the shell.
read -ra cflags <<< "$flags"
shim=(-DINT_WARP -D_GNU_SOURCE -DIEC_TTY_READ -DIEC_KILL_STANDIN -I"$IEC_ROOT" -I"$IEC_ROOT/common")
for source in tty/shim fs/shim exec/shim common/rpc common/sock_client compat/exit_wrap misc/account; do
    "${cc[@]}" "${cflags[@]}" "${shim[@]}" -DIEC_SHIM_MERGED_OPEN \
        -c "$IEC_ROOT/$source.c" -o "${source//\//_}.shim.o"
done
wraps=(symlink symlinkat readlink readlinkat lstat stat fstatat fstat chmod fchmod fchmodat
       open openat unlink unlinkat rename renameat access faccessat realpath
       link linkat opendir readdir scandir fopen freopen utimensat syscall
       read __read_chk close dup dup2 dup3 fcntl ioctl isatty ttyname ttyname_r
       tcgetattr tcsetattr tcgetpgrp tcsetpgrp getpt grantpt unlockpt ptsname
       openpty login_tty forkpty execve execv execvp execvpe execl execlp execle
       system popen pclose kill exit)
"${cc[@]}" -fuse-ld=lld -shared -o libopenssh.so ./*.iec.o ./*.shim.o \
    "$IEC_OPENSSL_DIR/lib/libcrypto.a" "$IEC_DEPS_LIB/libz.a" \
    "${wraps[@]/#/-Wl,--wrap=}" -lpthread -ldl -lm \
    -Wl,-soname,libopenssh.so,--version-script=iec.map,--gc-sections,--no-undefined \
    -Wl,-z,relro,-z,now,-z,noexecstack,-Bsymbolic-functions
"$CLANG_DIR/llvm-strip" --strip-unneeded libopenssh.so
iec_check_no_undefined_wraps "$CLANG_DIR/llvm-nm" libopenssh.so
if "$CLANG_DIR/llvm-nm" -D --undefined-only libopenssh.so | \
    grep -E ' U (exec[lv].*|system|popen|posix_spawnp?|set(res|re|e)?[ug]id|initgroups|getpwuid|__progname)$'; then
    iec_err "unexpected direct process or account API in libopenssh.so"
fi
actual=$("$CLANG_DIR/llvm-nm" -D --defined-only libopenssh.so | awk '$2 == "T" {print $3}' | LC_ALL=C sort)
expected=$(sed -n 's/^    \(iec_.*\);$/\1/p' iec.map | LC_ALL=C sort)
[[ "$actual" == "$expected" ]] || iec_err "unexpected OpenSSH exports: $actual"
"$CLANG_DIR/llvm-readelf" -d libopenssh.so | grep -E 'NEEDED|SONAME'
install -m 755 libopenssh.so "$OUT_DIR/libopenssh.so"
iec_log "OpenSSH $VER ready: $OUT_DIR/libopenssh.so"
