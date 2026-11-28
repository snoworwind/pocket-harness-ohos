#!/usr/bin/env bash
# build_delta.sh — delta (git diff viewer) as a Rust cdylib IEC command.
#
# delta is from dandavison/delta. Same cdylib approach as ripgrep/fd/bat.
#
# Output: $DELTA_OUT/libdelta.so → installed to IEC HAR libs.
set -euo pipefail

NATIVE_ROOT="${NATIVE_ROOT:-/var/tmp/deepseek-harmony-native}"
RUST_TARGET="${RUST_TARGET:-aarch64-unknown-linux-ohos}"
OHOS_TARGET="${OHOS_TARGET:-aarch64-linux-ohos}"
LIB_ARCH="${LIB_ARCH:-arm64-v8a}"
RUST_HOME_ROOT="${RUST_HOME_ROOT:-$NATIVE_ROOT}"
DELTA_REF="${DELTA_REF:-0.18.2}"
SRC="${SRC:-/var/tmp/delta-build/src}"
BUILD="${BUILD:-/var/tmp/delta-build/build}"
OUT="${DELTA_OUT:-/var/tmp/dsh-delta}"
export CARGO_HOME="$RUST_HOME_ROOT/cargo"
export RUSTUP_HOME="$RUST_HOME_ROOT/rustup"
export PATH="$CARGO_HOME/bin:$PATH"

if [ ! -f "$SRC/Cargo.toml" ]; then
	mkdir -p "$(dirname "$SRC")"
	git clone --depth 1 --branch "$DELTA_REF" https://github.com/dandavison/delta.git "$SRC"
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
    text += '\n[lib]\nname = "delta_ohos"\npath = "src/main.rs"\ncrate-type = ["cdylib"]\n'
    open(cargo, 'w', encoding='utf-8').write(text)

main = root + '/src/main.rs'
text = open(main, encoding='utf-8').read()
if 'iec_delta_main' not in text:
    text += '''
/// IEC entry point for delta.
#[no_mangle]
pub extern "C" fn iec_delta_main(argc: i32, argv: *const *const u8) -> i32 {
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
    *IEC_CLI_ARGS.lock().unwrap() = Some(args);
    let code = match run_app() {
        Ok(code) => code,
        Err(error) => {
            eprintln!("{error}");
            2
        }
    };
    *IEC_CLI_ARGS.lock().unwrap() = None;
    let _ = std::io::stdout().flush();
    let _ = std::io::stderr().flush();
    code
}
'''
    open(main, 'w', encoding='utf-8').write(text)
PY

# Patch clap arg parsing (delta reads std::env::args_os()).
python3 - "$BUILD" <<'PY'
import sys

root = sys.argv[1]
main = root + '/src/main.rs'
text = open(main, encoding='utf-8').read()
if 'static IEC_CLI_ARGS' not in text:
    anchor = '#[cfg(not(tarpaulin_include))]\nfn main()'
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

cli = root + '/src/cli.rs'
text = open(cli, encoding='utf-8').read()
old = 'std::env::args_os().collect::<Vec<_>>()'
if old not in text:
    raise SystemExit('delta CLI argument parser changed')
open(cli, 'w', encoding='utf-8').write(text.replace(old, 'crate::iec_args()', 1))
PY

LINKER_VAR="CARGO_TARGET_$(echo "$RUST_TARGET" | tr '[:lower:]-' '[:upper:]_')_LINKER"
export "$LINKER_VAR=$NATIVE_ROOT/compiler/bin/clang"
export "CC_${RUST_TARGET//-/_}=$NATIVE_ROOT/compiler/bin/clang"
export "CFLAGS_${RUST_TARGET//-/_}=--target=$OHOS_TARGET --sysroot=$NATIVE_ROOT/sdk/native/sysroot"
export LIBZ_SYS_STATIC=1
export RUSTFLAGS="-C link-arg=--target=$OHOS_TARGET -C link-arg=--sysroot=$NATIVE_ROOT/sdk/native/sysroot -C link-arg=-fuse-ld=lld"

echo "=== cargo build delta ($RUST_TARGET) ==="
if ! (cargo update -p ctrlc --precise 3.4.7 &&
	cargo build --locked --release --lib --target "$RUST_TARGET") \
	> "$BUILD/cargo.log" 2>&1; then
	tail -30 "$BUILD/cargo.log" >&2
	echo "cargo build failed (full log: $BUILD/cargo.log)" >&2
	exit 1
fi
tail -3 "$BUILD/cargo.log"

SO="$BUILD/target/$RUST_TARGET/release/libdelta_ohos.so"
[ -f "$SO" ] || { echo "libdelta_ohos.so not produced" >&2; exit 1; }
mkdir -p "$OUT"
cp "$SO" "$OUT/libdelta.so"

NM="$NATIVE_ROOT/sdk/native/llvm/bin/llvm-nm"
"$NM" -D --defined-only "$OUT/libdelta.so" | grep ' T iec_delta_main$' \
	|| { echo "iec_delta_main not exported" >&2; exit 1; }

STRIP="${STRIP:-$NATIVE_ROOT/sdk/native/llvm/bin/llvm-strip}"
if [ -x "$STRIP" ]; then "$STRIP" --strip-unneeded "$OUT/libdelta.so"; fi

mkdir -p "$NATIVE_ROOT/iec/platform/ohos/har/libs/$LIB_ARCH"
cp -f "$OUT/libdelta.so" "$NATIVE_ROOT/iec/platform/ohos/har/libs/$LIB_ARCH/libdelta.so"
echo "installed: $NATIVE_ROOT/iec/platform/ohos/har/libs/$LIB_ARCH/libdelta.so ($(stat -c%s "$OUT/libdelta.so") bytes)"
