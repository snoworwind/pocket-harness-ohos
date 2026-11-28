#!/usr/bin/env bash
# build_bat.sh — bat (cat with syntax highlighting) as a Rust cdylib IEC command.
#
# bat is from sharkdp/bat. Same cdylib approach as ripgrep/fd.
#
# Output: $BAT_OUT/libbat.so → installed to IEC HAR libs.
set -euo pipefail

NATIVE_ROOT="${NATIVE_ROOT:-/var/tmp/deepseek-harmony-native}"
RUST_TARGET="${RUST_TARGET:-aarch64-unknown-linux-ohos}"
OHOS_TARGET="${OHOS_TARGET:-aarch64-linux-ohos}"
LIB_ARCH="${LIB_ARCH:-arm64-v8a}"
RUST_HOME_ROOT="${RUST_HOME_ROOT:-$NATIVE_ROOT}"
BAT_REF="${BAT_REF:-v0.25.0}"
SRC="${SRC:-/var/tmp/bat-build/src}"
BUILD="${BUILD:-/var/tmp/bat-build/build}"
OUT="${BAT_OUT:-/var/tmp/dsh-bat}"
export CARGO_HOME="$RUST_HOME_ROOT/cargo"
export RUSTUP_HOME="$RUST_HOME_ROOT/rustup"
export PATH="$CARGO_HOME/bin:$PATH"

if [ ! -f "$SRC/Cargo.toml" ]; then
	mkdir -p "$(dirname "$SRC")"
	git clone --depth 1 --branch "$BAT_REF" https://github.com/sharkdp/bat.git "$SRC"
fi

rm -rf "$BUILD"; mkdir -p "$BUILD"
cp -a "$SRC/." "$BUILD/"
cd "$BUILD"

python3 - "$BUILD" <<'PY'
import sys

root = sys.argv[1]
cargo = root + '/Cargo.toml'
text = open(cargo, encoding='utf-8').read()
if '[lib]' not in text:
    text += '\n[lib]\nname = "bat_ohos"\npath = "src/main.rs"\ncrate-type = ["cdylib"]\n'
    open(cargo, 'w', encoding='utf-8').write(text)

main = root + '/src/main.rs'
text = open(main, encoding='utf-8').read()
if 'iec_bat_main' not in text:
    text += '''
/// IEC entry point for bat.
#[no_mangle]
pub extern "C" fn iec_bat_main(argc: i32, argv: *const *const u8) -> i32 {
    use std::ffi::{CStr, OsString};
    use std::io::Write as _;
    use std::os::unix::ffi::OsStringExt as _;

    let mut args = Vec::new();
    if argc > 0 && !argv.is_null() {
        for i in 0..argc as isize {
            let p = unsafe { *argv.offset(i) };
            if p.is_null() { break; }
            let arg = unsafe { CStr::from_ptr(p as *const std::os::raw::c_char) };
            args.push(OsString::from_vec(arg.to_bytes().to_vec()));
        }
    }
    let code = run();
    let _ = std::io::stdout().flush();
    let _ = std::io::stderr().flush();
    code
}
'''
    open(main, 'w', encoding='utf-8').write(text)
PY

# bat also reads std::env::args_os(); patch clap arg parsing.
python3 - "$BUILD" <<'PY'
import sys

root = sys.argv[1]
main = root + '/src/main.rs'
text = open(main, encoding='utf-8').read()
if 'IEC_CLI_ARGS' not in text:
    anchor = 'fn main()'
    if anchor in text:
        text = text.replace(anchor, '''static IEC_CLI_ARGS: std::sync::Mutex<Option<Vec<std::ffi::OsString>>> =
    std::sync::Mutex::new(None);

fn iec_args() -> Vec<std::ffi::OsString> {
    if let Some(args) = IEC_CLI_ARGS.lock().unwrap().as_ref() {
        return args.clone();
    }
    std::env::args_os().collect()
}

''' + anchor, 1)
        open(main, 'w', encoding='utf-8').write(text)
PY

LINKER_VAR="CARGO_TARGET_$(echo "$RUST_TARGET" | tr '[:lower:]-' '[:upper:]_')_LINKER"
export "$LINKER_VAR=$NATIVE_ROOT/compiler/bin/clang"
export RUSTFLAGS="-C link-arg=--target=$OHOS_TARGET -C link-arg=--sysroot=$NATIVE_ROOT/sdk/native/sysroot -C link-arg=-fuse-ld=lld"

echo "=== cargo build bat ($RUST_TARGET) ==="
if ! cargo build --release --target "$RUST_TARGET" \
	> "$BUILD/cargo.log" 2>&1; then
	tail -30 "$BUILD/cargo.log" >&2
	echo "cargo build failed (full log: $BUILD/cargo.log)" >&2
	exit 1
fi
tail -3 "$BUILD/cargo.log"

SO="$BUILD/target/$RUST_TARGET/release/libbat_ohos.so"
[ -f "$SO" ] || { echo "libbat_ohos.so not produced" >&2; exit 1; }
mkdir -p "$OUT"
cp "$SO" "$OUT/libbat.so"

NM="$NATIVE_ROOT/sdk/native/llvm/bin/llvm-nm"
"$NM" -D --defined-only "$OUT/libbat.so" | grep ' T iec_bat_main$' \
	|| { echo "iec_bat_main not exported" >&2; exit 1; }

STRIP="${STRIP:-$NATIVE_ROOT/sdk/native/llvm/bin/llvm-strip}"
if [ -x "$STRIP" ]; then "$STRIP" --strip-unneeded "$OUT/libbat.so"; fi

mkdir -p "$NATIVE_ROOT/iec/platform/ohos/har/libs/$LIB_ARCH"
cp -f "$OUT/libbat.so" "$NATIVE_ROOT/iec/platform/ohos/har/libs/$LIB_ARCH/libbat.so"
echo "installed: $NATIVE_ROOT/iec/platform/ohos/har/libs/$LIB_ARCH/libbat.so ($(stat -c%s "$OUT/libbat.so") bytes)"
