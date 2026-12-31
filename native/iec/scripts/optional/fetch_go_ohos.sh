#!/bin/bash
# fetch_go_ohos.sh — build (or verify) the OpenHarmony Go toolchain.
#
# Stock Go's linux/arm64 c-shared output uses the initial-exec TLS model, and
# musl refuses to dlopen such a library:
#
#   Error relocating libghcmd.so: initial-exec TLS resolves to dynamic definition
#
# GOOS=android is not an alternative: its runtime finds the goroutine TLS slot
# through bionic's fixed TP offsets / pthread_key scan, which musl does not
# provide. Apply our OpenHarmony port to the verified Go release instead.
set -euo pipefail

IEC_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
# shellcheck disable=SC1091
source "$IEC_ROOT/scripts/lib/common.sh"

DEST="${GO_OHOS_DEST:-$IEC_ROOT/build/go-ohos}"
readonly VERSION=1.27.5
readonly SOURCE_SHA256=72b8bac669666b1a72706f0703babf8936f316183afd4cdc479adb2a59b34779
PATCH="$IEC_ROOT/scripts/optional/go-ohos/openharmony.patch"
STAMP="$DEST/.go-ohos-source"
KEY="go$VERSION:$SOURCE_SHA256:$(iec_sha256 "$PATCH")"
export GOTOOLCHAIN=local

verify() {
    [[ -f "$STAMP" && "$(<"$STAMP")" == "$KEY" ]] ||
        iec_err "unverified OpenHarmony Go cache; move $DEST aside and rebuild for go$VERSION"
    [[ "$("$DEST/bin/go" env GOVERSION)" == "go$VERSION" ]] || iec_err "wrong Go version"
    "$DEST/bin/go" tool dist list | grep -Fx openharmony/arm64 >/dev/null ||
        iec_err "missing openharmony/arm64 target"
    "$DEST/bin/go" version
}

if [[ -x "$DEST/bin/go" ]]; then
    verify
    exit 0
fi
[[ ${1:-} != --verify ]] || iec_err "missing OpenHarmony Go toolchain: $DEST/bin/go"
[[ ! -e "$DEST" ]] || iec_err "move incomplete toolchain aside: $DEST"
BOOTSTRAP="${GO_BOOTSTRAP:-$(command -v go || true)}"
[[ -x "$BOOTSTRAP" ]] || iec_err "set GO_BOOTSTRAP to Go >=1.24.6"
BOOTSTRAP_ROOT="$("$BOOTSTRAP" env GOROOT)"
ARCHIVE="go$VERSION.src.tar.gz"
TGZ="${NATIVE_ROOT:-$IEC_ROOT/build}/downloads/$ARCHIVE"
iec_fetch_verified "https://dl.google.com/go/$ARCHIVE" "$TGZ" "$SOURCE_SHA256" "$ARCHIVE"

# Build in a clean sibling directory so a failed build cannot become a cache hit.
mkdir -p "$(dirname "$DEST")"
WORK="$(mktemp -d "$DEST.tmp.XXXXXXXX")"
trap 'rm -rf -- "$WORK"' EXIT
tar -xzf "$TGZ" -C "$WORK" --strip-components=1
[[ "$(head -n1 "$WORK/VERSION")" == "go$VERSION" ]] || iec_err "wrong Go source version"
patch --batch --forward --fuzz=0 -d "$WORK" -p1 < "$PATCH"
( cd "$WORK/src" && GOROOT_BOOTSTRAP="$BOOTSTRAP_ROOT" GOROOT_FINAL="$DEST" bash make.bash )
echo "$KEY" > "$WORK/.go-ohos-source"
mv -T "$WORK" "$DEST"
trap - EXIT
verify
