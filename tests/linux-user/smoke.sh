#!/bin/sh
# Run from the extracted demo directory in the app terminal.
set -eu
unset IEC_LINUX_ROOT
check_guest() {
    expected=$1
    shift
    rc=0
    result=$("$@") || rc=$?
    if [ "$rc" -ne 37 ] || [ "$result" != "$expected" ]; then
        printf 'FAIL %s (exit %s, output %s)\n' "$*" "$rc" "$result" >&2
        exit 1
    fi
    printf 'PASS %s (exit 37)\n' "$*"
}
check_guest hello linux ./hello
check_guest 'hello a b' linux --root ./musl-root ./musl-pie 'a b'
check_guest 'hello a b' linux --root ./musl-root ./musl-no-pie 'a b'
linux --root ./musl-root ./musl-workers exec
chmod +x ./hello ./musl-pie ./musl-no-pie ./musl-workers
check_guest hello ./hello
rc=0
diagnostic=$(./musl-pie 2>&1) || rc=$?
case "$rc:$diagnostic" in
    1:*IEC_LINUX_ROOT*) printf 'PASS missing guest root\n' ;;
    *) printf 'FAIL missing root (exit %s, output %s)\n' "$rc" "$diagnostic" >&2; exit 1 ;;
esac
export IEC_LINUX_ROOT=./musl-root
check_guest 'hello a b' ./musl-pie 'a b'
check_guest 'hello a b' ./musl-no-pie 'a b'
./musl-workers exec
# The Docker fixtures also include glibc. The small device demo ships musl only.
if [ -f ./glibc-pie ]; then
    chmod +x ./glibc-pie ./glibc-no-pie
    export IEC_LINUX_ROOT=./glibc-root
    check_guest 'hello a b' ./glibc-pie 'a b'
    check_guest 'hello a b' ./glibc-no-pie 'a b'
fi
unset IEC_LINUX_ROOT
check_guest hello linux ./hello
