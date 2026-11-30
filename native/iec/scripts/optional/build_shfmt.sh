#!/bin/bash
# build_shfmt.sh — shfmt (shell script formatter) as a Go c-shared IEC command.
#
# shfmt is from mvdan.cc/sh. The CLI at cmd/shfmt is package main; we add an
# ohos_export.go that wraps main() with an IEC-compatible entry point, then
# build with -buildmode=c-shared using the OpenHarmony Go toolchain.
#
# Requires: OpenHarmony Go toolchain (see fetch_go_ohos.sh).
#
# Output: platform/ohos/har/libs/arm64-v8a/libshfmtcmd.so
set -euo pipefail

IEC_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
ENV_FILE="$IEC_ROOT/scripts/env.sh"
[ -f "$ENV_FILE" ] || ENV_FILE="$IEC_ROOT/scripts/env.sh.example"
# shellcheck disable=SC1090
source "$ENV_FILE"
# shellcheck disable=SC1091
source "$IEC_ROOT/scripts/lib/common.sh"

SHFMT_REF="${SHFMT_REF:-v3.10.0}"
# Pin the immutable commit behind the tag: a moved tag must not change the
# source compiled into libshfmtcmd.so (the HAP runs it in the app process).
SHFMT_COMMIT="${SHFMT_COMMIT:-392da98b03853d889822bc2f62d61f4f92f37fa4}"
SRC="${SHFMT_SRC:-$IEC_ROOT/thirdparty/sh}"
OUT_DIR="$IEC_ROOT/platform/ohos/har/libs/arm64-v8a"
OUT="$OUT_DIR/libshfmtcmd.so"

GO_TOOLCHAIN="${GO_TOOLCHAIN:-${GO_OHOS:+$GO_OHOS/bin/go}}"
GO_TOOLCHAIN="${GO_TOOLCHAIN:-go}"
GO_OS="${GO_OS:-openharmony}"

command -v "$GO_TOOLCHAIN" >/dev/null 2>&1 || iec_err "Go toolchain not found: $GO_TOOLCHAIN"
"$GO_TOOLCHAIN" tool dist list 2>/dev/null | grep -qx "$GO_OS/arm64" \
	|| iec_err "Go toolchain has no $GO_OS/arm64 target. Run fetch_go_ohos.sh first."

iec_clone_if_missing "$SRC" "https://github.com/mvdan/sh.git" "$SHFMT_REF" "$SHFMT_COMMIT"
mkdir -p "$OUT_DIR"

# Convert main's os.Exit calls to an exit value recovered by the IEC entry.
EXPORT_FILE="$SRC/cmd/shfmt/ohos_export.go"
"${HOST_PY:-python3}" - "$SRC/cmd/shfmt/main.go" <<'PY'
import re, sys

path = sys.argv[1]
text = open(path, encoding="utf-8").read()
if 'iecShfmtExit(' in text:
    raise SystemExit(0)  # Already patched.

text = re.sub(r'\bos\.Exit\(', 'iecShfmtExit(', text)
open(path, "w", encoding="utf-8").write(text)
PY

cat > "$EXPORT_FILE" <<'GO'
package main

/*
#include <stdint.h>
*/
import "C"

import (
	"os"
	"unsafe"
)

type iecShfmtExitCode int

func iecShfmtExit(code int) { panic(iecShfmtExitCode(code)) }

//export iec_shfmt_main
func iec_shfmt_main(argc C.int, argv C.uintptr_t) (code C.int) {
	previousArgs := os.Args
	defer func() {
		os.Args = previousArgs
		if value := recover(); value != nil {
			if status, ok := value.(iecShfmtExitCode); ok {
				code = C.int(status)
			} else {
				panic(value)
			}
		}
	}()
	n := int(argc)
	args := unsafe.Slice((**C.char)(unsafe.Pointer(uintptr(argv))), n)
	os.Args = make([]string, n)
	for i, arg := range args {
		os.Args[i] = C.GoString(arg)
	}
	main()
	return 0
}
GO

( cd "$SRC" && \
	GOOS="$GO_OS" GOARCH=arm64 CGO_ENABLED=1 GOTOOLCHAIN=local \
	CC="$CLANG --target=$TARGET --sysroot=$SYSROOT" \
	"$GO_TOOLCHAIN" build -buildvcs=false -buildmode=c-shared -trimpath \
		-ldflags="-s -w" \
		-o "$OUT" ./cmd/shfmt ) \
	|| iec_err "shfmt Go build failed"

"$CLANG_DIR/llvm-nm" -D --defined-only "$OUT" | grep ' iec_shfmt_main$' >/dev/null \
	|| iec_err "shfmt: entry iec_shfmt_main is not exported"
if "$CLANG_DIR/llvm-readelf" -r "$OUT" | grep -q 'R_AARCH64_TLS_TPREL64'; then
	iec_err "shfmt: uses initial-exec TLS; build with OpenHarmony Go toolchain"
fi
rm -f "${OUT%.so}.h"
iec_log "done: $OUT ($(du -h "$OUT" | cut -f1))"
