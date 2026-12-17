#!/usr/bin/env bash
# One-shot build of the headless LibreOffice OHOS ARM64 runtime.
#
# Prerequisites are documented in native/libreoffice/README.md. In short:
#   - a Linux host with GCC >= 13 (or clang), Python >= 3.11 and the tools in
#     the README's apt list
#   - OHOS_SDK pointing at an OpenHarmony SDK root with native/sysroot
#   - about 25 GB free disk and 8+ GB RAM per compiler job
#
# Environment (all optional except OHOS_SDK):
#   LO_WORK        work directory (default: /build/libreoffice)
#   JOBS           parallel make jobs (default: number of CPUs)
#   OHOS_LLVM_BIN  clang 22 tool directory (default: $LO_WORK/toolchain/bin)
#   PYTHON         Python >= 3.11 (default: python3)
#   SKIP_SOURCES=1 skip fetch-sources.sh
#   SKIP_TOOLCHAIN=1 skip prepare-toolchain.sh
#   SKIP_BUILD=1   prepare/configure/stage only (no make)
set -euo pipefail

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
LO_WORK=${LO_WORK:-/build/libreoffice}
JOBS=${JOBS:-$( (nproc 2>/dev/null || sysctl -n hw.ncpu) )}
PYTHON=${PYTHON:-python3}
OHOS_SDK=${OHOS_SDK:?Point OHOS_SDK at the OpenHarmony SDK containing native/sysroot}
OHOS_LLVM_BIN=${OHOS_LLVM_BIN:-$LO_WORK/toolchain/bin}
export LO_WORK JOBS PYTHON OHOS_SDK OHOS_LLVM_BIN

case "$LO_WORK" in
  /home/*|/Users/*)
    echo "warning: LO_WORK ($LO_WORK) is under a user home directory; prefer a neutral root such as /build/libreoffice to avoid leaking host usernames into build outputs" >&2
    ;;
esac

SRC=$LO_WORK/src
LOGS=$LO_WORK/logs
OUT=$LO_WORK/out
STAGE=$LO_WORK/stage
mkdir -p "$LOGS" "$OUT"

run() {
  local name=$1
  shift
  echo "== $name"
  if ! "$@" >"$LOGS/$name.log" 2>&1; then
    echo "-- $name failed; last 40 lines of $LOGS/$name.log:" >&2
    tail -40 "$LOGS/$name.log" >&2
    exit 1
  fi
}

command -v git >/dev/null 2>&1 || { echo "git is required" >&2; exit 2; }
command -v python3 >/dev/null 2>&1 || { echo "python3 is required" >&2; exit 2; }
"$PYTHON" -c 'import sys; raise SystemExit(0 if sys.version_info >= (3, 11) else 1)' || {
  echo "Python >= 3.11 is required (set PYTHON)" >&2
  exit 2
}

if [[ "${SKIP_SOURCES:-0}" != 1 ]]; then
  run fetch-sources bash "$ROOT/native/libreoffice/fetch-sources.sh"
  run fetch-fonts bash "$ROOT/native/libreoffice/fetch-fonts.sh"
elif [[ ! -f "$LO_WORK/fonts/.lo-fonts-ready" ]]; then
  run fetch-fonts bash "$ROOT/native/libreoffice/fetch-fonts.sh"
fi

if [[ "${SKIP_TOOLCHAIN:-0}" != 1 ]]; then
  if [[ -x "$OHOS_LLVM_BIN/clang++" ]]; then
    echo "== prepare-toolchain (using $OHOS_LLVM_BIN)"
  else
    run prepare-toolchain bash "$ROOT/native/libreoffice/prepare-toolchain.sh"
  fi
fi

# A completed configure is the checkpoint: make may still be downloading or
# compiling. Hash the prepared tree (including generated configuration), not
# just HEAD: core normally comes from a tarball and patches are uncommitted.
checkpoint=$LO_WORK/.lo-configured.sha256
fingerprint() {
  "$PYTHON" - "$ROOT" "$SRC" <<'PY'
import hashlib, os, stat, subprocess, sys
from pathlib import Path

root, src = map(Path, sys.argv[1:])
digest = hashlib.sha256()

def add(value):
    digest.update(os.fsencode(value) + b'\0')

def visit(path):
    mode = path.lstat().st_mode
    add(path)
    add(str(mode))
    if stat.S_ISLNK(mode):
        add(os.readlink(path))
    elif stat.S_ISREG(mode):
        with path.open('rb') as f:
            add(hashlib.file_digest(f, 'sha256').hexdigest())
    elif stat.S_ISDIR(mode):
        for child in sorted(path.iterdir()):
            if child.name != '.git' and child not in outputs:
                visit(child)
    else:
        raise SystemExit(f'Unexpected source file: {path}')

core = src / 'core'
outputs = {core / d for d in ('workdir', 'workdir_for_build', 'instdir',
                             'instdir_for_build', 'external/tarballs')}
for key in ('LO_CORE_REVISION', 'LO_CORE_TARBALL_SHA256', 'AIRWORD_REVISION',
            'KIT_REVISION', 'OHOS_SDK', 'OHOS_LLVM_BIN', 'PYTHON', 'HOME',
            'CC_FOR_BUILD', 'CXX_FOR_BUILD', 'PKG_CONFIG_FOR_BUILD',
            'CFLAGS', 'CXXFLAGS', 'CPPFLAGS', 'LDFLAGS', 'LO_ASAN', 'LO_ENABLE_PDFIUM'):
    add(key)
    add(os.getenv(key, ''))
for name in ('native/libreoffice/build.sh', 'native/libreoffice/patches',
             'scripts/prepare-libreoffice-ohos.py', 'scripts/configure-libreoffice-ohos.sh',
             'native/iec/scripts/optional/node-ohos/libcxx_abi_compat.cc'):
    visit(root / name)
for tree in (core, src / 'airword', src / 'kit'):
    if (tree / '.git').exists():
        add(subprocess.check_output(['git', '-C', tree, 'rev-parse', 'HEAD']))
    visit(tree)
print(digest.hexdigest())
PY
}

if [[ -s "$checkpoint" && -s "$SRC/core/config_host.mk" && -s "$SRC/core/Makefile" ]] &&
   current=$(fingerprint) && [[ "$current" =~ ^[0-9a-f]{64}$ ]] &&
   [[ "$(<"$checkpoint")" == "$current" ]]; then
  echo '== resume configured LibreOffice tree (prepare/configure unchanged)'
else
  if [[ -e "$checkpoint" ]]; then
    echo '== checkpoint invalid; running normal prepare (use a clean LO_WORK if already patched)' >&2
    rm -f -- "$checkpoint"
  fi
  run prepare "$PYTHON" "$ROOT/scripts/prepare-libreoffice-ohos.py" \
  "$SRC/core" "$SRC/airword" "$SRC/kit" \
  --extra-patches "$ROOT/native/libreoffice/patches/0001-ohos-build-fixes.patch" \
  --extra-patches "$ROOT/native/libreoffice/patches/0002-dsh-pdf-rendering.patch" \
  --extra-patches "$ROOT/native/libreoffice/patches/0003-ohos-bootstrap-failure.patch" \
  --extra-patches "$ROOT/native/libreoffice/patches/0004-office-load-diagnostics.patch" \
  --extra-patches "$ROOT/native/libreoffice/patches/0005-ohos-component-library-path.patch" \
  --extra-patches "$ROOT/native/libreoffice/patches/0006-office-uno-load-diagnostics.patch" \
  --extra-patches "$ROOT/native/libreoffice/patches/0007-etonyek-ohos-compiler-rt.patch" \
  --extra-patches "$ROOT/native/libreoffice/patches/0008-office-frame-loader-diagnostics.patch" \
  --extra-patches "$ROOT/native/libreoffice/patches/0009-guard-filter-initialization.patch" \
  --extra-patches "$ROOT/native/libreoffice/patches/0010-office-initialize-sfx-filter-matcher.patch" \
  --extra-patches "$ROOT/native/libreoffice/patches/0011-office-preserve-load-errors.patch" \
  --extra-patches "$ROOT/native/libreoffice/patches/0012-office-view-and-odf-diagnostics.patch" \
  --extra-patches "$ROOT/native/libreoffice/patches/0013-office-offscreen-view-connection.patch" \
  --extra-patches "$ROOT/native/libreoffice/patches/0014-office-export-metadata-and-file-cleanup.patch" \
  --extra-patches "$ROOT/native/libreoffice/patches/0015-odf-sax-attribute-interface.patch" \
  --extra-patches "$ROOT/native/libreoffice/patches/0016-office-import-odt-metadata-dom.patch" \
  --extra-patches "$ROOT/native/libreoffice/patches/0017-office-hidden-view-and-format-paths.patch" \
  --extra-patches "$ROOT/native/libreoffice/patches/0018-office-csv-export-by-sheet-index.patch" \
  --extra-patches "$ROOT/native/libreoffice/patches/0019-office-preserve-csv-sheet-options.patch" \
  --extra-patches "$ROOT/native/libreoffice/patches/0020-office-local-calc-view-and-diagnostics.patch" \
  --extra-patches "$ROOT/native/libreoffice/patches/0021-office-odf-metadata-export-and-render-diagnostics.patch" \
  --extra-patches "$ROOT/native/libreoffice/patches/0022-office-impress-package-metadata-import.patch" \
  --extra-patches "$ROOT/native/libreoffice/patches/0023-office-slide-page-and-print-diagnostics.patch" \
  --extra-patches "$ROOT/native/libreoffice/patches/0024-office-impress-page-interface.patch" \
  --extra-patches "$ROOT/native/libreoffice/patches/0025-office-calc-cell-paint-diagnostics.patch" \
  --extra-patches "$ROOT/native/libreoffice/patches/0026-office-calc-text-output-diagnostics.patch" \
  --extra-patches "$ROOT/native/libreoffice/patches/0027-office-calc-metadata-and-formula-prefix.patch" \
  --extra-patches "$ROOT/native/libreoffice/patches/0028-office-odf-export-statistics.patch"

  run configure bash "$ROOT/scripts/configure-libreoffice-ohos.sh" "$SRC/core"
  current=$(fingerprint)
  tmp=$(mktemp "$checkpoint.XXXXXX")
  printf '%s\n' "$current" >"$tmp"
  mv -f -- "$tmp" "$checkpoint"
fi

if [[ "${SKIP_BUILD:-0}" != 1 ]]; then
  echo "== make -j$JOBS"
  if ! make -C "$SRC/core" -j"$JOBS" >"$LOGS/make.log" 2>&1; then
    echo "-- make failed; last 60 lines of $LOGS/make.log:" >&2
    tail -60 "$LOGS/make.log" >&2
    exit 1
  fi
fi

if [[ -f "$SRC/core/instdir/program/libsofficeapp.so" ]]; then
  run worker env KIT_REVISION="${KIT_REVISION:-}" \
    bash "$ROOT/scripts/build-libreoffice-ohos-helper.sh" "$SRC/core" "$SRC/kit" "$OUT"
  rm -rf "$STAGE"
  mkdir -p "$STAGE"
  stage_args=(
    "$SRC/core/instdir" "$OUT/libdshoffice.so" "$STAGE/runtime" "$STAGE/libraries"
  )
  if [[ -d "$LO_WORK/fonts" ]]; then
    stage_args+=(--fonts-dir "$LO_WORK/fonts")
  fi
  run stage "$PYTHON" "$ROOT/scripts/stage-libreoffice-ohos.py" "${stage_args[@]}"
  echo "runtime:   $STAGE/runtime"
  echo "libraries: $STAGE/libraries"
  echo "worker:    $OUT/libdshoffice.so"
else
  echo "build finished without instdir/program/libsofficeapp.so; check $LOGS/make.log" >&2
  exit 1
fi
