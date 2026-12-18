#!/usr/bin/env bash
# Host-only. Build the component runtime next to the WAMR Node bridge.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
out=${1:?usage: bash stage.sh OUTPUT_DIRECTORY}
archive=${JSCO_ARCHIVE:-${TMPDIR:-/tmp}/ph-jsco-0.2.0-preview.0.tgz}
if [[ ! -f "$archive" ]]; then
    tmp=$(mktemp "${archive}.XXXXXXXX")
    trap 'rm -f -- "$tmp"' EXIT
    curl -fsSL --proto '=https' --retry 3 -o "$tmp" \
        https://registry.npmjs.org/@pavelsavara/jsco/-/jsco-0.2.0-preview.0.tgz
    python3 "$here/stage.py" "$tmp" "$out"
    mv -- "$tmp" "$archive"
else
    python3 "$here/stage.py" "$archive" "$out"
fi
install -m 0644 "$here/component.mjs" "$out/"
