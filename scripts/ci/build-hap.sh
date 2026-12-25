#!/usr/bin/env bash
# Run in a fresh Ubuntu container with a clean git archive and read-only base assets.
set -euo pipefail
export DEBIAN_FRONTEND=noninteractive
apt-get update -qq
apt-get install -y -qq --no-install-recommends ca-certificates openjdk-17-jdk-headless curl \
  file unzip libgl1 libxext6 libxrender1 libxtst6 fontconfig libglib2.0-0 binutils python3 zstd xz-utils

python3 scripts/ci/hap.py /work/base
bash scripts/check-linuxuser.sh entry/libs/arm64-v8a/libqemu-aarch64.so readelf

# Huawei Command Line Tools 6.1.1.280, mirrored in two parts. Verify before extraction.
url=https://github.com/ErBWs/ohos-sdk/releases/download/6.1.1.280/ohos-sdk-linux-amd64.tar.gz
mkdir /work/sdk
for part in aa ab; do
  curl -fsSL --retry 4 --connect-timeout 30 "$url.$part" -o "/work/sdk/$part"
done
(
  cd /work/sdk
  echo 'c9bc62586835cb952094349dfd5857a7387d80b34e72562ab8e930aa9bdae02b  aa
fb964dc01cd385abc9f4d19eb96fa69f841e3a64b87ac94508ae48a8268cee06  ab' | sha256sum -c -
  cat aa ab | tar -xzf -
  rm aa ab
)
export JAVA_HOME=/usr/lib/jvm/java-17-openjdk-amd64
export DEVECO_HOME=/work/sdk/command-line-tools
export PATH="$DEVECO_HOME/tool/node/bin:$DEVECO_HOME/bin:$PATH"
python3 - <<'PY'
import json, os, sys
sys.path.insert(0, "scripts/ci")
from hap import SDK, require
with open(os.environ["DEVECO_HOME"] + "/sdk/default/sdk-pkg.json") as f:
    sdk = json.load(f)["data"]
require(sdk["version"] == SDK and sdk["releaseType"] == sdk["stage"] == "Release"
        and sdk["apiVersion"] == "24", f"Unexpected SDK: {sdk}")
print(sdk)
PY
node scripts/build.mjs --prebuilt-har --strict-runtime-manifest --build-mode debug --clean
node scripts/audit-release-assets.mjs --staged \
  --hap entry/build/default/outputs/default/entry-default-unsigned.hap \
  --native-zip /work/base/pocket-harness-native-arm64-v8a.zip
