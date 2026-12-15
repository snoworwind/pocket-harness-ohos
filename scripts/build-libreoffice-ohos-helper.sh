#!/usr/bin/env bash
# Build the DeepSeek headless worker as an IEC-loadable OHOS ARM64 library.
#
# KIT_REVISION overrides the pinned commit; KIT_REVISION= (empty) skips the
# revision check, which is what a tarball checkout needs.
set -euo pipefail

if [[ $# -ne 3 ]]; then
  echo "Usage: OHOS_SDK=... OHOS_LLVM_BIN=... $0 <LibreOffice-core> <dsh-libreoffice-kit> <output-directory>" >&2
  exit 2
fi

: "${OHOS_SDK:?Point OHOS_SDK at the OpenHarmony SDK containing native/sysroot}"
: "${OHOS_LLVM_BIN:?Point OHOS_LLVM_BIN at the OHOS Clang 22 tools using libc++ 22 and __n1}"
core=$1
kit=$2
out=$3
kit_revision="${KIT_REVISION-103dba4b8ac104f1fed096b6adc534057419f56a}"

if [[ -d "$kit/.git" && -n "$kit_revision" ]] &&
   { [[ $(git -C "$kit" rev-parse HEAD) != "$kit_revision" ]] ||
     [[ -n $(git -C "$kit" status --porcelain -- engine) ]]; }; then
  echo "Use a clean DeepSeek LibreOfficeKit checkout at $kit_revision (set KIT_REVISION= to skip)" >&2
  exit 2
fi

mkdir -p "$out"
library=$(mktemp "$out/.libdshoffice.XXXXXX")
worker_source=$(mktemp -d "$out/.worker-source.XXXXXX")
project=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
trap 'rm -f -- "$library" "$worker_source/worker.cxx"; rmdir -- "$worker_source"' EXIT
cp "$kit/engine/native/worker.cxx" "$worker_source/worker.cxx"
sed 's/\r$//' "$project/native/libreoffice/worker-ohos.patch" | patch -d "$worker_source" -p1

prefix_map_flags=(
  "-ffile-prefix-map=$core=/build/libreoffice/core"
  "-ffile-prefix-map=$kit=/build/libreoffice/kit"
  "-ffile-prefix-map=$out=/build/libreoffice/out"
  "-ffile-prefix-map=$project=/build/pocket-harness"
  "-ffile-prefix-map=$OHOS_SDK=/build/ohos/sdk"
)
if [[ -n "${LO_WORK:-}" ]]; then
  prefix_map_flags+=("-ffile-prefix-map=$LO_WORK=/build/libreoffice")
fi
if [[ -n "${HOME:-}" ]]; then
  prefix_map_flags+=("-ffile-prefix-map=$HOME=/build/home")
fi

"$OHOS_LLVM_BIN/clang++" --target=aarch64-linux-ohos \
  --sysroot="$OHOS_SDK/native/sysroot" -fuse-ld=lld -Qunused-arguments \
  "${prefix_map_flags[@]}" \
  -std=c++17 -O2 -fPIC -fstack-protector-strong -D_FORTIFY_SOURCE=2 -fvisibility=hidden -shared \
  -Wl,--no-undefined,-z,relro,-z,now,-soname,libdshoffice.so \
  -I"$core/include" -I"$worker_source" -I"$kit/engine/native" -x c++ - -ldl -o "$library" <<'CPP'
#include <cstddef>
#include <cxxabi.h>
#include <dlfcn.h>
#if !defined(__OHOS__) || _LIBCPP_VERSION / 10000 != 22
#error LibreOffice requires OHOS and libc++ 22
#endif
using std::__n1::size_t;

#define main dsh_native_worker_main
#include "worker.cxx"
#undef main

extern "C" __attribute__((visibility("default")))
int iec_libreoffice_main(int argc, char **argv)
{
    Dl_info library{};
    if (!dladdr(reinterpret_cast<const void*>(&iec_libreoffice_main), &library) || !library.dli_fname)
        return 2;
    const auto libraryDir = fs::path(library.dli_fname).parent_path();
    if (!libraryDir.is_absolute() ||
        setenv("POCKET_HARNESS_LO_LIBRARY_DIR", pathUtf8(libraryDir).c_str(), 1) != 0 ||
        setenv("POCKET_HARNESS_LO_LIBRARY_URL", fileUrl(pathUtf8(libraryDir)).c_str(), 1) != 0)
        return 2;
    return dsh_native_worker_main(argc, argv);
}
CPP

mv -f -- "$library" "$out/libdshoffice.so"
