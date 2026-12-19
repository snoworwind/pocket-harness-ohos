#!/usr/bin/env bash
# Linux only. Use a dedicated build tree, never a system qemu-aarch64.
set -euo pipefail
export LC_ALL=C
sample=$(realpath "$(dirname "$0")/../../../tests/linux-user/hello.S")
source "$(dirname "$0")/lib/linuxuser-source.sh"
build=${QEMU_BUILD:-$(mktemp -d)}
mkdir -p "$build"
cd "$build"
echo "Host build: $PWD"
[[ "$src" != "$PWD" ]] || exit 1

if [[ ! -f build.ninja ]]; then
    "$src/configure" --help >configure-help.txt
    grep -F -- '--enable-tcg-interpreter' configure-help.txt
    "$src/configure" "${qemu_options[@]}" --disable-download
fi
ninja -j "${JOBS:-4}" qemu-aarch64
check_linuxuser_config
./qemu-aarch64 --version | grep -Fx "qemu-aarch64 version $QEMU_VERSION"

aarch64-linux-gnu-gcc -nostdlib -static -no-pie -Wl,-e,_start -o hello "$sample"
readelf -h -lW hello >hello.elf
grep -E 'Class: +ELF64' hello.elf
grep -E 'Data: .*little endian' hello.elf
grep -E 'Type: +EXEC ' hello.elf
grep -E 'Machine: +AArch64' hello.elf
if grep -E '^ +(INTERP|DYNAMIC) ' hello.elf; then
    echo 'Expected a static guest' >&2
    exit 1
fi

rc=0
env -i ./qemu-aarch64 ./hello >actual || rc=$?
printf 'hello\n' | cmp - actual
echo "Guest exit: $rc (expected 37)"
test "$rc" -eq 37
