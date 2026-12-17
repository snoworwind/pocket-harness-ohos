#!/usr/bin/env bash
# Runs INSIDE a brand-new Ubuntu 24.04 Docker container (see
# scripts/build-terminal-libghostty-vt-docker.sh). Builds libghostty-vt from
# pinned sources with Zig, runs the host self-test, and cross-links the native
# terminal with the OHOS NDK. No host toolchain is used.
set -euo pipefail

PROJECT_DIR="${PROJECT_DIR:-/src}"
OUT_DIR="${OUT_DIR:-/out}"
OHOS_SDK="${OHOS_SDK:-/ohos-sdk}"
WORK_DIR="${WORK_DIR:-/work}"

GHOSTTY_VT_VERSION="${GHOSTTY_VT_VERSION:-1.1.0}"
GHOSTTY_VT_SHA256="${GHOSTTY_VT_SHA256:-e6bc7f1299b57c74c61fbf8d8a05cc102974d0a848731dae568bb7a362eee570}"
GHOSTTY_VT_DEPS_SHA256="${GHOSTTY_VT_DEPS_SHA256:-a4165a3ad16193a0740eb77d1b1379d43cfd90f42d42a89bf74ce21794eb5ac8}"
ZIG_VERSION="${ZIG_VERSION:-0.17.1}"
ZIG_X86_64_SHA256="${ZIG_X86_64_SHA256:-3581863e3cbcfd0fce0efc682ce7e9e93da96668a977791d356a26d2a7e9b17a}"
ZIG_AARCH64_SHA256="${ZIG_AARCH64_SHA256:-a1546d5646eb184437918d6635ca6b762a0e889eac09cef720ee7a1ed3fe7795}"
LIBGHOSTTY_VT_OPTIMIZE="${LIBGHOSTTY_VT_OPTIMIZE:-ReleaseSmall}"
LIBGHOSTTY_VT_SIMD="${LIBGHOSTTY_VT_SIMD:-true}"
LIBGHOSTTY_VT_FEATURES="${LIBGHOSTTY_VT_FEATURES:--all,+render-state,+grid-introspection}"

echo "[container] Ubuntu $(. /etc/os-release && echo "$VERSION_ID") / $(uname -m)"
export DEBIAN_FRONTEND=noninteractive
if ! command -v g++ >/dev/null 2>&1 || ! command -v curl >/dev/null 2>&1 || ! command -v xz >/dev/null 2>&1; then
  if [ -n "${APT_MIRROR:-}" ]; then
    echo "[container] apt mirror: $APT_MIRROR"
    sed -i -e "s|http://archive.ubuntu.com/ubuntu|${APT_MIRROR}|g" \
           -e "s|http://security.ubuntu.com/ubuntu|${APT_MIRROR}|g" \
           /etc/apt/sources.list.d/ubuntu.sources
  fi
  apt-get update -qq
  apt-get install -y -qq --no-install-recommends \
    ca-certificates curl xz-utils tar gzip build-essential libasan8 libubsan1 >/dev/null
fi

mkdir -p "$WORK_DIR/downloads" "$WORK_DIR/src" "$OUT_DIR"

download() {
  local url="$1" file="$2" sha="$3"
  if [ ! -f "$file" ]; then
    echo "[container] download $(basename "$file")"
    curl -fsSL --retry 3 -o "$file" "$url"
  fi
  echo "$sha  $file" | sha256sum -c -
}

HOST_ARCH="$(uname -m)"
case "$HOST_ARCH" in
  x86_64)
    ZIG_ASSET="zig-x86_64-linux-${ZIG_VERSION}"
    ZIG_SHA="$ZIG_X86_64_SHA256"
    HOST_TRIPLE="x86_64-linux-gnu"
    ;;
  aarch64|arm64)
    ZIG_ASSET="zig-aarch64-linux-${ZIG_VERSION}"
    ZIG_SHA="$ZIG_AARCH64_SHA256"
    HOST_TRIPLE="aarch64-linux-gnu"
    ;;
  *)
    echo "[container] unsupported container arch: $HOST_ARCH" >&2
    exit 1
    ;;
esac

ZIG_TAR="$WORK_DIR/downloads/${ZIG_ASSET}.tar.xz"
download "https://ziglang.org/download/${ZIG_VERSION}/${ZIG_ASSET}.tar.xz" "$ZIG_TAR" "$ZIG_SHA"
if [ ! -x "$WORK_DIR/tool/$ZIG_ASSET/zig" ]; then
  mkdir -p "$WORK_DIR/tool"
  tar -xf "$ZIG_TAR" -C "$WORK_DIR/tool"
fi
ZIG="$WORK_DIR/tool/$ZIG_ASSET/zig"
echo "[container] Zig $("$ZIG" version)"

SRC_TAR="$WORK_DIR/downloads/libghostty-vt-${GHOSTTY_VT_VERSION}.tar.gz"
DEPS_TAR="$WORK_DIR/downloads/libghostty-vt-${GHOSTTY_VT_VERSION}-deps.tar.gz"
download "https://release.files.ghostty.org/libghostty-vt/${GHOSTTY_VT_VERSION}/libghostty-vt-${GHOSTTY_VT_VERSION}.tar.gz" "$SRC_TAR" "$GHOSTTY_VT_SHA256"
download "https://release.files.ghostty.org/libghostty-vt/${GHOSTTY_VT_VERSION}/libghostty-vt-${GHOSTTY_VT_VERSION}-deps.tar.gz" "$DEPS_TAR" "$GHOSTTY_VT_DEPS_SHA256"
tar -xzf "$SRC_TAR" -C "$WORK_DIR/src"
tar -xzf "$DEPS_TAR" -C "$WORK_DIR/src"
SRC_DIR="$WORK_DIR/src/libghostty-vt-${GHOSTTY_VT_VERSION}"
DEPS_DIR="$WORK_DIR/src/libghostty-vt-${GHOSTTY_VT_VERSION}-deps"
[ -d "$SRC_DIR" ] && [ -d "$DEPS_DIR" ] || { echo "[container] missing extracted sources" >&2; exit 1; }

build_variant() {
  local name="$1" target="$2"
  local out="$WORK_DIR/out-$name"
  local cache="$WORK_DIR/zig-cache-$name"
  rm -rf "$out" "$cache"
  echo "[container] zig build $name (target=$target optimize=$LIBGHOSTTY_VT_OPTIMIZE simd=$LIBGHOSTTY_VT_SIMD features=$LIBGHOSTTY_VT_FEATURES)"
  (
    cd "$SRC_DIR"
    ZIG_GLOBAL_CACHE_DIR="$cache" "$ZIG" build \
      --prefix "$out" \
      --system "$DEPS_DIR" \
      -Dtarget="$target" \
      -Dcpu=baseline \
      -Doptimize="$LIBGHOSTTY_VT_OPTIMIZE" \
      -Dsimd="$LIBGHOSTTY_VT_SIMD" \
      -Dvt-features="$LIBGHOSTTY_VT_FEATURES"
  )
  [ -f "$out/lib/libghostty-vt.a" ] || { echo "[container] missing libghostty-vt.a for $name" >&2; exit 1; }
}

# The three builds use independent Zig caches (required with --system) and
# compile mostly in parallel; run them concurrently to keep a fresh-container
# rebuild reasonable.
echo "[container] building arm64-musl, x86_64-musl and host variants"
build_variant arm64-musl aarch64-linux-musl > "$WORK_DIR/build-arm64.log" 2>&1 &
PID_ARM=$!
build_variant x86_64-musl x86_64-linux-musl > "$WORK_DIR/build-x86_64.log" 2>&1 &
PID_X64=$!
build_variant host "$HOST_TRIPLE" > "$WORK_DIR/build-host.log" 2>&1 &
PID_HOST=$!
build_ok=1
wait "$PID_ARM" || build_ok=0
wait "$PID_X64" || build_ok=0
wait "$PID_HOST" || build_ok=0
if [ "$build_ok" -ne 1 ]; then
  for log in build-arm64.log build-x86_64.log build-host.log; do
    echo "[container] ----- $log -----"
    tail -40 "$WORK_DIR/$log" || true
  done
  echo "[container] zig build failed" >&2
  exit 1
fi

rm -rf "$OUT_DIR/include" "$OUT_DIR/lib" "$OUT_DIR/verify"
mkdir -p "$OUT_DIR/include" "$OUT_DIR/lib/arm64-v8a" "$OUT_DIR/lib/x86_64"
cp -R "$WORK_DIR/out-arm64-musl/include/." "$OUT_DIR/include/"
cp "$WORK_DIR/out-arm64-musl/lib/libghostty-vt.a" "$OUT_DIR/lib/arm64-v8a/libghostty-vt.a"
cp "$WORK_DIR/out-x86_64-musl/lib/libghostty-vt.a" "$OUT_DIR/lib/x86_64/libghostty-vt.a"

{
  echo "name=libghostty-vt"
  echo "version=$GHOSTTY_VT_VERSION"
  echo "zig=$ZIG_VERSION"
  echo "source_sha256=$GHOSTTY_VT_SHA256"
  echo "deps_sha256=$GHOSTTY_VT_DEPS_SHA256"
  echo "optimize=$LIBGHOSTTY_VT_OPTIMIZE"
  echo "simd=$LIBGHOSTTY_VT_SIMD"
  echo "features=$LIBGHOSTTY_VT_FEATURES"
  echo "built_in=fresh-docker-ubuntu-24.04"
} > "$OUT_DIR/BUILDINFO"

echo "[container] sizes:"
ls -l "$OUT_DIR/lib/arm64-v8a/libghostty-vt.a" "$OUT_DIR/lib/x86_64/libghostty-vt.a"

echo "[container] host self-test (ASan/UBSan)"
g++ -std=c++17 -O1 -g -fno-omit-frame-pointer -fsanitize=address,undefined \
  -I"$PROJECT_DIR/native/terminal" \
  -I"$OUT_DIR/include" \
  "$PROJECT_DIR/native/terminal/terminal_core.cpp" \
  "$PROJECT_DIR/native/terminal/tests/terminal_core_selftest.cpp" \
  "$WORK_DIR/out-host/lib/libghostty-vt.a" \
  -o "$WORK_DIR/terminal_core_selftest"
ASAN_OPTIONS=detect_leaks=1 "$WORK_DIR/terminal_core_selftest"

cross_link() {
  local abi="$1" target="$2"
  local clangxx="$OHOS_SDK/native/llvm/bin/clang++"
  local sysroot="$OHOS_SDK/native/sysroot"
  local lib="$OUT_DIR/lib/$abi/libghostty-vt.a"
  local outdir="$OUT_DIR/verify/$abi"
  [ -x "$clangxx" ] || { echo "[container] OHOS clang++ not found: $clangxx" >&2; exit 1; }
  [ -f "$lib" ] || { echo "[container] missing archive: $lib" >&2; exit 1; }
  if [ ! -d "$sysroot/usr/lib/$target" ]; then
    echo "[container] skip cross link for $abi: SDK has no sysroot/usr/lib/$target"
    return 0
  fi
  if [ ! -e "$sysroot/usr/lib/$target/libace_napi.z.so" ]; then
    echo "[container] skip cross link for $abi: SDK has no NAPI library for $target"
    return 0
  fi
  mkdir -p "$outdir"
  echo "[container] OHOS cross compile + link ($abi -> $target)"
  local -a cflags=(
    "--target=$target" "--sysroot=$sysroot" -fPIC -O2 -g0 -std=gnu++17
    -D__MUSL__ -fstack-protector-strong -fdata-sections -ffunction-sections
    -I"$PROJECT_DIR/native/terminal" -I"$OUT_DIR/include" -I"$sysroot/usr/include"
  )
  "$clangxx" "${cflags[@]}" -c "$PROJECT_DIR/native/terminal/terminal_core.cpp" -o "$outdir/terminal_core.o"
  "$clangxx" "${cflags[@]}" -c "$PROJECT_DIR/native/terminal/terminal_napi.cpp" -o "$outdir/terminal_napi.o"
  "$clangxx" "--target=$target" "--sysroot=$sysroot" -shared \
    -Wl,-soname,libdsh_terminal.so -Wl,-z,defs -Wl,--no-undefined \
    -o "$outdir/libdsh_terminal.so" \
    "$outdir/terminal_core.o" "$outdir/terminal_napi.o" "$lib" \
    -L"$sysroot/usr/lib/$target" -L"$OHOS_SDK/native/llvm/lib/$target" \
    -lace_napi.z -lc++_shared
  "$OHOS_SDK/native/llvm/bin/llvm-readelf" -h "$outdir/libdsh_terminal.so" | grep -E 'Class:|Machine:' || true
  "$OHOS_SDK/native/llvm/bin/llvm-readelf" -d "$outdir/libdsh_terminal.so" | grep NEEDED || true
  ls -l "$outdir/libdsh_terminal.so"
}

cross_link arm64-v8a aarch64-linux-ohos
cross_link x86_64 x86_64-linux-ohos

echo "[container] all done"
