#!/bin/bash
# build_yq.sh — yq (YAML/JSON processor) as a Go c-shared IEC command.
#
# yq is from github.com/mikefarah/yq. Same c-shared approach as gh.
#
# Requires: OpenHarmony Go toolchain (see fetch_go_ohos.sh).
#
# Output: platform/ohos/har/libs/arm64-v8a/libyqcmd.so
set -euo pipefail

IEC_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
ENV_FILE="$IEC_ROOT/scripts/env.sh"
[ -f "$ENV_FILE" ] || ENV_FILE="$IEC_ROOT/scripts/env.sh.example"
# shellcheck disable=SC1090
source "$ENV_FILE"
# shellcheck disable=SC1091
source "$IEC_ROOT/scripts/lib/common.sh"

YQ_REF="${YQ_REF:-v4.44.6}"
# Pin the immutable commit behind the tag: a moved tag must not change the
# source compiled into libyqcmd.so (the HAP runs it in the app process).
YQ_COMMIT="${YQ_COMMIT:-4839dbbf80445070a31c7a9c1055da527db2d5ee}"
SRC="${YQ_SRC:-$IEC_ROOT/thirdparty/yq}"
OUT_DIR="$IEC_ROOT/platform/ohos/har/libs/arm64-v8a"
OUT="$OUT_DIR/libyqcmd.so"

GO_TOOLCHAIN="${GO_TOOLCHAIN:-${GO_OHOS:+$GO_OHOS/bin/go}}"
GO_TOOLCHAIN="${GO_TOOLCHAIN:-go}"
GO_OS="${GO_OS:-openharmony}"

command -v "$GO_TOOLCHAIN" >/dev/null 2>&1 || iec_err "Go toolchain not found: $GO_TOOLCHAIN"
"$GO_TOOLCHAIN" tool dist list 2>/dev/null | grep -qx "$GO_OS/arm64" \
	|| iec_err "Go toolchain has no $GO_OS/arm64 target. Run fetch_go_ohos.sh first."

iec_clone_if_missing "$SRC" "https://github.com/mikefarah/yq.git" "$YQ_REF" "$YQ_COMMIT"
mkdir -p "$OUT_DIR"

# yq's main package is at the repo root (yq.go calls cobra). Patch it the
# same way as shfmt: capture the exit code for c-shared.
"${HOST_PY:-python3}" - "$SRC/yq.go" <<'PY'
import sys, re

path = sys.argv[1]
text = open(path, encoding="utf-8").read()
if 'iecYqExit(' in text:
    raise SystemExit(0)

text = re.sub(r'\bos\.Exit\(', 'iecYqExit(', text)
open(path, "w", encoding="utf-8").write(text)
PY

EXPORT_FILE="$SRC/ohos_export.go"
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

type iecYqExitCode int

func iecYqExit(code int) { panic(iecYqExitCode(code)) }

//export iec_yq_main
func iec_yq_main(argc C.int, argv C.uintptr_t) (code C.int) {
	previousArgs := os.Args
	defer func() {
		os.Args = previousArgs
		if value := recover(); value != nil {
			if status, ok := value.(iecYqExitCode); ok {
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
		-o "$OUT" . ) \
	|| iec_err "yq Go build failed"

"$CLANG_DIR/llvm-nm" -D --defined-only "$OUT" | grep ' iec_yq_main$' >/dev/null \
	|| iec_err "yq: entry iec_yq_main is not exported"
if "$CLANG_DIR/llvm-readelf" -r "$OUT" | grep -q 'R_AARCH64_TLS_TPREL64'; then
	iec_err "yq: uses initial-exec TLS; build with OpenHarmony Go toolchain"
fi
rm -f "${OUT%.so}.h"
iec_log "done: $OUT ($(du -h "$OUT" | cut -f1))"
