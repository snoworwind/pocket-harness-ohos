#!/usr/bin/env bash
set -euo pipefail
cd /tmp
export DEBIAN_FRONTEND=noninteractive
apt-get update
apt-get install -y --no-install-recommends build-essential cmake git curl ca-certificates \
    xz-utils bzip2 ninja-build pkg-config python3-venv python3-setuptools python3-wheel \
    python3-packaging libglib2.0-dev libffi-dev gcc-aarch64-linux-gnu libc6-dev-arm64-cross \
    zlib1g-dev flex bison gettext autoconf automake libtool patch file
fetch() {
    curl --fail --silent --show-error --location --retry 3 "$1" -o "$2"
    printf '%s  %s\n' "$3" "$2" | sha256sum -c -
}
fetch https://github.com/libffi/libffi/releases/download/v3.4.6/libffi-3.4.6.tar.gz \
    libffi-3.4.6.tar.gz b0dea9df23c863a7a50e825440f3ebffabd65df1497108e5d437747843895a4e
fetch https://github.com/PCRE2Project/pcre2/releases/download/pcre2-10.44/pcre2-10.44.tar.bz2 \
    pcre2-10.44.tar.bz2 d34f02e113cf7193a1ebf2770d3ac527088d485d4e047ed10e5d217c6ef5de96
fetch https://download.gnome.org/sources/glib/2.80/glib-2.80.5.tar.xz \
    glib-2.80.5.tar.xz 9f23a9de803c695bbfde7e37d6626b18b9a83869689dd79019bf3ae66c3e6771
fetch https://codeload.github.com/frida/proxy-libintl/tar.gz/refs/tags/0.4 \
    proxy.tar.gz 13ef3eea0a3bc0df55293be368dfbcff5a8dd5f4759280f28e030d1494a5dffb
fetch https://deb.debian.org/debian/pool/main/m/musl/musl_1.2.5.orig.tar.gz \
    musl.tar.gz a9a118bbe84d8764da0ea0d28b3ab3fae8477fc7e4085d90102b8596fc7c75e4
tar xf musl.tar.gz
for archive in libffi-*.tar.gz pcre2-*.tar.bz2 glib-*.tar.xz; do tar xf "$archive"; done
dest=glib-2.80.5/subprojects/proxy-libintl
mkdir -p "$dest"
tar xf proxy.tar.gz --strip-components=1 -C "$dest"
if [[ -f /tmp/src.tar.xz ]]; then
    export QEMU_ARCHIVE=/tmp/src.tar.xz
fi
source /repo/native/iec/scripts/lib/linuxuser-source.sh
# Meson emits relative paths in __FILE__. Keep the source basename deterministic.
mv "$src" "/tmp/qemu-$QEMU_VERSION"
ln -s "/tmp/qemu-$QEMU_VERSION" /tmp/qemu
python3 -m venv --system-site-packages /tmp/venv
/tmp/venv/bin/pip install --no-index /tmp/qemu/python/wheels/meson-*.whl
