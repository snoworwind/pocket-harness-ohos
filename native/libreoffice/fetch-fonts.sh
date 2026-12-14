#!/usr/bin/env bash
# Fetch and verify metric-compatible open-source Office fonts into $LO_WORK/fonts.
#
# Fonts:
#   - Carlito (Calibri metric-compatible, SIL OFL 1.1)
#   - Caladea (Cambria metric-compatible, SIL OFL 1.1)
#   - Liberation Fonts 2.1.5 (Arial / Times New Roman / Courier New metric-compatible, SIL OFL 1.1)
#   - OpenSymbol (opens___.ttf from $LO_WORK/src/core when present, MPL-2.0)
set -euo pipefail

LO_WORK=${LO_WORK:-/build/libreoffice}
DOWNLOAD_PROXY=${DOWNLOAD_PROXY:-}
FONTS_DIR=${LO_FONTS_DIR:-$LO_WORK/fonts}
CACHE_DIR=$LO_WORK/src/fonts-cache

CARLITO_URL=${LO_CARLITO_URL:-https://dev-www.libreoffice.org/src/c74b7223abe75949b4af367942d96c7a-crosextrafonts-carlito-20130920.tar.gz}
CARLITO_SHA256=${LO_CARLITO_SHA256:-4bd12b6cbc321c1cf16da76e2c585c925ce956a08067ae6f6c64eff6ccfdaf5a}

CALADEA_URL=${LO_CALADEA_URL:-https://dev-www.libreoffice.org/src/368f114c078f94214a308a74c7e991bc-crosextrafonts-20130214.tar.gz}
CALADEA_SHA256=${LO_CALADEA_SHA256:-c48d1c2fd613c9c06c959c34da7b8388059e2408d2bb19845dc3ed35f76e4d09}

LIBERATION_URL=${LO_LIBERATION_URL:-https://github.com/liberationfonts/liberation-fonts/files/7261482/liberation-fonts-ttf-2.1.5.tar.gz}
LIBERATION_SHA256=${LO_LIBERATION_SHA256:-7191c669bf38899f73a2094ed00f7b800553364f90e2637010a69c0e268f25d0}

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
    curl -fL --retry 5 --retry-all-errors -o "$out.part" "$url"
    mv -f "$out.part" "$out"
  elif command -v wget >/dev/null 2>&1; then
    wget -O "$out.part" "$url"
    mv -f "$out.part" "$out"
  else
    echo "curl or wget is required" >&2
    exit 2
  fi
}

fetch_and_extract() {
  local name=$1 url=$2 expected_sha=$3
  local archive="$CACHE_DIR/$name.tar.gz"
  local tmp="$CACHE_DIR/$name-extract"
  if [[ -f "$archive" && $(sha256_of "$archive") == "$expected_sha" ]]; then
    echo "ok $name @ ${expected_sha:0:12}"
  else
    rm -f "$archive"
    download "$url" "$archive"
    local actual
    actual=$(sha256_of "$archive")
    [[ "$actual" == "$expected_sha" ]] || {
      echo "$name checksum mismatch: $actual (expected $expected_sha)" >&2
      rm -f "$archive"
      exit 2
    }
  fi
  rm -rf "$tmp"
  mkdir -p "$tmp"
  tar -xzf "$archive" -C "$tmp"
  find "$tmp" -type f \( -iname '*.ttf' -o -iname '*.otf' -o -iname '*.ttc' \) -exec cp -f {} "$FONTS_DIR/" \;
  find "$tmp" -type f \( -iname 'LICENSE*' -o -iname 'COPYING*' -o -iname 'OFL*' \) | while IFS= read -r lic; do
    cp -f "$lic" "$FONTS_DIR/${name}-$(basename "$lic")"
  done
  rm -rf "$tmp"
}

mkdir -p "$CACHE_DIR" "$FONTS_DIR"

fetch_and_extract "carlito" "$CARLITO_URL" "$CARLITO_SHA256"
fetch_and_extract "caladea" "$CALADEA_URL" "$CALADEA_SHA256"
fetch_and_extract "liberation" "$LIBERATION_URL" "$LIBERATION_SHA256"

OPENSYMBOL="$LO_WORK/src/core/extras/source/truetype/symbol/opens___.ttf"
if [[ -f "$OPENSYMBOL" ]]; then
  cp -f "$OPENSYMBOL" "$FONTS_DIR/opens___.ttf"
  echo "copied opens___.ttf from LibreOffice core"
fi

touch "$FONTS_DIR/.lo-fonts-ready"
echo "staged Office fonts in $FONTS_DIR ($(find "$FONTS_DIR" -type f -iname '*.ttf' | wc -l) ttf files)"
