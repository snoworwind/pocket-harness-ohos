#!/usr/bin/env bash
# Pack an existing OHOS Node bridge and the pinned component runtime. No engine
# tree, Node rebuild or manifest update required. Paths may be outside the repo:
# JSCO_ARCHIVE=/tmp/components/jsco.tgz WASM_NODE_WORK=/tmp/node \
#   bash scripts/pack-wasm-bridge.sh /tmp/wasm-bridge.tar.zst
set -euo pipefail
export LC_ALL=C
umask 022
fail() { echo "pack-wasm-bridge: $*" >&2; exit 1; }
[[ $# -le 1 ]] || fail 'usage: bash pack-wasm-bridge.sh [OUTPUT.tar.zst]'
[[ ${LIB_ARCH:-arm64-v8a} == arm64-v8a ]] || fail 'expected OHOS ARM64'
project=${PROJECT:-$(cd "$(dirname "$0")/.." && pwd)}
build=${WASM_NODE_WORK:-$project/native/iec/build/wasm-node}/ohos
out=${1:-$project/entry/src/main/resources/rawfile/tools/wasm-bridge.tar.zst}
[[ $out == *.tar.zst && ! -d $out ]] || fail "expected a .tar.zst file: $out"
[[ -s $build/harmony_wasm.node && -s $build/wasm-node.cjs ]] || \
    fail "missing Node bridge in $build; run bash native/wasm-node/build.sh first"
cmp -s "$build/wasm-node.cjs" "$project/native/wasm-node/wasm-node.cjs" || \
    fail 'stale wasm-node.cjs; rebuild the native bridge and wrapper together'
reader=${READELF:-$(command -v readelf || command -v llvm-readelf || true)}
[[ -n $reader ]] || fail 'please install binutils or llvm-readelf'

# Stage only the two matched build outputs, never host binaries or npm test deps.
mkdir -p -- "$(dirname "$out")"
work=$(mktemp -d -- "${out}.XXXXXXXX")
trap 'rm -rf -- "$work"' EXIT
mkdir "$work/bin" "$work/harmony"
install -m 0644 "$build/wasm-node.cjs" "$build/harmony_wasm.node" "$work/harmony/"
addon=$work/harmony/harmony_wasm.node
"$reader" -h "$addon" | grep -F AArch64 >/dev/null || fail 'not an AArch64 addon'
"$reader" -W --dyn-syms "$addon" | grep -E 'GLOBAL +DEFAULT +[0-9]+ +napi_register_module_v1$' >/dev/null || \
    fail 'missing N-API registration export'
[[ $("$reader" -Wd "$addon" | awk '/\(NEEDED\)/ {print $NF}') == '[libc.so]' ]] || \
    fail 'unexpected OHOS addon dependencies (expected only libc.so)'
bash "$project/native/wasm-component/stage.sh" "$work/harmony/component"

# IEC resolves /bin/sh and the Node launcher under the current versioned sysroot.
# Opt in for this child only; -r also works without the normal NODE_OPTIONS.
cat > "$work/bin/wasm-component" <<'SH'
#!/bin/sh
: "${IEC_SYSROOT:?wasm-component requires the IEC runtime}"
export IEC_WASM_NODE=1
exec "$IEC_SYSROOT/bin/node" --jitless --disallow-code-generation-from-strings \
  -r "$IEC_SYSROOT/harmony/wasm-node.cjs" "$IEC_SYSROOT/harmony/component/component.mjs" "$@"
SH
chmod 0755 "$work/bin/wasm-component"

# No shared directory entries: the other runtime archives also unpack into bin/.
tar --format=gnu --mtime=@0 --owner=0 --group=0 --numeric-owner -C "$work" -cf - \
    bin/wasm-component harmony/wasm-node.cjs harmony/harmony_wasm.node \
    harmony/component/{component.mjs,jsco.mjs,LICENSE,THIRD-PARTY-NOTICES.TXT} \
    | zstd -15 -q -o "$work/bridge.zst"
zstd -qt "$work/bridge.zst"
mv -fT -- "$work/bridge.zst" "$out"
sha256sum -- "$out"
