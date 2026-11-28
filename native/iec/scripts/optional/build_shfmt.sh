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
SRC="${SHFMT_SRC:-$IEC_ROOT/thirdparty/sh}"
OUT_DIR="$IEC_ROOT/platform/ohos/har/libs/arm64-v8a"
OUT="$OUT_DIR/libshfmtcmd.so"

GO_TOOLCHAIN="${GO_TOOLCHAIN:-${GO_OHOS:+$GO_OHOS/bin/go}}"
GO_TOOLCHAIN="${GO_TOOLCHAIN:-go}"
GO_OS="${GO_OS:-openharmony}"

command -v "$GO_TOOLCHAIN" >/dev/null 2>&1 || iec_err "Go toolchain not found: $GO_TOOLCHAIN"
"$GO_TOOLCHAIN" tool dist list 2>/dev/null | grep -qx "$GO_OS/arm64" \
	|| iec_err "Go toolchain has no $GO_OS/arm64 target. Run fetch_go_ohos.sh first."

iec_clone_if_missing "$SRC" "https://github.com/mvdan/sh.git" "$SHFMT_REF"
mkdir -p "$OUT_DIR"

# Patch cmd/shfmt: rename main() to shfmtMain() returning int, then add an
# IEC export that calls it. shfmt's main() calls os.Exit(code); we capture the
# code instead.
EXPORT_FILE="$SRC/cmd/shfmt/ohos_export.go"
cat > "$EXPORT_FILE" <<'GO'
//go:build ignore
// +build ignore

// This file is only used for the OHOS c-shared build.
// It is excluded from normal builds by the ignore tag.
package main

/*
#include <stdint.h>
*/
import "C"

import (
	"os"
	"unsafe"
)

//export iec_shfmt_main
func iec_shfmt_main(argc C.int, argv C.uintptr_t) C.int {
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

# For c-shared builds we cannot use the ignore tag; instead we build with
# an overlay that includes the export. Simpler: remove the ignore tag and
# patch main to not call os.Exit when built as c-shared.
rm -f "$EXPORT_FILE"

# Patch main.go: wrap os.Exit so we can capture the exit code.
"${HOST_PY:-python3}" - "$SRC/cmd/shfmt/main.go" <<'PY'
import sys

path = sys.argv[1]
text = open(path, encoding="utf-8").read()
if 'iec_shfmt_exitcode' in text:
    raise SystemExit(0)  # Already patched.

# Inject a package-level exit-code variable and replace os.Exit.
text = text.replace(
    'package main',
    'package main\n\n// iec_shfmt_exitcode captures the exit code for the IEC c-shared entry.\nvar iec_shfmt_exitcode int',
    1
)
# Replace os.Exit(N) with { iec_shfmt_exitcode = N; return }.
import re
text = re.sub(r'\bos\.Exit\(', 'iecShfmtExit(', text)
# Add the helper function.
text += '\nfunc iecShfmtExit(code int) {\n\tiec_shfmt_exitcode = code\n\t// In c-shared mode we do not actually exit; the IEC wrapper reads the code.\n\t// For standalone builds this still exits.\n\tif os.Getenv("IEC_CSHARED") == "" {\n\t\tos.Exit(code)\n\t}\n}\n'
open(path, "w", encoding="utf-8").write(text)
PY

# Now create the export file without the ignore tag.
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

//export iec_shfmt_main
func iec_shfmt_main(argc C.int, argv C.uintptr_t) C.int {
	os.Setenv("IEC_CSHARED", "1")
	n := int(argc)
	args := unsafe.Slice((**C.char)(unsafe.Pointer(uintptr(argv))), n)
	os.Args = make([]string, n)
	for i, arg := range args {
		os.Args[i] = C.GoString(arg)
	}
	iec_shfmt_exitcode = 0
	main()
	return C.int(iec_shfmt_exitcode)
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
