#!/usr/bin/env bash
# Run in the disposable Linux container only.
set -euo pipefail
cd /tmp
export PATH="/tmp/venv/bin:$CLANG_DIR:$PATH"
export PKG_CONFIG_LIBDIR=/deps/lib/pkgconfig
unset PKG_CONFIG_PATH
export CC="$CLANG --target=$TARGET --sysroot=$SYSROOT"
export AR=llvm-ar RANLIB=llvm-ranlib NM=llvm-nm STRIP=llvm-strip
export CFLAGS="-O2 -fPIC $IEC_PREFIX_MAP_FLAGS -ffile-prefix-map=/tmp=/build/linuxuser"
for pkg in libffi-3.4.6 pcre2-10.50; do
    (
        cd "$pkg"
        opts=()
        if [[ "$pkg" == libffi* ]]; then
            opts+=(--disable-multi-os-directory --disable-exec-static-tramp)
        else
            opts+=(--enable-unicode --disable-jit --disable-pcre2grep-libz --disable-pcre2grep-libbz2)
        fi
        ./configure --host=aarch64-linux-musl --prefix=/deps --libdir=/deps/lib \
            --disable-shared --enable-static "${opts[@]}"
        make -j"$JOBS"
        make install
    )
done
cat >cross.ini <<EOF
[binaries]
c = ['$CLANG', '--target=$TARGET', '--sysroot=$SYSROOT']
ar = 'llvm-ar'
strip = 'llvm-strip'
pkg-config = 'pkg-config'
[host_machine]
system = 'linux'
cpu_family = 'aarch64'
cpu = 'aarch64'
endian = 'little'
[properties]
needs_exe_wrapper = true
glib_cv_stack_grows = false
glib_cv_uscore = false
EOF
meson setup glib-build glib-2.90.3 --cross-file cross.ini --prefix=/deps --libdir=lib \
    --default-library=static --wrap-mode=nodownload -Dtests=false -Dnls=disabled \
    -Dselinux=disabled -Dlibmount=disabled -Dlibelf=disabled -Dintrospection=disabled
ninja -C glib-build -j"$JOBS" glib/libglib-2.0.a subprojects/proxy-libintl-0.5/libintl.a gmodule/gmodule-visibility.h
# Use Meson's public header layout without building unrelated GIO and GObject targets.
python3 - <<'PY'
import json, pathlib, shutil
for src, dst in json.load(open('glib-build/meson-info/intro-installed.json')).items():
    if dst.startswith(('/deps/include/glib-2.0/glib/', '/deps/lib/glib-2.0/')) or dst in {
        '/deps/include/glib-2.0/glib.h', '/deps/include/glib-2.0/glib-unix.h',
        '/deps/include/glib-2.0/gmodule.h', '/deps/include/glib-2.0/gmodule/gmodule-visibility.h',
        '/deps/include/libintl.h', '/deps/lib/libintl.a', '/deps/lib/libglib-2.0.a',
        '/deps/lib/pkgconfig/glib-2.0.pc'
    }:
        pathlib.Path(dst).parent.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(src, dst)
PY
pkg-config --modversion glib-2.0 libffi libpcre2-8
