#!/usr/bin/env bash
# Run only inside the clean build container. The read-only plan is derived
# by the runner, never from downloaded assets or workflow input strings.
set -euo pipefail
export PROJECT="$PWD" OHOS_SDK="$DEVECO_HOME/sdk/default/openharmony"
export NATIVE_ROOT=${NATIVE_ROOT:-/var/tmp/deepseek-harmony-native}
har=native/iec/platform/ohos/har
tools=entry/src/main/resources/rawfile/tools
steps=$(python3 -c 'import json; print(" ".join(json.load(open("/work/base/plan.json"))["steps"]))')
has() { [[ " $steps " == *" $1 "* ]]; }
any() { for name in "$@"; do if has "$name"; then return 0; fi; done; return 1; }

python3 scripts/ci/hap.py stage
mkdir -p "$NATIVE_ROOT" "$NATIVE_ROOT/downloads" "$har/libs/arm64-v8a"
if [[ -n $steps ]]; then
  # Reuse the tested provisioning and component functions of the full build.
  source scripts/build-all-native-linux.sh
  export_build_env
  export LIBCXX22_INCLUDE="$NATIVE_ROOT/libcxx22-n1/include/c++/v1"
  export IEC_PREFIX_MAP_FLAGS="-ffile-prefix-map=$IEC_ROOT=/build/iec -ffile-prefix-map=$PROJECT/native=/build/src -ffile-prefix-map=$OHOS_SDK=/build/ohos/sdk -ffile-prefix-map=$HOME=/build/home"
  for part in $steps; do
    case "$part" in
      server|ncploader|terminal|cxx|bridge|wasm_cc|manifest|linuxuser|extra_commands) ;;
      *) step_sys_deps; break ;;
    esac
  done
  if any server ncploader terminal; then apt-get install -y -qq --no-install-recommends cmake ninja-build; fi
  if any engine npm addons node wasm_node office; then
    source native/iec/scripts/lib/node-version.sh
    export IEC_NODE_SRC="$NATIVE_ROOT/node-v$NODE_VERSION"
    npm install --ignore-scripts --prefix "$NATIVE_ROOT/host" --no-audit --no-fund "node-linux-x64@$NODE_VERSION"
    export PATH="$NATIVE_ROOT/host/node_modules/node-linux-x64/bin:$PATH"
    node --version
  fi
  if any node python wasm_tools addons rg bat office; then
    step_llvm22
    step_ohos_sdk
  fi
  if any node office; then step_python312; fi
  if any gh gitlfs shfmt yq; then step_go_ohos; fi
  if any rg bat python; then step_rust_toolchain; fi
  if has engine; then
    python3 scripts/ci/engine.py prepare "$NATIVE_ROOT/official-engine" "$(engine_version)" "$LO_KIT_VER"
    if has addons; then
      step_engine_deps
    else
      step_engine_deps runtime
      mkdir -p "$NATIVE_ROOT/addon-stage"
      tar -C "$NATIVE_ROOT/addon-stage" -xf "$tools/official-engine.tar.gz" --wildcards \
        './node_modules/*.node' './node_modules/@pocket-harness/harmony-image' \
        './node_modules/@deepseek-ai/node-addon-system-linux-arm64/package.json'
    fi
    python3 scripts/ci/engine.py check "$NATIVE_ROOT/official-engine"
  fi
  if has node; then
    step_node
  elif any addons wasm_tools python rg bat; then
    # Prepare Clang wrappers and libc++ 22 headers without compiling Node.
    bash native/toolchain/build-node24.sh src
  elif any wasm_node npm; then
    bash native/iec/scripts/optional/build_node.sh src
  fi
  if has npm && ! has node; then
    RESDIR="$NATIVE_ROOT/iec/platform/ohos/har/src/main/resources/rawfile/tools" \
      bash native/iec/scripts/optional/build_node.sh npm
  fi
  if any server ncploader terminal; then
    targets=()
    terminal=OFF
    if has server; then targets+=(iec_har); fi
    if has ncploader; then targets+=(ncploader); fi
    if has terminal; then terminal=ON; targets+=(dsh_terminal); fi
    cmake -G Ninja -S "$har/src/main/cpp" -B "$NATIVE_ROOT/har" \
      -DIEC_BUILD_TERMINAL="$terminal" -DCMAKE_BUILD_TYPE=Release \
      -DCMAKE_TOOLCHAIN_FILE="$OHOS_SDK/native/build/cmake/ohos.toolchain.cmake" \
      -DOHOS_ARCH=arm64-v8a -DOHOS_SDK_NATIVE_PLATFORM=ohos-18 \
      -DCMAKE_C_FLAGS="$IEC_PREFIX_MAP_FLAGS" -DCMAKE_CXX_FLAGS="$IEC_PREFIX_MAP_FLAGS"
    cmake --build "$NATIVE_ROOT/har" --target "${targets[@]}" -j "$JOBS"
    cp "$NATIVE_ROOT/har/"*.so "$har/libs/arm64-v8a/"
  fi
  if has cxx; then cp "$OHOS_SDK/native/llvm/lib/aarch64-linux-ohos/libc++_shared.so" "$har/libs/arm64-v8a/"; fi
  for part in $steps; do
    echo "==> $part"
    case "$part" in
      node|npm|server|ncploader|terminal|cxx|manifest|engine) ;;
      linuxuser) cp /work/qemu/libqemu-aarch64.so "$har/libs/arm64-v8a/" ;;
      bash) bash native/build-bash.sh ;;
      toybox|libarchive|extra_commands) bash "native/iec/scripts/build_$part.sh" ;;
      office) step_libreoffice ;;
      addons) step_addons ;;
      rg) step_rust_tools rg ;;
      ncurses)
        if any vim less; then bash native/iec/scripts/optional/build_python.sh --ncurses-only; fi ;;
      python)
        apt-get install -y -qq python3.12-venv
        python3.12 -m venv "$NATIVE_ROOT/py"
        "$NATIVE_ROOT/py/bin/python" -m pip install --only-binary=:all: \
          -r native/iec/scripts/optional/python-ohos/build-requirements.txt
        PATH="$NATIVE_ROOT/py/bin:$PATH" HOST_PYTHON="$NATIVE_ROOT/py/bin/python" \
          bash native/iec/scripts/optional/build_python.sh ;;
      wasm_node) bash native/wasm-node/build.sh ;;
      bridge)
        if ! has wasm_node; then
          bridge=native/iec/build/wasm-node/ohos
          mkdir -p "$bridge"
          tar -C "$bridge" -xf "$tools/wasm-bridge.tar.zst" --strip-components=1 harmony/harmony_wasm.node
          cp native/wasm-node/wasm-node.cjs "$bridge/"
        fi ;;
      *) bash "native/iec/scripts/optional/build_$part.sh" ;;
    esac
  done
fi

python3 scripts/ci/hap.py merge "$NATIVE_ROOT"
if any engine python vim npm wasm_cc bridge manifest; then
  if python3 -c 'import json,sys; sys.exit(not json.load(open("/work/base/plan.json")).get("source_manifest"))'; then
    cp "$tools/runtime-manifest.json" "$NATIVE_ROOT/source-manifest.json"
  fi
  bash scripts/pack-native.sh --incremental "$steps"
  if [[ -f "$NATIVE_ROOT/source-manifest.json" ]]; then
    # A committed launcher change must agree with the packaging recipe.
    node - "$NATIVE_ROOT/source-manifest.json" "$tools/runtime-manifest.json" <<'JS'
const assert = require('node:assert/strict');
const fs = require('node:fs');
const inputs = process.argv.slice(2).map(p => JSON.parse(fs.readFileSync(p, 'utf8')));
for (const data of inputs) delete data.version;
assert.deepEqual(...inputs, 'Update pack-native.sh and the runtime manifest together');
JS
  fi
  # Package only the normalized, audited archives in entry.
  if [[ -d "$har/src/main/resources/rawfile/tools" ]]; then
    mv "$har/src/main/resources/rawfile/tools" "$NATIVE_ROOT/generated-rawfile"
  fi
  if has engine; then
    for profile in sdk web; do
      NODE=node ENGINE_ARCHIVE="$tools/official-engine.tar.gz" bash scripts/check-engine-dump.sh "$profile"
    done
  fi
fi
bash scripts/check-linuxuser.sh entry/libs/arm64-v8a/libqemu-aarch64.so readelf
bash scripts/check-iec-libs.sh entry/libs/arm64-v8a '' readelf
python3 scripts/ci/hap.py zip
