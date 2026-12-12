#!/usr/bin/env bash
# 扫描清单内每个文件，找出真正的 ELF/PE 二进制（脚本不算）。
set -euo pipefail
R="${NATIVE_ROOT:-/var/tmp/deepseek-harmony-native}"
P="$(cd "$(dirname "$0")/../.." && pwd)"
LIST="${ENGINE_SHIP_LIST:-$P/scripts/engine-ship-files.txt}"
NM="$R/official-engine/node_modules"
python3 - "$NM" "$LIST" <<'PY'
from pathlib import Path
import sys

modules, listing = map(Path, sys.argv[1:])
found = 0
for name in listing.read_text(encoding="utf8").splitlines():
    with (modules / name).open('rb') as source:
        magic = source.read(4)
    if magic in (b'\x7fELF', b'\x00asm') or magic.startswith(b'MZ'):
        print("Unexpected binary:", name)
        found += 1
print("binary files:", found)
sys.exit(bool(found))
PY
