#!/usr/bin/env bash
set -euo pipefail
cc -x c - -ldl -o load <<'EOF'
#include <dlfcn.h>
#include <stdio.h>
#include <stdlib.h>
int main(int argc, char **argv) {
    void *lib = dlopen("./libqemu-aarch64.so", RTLD_NOW | RTLD_LOCAL);
    const char *symbol = getenv("TEST_DIRECT") ? "qemu_entry" : "iec_linux_main";
    int (*entry)(int,char **) = lib ? dlsym(lib, symbol) : NULL;
    if (!entry) { fprintf(stderr, "%s\n", dlerror()); return 125; }
    return entry(argc, argv);
}
EOF
cp /tmp/host/hello .
chmod 600 hello
expect() {
    local expected=$1 rc=0
    shift
    QEMU_CPU=invalid QEMU_VERSION=1 QEMU_STRACE=1 timeout -k 2 20 ./load "$@" >actual 2>err || rc=$?
    if [[ $rc != "$expected" ]]; then
        cat err >&2
        echo "linux $* returned $rc, expected $expected" >&2
        exit 1
    fi
}
for bad in ./missing ./load /dev/null ./actual; do
    expect 1 "$bad"
    test -s err && test ! -s actual
done
expect 2 --version
test -s err
aarch64-linux-gnu-gcc -nostdlib -no-pie -Wl,-e,_start -Wl,--dynamic-linker=/lib/ld.so \
    -o dynamic /repo/tests/linux-user/hello.S -Wl,--no-as-needed -lc
readelf -l dynamic | grep INTERP
expect 1 ./dynamic
bash "$(dirname "$0")/fixtures.sh"
expect 1 --root musl-root ./dynamic
mkdir -p incomplete/lib
for abi in musl glibc; do
    expect 0 --root "./$abi-root" "./$abi-workers"
    grep -Fx 'threads=4 count=4000 fork=23' actual
    expect 1 "./$abi-pie"
    grep -q -- '--root' err
    expect 1 --root incomplete "./$abi-pie"
    grep -q 'invalid AArch64 loader' err
    for mode in pie no-pie; do
        expect 37 --root "./$abi-root" "./$abi-$mode" 'a b'
        printf 'hello a b\n' | cmp - actual
        test ! -s err
    done
    mkdir -p "$abi-minimal/lib"
    cp "$abi-root"/lib/ld-* "$abi-minimal/lib/"
    expect 127 --root "$abi-minimal" "./$abi-pie"
    grep -q 'libguest_answer.so' err
done
ln -s "$PWD/musl-root/lib/ld-musl-aarch64.so.1" incomplete/lib/
expect 1 --root incomplete ./musl-pie
grep -q 'invalid AArch64 loader' err
echo 'Dynamic PIE, ET_EXEC, DT_NEEDED and dlopen passed for musl and glibc'
aarch64-linux-gnu-gcc -nostdlib -static -no-pie -o denied /repo/tests/linux-user/denied.S
expect 0 ./denied
for i in {1..31}; do
    expect 37 ./hello --version
    test ! -s err
    printf 'hello\n' | cmp - actual
done
echo 'Shared library host checks passed (31 hello calls in separate processes)'

# SpawnQemu may omit -0 when a request has no argv. Other launcher
# options are never part of this ABI, even if they are valid for linux.
TEST_DIRECT=1 expect 37 ./hello
printf 'hello\n' | cmp - actual
TEST_DIRECT=1 expect 2 -0 alias
TEST_DIRECT=1 expect 2 --root musl-root ./musl-pie
IEC_LINUX_ROOT=/invalid expect 37 --root musl-root ./musl-pie

mkdir -p bin
printf '#IECSOv2\n%s/libqemu-aarch64.so\niec_linux_main\n2\n0\n' "$PWD" >bin/linux
chmod 755 bin/linux hello
# Run the same script as the device demo with the real IEC exec shim.
iec=/repo/native/iec
cc -std=gnu11 -fPIC -shared -D_GNU_SOURCE -DINT_PRELOAD -I"$iec/common" \
    "$iec/exec/shim.c" "$iec/common/rpc.c" "$iec/common/sock_client.c" \
    -pthread -o exec-shim.so
cp /repo/tests/linux-user/smoke.sh .
cc -fPIC -shared /repo/tests/linux-user/sigsys-probe.c -ldl -o sigsys-probe.so
/tmp/musl/bin/musl-gcc /repo/tests/linux-user/sigsys.c -o musl-sigsys
printf '#IECSOv2\n%s/sigsys-probe.so\nprobe_main\n2\n0\n' "$PWD" >bin/sigsys-probe
chmod 755 bin/sigsys-probe
IEC_TEST_LINUXUSER_DIR="$PWD" bash /repo/native/iec/scripts/test_exec_session.sh

"$iec/build-cmake/dist/iec_server" >service.log 2>&1 &
server=$!
trap 'kill -KILL "$server" 2>/dev/null || true; wait "$server" 2>/dev/null || true' EXIT
source "$(dirname "$0")/guest-io.sh"
