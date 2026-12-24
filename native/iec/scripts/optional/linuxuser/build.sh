#!/usr/bin/env bash
# Executed offline in a new container, with only the native SDK mounted.
set -eo pipefail
cd /repo
scripts=/repo/native/iec/scripts
support=$scripts/optional/linuxuser
export OHOS_SDK=/sdk
export PIP_NO_INDEX=1
export IEC_ROOT=/repo/native/iec PARENT=/repo/native
source "$scripts/lib/ohos-toolchain.sh"
set -u
export QEMU_SRC=$(realpath /tmp/qemu)
source "$scripts/lib/linuxuser-source.sh"
export QEMU_BUILD=/tmp/host
bash "$support/deps.sh" >/tmp/deps.log 2>&1 &
deps=$!
bash "$scripts/test_linuxuser_host.sh"
wait "$deps" || { tail -40 /tmp/deps.log >&2; exit 1; }
(
    cd /tmp/musl-1.2.5
    CC=aarch64-linux-gnu-gcc CROSS_COMPILE=aarch64-linux-gnu- ./configure \
        --target=aarch64-linux-musl --prefix=/tmp/musl --syslibdir=/tmp/musl/lib \
        --enable-wrapper=gcc --disable-static &&
    make -j"$JOBS" &&
    make install &&
    # Keep the host's /lib untouched but emit the standard guest PT_INTERP.
    sed -i 's@-dynamic-linker /tmp/musl/lib/@-dynamic-linker /lib/@' /tmp/musl/lib/musl-gcc.specs
) >/tmp/musl.log 2>&1 || { tail -25 /tmp/musl.log >&2; exit 1; }

patch --batch --fuzz=0 -d "$src" -p1 <"$support/qemu.patch"
cp "$support"/iec_*.[ch] "$src/linux-user/"
build_id=$(bash "$scripts/lib/linuxuser-id.sh")
printf '\n__attribute__((used, retain)) static const char iec_build_id[] = "%s";\n' \
    "$build_id" >>"$src/linux-user/iec_linux.c"
mkdir "$src/iec"
cp -r "$scripts/../common" "$scripts/../fs" "$src/iec/"
# Private names keep the shim separate from libc and QEMU's link-time guards.
sed 's/^#include "intercept.h"$/#define IEC_EXPORT(name) iec_private_##name/' \
    "$scripts/../exec/shim.c" >"$src/iec/shim.c"
mkdir /tmp/host-lib /tmp/ohos /out
cd /tmp/host-lib
"$src/configure" "${qemu_options[@]}" --disable-download
check_linuxuser_config
so=libqemu-aarch64.so
(ninja -j"$JOBS" "$so" && bash "$support/test.sh") &
host=$!

cd /tmp/ohos
unset PKG_CONFIG_PATH
export PKG_CONFIG_LIBDIR=/deps/lib/pkgconfig
flags="--target=$TARGET --sysroot=$SYSROOT"
"$src/configure" "${qemu_options[@]}" --cross-prefix= \
    --cc="$CLANG $flags" --cxx="$CLANGXX $flags" --host-cc=cc \
    --extra-cflags="-fPIC $IEC_PREFIX_MAP_FLAGS -ffile-prefix-map=$src=/build/qemu -ffile-prefix-map=$PWD=/build/linuxuser" \
    --disable-download
check_linuxuser_config
ninja -j"$JOBS" "$so"
wait "$host"
"$CLANG_DIR/llvm-strip" -o "/out/$so" "$so"
cd /out
grep -aFq "$build_id" "$so" || { echo "Missing QEMU source ID" >&2; exit 1; }
readelf -h "$so" | grep -E 'Machine: +AArch64'
readelf -h "$so" | grep -E 'Type: +DYN'
readelf -d "$so" | grep -E 'NEEDED|SONAME'
readelf -d "$so" | grep -F "Library soname: [$so]"
test "$(nm -D --defined-only "$so" | awk '{print $3}')" = $'iec_linux_main\nqemu_entry'
if strings "$so" | grep -E '(^|/)tmp\.[[:alnum:]]+/qemu-|/repo/|/sdk/native/|/root/' ||
   readelf -lW "$so" | grep -E 'INTERP| RWE ' ||
   readelf -d "$so" | grep -E 'TEXTREL|FLAGS_1.*PIE' ||
   nm -Du "$so" | grep -E ' U (exec[lv].*|vfork|system|posix_spawnp?|clone)$'; then
    exit 1
fi
cp /tmp/host/hello .
cp -r /tmp/host-lib/{musl-root,musl-pie,musl-no-pie,musl-workers} .
stat -c '%n %s bytes' "$so"
sha256sum "$so" hello

# Build the two pre-dlopen callers with the same read-only SDK. The normal
# HAP build supplies these through the HAR, not the command library list.
maps="$IEC_PREFIX_MAP_FLAGS -ffile-prefix-map=/repo=/build -ffile-prefix-map=/tmp/iec-ohos=/build/out"
cmake -G Ninja -S /repo/native/iec/platform/ohos/har/src/main/cpp -B /tmp/iec-ohos \
    -DIEC_BUILD_TERMINAL=OFF -DCMAKE_BUILD_TYPE=Release \
    -DCMAKE_TOOLCHAIN_FILE=/sdk/native/build/cmake/ohos.toolchain.cmake \
    -DOHOS_ARCH=arm64-v8a -DOHOS_SDK_NATIVE_PLATFORM=ohos-18 \
    -DCMAKE_C_FLAGS="$maps" -DCMAKE_CXX_FLAGS="$maps"
cmake --build /tmp/iec-ohos --target iec_har ncploader -j"$JOBS"
for lib in libiec_server.so libncploader.so; do
    "$CLANG_DIR/llvm-strip" -o "/out/$lib" "/tmp/iec-ohos/$lib"
    readelf -h "$lib" | grep -E 'Machine: +AArch64'
    strings "$lib" | grep -Fx IEC_SIGSYS_TRACE
    sha256sum "$lib"
done
