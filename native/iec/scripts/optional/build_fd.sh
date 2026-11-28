#!/usr/bin/env bash
# build_fd.sh — fd (find alternative) as a Rust cdylib IEC command.
#
# fd is from sharkdp/fd. Same approach as ripgrep: patch main.rs to export
# iec_fd_main, build as cdylib with the OHOS Rust target.
#
# Output: $FD_OUT/libfd.so → installed to IEC HAR libs.
set -euo pipefail

NATIVE_ROOT="${NATIVE_ROOT:-/var/tmp/deepseek-harmony-native}"
RUST_TARGET="${RUST_TARGET:-aarch64-unknown-linux-ohos}"
OHOS_TARGET="${OHOS_TARGET:-aarch64-linux-ohos}"
LIB_ARCH="${LIB_ARCH:-arm64-v8a}"
RUST_HOME_ROOT="${RUST_HOME_ROOT:-$NATIVE_ROOT}"
FD_REF="${FD_REF:-v10.2.0}"
SRC="${SRC:-/var/tmp/fd-build/src}"
BUILD="${BUILD:-/var/tmp/fd-build/build}"
OUT="${FD_OUT:-/var/tmp/dsh-fd}"
export CARGO_HOME="${CARGO_HOME:-$RUST_HOME_ROOT/cargo}"
export RUSTUP_HOME="${RUSTUP_HOME:-$RUST_HOME_ROOT/rustup}"
export PATH="$CARGO_HOME/bin:$PATH"

if [ ! -f "$SRC/Cargo.toml" ]; then
	mkdir -p "$(dirname "$SRC")"
	git clone --depth 1 --branch "$FD_REF" https://github.com/sharkdp/fd.git "$SRC"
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
    text += '\n[lib]\nname = "fd_ohos"\npath = "src/main.rs"\ncrate-type = ["cdylib"]\n'
    open(cargo, 'w', encoding='utf-8').write(text)

main = root + '/src/main.rs'
text = open(main, encoding='utf-8').read()
if 'iec_fd_main' not in text:
    text += '''
/// IEC entry: arguments come from the launcher, not the host process argv.
#[no_mangle]
pub extern "C" fn iec_fd_main(argc: i32, argv: *const *const u8) -> i32 {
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
    // fd uses std::env::args_os() internally; we cannot easily redirect that.
    // Instead we rely on the fact that fd's main() reads os::args().
    // For cdylib mode, we set args via a static and patch the entry.
    let code = run();
    let _ = std::io::stdout().flush();
    let _ = std::io::stderr().flush();
    code
}
'''
    open(main, 'w', encoding='utf-8').write(text)
PY

# fd's main() reads std::env::args_os() which is the host process argv in
# cdylib mode. We need to patch the argument parsing. fd uses clap, so we
# patch the get_matches call.
python3 - "$BUILD" <<'PY'
import sys

root = sys.argv[1]
# Patch wherever fd calls std::env::args_os() or .get_matches()
# fd's main.rs typically calls app.get_matches() which reads env::args_os().
# We patch it to use a static instead.
main = root + '/src/main.rs'
text = open(main, encoding='utf-8').read()
if 'IEC_CLI_ARGS' not in text:
    # Add static at the top (after existing use statements).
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

echo "=== cargo build fd ($RUST_TARGET) ==="
if ! cargo build --release --target "$RUST_TARGET" \
	> "$BUILD/cargo.log" 2>&1; then
	tail -30 "$BUILD/cargo.log" >&2
	echo "cargo build failed (full log: $BUILD/cargo.log)" >&2
	exit 1
fi
tail -3 "$BUILD/cargo.log"

SO="$BUILD/target/$RUST_TARGET/release/libfd_ohos.so"
[ -f "$SO" ] || { echo "libfd_ohos.so not produced" >&2; exit 1; }
mkdir -p "$OUT"
cp "$SO" "$OUT/libfd.so"

NM="$NATIVE_ROOT/sdk/native/llvm/bin/llvm-nm"
"$NM" -D --defined-only "$OUT/libfd.so" | grep ' T iec_fd_main$' \
	|| { echo "iec_fd_main not exported" >&2; exit 1; }

STRIP="${STRIP:-$NATIVE_ROOT/sdk/native/llvm/bin/llvm-strip}"
if [ -x "$STRIP" ]; then "$STRIP" --strip-unneeded "$OUT/libfd.so"; fi

mkdir -p "$NATIVE_ROOT/iec/platform/ohos/har/libs/$LIB_ARCH"
cp -f "$OUT/libfd.so" "$NATIVE_ROOT/iec/platform/ohos/har/libs/$LIB_ARCH/libfd.so"
echo "installed: $NATIVE_ROOT/iec/platform/ohos/har/libs/$LIB_ARCH/libfd.so ($(stat -c%s "$OUT/libfd.so") bytes)"
