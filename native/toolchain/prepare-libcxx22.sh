#!/usr/bin/env bash
set -euo pipefail
shopt -s nullglob
ROOT=${NATIVE_BASE:-/var/tmp/deepseek-harmony-native}
DEBS_DIR="$ROOT/llvm22-debs"
rm -rf "$DEBS_DIR"
mkdir -p "$DEBS_DIR" "$ROOT/llvm22" "$ROOT/logs"
cd "$DEBS_DIR"
# libc++ 22 的头文件：NDK 自带的 libc++ 15 没有 std::views / ranges 算法，
# Node 24 的 V8 与 src 都依赖它们。
apt-get download libc++-22-dev libc++abi-22-dev > "$ROOT/logs/libcxx22-download.log" 2>&1 || {
  cat "$ROOT/logs/libcxx22-download.log" >&2; exit 1; }
pkgs=(libc++-22-dev_*.deb libc++abi-22-dev_*.deb)
if [ "${#pkgs[@]}" -ne 2 ]; then
  echo "error: expected 2 libc++22 .deb packages, found ${#pkgs[@]}" >&2
  exit 1
fi
for package in "${pkgs[@]}"; do dpkg-deb -x "$package" "$ROOT/llvm22"; done
ls "$ROOT/llvm22/usr/include/c++/v1" | head -3
echo LIBCXX22_READY
