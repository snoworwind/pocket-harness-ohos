#!/usr/bin/env bash
# Run from the configured OpenSSH source directory. Each CLI owns its own
# cleanup_exit, progress flags and libssh callbacks. Resolving those globally
# could e.g. run scp cleanup in the agent. Leave libc/IEC and libcrypto/zlib
# references unresolved until the final shared link.
set -euo pipefail
support=$(cd "$(dirname "$0")" && pwd)
ld=$1
objcopy=$2
make -j"${JOBS:-4}" -f Makefile -f "$support/clients.mk" SSH_PROGRAM=ssh iec-clients

echo '{ global:' > iec.map
while read -r cmd objects; do
    entry=iec_${cmd//-/_}_main
    read -ra inputs <<<"$objects"
    "$ld" -r -o "$cmd.partial.o" "${inputs[@]}" \
        --start-group libssh.a openbsd-compat/libopenbsd-compat.a --end-group
    "$objcopy" --keep-global-symbol=main "$cmd.partial.o" "$cmd.local.o"
    "$objcopy" --redefine-sym "main=$entry" "$cmd.local.o" "$cmd.iec.o"
    echo "    $entry;" >> iec.map
done < iec-clients.list
echo 'local: *; };' >> iec.map
