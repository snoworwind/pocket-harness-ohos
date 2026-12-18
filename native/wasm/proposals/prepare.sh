#!/usr/bin/env bash
# Sourced from build_wasm.sh after the WAMR sources have been extracted.
iec_fetch_verified 'https://codeload.github.com/simd-everywhere/simde/tar.gz/refs/tags/v0.8.2' \
    "$WORK/simde-0.8.2.tar.gz" ed2a3268658f2f2a9b5367628a85ccd4cf9516460ed8604eed369653d49b25fb 'SIMDe 0.8.2'
mkdir -p "$BUILD/src/simde"
tar -xzf "$WORK/simde-0.8.2.tar.gz" -C "$BUILD/src/simde" --strip-components=1 \
    simde-0.8.2/simde simde-0.8.2/COPYING
patch --batch --fuzz=0 -p1 -d "$BUILD/src" < "$SRC/proposals/threads.patch"
