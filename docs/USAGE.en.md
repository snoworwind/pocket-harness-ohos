# Features and limitations

[Home](../README.en.md) · [简体中文](USAGE.md)

This project packages the **official DeepSeek Harness** as a HarmonyOS app. The UI is the official web GUI (`dsh --profile web`), with the agent loop, tools, approvals, sessions and workspaces provided by `@deepseek-ai/dsh`. Node, Bash, Git, Python, ripgrep, LibreOffice and other CLI tools are cross-compiled for `aarch64-linux-ohos` and bundled inside the HAP — no adb, Termux or remote server required. The built-in terminal is rendered natively with libghostty-vt in the right sidebar.

Main runtime: Node 26.15.0 (`--jitless`), Bash 5.3, Git 2.56.0, CPython 3.12.14, ripgrep 14.1.1, LibreOffice (ARM64), toybox, libarchive, curl, jq, gh, Git LFS, Vim, etc. (full list in [docs/SOURCES.md](SOURCES.md))

## Features

- **Official Web GUI**: agent loop, tool calls, approvals, sessions and workspaces run on the upstream engine, with port reuse and client state restoration across launches.
- **Native terminal**: closable right-sidebar PTY tab with job control (`Ctrl-Z`, `fg`, `bg`), libghostty-vt rendering, and automatic working-directory tracking.
- **Built-in toolchain**: cross-compiled CLI tools and Python 3.12 runtime; ARM64 ships LibreOffice tools (`office` skill) by default, plus an isolated ArkWeb Agent browser (`dsh-harmony-browser`, available under `auto` / `danger-full-access` presets).
- **HarmonyOS integration**: priority-based back gesture, immersive/system bar toggle, selection quote positioning, main-thread attachment upload hook, and native image processing (`harmony_image.node`).
- **No-JIT & TLS trust**: pure-JS `fetch` polyfill for `--jitless` Node; full TLS verification with Mozilla roots plus optional `extra-ca.pem`.

<a id="wasm"></a>

## Run WebAssembly in the terminal (ARM64)

In Standard mode, ask the agent to run a `.wasm` file in the workspace using the `pocket-harness-wasm` skill. Chat mode offers neither local Wasm execution nor the agent browser. You can still use the terminal yourself.

To run the file manually, change to its directory in the terminal. `wasm` is a standalone WAMR interpreter. It neither starts Node nor adds a `WebAssembly` global to Node. If you don't have a `.wasm` file, the [on-device example](VALIDATION.md#wasm-smoke-test) shows how to create and run a small addition module without a compiler.

```bash
wasm --version
wasm app.wasm --help                         # Pass --help to the program
wasm filter.wasm < input.txt > output.txt    # No directory grant needed for pipes
wasm --dir=data --env=LANG=en_US app.wasm data/input.txt
wasm --invoke add math.wasm 10 20            # Prints 30 for an exported i32 addition
```

- The default entry is `_start`. WASI Preview 1 programs (e.g. Rust `wasm32-wasip1`) receive all arguments after the module name. Check the exit status with `echo $?`. For a library without `_start`, use `--invoke` with numeric exports (`i32`, `i64`, `f32`, `f64`).
- The guest gets stdin, stdout and stderr, but no host environment, directories or network by default. Repeat `--env=KEY=VALUE` and `--dir=PATH` **before** the module name as needed. **Directory grants allow changes and deletions.** Prefer a dedicated subdirectory; `--dir=.` grants the whole current directory. Only run trusted modules.
- The interpreter accepts wasm32 core modules up to 64 MiB with up to 256 MiB of linear memory. JavaScript glue, WASI Preview 2 components, SIMD and threads are not supported. No compiler is included on the device.

## Known Limitations

- The app unpacks the runtime on first launch, when the runtime version changes, or if installation checks fail. Updates limited to native libraries (including the terminal) or shell plugins can reuse the existing runtime. Normal cold start (excluding unpacking) is about 6 s on Mate 80 Pro Max; see the [validation notes](VALIDATION.md) for test coverage.
- `dsh web` binds `127.0.0.1` only; OS-level process sandboxing (bwrap / Landlock) is unavailable on HarmonyOS, so boundaries rely on permission presets and tool switches.
- No on-device `make`/`cc`/`gcc`; pip/npm packages with native extensions must be prebuilt on a build host.
- Background keep-alive uses a location continuous task (requires approximate-location permission; denying it only affects background survival).
- Not included: MCP console, voice, plugin marketplace, and persistent background execution.
