# Copy to a file you source before running native/libreoffice/build.sh, or
# export the variables yourself. Every value below is the script default.

# Where sources, toolchain, logs and build output live. About 25 GB are needed.
# Use a neutral root without personal usernames so compiled binaries and
# generated config resources (versionrc, main.xcd) do not embed host user paths.
export LO_WORK="${LO_WORK:-/build/libreoffice}"

# OpenHarmony SDK root that contains native/sysroot. Required.
# Get it from https://repo.huaweicloud.com/openharmony/os/6.1.1-LTS/
# (ohos-sdk-windows_linux-public.tar.gz, then linux/native-*.zip) or from the
# DevEco Studio SDK directory.
export OHOS_SDK="${OHOS_SDK:-/build/ohos/sdk}"

# clang 22 tools. Leave unset to build them in $LO_WORK/toolchain with
# native/libreoffice/prepare-toolchain.sh (recommended).
# export OHOS_LLVM_BIN="$LO_WORK/toolchain/bin"

# LLVM 22 installation used to assemble the toolchain (Ubuntu: llvm-22 packages,
# e.g. from apt.llvm.org or a distro mirror).
export LLVM_PREFIX="${LLVM_PREFIX:-/usr/lib/llvm-22}"

# Python >= 3.11 used by the LibreOffice build side.
export PYTHON="${PYTHON:-python3}"

# Parallel compiler jobs. Keep it at or below physical cores; LibreOffice C++
# compilation uses roughly 1.5-2 GB of RAM per job.
export JOBS="${JOBS:-$(nproc)}"

# Pinned sources. Override the repositories when a mirror is faster.
export LO_CORE_REVISION="${LO_CORE_REVISION:-4f8889f928840ed79f608083640e178becc96292}"
export LO_CORE_TARBALL_SHA256="${LO_CORE_TARBALL_SHA256:-bbdf40253c7789cf6847aceb4638cbd4339a12a392ec171fd5972bfd48ef4575}"
export AIRWORD_REVISION="${AIRWORD_REVISION:-3c4c0a9a2b79879704d6f7ba1b40c3b05ad6a93c}"
export KIT_REVISION="${KIT_REVISION:-103dba4b8ac104f1fed096b6adc534057419f56a}"
# export DOWNLOAD_PROXY="https://gh-proxy.com"   # optional, for the core tarball
# export AIRWORD_REPO="https://gitcode.com/Andy88/Harmony-LibreOffice.git"
# export KIT_REPO="https://github.com/deepseek-ai/dsh-libreoffice-kit.git"

# Set to 0 to omit PDFium and PDF page rasterization.
export LO_ENABLE_PDFIUM="${LO_ENABLE_PDFIUM:-1}"
