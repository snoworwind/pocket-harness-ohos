#!/usr/bin/env bash
# Run in the clean extension staging directory created by build_python.sh.
set -euo pipefail
source "$IEC_ROOT/scripts/lib/common.sh"
export LIBCXX22_INCLUDE="${LIBCXX22_INCLUDE:-${NATIVE_ROOT:-/var/tmp/deepseek-harmony-native}/libcxx22-n1/include/c++/v1}"
grep -Eq '^#define _LIBCPP_ABI_NAMESPACE +__n1$' "$LIBCXX22_INCLUDE/__config_site" ||
  iec_err "libc++ 22 headers with __n1 required (LIBCXX22_INCLUDE)"
export HOST_PYTHON="${HOST_PYTHON:-python3.12}"
export SCRIPTS="$IEC_ROOT/scripts/optional/python-ohos"
mkdir -p site
while read -r name sha url; do
  [[ -z "$name" || "$name" == '#'* ]] && continue
  dest="$SOURCE_CACHE/${url##*/}"
  if [[ "$name" == qhull ]]; then dest="$SOURCE_CACHE/qhull-8.0.2.tgz"; fi
  iec_fetch_verified "$url" "$dest" "$sha" "$name"
  case "$dest" in
    *.whl) unzip -qo "$dest" -d site ;;
    *.tgz) mkdir -p matplotlib/subprojects/packagecache; cp "$dest" matplotlib/subprojects/packagecache/ ;;
    *.tar.gz) mkdir -p "$name"; tar -xf "$dest" -C "$name" --strip-components=1 ;;
    *) iec_err "Unexpected package: $dest" ;;
  esac
done < "$SCRIPTS/packages.lock"

mkdir -p objects prefix/{include/python3.12,lib} site
cat > cc <<EOF
#!/bin/sh
exec $OHOS_SDK/native/llvm/bin/clang --target=aarch64-linux-ohos --sysroot=$OHOS_SDK/native/sysroot -fPIC -ffile-prefix-map=$PWD=/build/py $IEC_PREFIX_MAP_FLAGS "\$@"
EOF
chmod +x cc
cp -a "$PY_SRC/Include/." prefix/include/python3.12/
cp "$BLD/pyconfig.h" prefix/include/python3.12/
mkdir -p clang-resource
ln -sfn "$(clang-22 -print-resource-dir)/include" clang-resource/include
ln -sfn "$OHOS_SDK"/native/llvm/lib/clang/*/lib clang-resource/lib
cat > cxx <<EOF
#!/bin/sh
exec clang++-22 --target=aarch64-linux-ohos --sysroot=$OHOS_SDK/native/sysroot -fPIC -ffile-prefix-map=$PWD=/build/py $IEC_PREFIX_MAP_FLAGS -nostdinc++ -isystem "${LIBCXX22_INCLUDE:?}" -D_LIBCPP_HAS_MUSL_LIBC -D_LIBCPP_PROVIDES_DEFAULT_RUNE_TABLE -stdlib=libc++ -B$OHOS_SDK/native/llvm/bin -L$OHOS_SDK/native/llvm/lib/aarch64-linux-ohos -resource-dir=$PWD/clang-resource "\$@"
EOF
chmod +x cxx
cat > cross.ini <<EOF
[binaries]
c = '$PWD/cc'
cpp = '$PWD/cxx'
ar = '$OHOS_SDK/native/llvm/bin/llvm-ar'
strip = '$OHOS_SDK/native/llvm/bin/llvm-strip'
pkg-config = 'pkg-config'
python = '$HOST_PYTHON'
[host_machine]
system = 'linux'
cpu_family = 'aarch64'
cpu = 'aarch64'
endian = 'little'
[properties]
needs_exe_wrapper = true
longdouble_format = 'IEEE_QUAD_LE'
pkg_config_libdir = '$PWD/prefix/lib:$IEC_DEPS_LIB/pkgconfig'
[built-in options]
c_args = ['-I$PWD/prefix/include/python3.12','-DNDEBUG','-ffunction-sections','-fdata-sections']
cpp_args = ['-I$PWD/prefix/include/python3.12','-DNDEBUG','-ffunction-sections','-fdata-sections']
EOF
cat > prefix/lib/python-3.12.pc <<EOF
Name: Python
Description: OHOS CPython
Version: 3.12
Cflags: -I$PWD/prefix/include/python3.12
EOF
cat > prefix/lib/pybind11.pc <<EOF
Name: pybind11
Description: pybind11
Version: $("$HOST_PYTHON" -c 'import pybind11;print(pybind11.__version__)')
Cflags: -I$("$HOST_PYTHON" -c 'import pybind11;print(pybind11.get_include())')
EOF

bash "$SCRIPTS/rust.sh"
bash "$SCRIPTS/modules.sh"

# NumPy uses its bundled reference LAPACK. Build for baseline AArch64 only.
numpy_meson=( "$HOST_PYTHON" numpy/vendored-meson/meson/meson.py )
"${numpy_meson[@]}" setup np-build numpy --cross-file "$PWD/cross.ini" --buildtype=minsize \
  -Dcpu-dispatch=none -Ddisable-highway=true -Dblas=none -Dlapack=none
ninja -C np-build -j"$JOBS"
"${numpy_meson[@]}" install --no-rebuild --destdir "$PWD/np-install" -C np-build
SETUPTOOLS_SCM_PRETEND_VERSION=3.9.4 meson setup mpl-build matplotlib --cross-file "$PWD/cross.ini" \
  --buildtype=minsize -Db_lto=false -Dsystem-freetype=true -Dmacosx=false --wrap-mode=nodownload
ninja -C mpl-build -j"$JOBS"
meson install -C mpl-build --destdir "$PWD/mpl-install" --no-rebuild

# Pandas uses the NumPy C API. Point Meson at the installed target headers
# instead of NumPy from the build venv (whose ABI is x86_64).
np_include=$(find "$PWD/np-install" -path '*/numpy/_core/include' -type d -print -quit)
test -f "$np_include/numpy/arrayobject.h"
sed -i 's/np.get_include()/os.environ["NUMPY_TARGET_INCLUDE"]/g' pandas/pandas/meson.build
NUMPY_TARGET_INCLUDE="$np_include" meson setup pd-build pandas --cross-file "$PWD/cross.ini" \
  --buildtype=minsize -Db_lto=false --wrap-mode=nodownload
ninja -C pd-build -j"$JOBS"
meson install -C pd-build --destdir "$PWD/pd-install" --no-rebuild

# Intermediate shared objects never go into the shipped archive.
"$HOST_PYTHON" "$SCRIPTS/meson-objects.py"
"$HOST_PYTHON" "$SCRIPTS/stage.py"
