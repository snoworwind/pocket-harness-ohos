#!/usr/bin/env bash
set -euo pipefail
R=${NATIVE_BASE:-/var/tmp/deepseek-harmony-native}
TARGET=${TARGET:-aarch64-linux-ohos}
SDK_CLANG="$R/sdk/native/llvm/bin/clang"
if [ -n "${CLANG_LIB_DIR:-}" ]; then
  LIB="$CLANG_LIB_DIR"
elif [ -x "$SDK_CLANG" ]; then
  RESOURCE_DIR="$("$SDK_CLANG" -print-resource-dir)"
  LIB="$RESOURCE_DIR/lib/$TARGET"
else
  echo "error: missing SDK clang at $SDK_CLANG (or set CLANG_LIB_DIR)" >&2
  exit 1
fi
[ -f "$LIB/clang_rt.crtbegin.o" ] && [ -f "$LIB/clang_rt.crtend.o" ] || {
  echo "error: compiler-rt crt objects not found under $LIB" >&2
  exit 1
}
# 上游 clang 驱动会找 GCC 风格的 crtbeginS/crtendS；OHOS 工具链只带 compiler-rt 版本。
ln -sfn clang_rt.crtbegin.o "$LIB/crtbeginS.o"
ln -sfn clang_rt.crtend.o "$LIB/crtendS.o"
ls -la "$LIB/crtbeginS.o" "$LIB/crtendS.o"
echo CRT_ALIASES_READY
