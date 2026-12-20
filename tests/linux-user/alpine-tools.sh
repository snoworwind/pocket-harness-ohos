#!/usr/bin/env bash
# Optional second stage of build_linuxuser.sh. Only the package downloader
# needs networking. No guest programs run until the SDK is in the offline box.
set -euo pipefail
container=${1:?expected the isolated build container ID}
shift
[[ $(docker inspect -f '{{len .NetworkSettings.Networks}}' "$container") == 0 ]]
docker run --rm --security-opt=no-new-privileges alpine:3.22.2 sh -ec '
    cd /tmp
    mkdir sdk
    mirror=https://dl-cdn.alpinelinux.org/alpine/v3.22
    apk --root /tmp/sdk --arch aarch64 --keys-dir /usr/share/apk/keys/aarch64 \
        --repository "$mirror/main" --repository "$mirror/community" \
        --initdb --no-scripts add busybox busybox-binsh make gcc g++ musl-dev \
        nodejs npm python3 sqlite bash coreutils sed grep gawk findutils diffutils \
        git zstd tar gzip xz go jq binutils >&2
    tar cf - sdk
' | docker exec -i "$container" bash -ec 'mkdir /tmp/alpine; tar -C /tmp/alpine -xf -'
docker exec -i "$container" python3 - <<'PY'
import os
from pathlib import Path
root = Path('/tmp/alpine/sdk')
# apk on the downloader uses absolute symlinks. The device uses --link-root.
for link in root.rglob('*'):
    if link.is_symlink() and os.readlink(link).startswith('/'):
        target = os.path.relpath(root / os.readlink(link)[1:], link.parent)
        link.unlink()
        link.symlink_to(target)
# test.sh has already stopped its root-owned server.
for path in (Path('/tmp/exec_service.sock'), Path('/tmp/tty_service.sock')):
    if path.is_socket():
        path.unlink()
PY
docker exec -w /repo/native/iec "$container" cc -std=gnu11 -fPIC -shared \
    -D_GNU_SOURCE -DINT_PRELOAD -DIEC_KILL_STANDIN -Icommon exec/shim.c \
    common/rpc.c common/sock_client.c -pthread -o /tmp/host-lib/exec-kill.so
docker exec -i -u 1000:1000 -w /tmp/host-lib "$container" bash -es -- "$@" <<'SH'
log=$(mktemp)
/repo/native/iec/build-cmake/dist/iec_server >"$log" 2>&1 &
server=$!
trap 'kill -KILL "$server" 2>/dev/null || true; wait "$server" 2>/dev/null || true' EXIT
for i in {1..100}; do
    [[ -S /tmp/exec_service.sock && -S /tmp/tty_service.sock ]] && break
    sleep .05
done
kill -0 "$server" || { tail "$log"; exit 1; }
timeout 75 env IEC_SYSROOT="$PWD" IEC_JOB=52 LD_PRELOAD="$PWD/exec-kill.so" \
    python3 /repo/tests/linux-user/alpine-cancel.py /tmp/alpine/sdk "$server"
python3 /repo/tests/linux-user/alpine-tools.py /tmp/alpine/sdk "$@" || { tail "$log"; exit 1; }
SH
