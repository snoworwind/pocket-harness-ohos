#!/usr/bin/env bash
# Build the bundled ARM64 command in a fresh Ubuntu container.
set -euo pipefail
repo=$(cd "$(dirname "$0")/../../../.." && pwd)
if [[ -n ${QEMU_ARCHIVE:-} ]]; then
    QEMU_ARCHIVE=$(realpath "$QEMU_ARCHIVE")
fi
sdk=$(realpath "${OHOS_SDK:?set OHOS_SDK to a directory containing native/}/native")
[[ -x "$sdk/llvm/bin/clang" && -d "$sdk/sysroot" ]]
out=${LINUXUSER_OUT:-$(mktemp -d)}
mkdir -p "$out"
out=$(realpath "$out")
if [[ -n $(find "$out" -mindepth 1 -maxdepth 1 -print -quit) ]]; then
    echo 'Choose an empty LINUXUSER_OUT directory' >&2
    exit 1
fi
container=$(docker run -d --security-opt=no-new-privileges \
    --mount "type=bind,src=$sdk,dst=/sdk/native,readonly" ubuntu:24.04 sleep infinity)
trap 'docker rm -f "$container" >/dev/null' EXIT
cd "$repo"
support=native/iec/scripts/optional/linuxuser
tar -cf - native/iec/{CMakeLists.txt,main.cpp,common,compat,exec,fs,loader,logger,misc,tty} \
    native/iec/tools/{exec_session_selftest.cpp,embed_file.py} native/iec/assets/cacert.pem \
    native/iec/platform/ohos/har/src/main/cpp \
    native/iec/scripts/{lib/ohos-toolchain.sh,lib/linuxuser-{source,id}.sh,test_linuxuser_host.sh,test_exec_session.sh} \
    "$support" tests/linux-user | docker exec -i "$container" bash -ec \
    'mkdir /repo; tar -C /repo -xf -; find /repo -type f -exec sed -i "s/\\r$//" {} +'
if [[ -n ${QEMU_ARCHIVE:-} ]]; then
    docker cp "$QEMU_ARCHIVE" "$container:/tmp/src.tar.xz"
fi
docker exec "$container" bash "/repo/$support/sources.sh"
docker network disconnect bridge "$container"
docker exec -e JOBS="${JOBS:-6}" "$container" bash "/repo/$support/build.sh"
if [[ ${LINUXUSER_TEST_ALPINE:-0} == 1 ]]; then
    bash tests/linux-user/alpine-tools.sh "$container"
fi
docker cp "$container:/out/." "$out/"
echo "Verified ARM64 QEMU, IEC service, NCP loader and guests: $out"
