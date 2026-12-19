# Sourced by test.sh with a running IEC server in the isolated test container.
cc -I"$iec/common" -DINT_PRELOAD -D_GNU_SOURCE /repo/tests/linux-user/soft-pty.c \
    "$iec/tty/shim.c" "$iec/common/rpc.c" "$iec/common/sock_client.c" \
    -pthread -ldl -o soft-pty
for abi in musl glibc; do
    cc=aarch64-linux-gnu-gcc
    if [[ $abi == musl ]]; then cc=/tmp/musl/bin/musl-gcc; fi
    "$cc" -pie /repo/tests/linux-user/guest-io.c -o "$abi-io"
    mkdir tree
    printf 42 >tree/data
    printf 0711 >tree/data.IEC_CHMOD
    touch tree/other
    printf 0711 >tree/other.IEC_CHMOD
    printf data >tree/host.IEC_SYMLINK
    printf ../../outside >tree/bad.IEC_SYMLINK
    printf 0600 >tree/hidden.IEC_CHMOD
    root="$abi-io-root"
    cp -r "$abi-root" "$root"
    for item in "$root"/lib/{ld-*,libguest_answer.so,libguest_plugin.so}; do
        mv "$item" "$item.1"
        printf %s "$(basename "$item").1" >"$item.IEC_SYMLINK"
    done
    expect 37 --root "$root" "./$abi-pie" 'a b'
    printf 'hello a b\n' | cmp - actual
    expect 0 --root "$root" "./$abi-io" links
    test "$(cat tree/guest.IEC_SYMLINK)" = data
    test ! -e tree/data.IEC_CHMOD
    test ! -e tree/other.IEC_CHMOD
    test "$(stat -c %a tree/data)" = 640
    mv tree "$abi-results"

    mkdir -p sdk/bin sdk/usr/lib/bfd-plugins sdk/usr/libexec/gcc/aarch64-alpine-linux-musl/14.2.0 outside
    printf plugin >sdk/usr/libexec/gcc/aarch64-alpine-linux-musl/14.2.0/liblto_plugin.so
    printf secret >outside/secret
    ln -s ../outside sdk/outside
    ln -s ../../outside/secret sdk/bin/escape
    expect 0 --root "$root" --map-root-owner "./$abi-io" no-link-root
    for bad in / missing outside/secret; do
        expect 1 --link-root "$bad" --root "$root" "./$abi-io" package-links
        grep -q 'invalid guest link root' err
    done
    expect 0 --link-root sdk --map-root-owner --root "$root" "./$abi-io" package-links
    test "$(cat sdk/bin/sh.IEC_SYMLINK)" = busybox
    test "$(cat sdk/usr/lib/bfd-plugins/liblto_plugin.so.IEC_SYMLINK)" = \
        ../../libexec/gcc/aarch64-alpine-linux-musl/14.2.0/liblto_plugin.so
    test ! -e outside/link.IEC_SYMLINK && test ! -e sdk/bin/bad.IEC_SYMLINK
    expect 0 --root "$root" "./$abi-io" relative-text
    if python3 -c 'import os; os.setxattr("sdk", "user.probe", b"1")'; then
        expect 0 --link-root sdk --root "$root" "./$abi-io" package-text
    else
        expect 0 --link-root sdk --root "$root" "./$abi-io" relative-text
    fi
    # A stale xattr must never hide an actual change to the link from apk.
    printf changed >sdk/bin/sh.IEC_SYMLINK
    expect 0 --link-root sdk --root "$root" "./$abi-io" stale-text
    mv sdk "$abi-sdk"
    echo "$abi package links passed"

    export IEC_SYSROOT="$PWD" IEC_JOB=41
    (
        unset NODE_OPTIONS NODE_PATH PYTHONHOME PYTHONPATH
        for name in NODE_OPTIONS NODE_PATH PYTHONHOME PYTHONPATH; do
            case $name in
                NODE_OPTIONS) bits=1000;; NODE_PATH) bits=0100;;
                PYTHONHOME) bits=0010;; PYTHONPATH) bits=0001;;
            esac
            export "$name=host"
            expect 0 --root "$root" "./$abi-io" env
            grep -Fx "$bits" actual
            expect 0 --clean-env --root "$root" "./$abi-io" env
            grep -Fx 0000 actual
            unset "$name"
        done
    )
    mkdir -p "$root/bin" "$root/usr/bin"
    install -m 0600 "$abi-io" "$root/bin/tool"
    printf /bin/tool >"$root/bin/sh.IEC_SYMLINK"
    printf ../../bin/tool >"$root/usr/bin/env.IEC_SYMLINK"
    expect 0 --root "$root" --clean-env "./$abi-io" shell
    grep -Fx 'guest exec OK' actual
    unset IEC_SYSROOT IEC_JOB
    ./soft-pty "$root" "./$abi-io"
    echo "$abi guest I/O passed"
done

# A root build would make chown(0, 0) pass even without the explicit option.
python3 - <<'PY'
import os, shutil, subprocess, tempfile
with tempfile.TemporaryDirectory() as work:
    for f in ('load', 'libqemu-aarch64.so', 'musl-io'):
        shutil.copy(f, work)
    shutil.copytree('musl-root', work + '/musl-root')
    uid, gid = os.getuid() or 1000, os.getgid() or 1000
    if os.getuid() == 0:
        os.chown(work, uid, gid)
    cmd = ['./load', '--root', 'musl-root', './musl-io', 'owner']
    opts = dict(cwd=work, user=uid, group=gid, timeout=20)
    subprocess.run(['touch', 'owned'], check=True, **opts)
    baseline = subprocess.run(cmd, stderr=subprocess.PIPE, **opts)
    assert baseline.returncode == 1 and b'Operation not permitted' in baseline.stderr, baseline
    subprocess.run([cmd[0], '--map-root-owner', *cmd[1:]], check=True, **opts)
print('Unprivileged ownership mapping passed')
PY
