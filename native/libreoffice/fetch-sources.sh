#!/usr/bin/env bash
# Fetch the pinned LibreOffice OHOS sources into $LO_WORK/src.
#
# Sources:
#   LibreOffice core 4f8889f...   tarball from GitHub codeload (sha256 verified)
#   Harmony-LibreOffice 3c4c0a9   git (gitcode)
#   dsh-libreoffice-kit 103dba4   git (GitHub)
#
# Every URL can be overridden, so a mirror or an HTTP proxy can be used without
# editing this script:
#   LO_CORE_TARBALL   / LO_CORE_REVISION / LO_CORE_TARBALL_SHA256
#   AIRWORD_REPO      / AIRWORD_REVISION
#   KIT_REPO          / KIT_REVISION
#   DOWNLOAD_PROXY    prefix added to the tarball URL, e.g. https://gh-proxy.com/
set -euo pipefail

LO_WORK=${LO_WORK:-$HOME/lo-ohos}
LO_CORE_REVISION=${LO_CORE_REVISION:-4f8889f928840ed79f608083640e178becc96292}
LO_CORE_TARBALL_SHA256=${LO_CORE_TARBALL_SHA256:-bbdf40253c7789cf6847aceb4638cbd4339a12a392ec171fd5972bfd48ef4575}
LO_CORE_TARBALL=${LO_CORE_TARBALL:-https://codeload.github.com/LibreOffice/core/tar.gz/$LO_CORE_REVISION}
AIRWORD_REPO=${AIRWORD_REPO:-https://gitcode.com/Andy88/Harmony-LibreOffice.git}
AIRWORD_REVISION=${AIRWORD_REVISION:-3c4c0a9a2b79879704d6f7ba1b40c3b05ad6a93c}
KIT_REPO=${KIT_REPO:-https://github.com/deepseek-ai/dsh-libreoffice-kit.git}
KIT_REVISION=${KIT_REVISION:-103dba4b8ac104f1fed096b6adc534057419f56a}
DOWNLOAD_PROXY=${DOWNLOAD_PROXY:-}

SRC=$LO_WORK/src
mkdir -p "$SRC"

sha256_of() {
  if command -v sha256sum >/dev/null 2>&1; then sha256sum "$1" | cut -d' ' -f1
  elif command -v shasum >/dev/null 2>&1; then shasum -a 256 "$1" | cut -d' ' -f1
  else echo "sha256sum or shasum is required" >&2; exit 2; fi
}

download() {
  local url=$1 out=$2
  if [[ -n "$DOWNLOAD_PROXY" ]]; then url="${DOWNLOAD_PROXY%/}/$url"; fi
  echo "downloading $url"
  if command -v curl >/dev/null 2>&1; then
    curl -fL --retry 5 --retry-all-errors -o "$out" "$url"
  elif command -v wget >/dev/null 2>&1; then
    wget -O "$out" "$url"
  else
    echo "curl or wget is required" >&2
    exit 2
  fi
}

checkout_git() {
  local repo=$1 dest=$2 revision=$3
  if [[ -d "$dest/.git" ]]; then
    if [[ $(git -C "$dest" rev-parse HEAD) == "$revision" ]]; then
      echo "ok $dest @ ${revision:0:12}"
      return
    fi
    git -C "$dest" fetch --depth 1 origin "$revision"
    git -C "$dest" checkout -q FETCH_HEAD
    return
  fi
  rm -rf "$dest"
  mkdir -p "$dest"
  git -C "$dest" init -q
  git -C "$dest" remote add origin "$repo"
  if ! git -C "$dest" fetch --depth 1 origin "$revision"; then
    echo "shallow fetch of $revision failed; cloning the full history" >&2
    rm -rf "$dest"
    git clone -q "$repo" "$dest"
    git -C "$dest" checkout -q "$revision"
    return
  fi
  git -C "$dest" checkout -q FETCH_HEAD
}

# --- LibreOffice core (tarball, sha256 verified) ----------------------------
core=$SRC/core
marker=$core/.lo-source-revision
if [[ -f "$marker" && $(cat "$marker") == "$LO_CORE_REVISION" ]]; then
  echo "ok $core @ ${LO_CORE_REVISION:0:12}"
else
  tarball=$SRC/core-$LO_CORE_REVISION.tar.gz
  if [[ ! -f "$tarball" ]]; then
    download "$LO_CORE_TARBALL" "$tarball"
  fi
  actual=$(sha256_of "$tarball")
  [[ "$actual" == "$LO_CORE_TARBALL_SHA256" ]] || {
    echo "core tarball checksum mismatch: $actual" >&2
    exit 2
  }
  rm -rf "$core"
  mkdir -p "$core"
  tar -xzf "$tarball" -C "$core" --strip-components=1
  printf '%s\n' "$LO_CORE_REVISION" > "$marker"
  echo "extracted $core @ ${LO_CORE_REVISION:0:12}"
fi

# --- Harmony-LibreOffice (porting patches) ---------------------------------
checkout_git "$AIRWORD_REPO" "$SRC/airword" "$AIRWORD_REVISION"
# --- dsh-libreoffice-kit (worker + core patches) ---------------------------
checkout_git "$KIT_REPO" "$SRC/kit" "$KIT_REVISION"

cat <<EOF
sources ready under $SRC
  core    $SRC/core    ($LO_CORE_REVISION)
  airword $SRC/airword ($AIRWORD_REVISION)
  kit     $SRC/kit     ($KIT_REVISION)
EOF
