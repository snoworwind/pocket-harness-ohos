#!/usr/bin/env bash
set -euo pipefail
mkdir -p musl-root/lib glibc-root/lib
cp /tmp/musl/lib/libc.so musl-root/lib/ld-musl-aarch64.so.1
cp /tmp/musl-1.2.5/COPYRIGHT musl-root/
cp /usr/aarch64-linux-gnu/lib/{ld-linux-aarch64.so.1,libc.so.6} glibc-root/lib/
for abi in musl glibc; do
    cc=aarch64-linux-gnu-gcc
    if [[ $abi == musl ]]; then cc=/tmp/musl/bin/musl-gcc; fi
    lib="$abi-root/lib"
    "$cc" -pie -pthread /repo/tests/linux-user/workers.c -o "$abi-workers"
    "$cc" -shared -fPIC -x c - -o "$lib/libguest_answer.so" <<'EOF'
int guest_answer(void) { return 42; }
EOF
    "$cc" -shared -fPIC -x c - -o "$lib/libguest_plugin.so" <<'EOF'
const char *guest_greeting(void) { return "hello"; }
EOF
    for mode in pie no-pie; do
        "$cc" "-$mode" /repo/tests/linux-user/dynamic.c -L"$lib" -lguest_answer -ldl \
            -o "$abi-$mode"
        readelf -l "$abi-$mode" | grep 'Requesting program interpreter'
    done
done
