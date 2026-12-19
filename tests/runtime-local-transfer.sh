#!/bin/sh
# Offline smoke test for the application terminal. Only uses temporary files.
set -eu
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
cd "$tmp"
export HOME="$tmp" GIT_CONFIG_NOSYSTEM=1 GIT_TERMINAL_PROMPT=0
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_CONFIG_GLOBAL GIT_OBJECT_DIRECTORY
if [ -n "${IEC_SYSROOT:-}" ]; then
    test -f "$IEC_SYSROOT/bin/git-upload-pack"
    test -f "$IEC_SYSROOT/bin/git-receive-pack"
fi
git init -q -b main source
git init -q --bare -b main remote.git
echo first >source/message
git -C source add message
git -C source -c user.name=Test -c user.email=test@example.invalid commit -qm first
git clone source clone
cmp source/message clone/message
git -C source push "$tmp/remote.git" main
git clone remote.git downstream
echo second >>source/message
git -C source -c user.name=Test -c user.email=test@example.invalid commit -qam second
git -C source push "$tmp/remote.git" main
for repo in clone downstream; do
    git -C "$repo" pull --ff-only
    cmp source/message "$repo/message"
    git -C "$repo" fsck --full
done

python -c 'from wheel.util import urlsafe_b64decode as dec, urlsafe_b64encode as enc
for data in (b"", b"a", b"ab", b"abc", b"\xfb\xff"):
    assert dec(enc(data)) == data and b"=" not in enc(data)'
info=sample/demo-1.0.dist-info
mkdir -p "$info"
printf 'Wheel-Version: 1.0\nGenerator: smoke\nRoot-Is-Purelib: true\nTag: py3-none-any\n' >"$info/WHEEL"
printf 'Metadata-Version: 2.1\nName: demo\nVersion: 1.0\n' >"$info/METADATA"
echo 'value = 314' >sample/demo.py
python -m wheel pack sample
python -m wheel unpack demo-1.0-py3-none-any.whl
cmp sample/demo.py demo-1.0/demo.py
echo 'Git and wheel OK'
