# node-ohos — IEC-specific pieces of the Node.js port

This directory contains the sources that belong to IEC rather than to upstream
Node.js. The build itself is `../build_node.sh` (download, verify, configure,
ninja, re-link, pack npm).

```
iec_node_entry.cc        C entry points exported by libnode.so
patches/                 diffs against the upstream Node.js source
```

The entry wrapper lives outside the upstream source tree. The target version and source checksum come from `native/iec/scripts/lib/node-version.sh`. The current target is Node 26.15.0.

## Entry points

The IEC exec service loads a command object and calls a C symbol. Node's entry
is C++ (`node::Start(int, char**)`), so the wrapper provides:

| Symbol | Purpose |
| --- | --- |
| `iec_node_main` | run node |
| `iec_npm_main` | `[node, <sysroot>/npm/bin/npm-cli.js, args...]` |
| `iec_npx_main` | the same for npx |
| `iec_pnpm_main` | run `<sysroot>/engine/node_modules/pnpm/bin/pnpm.cjs` with Node |

The wrapper is self-contained and reads configuration from the environment:

- Set `IEC_NODE_JITLESS` to `on`, `off` or `auto`. Pocket Harness sets `on`,
  which adds `--jitless`. The wrapper probes executable memory in automatic mode.
- `IEC_SYSROOT` locates npm, npx and the pnpm bundled with the engine.
  The legacy fallbacks are `BSH_NODE_JITLESS` and `BSH_SYSROOT`.

The launchers in the application bootstrap should point at these symbols.

## Patches

| Patch | Purpose |
| --- | --- |
| `0001-jit-prctl-sandwich.patch` | Historical V8 JIT patch, explicitly skipped by `build_node.sh` |
| `0002-exec-path-from-argv0.patch` | `process.execPath` must use argv[0], not the host appspawn |
| `0003-make-unique-for-overwrite-cxx20.patch` | Provide an OHOS fallback for V8 vector allocation |
| `0004-smallvector-avoid-std-pair.patch` | Avoid `std::pair` in a V8 SmallVector that requires trivially copyable elements |
| `0005-zlib-crc32-clang15-target-attr.patch` | zlib CRC32 target attribute under clang 15 |
| `0006-cares-ohos-no-getservbyport-r.patch` | Disable the c-ares `getservbyport_r` feature on OHOS |

Configuration requires patch 0002. For each active patch, the script tests
forward application with zero fuzz, then checks for an already applied diff.
A mismatch or failed application stops the build. When updating `NODE_VERSION`,
verify all active patches against the new source tree. Build with LLVM 22 and
libc++ 22 headers configured for the SDK's `__n1` ABI. See the
[toolchain notes](../../../../toolchain/README.md).
