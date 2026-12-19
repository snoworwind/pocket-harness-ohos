# Shared by host tests and the ARM64 OHOS build.
# Upstream v11.2.0, commit 88504569ca0b866453260fbc01f7990bbbf40b47.
QEMU_VERSION=11.2.0
QEMU_SHA256=baae6eac4a6dbeffaff194e23f0fe7f72514480071bb2d0f0e9b70c3b4aaded5
if [[ -z ${QEMU_SRC:-} ]]; then
    cache=$(mktemp -d)
    echo "Extracting QEMU in $cache" >&2
    archive="qemu-$QEMU_VERSION.tar.xz"
    if [[ -n ${QEMU_ARCHIVE:-} ]]; then
        cp "$QEMU_ARCHIVE" "$cache/$archive"
    else
        curl -fsSL --retry 2 "https://download.qemu.org/$archive" -o "$cache/$archive"
    fi
    printf '%s  %s\n' "$QEMU_SHA256" "$cache/$archive" | sha256sum -c -
    tar -C "$cache" -xf "$cache/$archive"
    QEMU_SRC="$cache/qemu-$QEMU_VERSION"
fi
src=$(realpath "$QEMU_SRC")
if [[ $(<"$src/VERSION") != "$QEMU_VERSION" ]]; then
    echo "Expected QEMU $QEMU_VERSION" >&2
    exit 1
fi
qemu_options=(--target-list=aarch64-linux-user --enable-tcg-interpreter
              --disable-system --disable-docs --disable-werror)

check_linuxuser_config() {
    grep -E 'TCG backend +: TCI\b' meson-logs/meson-log.txt
    grep -Ex '#define CONFIG_TCG_INTERPRETER( 1)?' config-host.h
    grep -Fx 'TARGET_DIRS=aarch64-linux-user' config-host.mak
}
