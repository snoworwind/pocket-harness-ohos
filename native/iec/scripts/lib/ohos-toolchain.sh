# Shared by env.sh.example and the isolated QEMU build. The caller sets
# IEC_ROOT, PARENT and OHOS_SDK. Keep unrelated tool defaults out of this file.
CLANG="${CLANG:-$OHOS_SDK/native/llvm/bin/clang}"
CLANG_DIR="${CLANG_DIR:-$(dirname "$CLANG")}"
CLANGXX="${CLANGXX:-$CLANG_DIR/clang++}"
TARGET="${TARGET:-aarch64-linux-ohos}"
SYSROOT="${SYSROOT:-$OHOS_SDK/native/sysroot}"
# 统一映射构建路径，避免把构建机绝对路径与用户名嵌入产物二进制。
IEC_PREFIX_MAP_FLAGS="${IEC_PREFIX_MAP_FLAGS:--ffile-prefix-map=$IEC_ROOT=/build/iec -ffile-prefix-map=$PARENT=/build/src -ffile-prefix-map=$OHOS_SDK=/build/ohos/sdk -ffile-prefix-map=$HOME=/build/home}"
export CLANG CLANG_DIR CLANGXX TARGET SYSROOT IEC_PREFIX_MAP_FLAGS
