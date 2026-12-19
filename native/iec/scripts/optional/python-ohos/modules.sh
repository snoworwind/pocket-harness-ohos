#!/usr/bin/env bash
set -euo pipefail
incs=(-I"$PWD/prefix/include/python3.12" -I"$IEC_DEPS_INC" -DNDEBUG -Os -ffunction-sections -fdata-sections -fvisibility=hidden)
compile() {
  local name=$1 compiler=$2
  shift 2
  echo "Build $name"
  local files=() flags=() file
  for file in "$@"; do
    case $file in
      -*) flags+=("$file") ;;
      *) files+=("$file") ;;
    esac
  done
  mkdir -p "objs/$name"
  for file in "${files[@]}"; do
    ./"$compiler" "${incs[@]}" "${flags[@]}" -c "$file" -o "objs/$name/${file//\//_}.o"
  done
  ld.lld-22 -r --force-group-allocation "objs/$name/"*.o -o "objects/$name.o"
}
compile cffi cc -DFFI_BUILDING=1 -DUSE__THREAD -DHAVE_SYNC_SYNCHRONIZE cffi/src/c/_cffi_backend.c
compile msgpack cc -Imsgpack msgpack/msgpack/_cmsgpack.c
# OHOS has no utmpx login database. Keep other Linux statistics available.
sed -i '\|^#include <linux/if.h>|i #define _UAPI_LINUX_SOCKET_H' psutil/psutil/arch/linux/net.c
cat > psutil/psutil/arch/posix/users.c <<'C'
#include <Python.h>
PyObject *psutil_users(PyObject *self, PyObject *args) {
    PyErr_SetString(PyExc_NotImplementedError, "utmpx is unavailable on HarmonyOS");
    return NULL;
}
C
compile psutil cc -fvisibility=default -DPSUTIL_POSIX=1 -DPSUTIL_LINUX=1 -DPSUTIL_SIZEOF_PID_T=4 -DPSUTIL_VERSION=722 \
  psutil/psutil/{_psutil_linux.c,arch/{all,posix,linux}/*.c}
compile zstandard cc -Izstandard/c-ext -Izstandard/zstd -DZSTD_SINGLE_FILE -DZSTDLIB_VISIBLE= -DZDICTLIB_VISIBLE= \
  -DZSTDERRORLIB_VISIBLE= -DZDICT_QSORT=ZDICT_QSORT_C90 zstandard/c-ext/backend_c.c
cython -3 -I pyyaml/lib -o pyyaml/yaml/_yaml.c pyyaml/yaml/_yaml.pyx
compile yaml cc -Ilibyaml/include -DYAML_VERSION_MAJOR=0 -DYAML_VERSION_MINOR=2 -DYAML_VERSION_PATCH=5 \
  '-DYAML_VERSION_STRING="0.2.5"' libyaml/src/*.c pyyaml/yaml/_yaml.c
compile greenlet cxx -std=c++17 greenlet/src/greenlet/greenlet.cpp
compile kiwisolver cxx -std=c++17 -Ikiwisolver -I"$("$HOST_PYTHON" -c 'import cppy;print(cppy.get_include())')" kiwisolver/py/src/*.cpp
compile contourpy cxx -std=c++17 -DCONTOURPY_VERSION=1.3.2 -I"$("$HOST_PYTHON" -c 'import pybind11;print(pybind11.get_include())')" contourpy/src/*.cpp
compile rapidfuzz cxx -std=c++17 -Irapidfuzz/extern/rapidfuzz-cpp -Irapidfuzz/src/rapidfuzz \
  rapidfuzz/src/rapidfuzz/{fuzz_cpp,process_cpp_impl,utils_cpp,distance/_initialize_cpp,distance/metrics_cpp}.cxx rapidfuzz/src/rapidfuzz/utils.cpp
./cxx -std=c++17 -Os -c "$SCRIPTS/../node-ohos/libcxx_abi_compat.cc" -o objects/libcxx_abi_compat.o
source "$SCRIPTS/network.sh"
