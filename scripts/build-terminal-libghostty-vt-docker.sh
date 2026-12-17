#!/usr/bin/env bash
# Build libghostty-vt artifacts for the native terminal inside a brand-new
# Ubuntu 24.04 Docker container in WSL. The container is removed afterwards;
# every invocation gets a fresh container and no host toolchain is used.
#
# Usage (in WSL):
#   bash scripts/build-terminal-libghostty-vt-docker.sh
#
# If the current user cannot access the Docker socket:
#   wsl -u root bash scripts/build-terminal-libghostty-vt-docker.sh
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
OHOS_SDK="${OHOS_SDK:-/build/ohos/sdk}"
TARGET_DIR="$PROJECT_DIR/native/terminal/libghostty-vt"
STAGE_DIR="$TARGET_DIR/prebuilt.new"
FINAL_DIR="$TARGET_DIR/prebuilt"

command -v docker >/dev/null 2>&1 || { echo "docker is required in WSL" >&2; exit 1; }
if ! docker info >/dev/null 2>&1; then
  echo "Cannot access the Docker daemon. Run as root in WSL (wsl -u root ...) or join the docker group." >&2
  exit 1
fi
if [ ! -x "$OHOS_SDK/native/llvm/bin/clang++" ]; then
  echo "OHOS Linux SDK not found at $OHOS_SDK (set OHOS_SDK=...)" >&2
  exit 1
fi

rm -rf "$STAGE_DIR"
mkdir -p "$STAGE_DIR"

CONTAINER="dsh-libghostty-vt-$(date +%Y%m%d%H%M%S)-$$"
cleanup() {
  docker rm -f "$CONTAINER" >/dev/null 2>&1 || true
  rm -rf "$STAGE_DIR" >/dev/null 2>&1 || true
}
trap cleanup EXIT

echo "[host] fresh Docker container: $CONTAINER (ubuntu:24.04)"
docker run --rm --name "$CONTAINER" \
  -e "LIBGHOSTTY_VT_OPTIMIZE=${LIBGHOSTTY_VT_OPTIMIZE:-}" \
  -e "LIBGHOSTTY_VT_SIMD=${LIBGHOSTTY_VT_SIMD:-}" \
  -e "LIBGHOSTTY_VT_FEATURES=${LIBGHOSTTY_VT_FEATURES:-}" \
  -e "APT_MIRROR=${APT_MIRROR:-}" \
  -v "$PROJECT_DIR:/src:ro" \
  -v "$OHOS_SDK:/ohos-sdk:ro" \
  -v "$STAGE_DIR:/out" \
  ubuntu:24.04 bash /src/native/terminal/scripts/build-libghostty-vt-container.sh

rm -rf "$FINAL_DIR"
mv "$STAGE_DIR" "$FINAL_DIR"
trap - EXIT
echo "[host] artifacts: $FINAL_DIR"
find "$FINAL_DIR" -maxdepth 4 -type f -printf '  %p (%s bytes)\n' | sort
