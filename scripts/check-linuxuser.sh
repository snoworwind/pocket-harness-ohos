#!/usr/bin/env bash
# Called before installing a prebuilt library or replacing the staged runtime.
set -euo pipefail
export LC_ALL=C
lib=${1:?expected libqemu-aarch64.so}
shift
fail() { echo "ARM64 QEMU: $lib $*，请运行 build_linuxuser.sh" >&2; exit 1; }
[[ -s "$lib" ]] || fail "缺失或为空"
(( $# )) || fail "需要 readelf 或 llvm-readelf 校验入口"
header=$("$@" -h "$lib") || fail "无法读取 ELF"
[[ $header =~ Machine:[[:space:]]+AArch64 && $header =~ Type:[[:space:]]+DYN && $header =~ Class:[[:space:]]+ELF64 ]] ||
  fail "需要 ARM64 ELF64 共享库"
symbols=$("$@" -W --dyn-syms "$lib") || fail "无法读取动态符号"
for entry in qemu_entry iec_linux_main; do
  grep -E "FUNC +GLOBAL +DEFAULT +[0-9]+ +$entry$" <<<"$symbols" >/dev/null || fail "缺少 $entry"
done
id=$(bash "$(dirname "$0")/../native/iec/scripts/lib/linuxuser-id.sh")
grep -aFq "$id" "$lib" || fail "源码指纹缺失或不匹配（QEMU 版本、补丁或 IEC 适配已变化）"
