#!/usr/bin/env bash
# Check the actual ARM64 inputs before replacing any previously staged file.
set -euo pipefail
export LC_ALL=C
src=$1
fallback=$2
shift 2
readelf_cmd=("$@")
check() {
  local name=$1 lib="$src/$1" header symbols symbol
  shift
  if [[ ! -f "$lib" && -n "$fallback" ]]; then
    lib="$fallback/$name"
    [[ -f "$lib" ]] || return 0
  fi
  [[ -s "$lib" ]] || { echo "Missing IEC library: $lib" >&2; exit 1; }
  header=$("${readelf_cmd[@]}" -h "$lib")
  [[ $header =~ Machine:[[:space:]]+AArch64 && $header =~ Type:[[:space:]]+DYN && $header =~ Class:[[:space:]]+ELF64 ]] ||
    { echo "$lib: expected ARM64 ELF64 shared library" >&2; exit 1; }
  symbols=$("${readelf_cmd[@]}" -W --dyn-syms "$lib" |
    awk '$4 == "FUNC" && $5 == "GLOBAL" && $6 == "DEFAULT" && $7 ~ /^[0-9]+$/ {print $8}')
  for symbol in "$@"; do
    grep -Fxq "$symbol" <<<"$symbols" || {
      echo "$lib: missing defined function $symbol. Rebuild the command library." >&2
      exit 1
    }
  done
}
check libnode.so iec_node_main __wrap_kill
check libbash.so iec_bash_main __wrap_read __wrap___read_chk
check libtoybox.so bsh_toybox_main __wrap_read __wrap___read_chk
check libpython.so Py_BytesMain __wrap_kill __wrap_read __wrap___read_chk \
  PyInit__bz2 PyInit__sqlite3 PyInit__lzma
check libopenssh.so iec_ssh_main iec_scp_main iec_sftp_main iec_ssh_keygen_main \
  iec_ssh_agent_main iec_ssh_add_main iec_ssh_keyscan_main
