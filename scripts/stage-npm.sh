#!/usr/bin/env bash
# Reproduce the npm archive from Node's unmodified deps/npm plus locked JS fixes.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
input="${1:?npm archive}"
cache="${2:?verified package cache}"
output="${3:?output tar}"
stage="$(mktemp -d "$(dirname "$output")/npm-stage.XXXXXX")"
trap 'rm -rf "$stage"' EXIT
tar -xf "$input" -C "$stage"
python3 "$root/scripts/security-deps.py" npm "$stage/npm" "$cache"
tar --sort=name --mtime='2026-01-01 00:00:00' --owner=0 --group=0 --numeric-owner \
  -C "$stage" -cf "$output" npm
