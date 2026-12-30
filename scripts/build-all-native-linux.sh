#!/usr/bin/env bash
# ==============================================================================
# Pocket Harness (HarmonyOS) — 全新 Linux 机器一键编译全部原生库脚本
# 从当前仓库构建 arm64-v8a，不切换分支。建议在独立 Ubuntu 24.04 x86_64 容器中运行。
#
# 会使用 root/sudo 安装软件和第三方软件源；建议预留 150 GiB 磁盘、16 GiB 内存及交换空间。
# 推荐环境: 使用中性用户名（如 builder）并在 /build/pocket-harness-ohos 下构建，
#          避免宿主机用户名（如 ubuntu）或 /home/<user> 路径进入产物触发发布审计失败。
#
# 快速开始:
#   bash scripts/build-all-native-linux.sh [-j 4] [--use-cn-mirror]
#   路径选项：--project DIR --native-root DIR --ohos-sdk DIR --lo-work DIR
#
# 常用选项:
#   ./build-all-native-linux.sh --use-cn-mirror       # 国内网络启用 LLVM / Go / Rustup 镜像
#   ./build-all-native-linux.sh --skip-libreoffice    # 同时跳过打包
#   ./build-all-native-linux.sh --skip-pack           # 只编译原生库，不执行 pack-native.sh
#   ./build-all-native-linux.sh --refresh-ship-list   # 若上游 npm 传递依赖漂移，自动重生成引擎清单
#   ./build-all-native-linux.sh --list-steps          # 列出全部阶段名称
#   ./build-all-native-linux.sh --from-step node      # 从指定阶段起继续/重跑（配合 --force 可强制重跑）
#   ./build-all-native-linux.sh --only-step rust-tools # 仅运行单个阶段（自动忽略该阶段 .done）
#   LINUXUSER_PREBUILT=/path/to/libqemu-aarch64.so   # 容器内无 Docker 时传入外部隔离构建的库
#   LINUXUSER_TEST_ALPINE=1 bash scripts/build-all-native-linux.sh --only-step linuxuser
#   bash scripts/build-all-native-linux.sh --only-step iec-tests  # 宿主终端、子进程和取消回归
#   ./build-all-native-linux.sh --force               # 忽略已完成标记强制重跑
# ==============================================================================
set -euo pipefail

# ── 默认配置（均可通过环境变量或命令行参数覆盖）──────────────────────────────
PROJECT="${PROJECT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)}"
NATIVE_ROOT="${NATIVE_ROOT:-/var/tmp/deepseek-harmony-native}"
ADDON_SRC="${ADDON_SRC:-/var/tmp/dsh-require-builtin}"
OHOS_SDK="${OHOS_SDK:-/build/ohos/sdk}"
LO_WORK="${LO_WORK:-/build/libreoffice}"

OHOS_SDK_URL="${OHOS_SDK_URL:-https://repo.huaweicloud.com/openharmony/os/6.1.1-LTS/ohos-sdk-windows_linux-public.tar.gz}"
OHOS_SDK_SHA256="${OHOS_SDK_SHA256:-b55665d9e625966def3cc47cc9f09ab5e694d01c0fd9826b5b1b2a653d7d8d3c}"

GO_BOOTSTRAP_VER="${GO_BOOTSTRAP_VER:-1.26.12}"
GO_BOOTSTRAP_SHA256="${GO_BOOTSTRAP_SHA256:-625e6b3f7170876645a980a9c5813c1bba8b3182ba2d06f002b8dcbb599b9f1f}"

# 可选锁定：传入 package-lock.json 路径以使用 npm ci 避免传递依赖漂移；
# 两个原生插件上游源码分别按独立的 Git 提交锁定。
ENGINE_LOCKFILE="${ENGINE_LOCKFILE:-}"
REQUIRE_BUILTIN_REF="${REQUIRE_BUILTIN_REF:-a58d3599a2e551d7d706d1ff796c9fd4bbaff63c}"
NODE_ADDON_API_REF="${NODE_ADDON_API_REF:-2faf3294972dfcb3707fd5e28d451485f19e3dad}"

CPU_COUNT="$(nproc 2>/dev/null || echo 4)"
JOBS="${JOBS:-$(( CPU_COUNT > 8 ? 8 : CPU_COUNT ))}"
# Node/V8 与 LibreOffice 内存占用较高，默认限制最大并行度避免 OOM
NODE_JOBS="${NODE_JOBS:-$JOBS}"
LO_JOBS="${LO_JOBS:-$NODE_JOBS}"

USE_CN_MIRROR="${USE_CN_MIRROR:-0}"
SKIP_LIBREOFFICE="${SKIP_LIBREOFFICE:-0}"
SKIP_PACK="${SKIP_PACK:-0}"
REFRESH_SHIP_LIST="${REFRESH_SHIP_LIST:-0}"
FORCE_REBUILD="${FORCE_REBUILD:-0}"
FROM_STEP=""
ONLY_STEP=""
LIST_STEPS=0

ALL_STEPS=(
  repo
  sys-deps
  python312
  node-host
  iec-tests
  llvm22
  ohos-sdk
  rust-toolchain
  go-ohos
  engine-deps
  node
  addons
  core-libs
  shell-and-archive
  python-and-editors
  cli-c-tools
  go-tools
  rust-tools
  linuxuser
  sync-libs
  libreoffice
  pack
)

# ── 日志与辅助函数 ─────────────────────────────────────────────────────────────
log()  { printf '\n\033[1;34m[build-all]\033[0m %s\n' "$*"; }
ok()   { printf '\033[1;32m[   OK   ]\033[0m %s\n' "$*"; }
warn() { printf '\033[1;33m[  WARN  ]\033[0m %s\n' "$*" >&2; }
die()  { printf '\033[1;31m[  FAIL  ]\033[0m %s\n' "$*" >&2; exit 1; }

usage() {
  sed -n '2,/^set -/ { /^#/s/^# \{0,1\}//p; }' "$0"
  exit 0
}

require_arg() {
  local opt="$1" argc="$2"
  [[ "$argc" -ge 2 ]] || die "参数 $opt 缺少取值（运行 --help 查看用法）"
}

is_valid_step() {
  local needle="$1" s
  for s in "${ALL_STEPS[@]}"; do
    [[ "$s" == "$needle" ]] && return 0
  done
  return 1
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --project)           require_arg "$1" "$#"; PROJECT="$2"; shift 2 ;;
    --native-root)       require_arg "$1" "$#"; NATIVE_ROOT="$2"; shift 2 ;;
    --ohos-sdk)          require_arg "$1" "$#"; OHOS_SDK="$2"; shift 2 ;;
    --lo-work)           require_arg "$1" "$#"; LO_WORK="$2"; shift 2 ;;
    --jobs|-j)           require_arg "$1" "$#"; JOBS="$2"; NODE_JOBS="$2"; LO_JOBS="$2"; shift 2 ;;
    --use-cn-mirror)     USE_CN_MIRROR=1; shift ;;
    --skip-libreoffice)  SKIP_LIBREOFFICE=1; shift ;;
    --skip-pack)         SKIP_PACK=1; shift ;;
    --refresh-ship-list) REFRESH_SHIP_LIST=1; shift ;;
    --force)             FORCE_REBUILD=1; shift ;;
    --from-step)         require_arg "$1" "$#"; FROM_STEP="$2"; shift 2 ;;
    --only-step)         require_arg "$1" "$#"; ONLY_STEP="$2"; shift 2 ;;
    --list-steps)        LIST_STEPS=1; shift ;;
    -h|--help)           usage ;;
    *)                   die "未知参数: $1（运行 --help 查看用法）" ;;
  esac
done

if [[ "$LIST_STEPS" -eq 1 ]]; then
  printf '%s\n' "${ALL_STEPS[@]}"
  exit 0
fi

# 校验阶段参数合法性与互斥性
if [[ -n "$FROM_STEP" && -n "$ONLY_STEP" ]]; then
  die "--from-step 与 --only-step 不能同时使用"
fi
if [[ -n "$FROM_STEP" ]] && ! is_valid_step "$FROM_STEP"; then
  die "未知阶段名 --from-step $FROM_STEP（运行 --list-steps 查看合法阶段）"
fi
if [[ -n "$ONLY_STEP" ]] && ! is_valid_step "$ONLY_STEP"; then
  die "未知阶段名 --only-step $ONLY_STEP（运行 --list-steps 查看合法阶段）"
fi

# ── 基础环境检查 ───────────────────────────────────────────────────────────────
[[ "$(uname -s)" == "Linux" ]] || die "本脚本仅支持 Linux（当前: $(uname -s)）"
[[ "$(uname -m)" == "x86_64" ]] || die "交叉编译工具链需要 x86_64 Linux 宿主机（当前: $(uname -m)）"

SUDO=""
if [[ "${EUID:-$(id -u)}" -ne 0 ]]; then
  command -v sudo >/dev/null 2>&1 || die "非 root 用户需要 sudo 权限以安装系统依赖"
  SUDO="sudo"
fi

for jobs in "$JOBS" "$NODE_JOBS" "$LO_JOBS"; do
  [[ "$jobs" =~ ^[1-9][0-9]*$ ]] || die '并行度必须是正整数'
done
for var in PROJECT NATIVE_ROOT OHOS_SDK LO_WORK ADDON_SRC; do
  path=$(realpath -m -- "${!var}") || die "$var 路径无效"
  [[ "$path" != / && ! "$path" =~ [[:space:]] ]] || die "$var 不可为根目录或包含空白"
  printf -v "$var" '%s' "$path"
done
[[ -f "$PROJECT/scripts/pack-native.sh" && -d "$PROJECT/native/iec" ]] || die '请通过 --project 指向完整源码仓库'
cd "$PROJECT"
source "$PROJECT/scripts/engine-versions.sh"

# 发布资产审计前置检查（对应 scripts/audit-release-assets.mjs 的路径与用户名规则）
CUR_USER="$(id -un)"
case "$CUR_USER" in
  root|build|builder|runner|ci|admin|user|dev|nobody) ;;
  *)
    warn '建议使用 builder 等中性用户，避免用户名进入发布资产。'
    ;;
esac
case "$PROJECT" in
  /home/*|/Users/*)
    warn "仓库目录 '$PROJECT' 位于用户主目录下，部分第三方构建脚本可能将绝对路径编入 .so 导致发布审计失败；建议改为 --project /build/pocket-harness-ohos。"
    ;;
esac

# 仅对本脚本实际使用的目标目录建目录并赋权（不递归 chown 整个 /build）
ensure_owned_dir() {
  local dir="$1"
  if [[ ! -d "$dir" ]]; then
    $SUDO install -d -o "$(id -u)" -g "$(id -g)" "$dir"
  fi
  [[ -w "$dir" ]] || die "目录不可写：$dir，请使用独立、可写的构建目录"
}

STATE_DIR="$NATIVE_ROOT/.build-all-state"
LOG_DIR="$NATIVE_ROOT/logs/build-all"
HOST_VENV="$NATIVE_ROOT/host-venv"
ensure_owned_dir "$NATIVE_ROOT"
ensure_owned_dir "$STATE_DIR"
ensure_owned_dir "$LOG_DIR"
ensure_owned_dir "$OHOS_SDK"
ensure_owned_dir "$LO_WORK"
ensure_owned_dir "$ADDON_SRC"
exec 9>"$STATE_DIR/lock"
flock -n 9 || die "已有构建占用 $NATIVE_ROOT"
exec > >(tee -a "$LOG_DIR/master.log") 2>&1
trap 'echo "EXIT_CODE=$?"' EXIT

# 国内镜像配置
if [[ "$USE_CN_MIRROR" -eq 1 ]]; then
  export GOPROXY="${GOPROXY:-https://goproxy.cn,direct}"
  export RUSTUP_DIST_SERVER="${RUSTUP_DIST_SERVER:-https://rsproxy.cn}"
  export RUSTUP_UPDATE_ROOT="${RUSTUP_UPDATE_ROOT:-https://rsproxy.cn/rustup}"
fi

# An explicit test request must not silently select a prebuilt or skip linuxuser.
case "${LINUXUSER_TEST_ALPINE:-0}" in
  0) ;;
  1)
    [[ -z ${LINUXUSER_PREBUILT:-} ]] || die "LINUXUSER_TEST_ALPINE=1 需要源码构建，请取消 LINUXUSER_PREBUILT，或在外层隔离构建时运行扩展回归"
    [[ -z $ONLY_STEP || $ONLY_STEP == linuxuser ]] || die "扩展回归要求选择 linuxuser 阶段"
    case "$FROM_STEP" in sync-libs|libreoffice|pack) die "--from-step 跳过了请求的 linuxuser 扩展回归" ;; esac
    ;;
  *) die "LINUXUSER_TEST_ALPINE 只接受 0 或 1" ;;
esac

stage_key() {
  local name=$1 fn=$2
  local -a recipe=("$fn")
  # QEMU's Docker build uses its own toolchain environment.
  if [[ "$name" != linuxuser ]]; then recipe+=(export_build_env); fi
  if [[ "$name" == engine-deps || "$name" == addons ]]; then
    recipe+=(prepare_addon_sources clone_or_pin_repo)
    export REQUIRE_BUILTIN_REF NODE_ADDON_API_REF ADDON_SRC
  fi
  if [[ "$name" == engine-deps || "$name" == pack ]]; then
    export PNPM_VER PNPM_SHA256 LO_KIT_VER ENGINE_LOCKFILE
  fi
  case "$name" in
    iec-tests|engine-deps|go-ohos|node|addons|core-libs|shell-and-archive|python-and-editors|cli-c-tools|go-tools|rust-tools|linuxuser|sync-libs|pack)
      NATIVE_ROOT="$NATIVE_ROOT" OHOS_SDK="$OHOS_SDK" LO_WORK="$LO_WORK" \
        python3 "$PROJECT/scripts/native-build-key.py" "$name" "$(declare -f "${recipe[@]}")"
      ;;
    *) echo legacy ;;
  esac
}

# ── 阶段调度器（支持断点续跑，被 skip 的阶段绝不写 .done）────────────────────
run_step() {
  local name="$1"
  local fn="step_${name//-/_}"
  local stamp="$STATE_DIR/${name}.done"

  if [[ -n "$ONLY_STEP" && "$name" != "$ONLY_STEP" ]]; then
    return 0
  fi
  if [[ -n "$FROM_STEP" ]]; then
    if [[ "$name" == "$FROM_STEP" ]]; then
      FROM_STEP=""
    else
      return 0
    fi
  fi

  # 显式跳过逻辑前置，确保未真正执行的阶段绝不会误落 .done 标记
  if [[ "$name" == "libreoffice" && "$SKIP_LIBREOFFICE" -eq 1 ]]; then
    warn "已指定 --skip-libreoffice，跳过 libreoffice 阶段（不写入完成标记）"
    return 0
  fi
  if [[ "$name" == "pack" ]]; then
    if [[ "$SKIP_PACK" -eq 1 ]]; then
      warn "已指定 --skip-pack，跳过 pack 阶段（不写入完成标记）"
      return 0
    fi
    if [[ "$SKIP_LIBREOFFICE" -eq 1 ]]; then
      warn "已跳过 LibreOffice，无法执行完整 ARM64 pack-native.sh（不写入完成标记）；补跑 LibreOffice 后可直接重跑本脚本完成打包"
      return 0
    fi
  fi

  local key
  if [[ "$FORCE_REBUILD" -eq 0 && -s "$stamp" && -z "$ONLY_STEP" &&
        !( "$name" == pack && "$REFRESH_SHIP_LIST" == 1 ) &&
        !( "$name" == linuxuser && ${LINUXUSER_TEST_ALPINE:-0} == 1 ) ]]; then
    key=$(stage_key "$name" "$fn")
    if [[ "$key" == legacy || "$key" == "$(cat "$stamp")" ]]; then
      ok "跳过已完成阶段: $name（使用 --force 可重跑）"
      return 0
    fi
    log "$name 输入或产物已变化，重新执行"
  fi

  # 重跑失败时不能沿用旧的成功标记；打包依赖所有编译结果。
  rm -f -- "$stamp" "$STATE_DIR/pack.done"
  case "$name" in
    node|core-libs|shell-and-archive|python-and-editors|cli-c-tools|go-tools|rust-tools|linuxuser)
      rm -f -- "$STATE_DIR/sync-libs.done" ;;
  esac
  log "开始阶段: $name"
  local start_ts
  start_ts="$(date +%s)"
  "$fn"
  local elapsed=$(( $(date +%s) - start_ts ))
  key=$(stage_key "$name" "$fn")
  if [[ "$key" == legacy ]]; then key=$(date -Iseconds); fi
  printf '%s\n' "$key" > "$stamp"
  ok "阶段完成: $name（耗时 ${elapsed}s）"
}

# ── 辅助：运行子脚本并记录日志 ────────────────────────────────────────────────
run_logged() {
  local label="$1"
  shift
  local logfile="$LOG_DIR/${label}.log"
  log "执行 $label -> $logfile"
  if ! "$@" >"$logfile" 2>&1; then
    echo "---- $label 失败，最后 50 行日志 ($logfile) ----" >&2
    tail -n 50 "$logfile" >&2
    return 1
  fi
  ok "$label 完成"
}

# ── 辅助：安全下载并先校验 .part 再落盘 ───────────────────────────────────────
download_verified() {
  local url="$1" dest="$2" expected_sha="$3" label="$4"
  if [[ -f "$dest" ]]; then
    if echo "${expected_sha}  ${dest}" | sha256sum -c - >/dev/null 2>&1; then
      ok "$label 缓存校验通过: $dest"
      return 0
    fi
    warn "$label 已有缓存校验失败，删除损坏文件并重新下载: $dest"
    rm -f "$dest"
  fi
  log "下载 $label ..."
  rm -f "${dest}.part"
  curl -fL --retry 3 "$url" -o "${dest}.part"
  if ! echo "${expected_sha}  ${dest}.part" | sha256sum -c -; then
    rm -f "${dest}.part"
    die "$label SHA-256 校验失败（已清理损坏临时文件）"
  fi
  mv -f "${dest}.part" "$dest"
  ok "$label 下载并校验通过"
}

# ── 导出共享编译环境 ──────────────────────────────────────────────────────────
export_build_env() {
  export PROJECT
  export NATIVE_ROOT
  export NATIVE_BASE="$NATIVE_ROOT"
  export ADDON_SRC
  export OHOS_SDK
  export LO_WORK
  export JOBS
  export IEC_ROOT="$PROJECT/native/iec"
  export IEC_SOURCE_CACHE="$PROJECT/native/iec/thirdparty"
  export TARGET="aarch64-linux-ohos"
  export NATIVE_ARCH="arm64-v8a"
  export LIB_ARCH="arm64-v8a"
  export LLVM_PREFIX="/usr/lib/llvm-22"
  export CARGO_HOME="$NATIVE_ROOT/cargo"
  export RUSTUP_HOME="$NATIVE_ROOT/rustup"
  export GO_OHOS="$PROJECT/native/iec/build/go-ohos"
  export GO_OHOS_DEST="$GO_OHOS"
  export GO_TOOLCHAIN="$GO_OHOS/bin/go"

  local py312
  py312="$(command -v python3.12 2>/dev/null || true)"
  if [[ -n "$py312" ]]; then
    export PYTHON="$py312"
    export HOST_PYTHON="$py312"
  fi

  local extra_path="$CARGO_HOME/bin:$NATIVE_ROOT/go-bootstrap/bin"
  if [[ -d "$HOST_VENV/bin" ]]; then
    extra_path="$HOST_VENV/bin:$extra_path"
  fi
  export PATH="$extra_path:$PATH"
}

# ==============================================================================
# 各阶段实现
# ==============================================================================

step_repo() {
  [[ -w "$PROJECT" && -f "$PROJECT/native/iec/scripts/lib/node-version.sh" ]] || die '仓库不完整或不可写'
  ok "使用已有仓库: $PROJECT"
}

step_sys_deps() {
  command -v apt-get >/dev/null 2>&1 || die "目前仅自动安装 Debian/Ubuntu (apt-get) 系统依赖"
  $SUDO apt-get update
  # 包含 ed（GNU bc 1.07.1 构建期 fix-libmath_h 硬依赖）及全部交叉编译所需宿主工具
  DEBIAN_FRONTEND=noninteractive $SUDO apt-get install -y \
    build-essential autoconf automake libtool libtool-bin \
    bison flex gperf nasm cmake ninja-build meson pkg-config \
    git curl wget zip unzip xz-utils bzip2 zstd gawk gettext \
    perl libarchive-zip-perl ncurses-bin ccache ca-certificates \
    gnupg lsb-release software-properties-common \
    gcc-aarch64-linux-gnu file patch m4 texinfo rsync ed
}

step_python312() {
  local py312 codename
  codename="$(lsb_release -cs)"

  if ! command -v python3.12 >/dev/null 2>&1; then
    if [[ "$codename" == "jammy" ]] || ! apt-cache show python3.12 >/dev/null 2>&1; then
      $SUDO add-apt-repository -y ppa:deadsnakes/ppa
      $SUDO apt-get update
    fi
    DEBIAN_FRONTEND=noninteractive $SUDO apt-get install -y \
      python3.12 python3.12-venv python3.12-dev
  fi
  py312="$(command -v python3.12)"
  ok "已就绪: $($py312 --version) ($py312)"

  # build_python.sh 硬依赖 python3.12 -m pip download（全新 Ubuntu 22.04/24.04 默认缺失）
  if ! "$py312" -m pip --version >/dev/null 2>&1; then
    log "为 $py312 安装 pip ..."
    if [[ "$codename" != "jammy" ]]; then
      DEBIAN_FRONTEND=noninteractive $SUDO apt-get install -y python3-pip || true
    fi
    if ! "$py312" -m pip --version >/dev/null 2>&1; then
      if "$py312" -m ensurepip --upgrade >/dev/null 2>&1; then
        :
      else
        local get_pip="$NATIVE_ROOT/downloads/get-pip.py"
        mkdir -p "$NATIVE_ROOT/downloads"
        curl -fsSL https://bootstrap.pypa.io/get-pip.py -o "$get_pip"
        $SUDO "$py312" "$get_pip" --break-system-packages
      fi
    fi
  fi
  "$py312" -m pip --version || die "$py312 -m pip 不可用"

  # Ubuntu 22.04 官方源 meson 0.61.2 过旧，无法构建 leancrypto 1.9.1；低于 1.0 时安装独立新版 meson
  local meson_ver=""
  if command -v meson >/dev/null 2>&1; then
    meson_ver="$(meson --version 2>/dev/null || true)"
  fi
  if [[ -z "$meson_ver" ]] || ! "$py312" -c 'import sys; v=tuple(int(x) for x in sys.argv[1].split(".")[:2]); sys.exit(0 if v>=(1,0) else 1)' "$meson_ver"; then
    log "检测到宿主机 meson (${meson_ver:-缺失}) < 1.0，创建独立 venv 安装 meson>=1.3 ..."
    rm -rf "$HOST_VENV"
    "$py312" -m venv "$HOST_VENV"
    "$HOST_VENV/bin/pip" install --upgrade 'meson>=1.3'
    ok "独立 meson 就绪: $("$HOST_VENV/bin/meson" --version)"
  else
    ok "宿主机 meson 已满足要求: $meson_ver"
  fi
}

step_node_host() {
  if command -v node >/dev/null 2>&1; then
    local major
    major="$(node -p 'parseInt(process.versions.node.split(".")[0], 10)')"
    if [[ "$major" -ge 22 ]] && command -v npm >/dev/null; then
      ok "宿主机 Node.js 已满足要求: $(node -v)"
      return 0
    fi
  fi
  log "安装宿主机 Node.js 22 LTS..."
  curl -fsSL https://deb.nodesource.com/setup_22.x | ${SUDO:+$SUDO -E} bash -
  DEBIAN_FRONTEND=noninteractive $SUDO apt-get install -y nodejs
  ok "宿主机 Node.js 已安装: $(node -v) / npm $(npm -v)"
}

step_iec_tests() {
  command -v node >/dev/null || die "IEC 回归需要 Node，请先执行 node-host"
  run_logged iec-native-host bash "$PROJECT/native/iec/scripts/test_iec_native_host.sh" || die "IEC 宿主回归失败"
  run_logged iec-exec-session bash "$PROJECT/native/iec/scripts/test_exec_session.sh" || die "IEC 会话回归失败"
}

step_llvm22() {
  if [[ -x /usr/lib/llvm-22/bin/clang && -x /usr/lib/llvm-22/bin/clang++ && -d /usr/lib/llvm-22/include/c++/v1 ]]; then
    ok "LLVM 22 与 libc++-22-dev 已就绪"
    return 0
  fi
  local codename repo_base
  codename="$(lsb_release -cs)"
  if [[ "$USE_CN_MIRROR" -eq 1 ]]; then
    repo_base="https://mirrors.tuna.tsinghua.edu.cn/llvm-apt/${codename}/"
  else
    repo_base="https://apt.llvm.org/${codename}/"
  fi

  $SUDO mkdir -p /etc/apt/keyrings
  curl -fsSL https://apt.llvm.org/llvm-snapshot.gpg.key \
    | gpg --dearmor \
    | $SUDO tee /etc/apt/keyrings/llvm.gpg >/dev/null
  echo "deb [signed-by=/etc/apt/keyrings/llvm.gpg] ${repo_base} llvm-toolchain-${codename}-22 main" \
    | $SUDO tee /etc/apt/sources.list.d/llvm22.list >/dev/null

  $SUDO apt-get update
  DEBIAN_FRONTEND=noninteractive $SUDO apt-get install -y \
    clang-22 lld-22 llvm-22 libc++-22-dev libc++abi-22-dev
  [[ -x /usr/lib/llvm-22/bin/clang && -x /usr/lib/llvm-22/bin/clang++ ]] \
    || die "LLVM 22 安装异常：缺少 /usr/lib/llvm-22/bin/clang 或 clang++"
  ok "LLVM 22 安装完成: $(/usr/lib/llvm-22/bin/clang --version | head -n1)"
}

step_ohos_sdk() {
  mkdir -p "$NATIVE_ROOT/downloads" "$OHOS_SDK"
  if [[ ! -x "$OHOS_SDK/native/llvm/bin/clang" || ! -d "$OHOS_SDK/native/sysroot" ]]; then
    local tgz="$NATIVE_ROOT/downloads/ohos-sdk-windows_linux-public.tar.gz"
    download_verified "$OHOS_SDK_URL" "$tgz" "$OHOS_SDK_SHA256" "OpenHarmony 6.1.1-LTS SDK"

    local unpack_tmp="$NATIVE_ROOT/downloads/ohos-sdk-extract"
    rm -rf "$unpack_tmp"
    mkdir -p "$unpack_tmp"
    tar -xzf "$tgz" -C "$unpack_tmp" --wildcards 'ohos-sdk/linux/native-linux-x64-*.zip'
    local native_zip
    native_zip="$(find "$unpack_tmp" -name 'native-linux-x64-*.zip' | head -n1)"
    [[ -n "$native_zip" ]] || die "SDK 压缩包中未找到 native-linux-x64-*.zip"
    unzip -q -o "$native_zip" -d "$OHOS_SDK"
    rm -rf "$unpack_tmp"
  fi
  [[ -x "$OHOS_SDK/native/llvm/bin/clang" ]] || die "OHOS SDK 无效: 缺少 $OHOS_SDK/native/llvm/bin/clang"

  # 将 $NATIVE_ROOT/sdk 链接到 $OHOS_SDK，并组装 build-node24.sh 所需的 llvm22/ndk-cxx 目录结构
  ln -sfn "$OHOS_SDK" "$NATIVE_ROOT/sdk"

  mkdir -p "$NATIVE_ROOT/ndk-cxx/lib"
  ln -sfn "$OHOS_SDK/native/llvm/lib/aarch64-linux-ohos" "$NATIVE_ROOT/ndk-cxx/lib/aarch64-linux-ohos"

  local sdk_rt_dir
  sdk_rt_dir="$(ls -d "$OHOS_SDK"/native/llvm/lib/clang/*/lib/aarch64-linux-ohos 2>/dev/null | head -n1)"
  [[ -n "$sdk_rt_dir" ]] || die "未找到 OHOS SDK compiler-rt 目录"

  # 补齐 crtbeginS.o / crtendS.o 别名（上游 clang 22 驱动查找 GCC 风格名称）
  NATIVE_BASE="$NATIVE_ROOT" CLANG_LIB_DIR="$sdk_rt_dir" \
    bash "$PROJECT/native/toolchain/fix-crt-aliases.sh"

  # 组装 $NATIVE_ROOT/llvm22/usr（供 build-node24.sh 直接消费，不污染系统目录）
  # 注意：apt.llvm.org 的 /usr/lib/llvm-22/bin/ 下是 clang 与 clang++（无 clang++-22）
  [[ -x /usr/lib/llvm-22/bin/clang ]]   || die "缺少 /usr/lib/llvm-22/bin/clang"
  [[ -x /usr/lib/llvm-22/bin/clang++ ]] || die "缺少 /usr/lib/llvm-22/bin/clang++"
  [[ -d /usr/lib/llvm-22/include/c++/v1 ]] || die "缺少 /usr/lib/llvm-22/include/c++/v1"

  rm -rf "$NATIVE_ROOT/llvm22"
  mkdir -p \
    "$NATIVE_ROOT/llvm22/usr/bin" \
    "$NATIVE_ROOT/llvm22/usr/include/c++" \
    "$NATIVE_ROOT/llvm22/usr/lib/clang/22/lib"

  ln -sfn /usr/lib/llvm-22/bin/clang     "$NATIVE_ROOT/llvm22/usr/bin/clang-22"
  ln -sfn /usr/lib/llvm-22/bin/clang++   "$NATIVE_ROOT/llvm22/usr/bin/clang++-22"
  ln -sfn /usr/lib/llvm-22/include/c++/v1 "$NATIVE_ROOT/llvm22/usr/include/c++/v1"
  ln -sfn /usr/lib/llvm-22/lib/clang/22/include "$NATIVE_ROOT/llvm22/usr/lib/clang/22/include"
  ln -sfn "$sdk_rt_dir" "$NATIVE_ROOT/llvm22/usr/lib/clang/22/lib/aarch64-linux-ohos"
  ln -sfn /usr/lib/x86_64-linux-gnu "$NATIVE_ROOT/llvm22/usr/lib/x86_64-linux-gnu"

  # 探针校验：确保两个软链接均有效可执行
  [[ -x "$NATIVE_ROOT/llvm22/usr/bin/clang-22" && -x "$NATIVE_ROOT/llvm22/usr/bin/clang++-22" ]] \
    || die "llvm22 wrapper 软链接校验失败"

  # 写入 native/iec/scripts/env.sh（让全部 IEC 构建脚本自动指向本机 OHOS_SDK）
  local config="$PROJECT/native/iec/scripts/env.sh"
  if [[ -e "$config" ]] && ! grep -qx '# Auto-generated by build-all-native-linux.sh' "$config"; then
    die "保留已有本地配置 $config，请备份并移走后续跑"
  fi
  {
    echo '# Auto-generated by build-all-native-linux.sh'
    printf 'export OHOS_SDK=%q\n' "$OHOS_SDK"
    cat <<'EOF'
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/env.sh.example"
EOF
  } > "$config"
  ok "OpenHarmony SDK 与 LLVM 22 交叉环境已就绪 ($OHOS_SDK)"
}

step_rust_toolchain() {
  export_build_env
  mkdir -p "$CARGO_HOME" "$RUSTUP_HOME"
  if [[ ! -x "$CARGO_HOME/bin/rustup" ]]; then
    log "安装独立 rustup 到 $RUSTUP_HOME ..."
    curl --proto '=https' --tlsv1.2 -sSf https://sh.rustup.rs \
      | sh -s -- -y --no-modify-path --default-toolchain stable
  fi
  "$CARGO_HOME/bin/rustup" target add aarch64-unknown-linux-ohos
  ok "Rust 工具链就绪: $("$CARGO_HOME/bin/rustc" --version)"
}

step_go_ohos() {
  export_build_env
  if [[ -x "$GO_TOOLCHAIN" ]]; then
    bash "$PROJECT/native/iec/scripts/optional/fetch_go_ohos.sh" --verify
    return 0
  fi

  local bootstrap_go=""
  if command -v go >/dev/null 2>&1; then
    local gver
    gver="$(go env GOVERSION)"
    if dpkg --compare-versions "${gver#go}" ge 1.24.6; then
      bootstrap_go="$(command -v go)"
    fi
  fi

  if [[ -z "$bootstrap_go" ]]; then
    local go_dir="$NATIVE_ROOT/go-bootstrap"
    if [[ ! -x "$go_dir/bin/go" ]]; then
      local go_tgz="$NATIVE_ROOT/downloads/go${GO_BOOTSTRAP_VER}.linux-amd64.tar.gz"
      local go_url="https://dl.google.com/go/go${GO_BOOTSTRAP_VER}.linux-amd64.tar.gz"
      if [[ "$USE_CN_MIRROR" -eq 1 ]]; then
        go_url="https://golang.google.cn/dl/go${GO_BOOTSTRAP_VER}.linux-amd64.tar.gz"
      fi
      download_verified "$go_url" "$go_tgz" "$GO_BOOTSTRAP_SHA256" "Go ${GO_BOOTSTRAP_VER} bootstrap"
      rm -rf "$go_dir"
      mkdir -p "$go_dir"
      tar -xzf "$go_tgz" -C "$go_dir" --strip-components=1
    fi
    bootstrap_go="$go_dir/bin/go"
  fi

  run_logged fetch-go-ohos env GO_BOOTSTRAP="$bootstrap_go" \
    bash "$PROJECT/native/iec/scripts/optional/fetch_go_ohos.sh" \
    || die "fetch_go_ohos.sh 执行失败"
}

clone_or_pin_repo() {
  local url="$1" dest="$2" ref="$3" sentinel="$4"
  if [[ ! -e "$dest" ]]; then
    git init -q "$dest"
    git -C "$dest" remote add origin "$url"
    git -C "$dest" fetch --depth 1 origin "$ref"
    git -C "$dest" checkout -q --detach FETCH_HEAD
  fi
  [[ -f "$dest/$sentinel" && -e "$dest/.git" ]] || die "插件源码不完整：$dest"
  local expected head status
  expected=$(git -C "$dest" rev-parse --verify "$ref^{commit}") || die "缺少插件源码版本 $ref，请使用干净的 ADDON_SRC"
  head=$(git -C "$dest" rev-parse HEAD) || die "无法读取插件提交：$dest"
  status=$(git -C "$dest" status --porcelain --untracked-files=all) || die "无法检查插件源码：$dest"
  [[ "$head" == "$expected" && -z "$status" ]] || die "插件源码与 $ref 不一致，请使用干净的 ADDON_SRC"
}

engine_version() {
  local version
  version=$(sed -nE 's/^ENGINE_VERSION="([0-9A-Za-z.+-]+)"[[:space:]]*$/\1/p' "$PROJECT/scripts/pack-native.sh") || return 1
  [[ -n "$version" && "$version" != *$'\n'* ]] || return 1
  printf '%s\n' "$version"
}

# 清单与候选文件放在同一文件系统；任一 profile 或生成器失败均不覆盖旧清单。
refresh_engine_ship_list() (
  local eng="$NATIVE_ROOT/official-engine" list="$PROJECT/scripts/engine-ship-files.txt"
  local tmp profile
  tmp=$(mktemp -d "$PROJECT/scripts/.ship-list.XXXXXXXX") || exit 1
  trap 'rm -rf -- "$tmp"' EXIT
  for profile in sdk web; do
    mkdir -p "$tmp/$profile-home" || exit 1
    ( cd "$eng" && DSH_HOME="$tmp/$profile-home" node node_modules/@deepseek-ai/dsh/lib/bin.js \
        --profile "$profile" --dump-config ) >"$tmp/$profile.yml" 2>"$tmp/$profile.err" || {
      cat "$tmp/$profile.err" >&2; exit 1
    }
    if [[ -s "$tmp/$profile.err" ]] || ! grep -q "name: '@deepseek-ai/dsh-" "$tmp/$profile.yml"; then
      echo "$profile dump 不完整或存在诊断信息" >&2
      cat "$tmp/$profile.err" >&2
      exit 1
    fi
  done
  NATIVE_ROOT="$NATIVE_ROOT" NM="$eng/node_modules" NODE=node OUT="$tmp/list" \
    bash "$PROJECT/scripts/engine-prune/regenerate-ship-list.sh" "$tmp/sdk.yml" "$tmp/web.yml" || exit 1
  [[ -s "$tmp/list" ]] || exit 1
  # 生成器已执行 check-ship-list；避免无变化时改写时间戳。
  cmp -s "$tmp/list" "$list" || mv -fT "$tmp/list" "$list"
)

check_engine_deps() {
  local nm="$NATIVE_ROOT/official-engine/node_modules" version
  version=$(engine_version) || die "无法从 pack-native.sh 读取唯一 ENGINE_VERSION"
  node -e 'process.exit(require(process.argv[1]).version === process.argv[2] ? 0 : 1)' \
    "$nm/@deepseek-ai/dsh/package.json" "$version" || die "官方引擎版本不符，需 $version；检查 ENGINE_LOCKFILE 与依赖树"
  if [[ "$REFRESH_SHIP_LIST" -eq 1 && "${ship_list_refreshed:-0}" -eq 0 ]]; then
    run_logged regenerate-ship-list refresh_engine_ship_list || die "SDK/Web 双配置重建引擎清单失败"
    ship_list_refreshed=1
  fi
  node "$PROJECT/scripts/engine-prune/check-ship-list.mjs" "$nm" "$PROJECT/scripts/engine-ship-files.txt" \
    || die "引擎清单不匹配：请还原固定依赖或加 --refresh-ship-list 重跑"
}

step_engine_deps() {
  export_build_env
  # 1. 引擎版本以 pack-native.sh 为准。
  local DSH_ENGINE_VER
  DSH_ENGINE_VER=$(engine_version) || die "无法从 pack-native.sh 读取唯一 ENGINE_VERSION"
  local eng_dir="$NATIVE_ROOT/official-engine"
  mkdir -p "$eng_dir"
  if [[ -n "$ENGINE_LOCKFILE" ]]; then
    [[ -f "$ENGINE_LOCKFILE" ]] || die "指定的 ENGINE_LOCKFILE 不存在: $ENGINE_LOCKFILE"
    cp -f "$ENGINE_LOCKFILE" "$eng_dir/package-lock.json"
  fi

  local kit_pkg="$eng_dir/node_modules/@deepseek-ai/libreoffice-kit/package.json"
  local kit_nested="$eng_dir/node_modules/@deepseek-ai/dsh-office-kit/node_modules/@deepseek-ai/libreoffice-kit"
  if [[ ! -f "$eng_dir/node_modules/@deepseek-ai/dsh/package.json" || ! -f "$kit_pkg" || -d "$kit_nested" ]] ||
     ! node -e 'process.exit(require(process.argv[1]).version === process.argv[2] ? 0 : 1)' "$kit_pkg" "$LO_KIT_VER"; then
    # DSH 精确锁定旧 Kit。只补装顶层包会让它继续加载未打鸿蒙补丁的嵌套副本。
    (
      cd "$eng_dir"
      [[ -f package.json ]] || printf '{"name":"official-engine-staging","private":true}\n' > package.json
      npm pkg delete 'dependencies.@deepseek-ai/libreoffice-kit'
      npm pkg set "overrides.@deepseek-ai/libreoffice-kit=$LO_KIT_VER" "dependencies.@deepseek-ai/dsh=$DSH_ENGINE_VER"
    )
    if [[ -f "$eng_dir/package-lock.json" && ( -n "$ENGINE_LOCKFILE" || ! -d "$eng_dir/node_modules" ) ]]; then
      log "检测到 package-lock.json，使用 npm ci --ignore-scripts 还原锁定依赖树..."
      ( cd "$eng_dir" && npm ci --ignore-scripts )
    else
      log "安装 @deepseek-ai/dsh@${DSH_ENGINE_VER} 与 @deepseek-ai/libreoffice-kit@${LO_KIT_VER}..."
      ( cd "$eng_dir" && npm install --ignore-scripts )
    fi
  fi
  [[ ! -d "$kit_nested" ]] || die "发现未打补丁的嵌套 LibreOffice Kit，请重新生成安装锁"

  check_engine_deps

  # 2. pnpm 归档与 SHA-256 校验文件
  local pnpm_dir="$NATIVE_ROOT/pnpm-pack"
  local pnpm_tgz="$pnpm_dir/pnpm-${PNPM_VER}.tgz"
  mkdir -p "$pnpm_dir"
  if [[ ! -f "$pnpm_tgz" ]]; then
    log "打包 pnpm@${PNPM_VER}..."
    ( cd "$pnpm_dir" && npm pack "pnpm@${PNPM_VER}" )
  fi
  verify_pnpm "$pnpm_tgz" || die "pnpm@$PNPM_VER 与固定摘要不一致"
  ( cd "$pnpm_dir" && sha256sum "pnpm-${PNPM_VER}.tgz" > "pnpm-${PNPM_VER}.tgz.sha256" )

  if [[ ${1:-} == runtime ]]; then return; fi  # CI selection
  # 3. Node 原生插件上游源码 (dsh-node-addon-require-builtin + node-addon-api)
  prepare_addon_sources
  ok "官方引擎依赖、pnpm 与插件源码已就绪"
}

prepare_addon_sources() {
  mkdir -p "$ADDON_SRC/napi"
  clone_or_pin_repo \
    "https://github.com/deepseek-ai/dsh-node-addon-require-builtin.git" \
    "$ADDON_SRC/repo" \
    "$REQUIRE_BUILTIN_REF" \
    "packages/native/src/node_api_addon.cc"
  clone_or_pin_repo \
    "https://github.com/nodejs/node-addon-api.git" \
    "$ADDON_SRC/napi/node-addon-api" \
    "$NODE_ADDON_API_REF" \
    "napi.h"
}

step_node() {
  export_build_env
  if ! run_logged build-node24 env NATIVE_BASE="$NATIVE_ROOT" PROJECT="$PROJECT" JOBS="$NODE_JOBS" \
      bash "$PROJECT/native/toolchain/build-node24.sh" all; then
    # build-node24.sh 内部二次重定向了探测与构建日志，失败时一并打印便于排错
    for sublog in "$NATIVE_ROOT/logs/compiler-probe.log" "$NATIVE_ROOT"/logs/node*.log; do
      if [[ -f "$sublog" ]]; then
        echo "---- 附加日志尾部 ($sublog) ----" >&2
        tail -n 50 "$sublog" >&2
      fi
    done
    die "build-node24.sh 执行失败"
  fi
}

step_addons() {
  export_build_env
  prepare_addon_sources
  [[ -x "$NATIVE_ROOT/compiler/bin/clang" && -x "$NATIVE_ROOT/compiler/bin/clang++" ]] \
    || die "缺少交叉编译器 wrapper（$NATIVE_ROOT/compiler/bin/clang{,++}），请先执行 node 阶段"
  run_logged build-addons env -u TARGET NATIVE_ROOT="$NATIVE_ROOT" ADDON_SRC="$ADDON_SRC" JOBS="$JOBS" \
    bash "$PROJECT/native/toolchain/build-addons.sh" \
    || die "build-addons.sh 执行失败"
}

step_core_libs() {
  export_build_env
  run_logged build-extra-commands bash "$PROJECT/native/iec/scripts/build_extra_commands.sh" || die "build_extra_commands 失败"
  run_logged build-zlib           bash "$PROJECT/native/iec/scripts/optional/build_zlib.sh" || die "build_zlib 失败"
  run_logged build-bzip2          bash "$PROJECT/native/iec/scripts/optional/build_bzip2.sh" || die "build_bzip2 失败"
  run_logged build-pcre2          bash "$PROJECT/native/iec/scripts/optional/build_pcre2.sh" || die "build_pcre2 失败"
  run_logged build-openssl        bash "$PROJECT/native/iec/scripts/optional/build_openssl.sh" || die "build_openssl 失败"
  run_logged build-gnutls         bash "$PROJECT/native/iec/scripts/optional/build_gnutls.sh" || die "build_gnutls 失败"
  run_logged build-curl           bash "$PROJECT/native/iec/scripts/optional/build_curl.sh" || die "build_curl 失败"
  run_logged build-xz             bash "$PROJECT/native/iec/scripts/optional/build_xz.sh" || die "build_xz 失败"
  run_logged build-zstd           bash "$PROJECT/native/iec/scripts/optional/build_zstd.sh" || die "build_zstd 失败"
  run_logged build-sqlite3        bash "$PROJECT/native/iec/scripts/optional/build_sqlite3.sh" || die "build_sqlite3 失败"
}

step_shell_and_archive() {
  export_build_env
  run_logged build-bash       env OHOS_SDK="$OHOS_SDK" IEC_ROOT="$PROJECT/native/iec" JOBS="$JOBS" \
    bash "$PROJECT/native/build-bash.sh" || die "build-bash 失败"
  run_logged build-toybox     bash "$PROJECT/native/iec/scripts/build_toybox.sh" || die "build_toybox 失败"
  run_logged build-libarchive bash "$PROJECT/native/iec/scripts/build_libarchive.sh" || die "build_libarchive 失败"
}

step_python_and_editors() {
  export_build_env
  run_logged build-libxml2     bash "$PROJECT/native/iec/scripts/optional/build_libxml2.sh" || die "build_libxml2 失败"
  run_logged build-libxslt     bash "$PROJECT/native/iec/scripts/optional/build_libxslt.sh" || die "build_libxslt 失败"
  run_logged build-pillow-deps bash "$PROJECT/native/iec/scripts/optional/build_pillow_deps.sh" || die "build_pillow_deps 失败"
  local pytools="$NATIVE_ROOT/python-extension-venv"
  DEBIAN_FRONTEND=noninteractive $SUDO apt-get install -y python3.12-venv
  python3.12 -m venv "$pytools"
  "$pytools/bin/python" -m pip install --only-binary=:all: \
    -r "$PROJECT/native/iec/scripts/optional/python-ohos/build-requirements.txt"
  run_logged build-python env PATH="$pytools/bin:$PATH" HOST_PYTHON="$pytools/bin/python" \
    LIBCXX22_INCLUDE="$NATIVE_ROOT/libcxx22-n1/include/c++/v1" \
    bash "$PROJECT/native/iec/scripts/optional/build_python.sh" || die "build_python 失败"
  run_logged build-less        bash "$PROJECT/native/iec/scripts/optional/build_less.sh" || die "build_less 失败"
  run_logged build-vim         bash "$PROJECT/native/iec/scripts/optional/build_vim.sh" || die "build_vim 失败"
}

step_cli_c_tools() {
  export_build_env
  run_logged build-git        bash "$PROJECT/native/iec/scripts/optional/build_git.sh" || die "build_git 失败"
  run_logged build-curlcmd    bash "$PROJECT/native/iec/scripts/optional/build_curlcmd.sh" || die "build_curlcmd 失败"
  run_logged build-opensslcmd bash "$PROJECT/native/iec/scripts/optional/build_opensslcmd.sh" || die "build_opensslcmd 失败"
  run_logged build-jq         bash "$PROJECT/native/iec/scripts/optional/build_jq.sh" || die "build_jq 失败"
  # 串行：Node 桥复用独立解释器已校验的 WAMR 归档。node 阶段还准备了指定
  # 版本的 Node 源码、LLVM 22 和 libcxx22-n1（WABT/Binaryen 的前置依赖）。
  run_logged build-wasm       bash "$PROJECT/native/iec/scripts/optional/build_wasm.sh" || die "build_wasm 失败"
  run_logged build-wasm-node  bash "$PROJECT/native/wasm-node/build.sh" || die "wasm-node 构建失败，请确认已完成 node 阶段"
  run_logged build-wasm-tools bash "$PROJECT/native/iec/scripts/optional/build_wasm_tools.sh" || die "build_wasm_tools 失败"
  run_logged build-wasm-cc    bash "$PROJECT/native/iec/scripts/optional/build_wasm_cc.sh" || die "build_wasm_cc 失败"
  run_logged build-bc         bash "$PROJECT/native/iec/scripts/optional/build_bc.sh" || die "build_bc 失败"
  run_logged build-grep       bash "$PROJECT/native/iec/scripts/optional/build_grep.sh" || die "build_grep 失败"
  run_logged build-openssh    bash "$PROJECT/native/iec/scripts/optional/build_openssh.sh" || die "build_openssh 失败"
  run_logged build-tree       bash "$PROJECT/native/iec/scripts/optional/build_tree.sh" || die "build_tree 失败"
  run_logged build-rsync      bash "$PROJECT/native/iec/scripts/optional/build_rsync.sh" || die "build_rsync 失败"
  run_logged build-bzip2cmd   bash "$PROJECT/native/iec/scripts/optional/build_bzip2cmd.sh" || die "build_bzip2cmd 失败"
}

step_go_tools() {
  export_build_env
  bash "$PROJECT/native/iec/scripts/optional/fetch_go_ohos.sh" --verify || die "请先执行 go-ohos 阶段"
  run_logged build-gh     bash "$PROJECT/native/iec/scripts/optional/build_gh.sh" || die "build_gh 失败"
  run_logged build-gitlfs bash "$PROJECT/native/iec/scripts/optional/build_gitlfs.sh" || die "build_gitlfs 失败"
  run_logged build-shfmt  bash "$PROJECT/native/iec/scripts/optional/build_shfmt.sh" || die "build_shfmt 失败"
  run_logged build-yq     bash "$PROJECT/native/iec/scripts/optional/build_yq.sh" || die "build_yq 失败"
}

step_rust_tools() {
  export_build_env
  [[ -x "$NATIVE_ROOT/compiler/bin/clang" ]] \
    || die "缺少交叉编译器 wrapper（$NATIVE_ROOT/compiler/bin/clang），请先执行 node 阶段"
  local rg_build="$NATIVE_ROOT/ripgrep-build"
  if [[ ! -f "$rg_build/src/crates/core/main.rs" ]]; then
    mkdir -p "$rg_build/src"
    download_verified \
        "https://github.com/BurntSushi/ripgrep/archive/refs/tags/14.1.1.tar.gz" \
        "$rg_build/ripgrep.tar.gz" \
        "4dad02a2f9c8c3c8d89434e47337aa654cb0e2aa50e806589132f186bf5c2b66" \
        "ripgrep 14.1.1"
    tar -xzf "$rg_build/ripgrep.tar.gz" -C "$rg_build/src" --strip-components=1
  fi
  run_logged build-ripgrep env \
    NATIVE_ROOT="$NATIVE_ROOT" \
    SRC="$rg_build/src" \
    BUILD="$rg_build/build" \
    PCRE2=1 \
    PCRE2_PREFIX="$PROJECT/native/iec/build/sysroot/usr" \
    bash "$PROJECT/scripts/rg/build-ripgrep.sh" || die "build-ripgrep 失败"
  if [[ ${1:-} == rg ]]; then return; fi  # CI selection
  run_logged build-bat env NATIVE_ROOT="$NATIVE_ROOT" \
    bash "$PROJECT/native/iec/scripts/optional/build_bat.sh" || die "build_bat 失败"
}

step_linuxuser() {
  local dest="$NATIVE_ROOT/iec/platform/ohos/har/libs/arm64-v8a/libqemu-aarch64.so"
  local lib="${LINUXUSER_PREBUILT:-}" out
  if [[ -z "$lib" ]]; then
    command -v docker >/dev/null || die "请在外层运行 build_linuxuser.sh 并通过 LINUXUSER_PREBUILT 传入 libqemu-aarch64.so，详见 docs/BUILD.md"
    out=$(mktemp -d "$NATIVE_ROOT/linuxuser.XXXXXXXX")
    run_logged build-linuxuser env OHOS_SDK="$OHOS_SDK" JOBS="$JOBS" \
      LINUXUSER_OUT="$out" LINUXUSER_TEST_ALPINE="${LINUXUSER_TEST_ALPINE:-0}" \
      bash "$PROJECT/native/iec/scripts/optional/build_linuxuser.sh" || die "QEMU 隔离构建失败"
    lib="$out/libqemu-aarch64.so"
  fi
  bash "$PROJECT/scripts/check-linuxuser.sh" "$lib" readelf
  if [[ ! "$lib" -ef "$dest" ]]; then install -Dm644 "$lib" "$dest"; fi
}

step_sync_libs() {
  export_build_env
  local proj_libs="$PROJECT/native/iec/platform/ohos/har/libs/arm64-v8a"
  local dest_libs="$NATIVE_ROOT/iec/platform/ohos/har/libs/arm64-v8a"
  mkdir -p "$dest_libs"

  # 直接产出到 $dest_libs 的库不从 HAR 同步，避免旧残留覆盖新产物。
  shopt -s nullglob
  local so_files=("$proj_libs"/*.so*)
  shopt -u nullglob
  if [[ "${#so_files[@]}" -gt 0 ]]; then
    local f base
    for f in "${so_files[@]}"; do
      base="$(basename "$f")"
      case "$base" in
        libnode.so|librg.so|libbatcmd.so|libqemu-aarch64.so) continue ;;
        libdropbear.so|libsftpcmd.so) continue ;; # 旧树中的 SSH 库在新库核验后清理
      esac
      cp -af "$f" "$dest_libs/$base"
    done
  else
    warn "$proj_libs 中未找到 .so 文件"
  fi

  # 核对 pack-native.sh 要求的全部 arm64-v8a 原生库
  local outputs expected_libs
  outputs=$(python3 "$PROJECT/scripts/ci/inventory.py") || die "无法读取 ARM64 原生库清单"
  read -r -a expected_libs <<< "$outputs"
  local missing=()
  for lib in "${expected_libs[@]}"; do
    [[ -f "$dest_libs/$lib" ]] || missing+=("$lib")
  done
  if [[ "${#missing[@]}" -gt 0 ]]; then
    die "同步后仍缺少原生库: ${missing[*]}"
  fi
  bash "$PROJECT/scripts/check-iec-libs.sh" "$dest_libs" "" readelf
  bash "$PROJECT/scripts/check-linuxuser.sh" "$dest_libs/libqemu-aarch64.so" readelf
  rm -f -- "$proj_libs"/{libdropbear,libsftpcmd}.so "$dest_libs"/{libdropbear,libsftpcmd}.so
  ok "全部 ${#expected_libs[@]} 个核心/命令行原生库已汇集至 $dest_libs"
}

step_libreoffice() {
  export_build_env
  [[ -n "${PYTHON:-}" && -x "${PYTHON:-}" ]] || die "未找到 python3.12（LibreOffice 构建要求 Python >= 3.11）"

  # Ubuntu 22.04 默认 GCC 11 (< 13)；显式传入 LLVM 22 宿主编译器以避开 configure-libreoffice-ohos.sh 的 clang++-22 剥离缺陷
  local lo_cc_env=()
  local gcc_major=0
  if command -v gcc >/dev/null 2>&1; then
    gcc_major="$(gcc -dumpversion | cut -d. -f1)"
  fi
  if [[ "$gcc_major" -lt 13 ]]; then
    log "宿主机 GCC (${gcc_major}) < 13，显式使用 /usr/lib/llvm-22/bin/clang{,++} 作为 LibreOffice 宿主编译器"
    lo_cc_env=(
      CC_FOR_BUILD="/usr/lib/llvm-22/bin/clang"
      CXX_FOR_BUILD="/usr/lib/llvm-22/bin/clang++"
    )
  fi

  run_logged build-libreoffice env -u TARGET \
    OHOS_SDK="$OHOS_SDK" \
    LO_WORK="$LO_WORK" \
    LLVM_PREFIX="/usr/lib/llvm-22" \
    PYTHON="$PYTHON" \
    JOBS="$LO_JOBS" \
    "${lo_cc_env[@]}" \
    bash "$PROJECT/native/libreoffice/build.sh" \
    || die "LibreOffice 构建失败"
}

step_pack() {
  export_build_env
  check_engine_deps  # 支持 --only pack 和已有 engine-deps.done 的断点续跑
  local tools="$PROJECT/entry/src/main/resources/rawfile/tools" profile
  local libs="$PROJECT/entry/libs/arm64-v8a"
  [[ -d "$LO_WORK/stage/runtime" && -d "$LO_WORK/stage/libraries" && -s "$LO_WORK/out/libdshoffice.so" ]] \
    || die "LibreOffice stage 或 worker 缺失，请补跑 libreoffice"
  run_logged pack-native env \
    LIB_ARCH=arm64-v8a SKIP_RELEASE_AUDIT=0 \
    OFFICE_NATIVE_INSDIR="$LO_WORK/src/core/instdir" OFFICE_NATIVE_WORKER="$LO_WORK/out/libdshoffice.so" \
    NATIVE_ROOT="$NATIVE_ROOT" \
    PROJECT="$PROJECT" \
    LO_WORK="$LO_WORK" \
    bash "$PROJECT/scripts/pack-native.sh" \
    || die "pack-native.sh 执行失败"
  cmp -s "$LO_WORK/out/libdshoffice.so" "$libs/libdshoffice.so" || die "打包的 LibreOffice worker 与构建结果不一致"
  run_logged runtime-manifest node "$PROJECT/scripts/runtime-manifest.mjs" check || die "运行时清单验收失败"
  for profile in sdk web; do
    run_logged "engine-dump-$profile" env NODE=node ENGINE_ARCHIVE="$tools/official-engine.tar.gz" \
      bash "$PROJECT/scripts/check-engine-dump.sh" "$profile" || die "归档引擎 $profile 配置与完整依赖树不一致"
  done
  run_logged audit-release npm --prefix "$PROJECT" run audit:release || die "发布审计失败"
}

# ==============================================================================
# 主流程
# ==============================================================================
if [[ ${BASH_SOURCE[0]} != "$0" ]]; then return 0; fi  # CI selection
log "Pocket Harness 全量原生库一键构建启动"
echo "  仓库目录:    $PROJECT"
echo "  构建根目录:  $NATIVE_ROOT"
echo "  OHOS SDK:    $OHOS_SDK"
echo "  LibreOffice: $LO_WORK (skip=$SKIP_LIBREOFFICE)"
echo "  并行任务数:  JOBS=$JOBS / NODE_JOBS=$NODE_JOBS / LO_JOBS=$LO_JOBS"

for step in "${ALL_STEPS[@]}"; do
  run_step "$step"
done

log "所选阶段完成。日志：$LOG_DIR"
if [[ -s "$STATE_DIR/pack.done" && "$SKIP_PACK" -eq 0 && "$SKIP_LIBREOFFICE" -eq 0 ]]; then
  echo "  - HAP 打包资产:   $PROJECT/entry/libs/arm64-v8a/ & $PROJECT/entry/src/main/resources/rawfile/tools/"
fi
