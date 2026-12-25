#!/usr/bin/env bash
# Run in a fresh Ubuntu container with a clean git archive and read-only base assets.
set -euo pipefail
export DEBIAN_FRONTEND=noninteractive
if [[ ${1:-} == setup ]]; then
apt-get update -qq
apt-get install -y -qq --no-install-recommends ca-certificates openjdk-21-jdk-headless curl libatomic1 \
  file zip unzip libgl1 libxext6 libxrender1 libxtst6 fontconfig libglib2.0-0 binutils python3 zstd xz-utils

# The runner verified Huawei's signature. Check the read-only mount before extracting.
digest=$(python3 -c 'import json; print(json.load(open("scripts/ci/sdk.json"))["sha256"])')
echo "$digest  /work/download/cli.zip" | sha256sum -c -
unzip -q /work/download/cli.zip -d /work/sdk
exit 0
fi
export JAVA_HOME=/usr/lib/jvm/java-21-openjdk-amd64
export DEVECO_HOME=/work/sdk/command-line-tools
export PATH="$DEVECO_HOME/tool/node/bin:$DEVECO_HOME/bin:$PATH"
python3 - <<'PY'
import json, os, sys
sys.path.insert(0, "scripts/ci")
from hap import SDK, TOOLCHAIN, require
with open(os.environ["DEVECO_HOME"] + "/sdk/default/sdk-pkg.json") as f:
    sdk = json.load(f)["data"]
require(sdk["version"] == SDK and sdk["releaseType"] == sdk["stage"] == "Release"
        and sdk["apiVersion"] == TOOLCHAIN["api"], f"Unexpected SDK: {sdk}")
print(sdk)
PY
bash scripts/ci/build-parts.sh
node scripts/build.mjs --prebuilt-har --strict-runtime-manifest --build-mode debug --clean
node scripts/audit-release-assets.mjs --staged \
  --hap entry/build/default/outputs/default/entry-default-unsigned.hap \
  --native-zip pocket-harness-native-arm64-v8a.zip
