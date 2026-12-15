#!/usr/bin/env bash
# build_bat.sh — bat (cat with syntax highlighting) as a Rust cdylib IEC command.
#
# bat is from sharkdp/bat. Same cdylib approach as ripgrep.
#
# Output: $BAT_OUT/libbat.so → libbatcmd.so in IEC HAR libs.
set -euo pipefail

NATIVE_ROOT="${NATIVE_ROOT:-/var/tmp/deepseek-harmony-native}"
RUST_TARGET="${RUST_TARGET:-aarch64-unknown-linux-ohos}"
OHOS_TARGET="${OHOS_TARGET:-aarch64-linux-ohos}"
LIB_ARCH="${LIB_ARCH:-arm64-v8a}"
RUST_HOME_ROOT="${RUST_HOME_ROOT:-$NATIVE_ROOT}"
BAT_REF="${BAT_REF:-v0.25.0}"
# Pin the immutable commit behind the tag; cargo must also honor the lockfile.
# A moved tag or a drifted dependency tree must not change libbatcmd.so, which
# ships in the HAP and runs inside the app process.
BAT_COMMIT="${BAT_COMMIT:-25f4f96ea3afb6fe44552f3b38ed8b1540ffa1b3}"
SRC="${SRC:-/var/tmp/bat-build/src}"
BUILD="${BUILD:-/var/tmp/bat-build/build}"
OUT="${BAT_OUT:-/var/tmp/dsh-bat}"
export CARGO_HOME="$RUST_HOME_ROOT/cargo"
export RUSTUP_HOME="$RUST_HOME_ROOT/rustup"
export PATH="$CARGO_HOME/bin:$PATH"

if [ ! -e "$SRC/.git" ]; then
	if [ -e "$SRC" ]; then
		echo "ERROR: $SRC exists but is not a git checkout; remove it to fetch bat $BAT_COMMIT" >&2
		exit 1
	fi
	mkdir -p "$(dirname "$SRC")"
	git init -q "$SRC"
	git -C "$SRC" remote add origin https://github.com/sharkdp/bat.git
	if ! git -C "$SRC" fetch --depth 1 origin "$BAT_COMMIT" >/dev/null 2>&1; then
		# Hosts that cannot fetch by SHA fall back to the tag, then verify the
		# resulting HEAD below instead of trusting the tag.
		git -C "$SRC" fetch --depth 1 origin "$BAT_REF" \
			|| { echo "ERROR: cannot fetch bat $BAT_COMMIT" >&2; exit 1; }
	fi
	git -C "$SRC" checkout -q --detach FETCH_HEAD \
		|| { echo "ERROR: cannot checkout bat $BAT_COMMIT" >&2; exit 1; }
fi
HEAD="$(git -C "$SRC" rev-parse HEAD 2>/dev/null || true)"
[ "$HEAD" = "$BAT_COMMIT" ] \
	|| { echo "ERROR: bat checkout is ${HEAD:-unknown}, expected $BAT_COMMIT" >&2; exit 1; }
SRC="$(cd "$SRC" && pwd)"

rm -rf "$BUILD"; mkdir -p "$BUILD"
cp -a "$SRC/." "$BUILD/"
cd "$BUILD"

python3 - "$BUILD" "$SRC" <<'PY'
import json, sys

root = sys.argv[1]
# Keep bat's upstream library as a dependency while building the CLI as a cdylib.
cargo = root + '/Cargo.toml'
text = open(cargo, encoding='utf-8').read()
if 'name = "bat"\n' not in text or '[dependencies]\n' not in text:
    raise SystemExit('bat Cargo manifest changed')
text = text.replace('name = "bat"\n', 'name = "bat-iec"\n', 1)
text = text.replace('[dependencies]\n',
                    f'[dependencies]\nbat = {{ path = {json.dumps(sys.argv[2])} }}\n', 1)
text += '\n[lib]\nname = "bat_ohos"\npath = "src/bin/bat/main.rs"\ncrate-type = ["cdylib"]\n'
open(cargo, 'w', encoding='utf-8').write(text)

main = root + '/src/bin/bat/main.rs'
text = open(main, encoding='utf-8').read()
if 'iec_bat_main' not in text:
    text += '''
/// IEC entry point for bat.
#[allow(unsafe_code)]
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
    *IEC_CLI_ARGS.lock().unwrap() = Some(args);
    let code = match run() {
        Ok(true) => 0,
        Ok(false) => 1,
        Err(error) => {
            default_error_handler(&error, &mut std::io::stderr().lock());
            1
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

# bat also reads std::env::args_os(); patch clap arg parsing.
python3 - "$BUILD" <<'PY'
import sys

root = sys.argv[1]
main = root + '/src/bin/bat/main.rs'
text = open(main, encoding='utf-8').read()
if 'static IEC_CLI_ARGS' not in text:
    anchor = 'fn main()'
    if anchor in text:
        text = text.replace(anchor, '''static IEC_CLI_ARGS: std::sync::Mutex<Option<Vec<std::ffi::OsString>>> =
    std::sync::Mutex::new(None);

fn iec_args() -> std::vec::IntoIter<std::ffi::OsString> {
    if let Some(args) = IEC_CLI_ARGS.lock().unwrap().as_ref() {
        return args.clone().into_iter();
    }
    wild::args_os().collect::<Vec<_>>().into_iter()
}

''' + anchor, 1)
        open(main, 'w', encoding='utf-8').write(text)

app = root + '/src/bin/bat/app.rs'
text = open(app, encoding='utf-8').read()
if 'wild::args_os()' not in text:
    raise SystemExit('bat CLI argument parser changed')
open(app, 'w', encoding='utf-8').write(text.replace('wild::args_os()', 'crate::iec_args()'))
PY

LINKER_VAR="CARGO_TARGET_$(echo "$RUST_TARGET" | tr '[:lower:]-' '[:upper:]_')_LINKER"
export "$LINKER_VAR=$NATIVE_ROOT/compiler/bin/clang"
export "CC_${RUST_TARGET//-/_}=$NATIVE_ROOT/compiler/bin/clang"
export "CFLAGS_${RUST_TARGET//-/_}=--target=$OHOS_TARGET --sysroot=$NATIVE_ROOT/sdk/native/sysroot -ffile-prefix-map=$BUILD=/build/bat -ffile-prefix-map=$NATIVE_ROOT=/build/native -ffile-prefix-map=$HOME=/build/home"
export LIBZ_SYS_STATIC=1
export RUSTFLAGS="-C link-arg=--target=$OHOS_TARGET -C link-arg=--sysroot=$NATIVE_ROOT/sdk/native/sysroot -C link-arg=-fuse-ld=lld --remap-path-prefix=$BUILD=/build/bat --remap-path-prefix=$CARGO_HOME=/build/cargo --remap-path-prefix=$RUSTUP_HOME=/build/rustup --remap-path-prefix=$HOME=/build/home"

echo "=== cargo fetch upstream bat (--locked) & build bat-iec ($RUST_TARGET, --offline) ==="
if ! (cargo fetch --locked --manifest-path "$SRC/Cargo.toml" && \
	cargo build --release --lib --target "$RUST_TARGET" --offline) \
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
cp -f "$OUT/libbat.so" "$NATIVE_ROOT/iec/platform/ohos/har/libs/$LIB_ARCH/libbatcmd.so"
echo "installed: $NATIVE_ROOT/iec/platform/ohos/har/libs/$LIB_ARCH/libbatcmd.so ($(stat -c%s "$OUT/libbat.so") bytes)"
