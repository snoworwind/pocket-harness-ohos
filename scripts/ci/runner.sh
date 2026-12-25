#!/usr/bin/env bash
set -euo pipefail
work=${RUNNER_TEMP:?}
mkdir "$work/src" "$work/qemu"
git archive HEAD | tar -xf - -C "$work/src"
container=$(docker run --rm -d \
  -v "$work/src:/build/ph" -v "$work/base:/work/base:ro" -v "$work/qemu:/work/qemu:ro" \
  -v "$work/sdk-download:/work/download:ro" \
  -w /build/ph ubuntu:24.04 sleep infinity)
trap 'docker rm -f "$container" >/dev/null' EXIT
docker exec "$container" bash scripts/ci/build-hap.sh setup
rm -f "$work/sdk-download/cli.zip"
# These two existing scripts start their own separate containers. Never
# expose the runner's Docker socket or credentials to the compiler.
selected() { jq -e --arg name "$1" '.steps | index($name) != null' "$work/base/plan.json" >/dev/null; }
if selected linuxuser || selected terminal; then
  export OHOS_SDK="$work/native-sdk"
  mkdir "$OHOS_SDK"
  docker cp "$container:/work/sdk/command-line-tools/sdk/default/openharmony/native" "$OHOS_SDK/native"
  cd "$work/src"
  if selected linuxuser; then
    LINUXUSER_OUT="$work/qemu" bash native/iec/scripts/optional/build_linuxuser.sh
  fi
  if selected terminal; then
    bash scripts/build-terminal-libghostty-vt-docker.sh
  fi
fi
docker exec "$container" bash scripts/ci/build-hap.sh build
