#!/usr/bin/env bash
# 把 WSL 里交叉编译出的鸿蒙原生库和官方引擎打包进应用工程。
#
# 用法（在 WSL 内）：
#   bash scripts/pack-native.sh            # 缺任何原生库就失败
#   bash scripts/pack-native.sh --partial  # 缺库时跳过并报告（用于分阶段验证）
#
# 输入：
#   $NATIVE_ROOT/iec/platform/ohos/har/libs/arm64-v8a/*.so   交叉编译产物
#   $NATIVE_ROOT/official-engine/node_modules                官方引擎依赖树
#   $ENGINE_SHIP_LIST                                        精简后的待打包文件清单
# 输出：
#   entry/libs/arm64-v8a/*.so                                随 HAP 安装的原生库
#   entry/src/main/resources/rawfile/tools/official-engine.tar.gz
#   entry/src/main/resources/rawfile/tools/runtime-manifest.json
set -euo pipefail

NATIVE_ROOT="${NATIVE_ROOT:-/var/tmp/deepseek-harmony-native}"
PROJECT="${PROJECT:-$(cd "$(dirname "$0")/.." && pwd)}"
LIB_ARCH="${LIB_ARCH:-arm64-v8a}"
case "$LIB_ARCH" in
  arm64-v8a) ELF_MACHINE=AArch64 ;;
  x86_64) ELF_MACHINE='Advanced Micro Devices X86-64' ;;
  *) echo "Unsupported library ABI: $LIB_ARCH" >&2; exit 1 ;;
esac
LIB_SRC="$NATIVE_ROOT/iec/platform/ohos/har/libs/$LIB_ARCH"
WORK="$NATIVE_ROOT/pack"
PARTIAL=0
[ "${1:-}" = "--partial" ] && PARTIAL=1

# Only the isolated CI staging tree may reuse an already verified set of assets.  # CI selection
pack_part() { [[ ${1:?} && ( $selection == all || " $selection " == *" $1 "* ) ]]; }  # CI selection
selection=all  # CI selection
if [[ ${1:-} == --incremental ]]; then  # CI selection
  selection=${2:?missing component list}  # CI selection
  [[ $LIB_ARCH == arm64-v8a && -f /work/base/base.json ]] || exit 1  # CI selection
fi  # CI selection
ENGINE_VERSION="0.3.0-rc.5"
source "$PROJECT/native/iec/scripts/lib/node-version.sh"

fail() { echo "pack-native: $*" >&2; exit 1; }
note() { echo "pack-native: $*"; }
if command -v readelf >/dev/null 2>&1; then
  READELF=(readelf)
elif command -v llvm-readelf >/dev/null 2>&1; then
  READELF=(llvm-readelf)
elif command -v xcrun >/dev/null 2>&1 && xcrun --find llvm-readelf >/dev/null 2>&1; then
  READELF=(xcrun llvm-readelf)
else
  READELF=()
fi
if [ "$LIB_ARCH" = arm64-v8a ]; then
  # QEMU is used both by the linux launcher and by direct ELF dispatch.
  # Validate it before removing the previous output, even for --partial.
  bash "$PROJECT/scripts/check-linuxuser.sh" "$LIB_SRC/libqemu-aarch64.so" "${READELF[@]}"
  fallback=""
  if [[ $PARTIAL == 1 ]]; then fallback="$PROJECT/entry/libs/$LIB_ARCH"; fi
  bash "$PROJECT/scripts/check-iec-libs.sh" "$LIB_SRC" "$fallback" "${READELF[@]}"
  if [ -z "${LO_WORK:-}" ]; then
    if [ -d /build/libreoffice ] || [ ! -d "$HOME/lo-ohos" ]; then
      LO_WORK=/build/libreoffice
    else
      LO_WORK="$HOME/lo-ohos"
      note "警告：回退使用 $LO_WORK（建议迁移到固定构建目录 /build/libreoffice 以避免产物嵌入用户名）"
    fi
  fi
  OFFICE_NATIVE_INSDIR="${OFFICE_NATIVE_INSDIR:-$LO_WORK/src/core/instdir}"
  OFFICE_NATIVE_WORKER="${OFFICE_NATIVE_WORKER:-$LO_WORK/out/libdshoffice.so}"
  if pack_part office; then  # CI selection
  if [ ! -f "$OFFICE_NATIVE_INSDIR/program/libsofficeapp.so" ] || [ ! -f "$OFFICE_NATIVE_WORKER" ]; then
    fail "ARM64 安装包需要 LibreOffice；先运行 native/libreoffice/build.sh，或设置 OFFICE_NATIVE_INSDIR 和 OFFICE_NATIVE_WORKER 指向已构建产物"
  fi
  fi  # CI selection
  if pack_part engine; then  # CI selection
  KIT_PACKAGE="$NATIVE_ROOT/official-engine/node_modules/@deepseek-ai/libreoffice-kit/package.json"
  if [ ! -f "$KIT_PACKAGE" ] || ! node -e 'process.exit(require(process.argv[1]).version === "0.2.5" ? 0 : 1)' "$KIT_PACKAGE"; then
    fail "ARM64 引擎依赖需要 @deepseek-ai/libreoffice-kit@0.2.5，请更新 official-engine 依赖快照"
  fi
  fi  # CI selection
elif [ -n "${OFFICE_NATIVE_INSDIR:-}${OFFICE_NATIVE_WORKER:-}" ]; then
  fail "鸿蒙 LibreOffice 目前需要 arm64-v8a"
fi
file_size() { stat -Lc%s "$1" 2>/dev/null || stat -Lf%z "$1"; }

# name|library|entry|arity|elf-stub
# 最后一列非空表示该命令同时需要 ELF 启动桩：bin/<name> 是真正的 ELF（Go 的
# os/exec 直接 execve 才能执行），启动器写到 bin/<name>.iecso。git-lfs 与 gh 都用
# Go 的 os/exec 调 `git`，没有桩时会报 exec format error。
COMMANDS='bash|libbash.so|iec_bash_main|3
sh|libbash.so|iec_bash_main|3
toybox|libtoybox.so|bsh_toybox_main
node|libnode.so|iec_node_main
npm|libnode.so|iec_npm_main
npx|libnode.so|iec_npx_main
pnpm|libnode.so|iec_pnpm_main
python|libpython.so|Py_BytesMain
python3|libpython.so|Py_BytesMain
pip|libpython.so|iec_pip_main
tar|libbsdtar.so|iec_bsdtar_main
cpio|libbsdcpio.so|iec_bsdcpio_main
unzip|libbsdunzip.so|iec_bsdunzip_main
zip|libzipcmd.so|iec_zip_main
rg|librg.so|iec_rg_main
git|libgit.so|iec_git_main
git-upload-pack|libgit.so|iec_git_main
git-receive-pack|libgit.so|iec_git_main
git-remote-http|libgit-remote-http.so|iec_git_remote_http_main
git-remote-https|libgit-remote-http.so|iec_git_remote_http_main
git-lfs|libgitlfscmd.so|iec_gitlfs_main
curl|libcurlcmd.so|iec_curl_main
jq|libjqcmd.so|iec_jq_main
bc|libbccmd.so|iec_bc_main
nc|libnc.so|iec_nc_main
hexdump|libhexdump.so|iec_hexdump_main
diff|libdiff.so|iec_diff_main
ssh|libopenssh.so|iec_ssh_main
scp|libopenssh.so|iec_scp_main
sftp|libopenssh.so|iec_sftp_main
ssh-keygen|libopenssh.so|iec_ssh_keygen_main
ssh-agent|libopenssh.so|iec_ssh_agent_main
ssh-add|libopenssh.so|iec_ssh_add_main
ssh-keyscan|libopenssh.so|iec_ssh_keyscan_main
less|liblesscmd.so|iec_less_main
more|liblesscmd.so|iec_less_main
vi|libvimcmd.so|iec_vim_main
vim|libvimcmd.so|iec_vim_main
gh|libghcmd.so|iec_gh_main
openssl|libopensslcmd.so|iec_openssl_main
tree|libtreecmd.so|iec_tree_main
sqlite3|libsqlite3cmd.so|iec_sqlite3_main
rsync|librsynccmd.so|iec_rsync_main
xz|libxzcmd.so|iec_xz_main
unxz|libxzcmd.so|iec_xz_main
xzcat|libxzcmd.so|iec_xz_main
lzma|libxzcmd.so|iec_xz_main
unlzma|libxzcmd.so|iec_xz_main
lzcat|libxzcmd.so|iec_xz_main
zstd|libzstdcmd.so|iec_zstd_main
unzstd|libzstdcmd.so|iec_zstd_main
zstdcat|libzstdcmd.so|iec_zstd_main'

# 新命令构建脚本目前只产出 arm64 版本。
ARM64_COMMANDS='bzip2|libbzip2cmd.so|iec_bzip2_main
bunzip2|libbzip2cmd.so|iec_bzip2_main
bzcat|libbzip2cmd.so|iec_bzip2_main
shfmt|libshfmtcmd.so|iec_shfmt_main
yq|libyqcmd.so|iec_yq_main
bat|libbatcmd.so|iec_bat_main
grep|libgrepcmd.so|iec_grep_main
egrep|libgrepcmd.so|iec_egrep_main
fgrep|libgrepcmd.so|iec_fgrep_main
wasm|libwasmcmd.so|iec_wasm_main
wat2wasm|libwasmtools.so|iec_wat2wasm_main
wasm2wat|libwasmtools.so|iec_wasm2wat_main
wasm-objdump|libwasmtools.so|iec_wasm_objdump_main
wasm-validate|libwasmtools.so|iec_wasm_validate_main
wasm-strip|libwasmtools.so|iec_wasm_strip_main
wasm-opt|libwasmtools.so|iec_wasm_opt_main
linux|libqemu-aarch64.so|iec_linux_main'

# libarchive.so.13 不是命令行工具，而是 archive_extract.cpp 用 dlopen 加载的共享库：
# 设备上的 unpackResource()（首次启动解官方引擎和 npm）少了它就会返回非 0。
# libgit-remote-http.so 同时承载 git-remote-http 与 git-remote-https 两个启动器。
LIBS='libbash.so libtoybox.so libbsdtar.so libbsdcpio.so libbsdunzip.so libzipcmd.so libnode.so libpython.so librg.so libarchive.so.13 libgit.so libgit-remote-http.so libgitlfscmd.so libcurlcmd.so libjqcmd.so libbccmd.so libnc.so libhexdump.so libdiff.so libopenssh.so liblesscmd.so libvimcmd.so libghcmd.so libopensslcmd.so libtreecmd.so libsqlite3cmd.so librsynccmd.so libxzcmd.so libzstdcmd.so'
if [ "$LIB_ARCH" = arm64-v8a ]; then
  COMMANDS="$COMMANDS"$'\n'"$ARM64_COMMANDS"
  LIBS="$LIBS libbzip2cmd.so libshfmtcmd.so libyqcmd.so libbatcmd.so libgrepcmd.so libwasmcmd.so libwasmtools.so libqemu-aarch64.so"
fi

if pack_part engine; then  # CI selection
ENGINE_PACKAGE="$NATIVE_ROOT/official-engine/node_modules/@deepseek-ai/dsh/package.json"
FOUND_ENGINE_VERSION=$(node -p 'require(process.argv[1]).version' "$ENGINE_PACKAGE") \
  || fail "无法读取官方引擎版本：$ENGINE_PACKAGE"
[ "$FOUND_ENGINE_VERSION" = "$ENGINE_VERSION" ] \
  || fail "引擎版本不匹配：需要 $ENGINE_VERSION，实际为 $FOUND_ENGINE_VERSION"

fi  # CI selection
if [ -f "$LIB_SRC/libnode.so" ]; then
  if ! grep -a -F -q "node.js/v$NODE_VERSION" "$LIB_SRC/libnode.so"; then
    FOUND_NODE_STR="$(grep -a -o -E 'node\.js/v[0-9]+\.[0-9]+\.[0-9]+' "$LIB_SRC/libnode.so" | head -n 1 || true)"
    fail "libnode.so 版本不匹配：需要 v$NODE_VERSION（见 node-version.sh），实际为 ${FOUND_NODE_STR:-未知}（$LIB_SRC/libnode.so）；请检查 NATIVE_ROOT 是否指向对应 Node $NODE_VERSION 的构建树"
  fi
fi

mkdir -p "$PROJECT/entry/libs/$LIB_ARCH" \
         "$PROJECT/entry/src/main/resources/rawfile/tools"
# 全量打包时先清理上次残留的 .so（含 LibreOffice 核心库），避免重复运行
# pack-native.sh 时被 stage-libreoffice-ohos.py 报“与已有 HAP 库冲突”。
if pack_part office; then  # CI selection
if [ "$PARTIAL" -eq 0 ]; then
  rm -f "$PROJECT/entry/libs/$LIB_ARCH/"*.so "$PROJECT/entry/libs/$LIB_ARCH/"*.so.*
else
  # 移除旧库，切换目标架构时不保留 ARM64 QEMU。
  rm -f "$PROJECT/entry/libs/$LIB_ARCH/"{liblinuxuser,libdropbear,libsftpcmd}.so
  if [ "$LIB_ARCH" != arm64-v8a ]; then
    rm -f "$PROJECT/entry/libs/$LIB_ARCH/libqemu-aarch64.so"
  fi
fi

fi  # CI selection
missing=()
for lib in $LIBS; do
  if [ ! -f "$LIB_SRC/$lib" ]; then
    missing+=("$lib")
    [ "$PARTIAL" -eq 1 ] && continue
    fail "缺少原生库 $lib（先构建：scripts/optional/build_node.sh 等）"
  fi
  if [ "${#READELF[@]}" -gt 0 ]; then
    "${READELF[@]}" -h "$LIB_SRC/$lib" | grep -F "$ELF_MACHINE" >/dev/null || fail "$lib 的 ELF 架构不匹配 $LIB_ARCH"
  fi
  cp -f "$LIB_SRC/$lib" "$PROJECT/entry/libs/$LIB_ARCH/$lib"
  note "libs/$lib $(file_size "$LIB_SRC/$lib") 字节"
done

# 解包目录名由归档字节和命令清单决定，在归档生成后计算。
TOOLS="$PROJECT/entry/src/main/resources/rawfile/tools"
MANIFEST="$TOOLS/runtime-manifest.json"
SHIP_LIST="${ENGINE_SHIP_LIST:-$PROJECT/scripts/engine-ship-files.txt}"

# 与下方写清单时的命令判据保持一致。--partial 可复用 entry/libs 里已有的库，
# 但只要清单包含 wasm，就必须同时提供两个本次构建的归档，不复用旧 rawfile。
if pack_part wasm_cc || pack_part bridge; then  # CI selection
if [ "$LIB_ARCH" = arm64-v8a ] && [ -f "$PROJECT/entry/libs/$LIB_ARCH/libwasmcmd.so" ]; then
  if pack_part wasm_cc; then  # CI selection
  WASM_CC_SRC="$PROJECT/native/iec/platform/ohos/har/src/main/resources/rawfile/tools/wasm-cc.tar.zst"
  [ -s "$WASM_CC_SRC" ] || fail "缺少 $WASM_CC_SRC（先运行 native/iec/scripts/optional/build_wasm_cc.sh）"
  if [ "${#READELF[@]}" -gt 0 ]; then
    "${READELF[@]}" -W --dyn-syms "$PROJECT/entry/libs/$LIB_ARCH/libwasmcmd.so" | \
      grep -E 'GLOBAL +DEFAULT +[0-9]+ +iec_wasm_python_v1$' >/dev/null || fail "libwasmcmd.so 缺少 Python 桥，请重新运行 build_wasm.sh"
  fi
  zstd -qt < "$WASM_CC_SRC" || fail "wasm-cc.tar.zst zstd 校验失败"
  fi  # CI selection
  if pack_part bridge; then  # CI selection
  PROJECT="$PROJECT" bash "$PROJECT/scripts/pack-wasm-bridge.sh" "$TOOLS/wasm-bridge.tar.zst" || fail "Wasm 桥打包失败"
  # 工具链已由 package.py 规范化元数据，按原字节复制，不二次转码。
  fi  # CI selection
  if pack_part wasm_cc; then  # CI selection
  cp -f "$WASM_CC_SRC" "$TOOLS/wasm-cc.tar.zst"
  note "wasm-cc.tar.zst $(file_size "$WASM_CC_SRC") 字节"
  fi  # CI selection
else
  # 不让同一检出中上次 ARM64 的 .node 和编译器被 hvigor 带进 x86_64 包。
  rm -f -- "$TOOLS/wasm-bridge.tar.zst" "$TOOLS/wasm-cc.tar.zst"
fi

fi  # CI selection
# 引擎：精简后的 sdk 闭包 + harmony 宿主脚本。
ENGINE_TAR="$PROJECT/entry/src/main/resources/rawfile/tools/official-engine.tar.gz"
ENGINE_SUMS="$PROJECT/entry/src/main/resources/rawfile/tools/official-engine.sha256"
if pack_part engine; then  # CI selection
[ -f "$SHIP_LIST" ] \
  || fail "缺少引擎文件清单 $SHIP_LIST（不能跳过 official-engine.tar.gz）"
if [ -f "$SHIP_LIST" ]; then
  rm -rf "$WORK/engine"
  mkdir -p "$WORK/engine/node_modules" "$WORK/engine/harmony"
  note "解包引擎文件清单：$(wc -l < "$SHIP_LIST") 个文件"
  sed 's/\r$//' "$SHIP_LIST" > "$WORK/ship-files.txt"
  # 清单是静态快照：依赖树升级后如果不重新生成，新文件会被静默漏打，只在设备上
  # 加载到那个包时才报 ERR_MODULE_NOT_FOUND。这里在打 tar 之前按「已登记的包必须
  # 完整」核对一次，缺文件直接失败。
  node "$PROJECT/scripts/engine-prune/check-ship-list.mjs" \
    "$NATIVE_ROOT/official-engine/node_modules" "$WORK/ship-files.txt" \
    || fail "引擎文件清单与依赖树不一致（见上）：重新生成 scripts/engine-ship-files.txt 后重试"
  NATIVE_ROOT="$NATIVE_ROOT" ENGINE_SHIP_LIST="$WORK/ship-files.txt" \
    bash "$PROJECT/scripts/engine-prune/scan-binaries.sh" || fail "清单含未授权的二进制文件"
  tar -C "$NATIVE_ROOT/official-engine/node_modules" -czf "$WORK/shipped.tar.gz" -T "$WORK/ship-files.txt"
  tar -C "$WORK/engine/node_modules" -xzf "$WORK/shipped.tar.gz"
  if [ -n "${OFFICE_NATIVE_INSDIR:-}" ]; then
    node "$PROJECT/scripts/engine-patch/libreoffice-ohos.mjs" \
      "$WORK/engine/node_modules/@deepseek-ai/libreoffice-kit/lib/index.js"
    STAGE_FONT_ARGS=()
    OFFICE_NATIVE_FONTS="${OFFICE_NATIVE_FONTS:-${LO_WORK:-/build/libreoffice}/fonts}"
    if [ -d "$OFFICE_NATIVE_FONTS" ]; then
      STAGE_FONT_ARGS=(--fonts-dir "$OFFICE_NATIVE_FONTS")
    fi
    if pack_part office; then  # CI selection
    python3 "$PROJECT/scripts/stage-libreoffice-ohos.py" "$OFFICE_NATIVE_INSDIR" \
      "$OFFICE_NATIVE_WORKER" "$WORK/engine/libreoffice" "$PROJECT/entry/libs/$LIB_ARCH" \
      "${STAGE_FONT_ARGS[@]}"
    else  # CI selection
      tar -C "$WORK/engine" -xf "$ENGINE_TAR" ./libreoffice  # CI selection
    fi  # CI selection
    COMMANDS="$COMMANDS"$'\n''dsh-office-worker|libdshoffice.so|iec_libreoffice_main'
  fi
  cp "$PROJECT/native/terminal-host.cjs" "$WORK/engine/harmony/terminal-host.cjs"
  cp "$PROJECT/native/node-preload.mjs" "$WORK/engine/harmony/node-preload.mjs"
  # @vscode/ripgrep 只是给引擎找 rg 路径的壳；上游包会 require 平台预编译包，
  # 鸿蒙没有那个包，所以换成指向运行时启动器的同名包（本工程自写，MIT）。
  RIPGREP_PKG="$WORK/engine/node_modules/@vscode/ripgrep"
  rm -rf "$RIPGREP_PKG"
  mkdir -p "$RIPGREP_PKG/lib"
  cat > "$RIPGREP_PKG/package.json" <<'EOF'
{
  "name": "@vscode/ripgrep",
  "version": "1.18.0-harmony.1",
  "description": "HarmonyOS shim: resolves the IEC-launched ripgrep built from source.",
  "type": "module",
  "main": "./lib/index.js",
  "exports": {
    ".": {
      "default": "./lib/index.js"
    }
  },
  "license": "MIT"
}
EOF
  cat > "$RIPGREP_PKG/lib/index.js" <<'EOF'
// 上游 @vscode/ripgrep 会解析 @vscode/ripgrep-<platform>-<arch> 里的预编译 rg。
// 鸿蒙版没有预编译包：rg 由本工程从 ripgrep 源码编译成 librg.so，并由 IEC 在
// <sysroot>/bin/rg 生成启动器，这里只负责把路径告诉引擎。
import path from 'node:path';
const root = process.env.IEC_SYSROOT || '';
export const rgPath = path.join(root, 'bin', 'rg');
EOF
  note "已写入 @vscode/ripgrep 兼容包（指向 <sysroot>/bin/rg）"

  ADDON_STAGE="${ADDON_STAGE:-$NATIVE_ROOT/addon-stage}"
  if [ -d "$ADDON_STAGE/node_modules" ]; then
    cp -a "$ADDON_STAGE/node_modules/." "$WORK/engine/node_modules/"
    note "已叠加原生插件：$(find "$ADDON_STAGE/node_modules" -name '*.node' | wc -l) 个 .node"
  else
    fail "未找到原生插件目录：$ADDON_STAGE（引擎启动会缺少 require-builtin / flock）"
  fi
  # 壳层插件（harmony-compat / 原生终端）随 HAP rawfile 分发，应用启动时同步进
  # profile，不再打进引擎归档：否则改一行插件文案就会改变归档字节、进而换运行时
  # 版本、触发所有设备重新解包 450 MB。这里顺手清掉旧暂存树里遗留的副本，保证
  # 重新打包后的归档里没有它。
  rm -rf "$WORK/engine/node_modules/@deepseek-ai/dsh-harmony-compat"
  rm -f "$WORK/engine/harmony/harmony-compat.patch.yml"
  note "壳层插件改由 rawfile 分发，引擎归档不再包含 harmony-compat"
  # 图片附件：随包引擎不含 sharp 原生模块，ArkWeb 侧也没有 WASM 兜底，给
  # attachment-local 追加纯 JS 头解析 + 原字节透传（issue #1 方案 B）。
  # 补丁在解包后的暂存树上原地追加，不改上游 node_modules，也不改 ship 清单。
  ATTACHMENT_INDEX="$WORK/engine/node_modules/@deepseek-ai/dsh-attachment-local/lib/index.js"
  [ -f "$ATTACHMENT_INDEX" ] || fail "引擎里找不到 @deepseek-ai/dsh-attachment-local/lib/index.js"
  node "$PROJECT/scripts/engine-patch/attachment-pure-js.mjs" "$ATTACHMENT_INDEX" \
    || fail "附件图片纯 JS 降级补丁应用失败"
  note "附件图片降级补丁已应用"

  node "$PROJECT/scripts/engine-patch/check-nested-deps.mjs" "$WORK/engine" \
    || fail "嵌套依赖检查失败"

  node "$PROJECT/scripts/engine-patch/boot-perf-cache.mjs" "$WORK/engine" \
    || fail "引擎启动缓存补丁应用失败"
  note "引擎启动缓存补丁已应用"

  node "$PROJECT/scripts/engine-patch/composer-enter.mjs" "$WORK/engine/node_modules/@deepseek-ai/dsh-client-ui-conversation/lib" \
    || fail "会话回车换行设置补丁应用失败"

  PTC_INDEX="$WORK/engine/node_modules/@deepseek-ai/dsh-ptc-runtime-node/lib/index.js"
  if [ -f "$PTC_INDEX" ]; then
    node "$PROJECT/scripts/engine-patch/ptc-ohos.mjs" "$PTC_INDEX" \
      || fail "PTC 运行时鸿蒙环境补丁应用失败"
    note "PTC 运行时鸿蒙环境补丁已应用"
  fi

  printf '{"name":"deepseek-harmony-engine","private":true,"version":"%s"}\n' "$ENGINE_VERSION" \
    > "$WORK/engine/package.json"

  # pnpm：DSH 的插件管理器用 `execa("pnpm")` 装/删用户插件，设备上没有它就装不了。
  # 随引擎分发（JS 实现，由 libnode.so 的 iec_pnpm_main 入口启动）。
  PNPM_TGZ="${PNPM_TGZ:-$NATIVE_ROOT/pnpm-pack/pnpm-10.34.9.tgz}"
  if [ -f "$PNPM_TGZ" ]; then
    if [ -n "${PNPM_SHA256:-}" ]; then
      echo "${PNPM_SHA256}  ${PNPM_TGZ}" | sha256sum -c - || fail "pnpm 归档 SHA-256 校验失败：$PNPM_TGZ"
    elif [ -f "${PNPM_TGZ}.sha256" ]; then
      ( cd "$(dirname "$PNPM_TGZ")" && sha256sum -c "$(basename "${PNPM_TGZ}.sha256")" ) || fail "pnpm 归档 SHA-256 校验失败"
    else
      fail "缺少 pnpm 完整性校验（请设置 PNPM_SHA256 或提供 ${PNPM_TGZ}.sha256）"
    fi
    rm -rf "$WORK/engine/node_modules/pnpm"
    mkdir -p "$WORK/engine/node_modules/pnpm"
    tar -xzf "$PNPM_TGZ" -C "$WORK/engine/node_modules/pnpm" --strip-components=1
    # pnpm's optional reflink/fastlist helpers target Windows/macOS. They are neither
    # OHOS libraries nor locally compiled artifacts; pnpm has a JS fallback.
    find "$WORK/engine/node_modules/pnpm" -type f \( -name '*.node' -o -name '*.exe' -o -name '*.dll' -o -name '*.dylib' \) -delete
    note "pnpm $(grep -m1 '\"version\"' "$WORK/engine/node_modules/pnpm/package.json" | tr -d ' ",' | cut -d: -f2) 已打包"
  else
    fail "未找到 $PNPM_TGZ，设备上将无法安装插件"
  fi
  while IFS= read -r addon; do
    if [ "${#READELF[@]}" -gt 0 ]; then
      "${READELF[@]}" -h "$addon" | grep -F "$ELF_MACHINE" >/dev/null || fail "原生插件架构不匹配 $LIB_ARCH: $addon"
    fi
  done < <(find "$WORK/engine" -type f -name '*.node')
  # 完整性清单：上游依赖树可能没有 lockfile；有则一并归档，并总是生成逐文件
  # SHA-256 清单（ENGINE-MANIFEST.sha256），便于 runtime-manifest/审计抽查。
  if [ -f "$NATIVE_ROOT/official-engine/package-lock.json" ]; then
    cp -f "$NATIVE_ROOT/official-engine/package-lock.json" "$WORK/engine/package-lock.json"
    note "已归档 package-lock.json"
  else
    note "警告：$NATIVE_ROOT/official-engine 缺少 package-lock.json，仅依赖逐文件 SHA-256 清单"
  fi
  python3 "$PROJECT/scripts/security-deps.py" engine "$WORK/engine" "$NATIVE_ROOT/security-deps"
  ( cd "$WORK/engine" && \
    find . -type f ! -name ENGINE-MANIFEST.sha256 -print0 | sort -z | xargs -0 -r sha256sum \
  ) > "$WORK/engine/ENGINE-MANIFEST.sha256" \
    || fail "生成 ENGINE-MANIFEST.sha256 失败"
  note "引擎完整性清单：$(wc -l < "$WORK/engine/ENGINE-MANIFEST.sha256") 个文件"
  command -v zstd >/dev/null 2>&1 || fail "缺少 zstd（运行时归档使用 zstd 压缩以加速设备解包）"
  tar --sort=name --mtime='2026-01-01 00:00:00' --owner=0 --group=0 --numeric-owner \
      -C "$WORK/engine" -cf - . | zstd -15 -T0 -q -f -o "$ENGINE_TAR"
  zstd -t -q "$ENGINE_TAR" || fail "official-engine.tar.gz zstd 自校验失败"
  note "official-engine.tar.gz (zstd) $(file_size "$ENGINE_TAR") 字节"
  ( cd "$(dirname "$ENGINE_SUMS")" && sha256sum official-engine.tar.gz ) > "$ENGINE_SUMS" \
    || fail "生成 official-engine.sha256 失败"
  ( cd "$(dirname "$ENGINE_SUMS")" && sha256sum -c official-engine.sha256 >/dev/null ) \
    || fail "official-engine.sha256 自校验失败"
  note "official-engine.sha256 已写入并自校验通过"
fi

else  # CI selection
  COMMANDS="$COMMANDS"$'\n''dsh-office-worker|libdshoffice.so|iec_libreoffice_main'  # CI selection
fi  # CI selection
if [ "${#missing[@]}" -gt 0 ]; then
  note "缺库：${missing[*]}"
fi

# 统一把外部产出的 tar/tar.gz 规范所有者元数据后转成 zstd（保留与 HAR 同名的 rawfile，
# 避免合并资源时同时打入两份；设备端 libarchive.so.13 内置 libzstd，按内容魔数自动识别）。
repack_zstd() {
  local src="$1" dst="$2" label="$3"
  local raw="$WORK/$(basename "$dst").raw"
  local norm="$WORK/$(basename "$dst").norm"
  local zst="$WORK/$(basename "$dst").zst"
  command -v zstd >/dev/null 2>&1 || fail "缺少 zstd"
  command -v python3 >/dev/null 2>&1 || fail "缺少 python3（用于规范 TAR 所有者元数据）"
  local magic
  magic=$(od -An -tx1 -N4 "$src" | tr -d ' \n')
  case "$magic" in
    1f8b*) gzip -dc "$src" > "$raw" ;;
    28b52ffd*) zstd -dc "$src" > "$raw" ;;
    *) cp -f "$src" "$raw" ;;
  esac
  python3 "$PROJECT/scripts/normalize-tar.py" "$raw" "$norm" \
    || fail "$label TAR 所有者规范化失败"
  zstd -15 -T0 -q -f "$norm" -o "$zst"
  zstd -dc "$zst" | cmp - "$norm" || fail "$label zstd 压缩校验失败"
  cp -f "$zst" "$dst"
  rm -f "$raw" "$norm" "$zst"
  note "$label (zstd, normalized) $(file_size "$dst") 字节"
}

# CPython 标准库（含 pip/setuptools/wheel）与 Vim 运行时由各自构建脚本产出。
PYTHON_STDLIB_SRC="$PROJECT/native/iec/platform/ohos/har/src/main/resources/rawfile/tools/python-stdlib.tar"
if pack_part python; then  # CI selection
if [ -f "$PYTHON_STDLIB_SRC" ]; then
  repack_zstd "$PYTHON_STDLIB_SRC" \
    "$PROJECT/entry/src/main/resources/rawfile/tools/python-stdlib.tar" \
    "python-stdlib.tar"
  # 门禁：核对 libpython.so 与 python-stdlib.tar 的静态内置扩展一致，防止复用旧版
  # libpython.so 导致设备上 import bz2 / lxml / PIL 报 builtin module not found。
  if [ -f "$PROJECT/entry/libs/$LIB_ARCH/libpython.so" ] && command -v strings >/dev/null 2>&1; then
    tar -tf "$PROJECT/entry/src/main/resources/rawfile/tools/python-stdlib.tar" > "$WORK/python-stdlib.list"
    pip_ver=$(sed -nE 's/^PIP_VER="\$\{PIP_VER:-([0-9.]+)\}".*/\1/p' "$PROJECT/native/iec/scripts/optional/build_python.sh")
    pip_wheels=$(grep -E '/ensurepip/_bundled/pip-.*\.whl$' "$WORK/python-stdlib.list" || true)
    [[ -n "$pip_ver" && "$pip_wheels" == "python/lib/python3.12/ensurepip/_bundled/pip-$pip_ver-py3-none-any.whl" ]] \
      || fail "ensurepip 与锁定版本不一致，请重建 Python"
    grep -Fxq "python/lib/python3.12/site-packages/pip-$pip_ver.dist-info/METADATA" "$WORK/python-stdlib.list" \
      || fail "site-packages 与 ensurepip 的 pip 版本不一致"
    setuptools_ver=$(sed -n 's/\r$//;s/^setuptools==//p' "$PROJECT/native/iec/scripts/optional/python-ohos/build-requirements.txt")
    [[ "$setuptools_ver" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || fail "setuptools 版本锁定无效"
    setuptools_meta=$(grep -E '^python/lib/python3\.12/site-packages/setuptools-[^/]+\.dist-info/METADATA$' "$WORK/python-stdlib.list" || true)
    [[ "$setuptools_meta" == "python/lib/python3.12/site-packages/setuptools-$setuptools_ver.dist-info/METADATA" ]] \
      || fail "请重新打包 Python，归档必须仅包含 setuptools $setuptools_ver"
    if grep -Fxq 'python/lib/python3.12/site-packages/setuptools/package_index.py' "$WORK/python-stdlib.list"; then
      fail "python-stdlib.tar 残留旧版 setuptools/package_index.py"
    fi
    for required in site-packages/wheel/util.py site-packages/numpy/_core/tests/_natype.py lib2to3/{__init__.py,Grammar.txt,PatternGrammar.txt,fixes/fix_print.py}; do
      grep -Fxq "python/lib/python3.12/$required" "$WORK/python-stdlib.list" \
        || fail "python-stdlib.tar 缺少 $required，请重新运行 build_python.sh"
    done
    strings "$PROJECT/entry/libs/$LIB_ARCH/libpython.so" > "$WORK/libpython.strings"
    grep -Fq 'PyInit__bz2' "$WORK/libpython.strings" \
      || fail "libpython.so 缺少 _bz2 静态扩展，请重新运行 native/iec/scripts/optional/build_python.sh"
    grep -Fq 'PyInit__sqlite3' "$WORK/libpython.strings" \
      || fail "libpython.so 缺少 _sqlite3 静态扩展，请重新运行 native/iec/scripts/optional/build_python.sh"
    source "$PROJECT/native/iec/scripts/optional/python-ohos/extensions.sh"
    for mod in "${PY_EXT_MODULES[@]}"; do
      grep -Fxq "PyInit_${mod##*.}" "$WORK/libpython.strings" \
        || fail "libpython.so 缺少 $mod 静态扩展，请重新运行 build_python.sh"
      if [[ "$mod" == *.* ]]; then
        grep -Fxq "python/lib/python3.12/site-packages/${mod//.//}.py" "$WORK/python-stdlib.list" \
          || fail "python-stdlib.tar 缺少 $mod 垫片，请重新运行 build_python.sh"
      fi
    done
    grep -Fxq 'python/lib/python3.12/site-packages/brotli.py' "$WORK/python-stdlib.list" \
      || fail "python-stdlib.tar 缺少 brotli.py"
    if [ "$LIB_ARCH" = arm64-v8a ] && [ -f "$PROJECT/entry/libs/$LIB_ARCH/libwasmcmd.so" ]; then
      grep -Fq 'python/lib/python3.12/pocket_wasm.py' "$WORK/python-stdlib.list" && \
        grep -Fq 'PyInit__ctypes' "$WORK/libpython.strings" \
        || fail "缺少 pocket_wasm.py 或 _ctypes 静态扩展，请重新运行 native/iec/scripts/optional/build_python.sh"
    fi
    if grep -Fq 'site-packages/lxml/etree.py' "$WORK/python-stdlib.list"; then
      grep -Eq 'PyInit_etree|lxml\.etree' "$WORK/libpython.strings" \
        || fail "libpython.so 与 python-stdlib.tar 不匹配：stdlib 含 lxml 垫片但 libpython.so 缺少 lxml 静态扩展"
    fi
    if grep -Fq 'site-packages/PIL/_imaging.py' "$WORK/python-stdlib.list"; then
      grep -Eq 'PyInit__imaging|PIL\._imaging' "$WORK/libpython.strings" \
        || fail "libpython.so 与 python-stdlib.tar 不匹配：stdlib 含 Pillow 垫片但 libpython.so 缺少 Pillow 静态扩展"
    fi
    if [ "${#READELF[@]}" -gt 0 ] && command -v python3 >/dev/null 2>&1; then
      HAS_LXML=0; grep -Fq 'site-packages/lxml/etree.py' "$WORK/python-stdlib.list" && HAS_LXML=1
      HAS_PIL=0; grep -Fq 'site-packages/PIL/_imaging.py' "$WORK/python-stdlib.list" && HAS_PIL=1
      python3 - "$PROJECT/entry/libs/$LIB_ARCH/libpython.so" "$HAS_LXML" "$HAS_PIL" "${PY_EXT_MODULES[*]}" "${READELF[@]}" <<'PY' \
        || fail "libpython.so 的 _PyImport_Inittab 缺少必需内置模块登记（请用 PY_RECONFIGURE=1 重编 build_python.sh）"
import subprocess, sys
so, has_lxml, has_pil, readelf_cmd = sys.argv[1], sys.argv[2] == "1", sys.argv[3] == "1", sys.argv[5:]
required = ["PyInit__bz2", "PyInit__sqlite3", "PyInit__lzma"]
required.extend("PyInit_" + mod.rsplit(".", 1)[-1] for mod in sys.argv[4].split())
if has_lxml:
    required.append("PyInit_etree")
if has_pil:
    required.append("PyInit__imaging")
syms = subprocess.check_output(readelf_cmd + ["-Ws", "--dyn-syms", so], text=True)
addrs = {}
inittab_ptr = None
for line in syms.splitlines():
    parts = line.split()
    if len(parts) < 8:
        continue
    name = parts[-1]
    if name == "PyImport_Inittab":
        inittab_ptr = int(parts[1], 16)
    elif name in required:
        addrs[name] = int(parts[1], 16)
assert inittab_ptr is not None, "missing PyImport_Inittab"
rela = subprocess.check_output(readelf_cmd + ["-rW", so], text=True)
rel_map = {}
for line in rela.splitlines():
    parts = line.split()
    if len(parts) >= 4:
        try:
            off = int(parts[0], 16)
        except ValueError:
            continue
        rel_map[off] = line
assert inittab_ptr in rel_map, f"no relocation for PyImport_Inittab @ 0x{inittab_ptr:x}"
# R_AARCH64_RELATIVE / R_X86_64_RELATIVE: last token is addend hex
inittab_start = int(rel_map[inittab_ptr].split()[-1], 16)
# Walk 16-byte struct _inittab { const char *name; PyObject *(*initfunc)(void); }
init_lines = []
cur = inittab_start
while cur in rel_map or (cur + 8) in rel_map:
    if (cur + 8) in rel_map:
        init_lines.append(rel_map[cur + 8].lower())
    cur += 16
for req in required:
    assert req in addrs, f"missing symbol {req}"
    hex_addr = f"{addrs[req]:x}"
    req_l = req.lower()
    assert any(req_l in l or hex_addr in l for l in init_lines), f"{req} not registered in _PyImport_Inittab"
PY
    fi
    rm -f "$WORK/python-stdlib.list" "$WORK/libpython.strings"
    note "libpython.so 与 python-stdlib.tar 静态扩展一致性校验通过"
  fi
else
  fail "缺少 $PYTHON_STDLIB_SRC（先运行 native/iec/scripts/optional/build_python.sh）"
fi
fi  # CI selection
if pack_part vim; then  # CI selection
VIM_RUNTIME_SRC="$PROJECT/native/iec/platform/ohos/har/src/main/resources/rawfile/tools/vim-runtime.tar.gz"
if [ -f "$VIM_RUNTIME_SRC" ]; then
  repack_zstd "$VIM_RUNTIME_SRC" \
    "$PROJECT/entry/src/main/resources/rawfile/tools/vim-runtime.tar.gz" \
    "vim-runtime.tar.gz"
else
  fail "缺少 $VIM_RUNTIME_SRC（先运行 native/iec/scripts/optional/build_vim.sh）"
fi

fi  # CI selection
# npm 用我们自己编的 Node 源码里的 deps/npm 打包，而不是上游仓库里的旧副本。
# npm.tar.gz 已改为构建产物（不再跟踪）：缺少本次构建产物时直接失败，绝不回退到
# 仓库里的旧归档；--partial 只影响原生库缺失，不改变这条规则。
REBUILT_NPM="$NATIVE_ROOT/iec/platform/ohos/har/src/main/resources/rawfile/tools/npm.tar.gz"
PROJECT_NPM="$PROJECT/entry/src/main/resources/rawfile/tools/npm.tar.gz"
if pack_part npm; then  # CI selection
[ -f "$REBUILT_NPM" ] \
  || fail "缺少本次 Node 构建产出的 npm.tar.gz：$REBUILT_NPM（先跑 scripts/optional/build_node.sh；不要复用旧副本）"
bash "$PROJECT/scripts/stage-npm.sh" "$REBUILT_NPM" "$NATIVE_ROOT/security-deps" "$WORK/npm-stage.tar"
repack_zstd "$WORK/npm-stage.tar" "$PROJECT_NPM" "npm.tar.gz"
fi  # CI selection

# 运行时清单。version 不在这里手算：交给 scripts/runtime-manifest.mjs 按
# 运行时归档（含 ARM64 的 Wasm 归档）的字节 + commands 列表计算，并把
# 哈希只在此时临时计算，不写进清单，没有任何需要人跟的数据。entry/libs 的 .so
# 不计入：它们直接从 HAP 加载、启动器每次启动重写，原生库变化不需要换运行时目录。
# 归档变了版本一定变，不会出现「产物变了但清单没变」。
[ -s "$ENGINE_TAR" ] || fail "缺少 $ENGINE_TAR（引擎归档未生成，拒绝继续）"
[ -s "$ENGINE_SUMS" ] || fail "缺少 $ENGINE_SUMS（引擎完整性清单未生成，拒绝继续）"
[ -s "$PROJECT_NPM" ] || fail "缺少 $PROJECT_NPM（npm.tar.gz 未生成，拒绝继续）"
{
  printf '{\n  "version": "",\n  "engineVersion": "%s",\n  "nodeVersion": "%s",\n  "commands": [\n' \
    "$ENGINE_VERSION" "$NODE_VERSION"
  first=1
  while IFS='|' read -r name library entry arity stub; do
    [ -z "$name" ] && continue
    [ -f "$PROJECT/entry/libs/$LIB_ARCH/$library" ] || continue
    [ "$first" -eq 1 ] || printf ',\n'
    first=0
    if [ -n "$arity" ] && [ -n "$stub" ]; then
      printf '    { "name": "%s", "library": "%s", "entry": "%s", "arity": %s, "elfStub": true }' "$name" "$library" "$entry" "$arity"
    elif [ -n "$arity" ]; then
      printf '    { "name": "%s", "library": "%s", "entry": "%s", "arity": %s }' "$name" "$library" "$entry" "$arity"
    elif [ -n "$stub" ]; then
      printf '    { "name": "%s", "library": "%s", "entry": "%s", "elfStub": true }' "$name" "$library" "$entry"
    else
      printf '    { "name": "%s", "library": "%s", "entry": "%s" }' "$name" "$library" "$entry"
    fi
  done <<< "$COMMANDS"
  printf '\n  ]\n}\n'
} > "$MANIFEST"
if ! command -v node >/dev/null 2>&1; then
  fail "找不到 node，无法计算 runtime-manifest.version；请先安装 Node 18+ 后重跑，或直接运行 node scripts/runtime-manifest.mjs sync"
fi
node "$PROJECT/scripts/runtime-manifest.mjs" sync
RUNTIME_VERSION=$(sed -n 's/^  "version": "\([^"]*\)",$/\1/p' "$MANIFEST" | head -1)
[ -n "$RUNTIME_VERSION" ] || fail "runtime-manifest.version 回读失败"
note "runtime-manifest.json 已写入：version=$RUNTIME_VERSION（$(grep -c '"name"' "$MANIFEST") 个命令）"
if [ "${SKIP_RELEASE_AUDIT:-0}" != "1" ]; then
  node "$PROJECT/scripts/audit-release-assets.mjs" --staged \
    || fail "发布资产隐私与完整性审计未通过（排查上述问题，或在分阶段调试时设置 SKIP_RELEASE_AUDIT=1）"
  note "发布资产隐私与完整性审计通过"
fi
note "完成"
