#!/usr/bin/env bash
# Same relative names and LF bytes on the build machine and in the container.
# Keep the ID in .rodata so copying just the stripped .so is sufficient.
set -euo pipefail
export LC_ALL=C
cd "$(dirname "$0")/../.."
hash=(sha256sum)
if ! command -v sha256sum >/dev/null; then hash=(shasum -a 256); fi
{
    for file in scripts/lib/linuxuser-{id,source}.sh scripts/lib/ohos-toolchain.sh \
        scripts/optional/linuxuser/{sources.sh,deps.sh,build.sh,qemu.patch,iec_*.[ch]} \
        common/{*.h,rpc.c,sock_client.c} fs/*.[ch] exec/shim.c; do
        printf '%s\0' "$file"
        sed 's/\r$//' "$file" | "${hash[@]}"
    done
} | "${hash[@]}" | awk '{print "IEC_LINUXUSER_SHA256=" $1}'
