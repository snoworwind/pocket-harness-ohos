# Features and limitations

[Home](../README.en.md) · [简体中文](USAGE.md)

This project packages the **official DeepSeek Harness** as a HarmonyOS app. The UI is the official web GUI (`dsh --profile web`), with the agent loop, tools, approvals, sessions and workspaces provided by `@deepseek-ai/dsh`. Node, Bash, Git, Python, ripgrep, LibreOffice and other CLI tools are cross-compiled for `aarch64-linux-ohos` and bundled inside the HAP — no adb, Termux or remote server required. The built-in terminal is rendered natively with libghostty-vt in the right sidebar.

Main runtime: Node 26.15.1 (`--jitless`), Bash 5.3, Git 2.98.0, CPython 3.12.16, ripgrep 14.1.1, LibreOffice (ARM64), toybox, libarchive, curl, jq, gh, Git LFS, Vim, etc. (full list in [docs/SOURCES.md](SOURCES.md))

**Upgrading from an earlier version?** Check the auxiliary models for titles, timeline reports and translation. Automatic selection in DSH 0.4.0-rc.1 may change which provider receives content and how much requests cost. See the [migration notes in Chinese](DSH-0.4.0-rc.1-UPGRADE.md) for custom plugins and presets.

**OpenSSH 10.7** ships as 10.7p1 and reports 10.7p2 in `ssh -V`. [Upstream confirms both archives are identical](https://www.openssh.org/txt/release-10.7). Reconnect multiplexed sessions if your `ControlPath` uses `%C` or `%j`. A failed `KnownHostsCommand` now stops the connection.

## Features

- **Official Web GUI**: agent loop, tool calls, approvals, sessions and workspaces run on the upstream engine, with port reuse and client state restoration across launches.
- **Native terminal**: closable right-sidebar PTY tab with job control (`Ctrl-Z`, `fg`, `bg`), libghostty-vt rendering, and automatic working-directory tracking.
- With DSH’s experimental persistent terminals plugin enabled, open **Agent 终端** in the right sidebar and select a terminal from the current session. As in the native terminal, long-press to select and copy text or tap to open the keyboard. Typing or pressing a shortcut gives you control. Choose **交还 Agent** to give it back.
  - To leave the task running, collapse the sidebar or close the Agent terminal tab. **Disabling the plugin can interrupt tasks.** In an [on-device test](VALIDATION.md#agent-terminal-disable-ssh), the agent-controlled terminal and its idle SSH client both exited when the plugin was disabled.
- **Built-in toolchain**: cross-compiled CLI tools and Python 3.12 runtime; ARM64 ships LibreOffice tools (`office` skill) by default, plus an isolated ArkWeb Agent browser (`dsh-harmony-browser`, available under `auto` / `danger-full-access` presets).
- **HarmonyOS integration**: priority-based back gesture, immersive/system bar toggle, selection quote positioning, main-thread attachment upload hook, and native image processing (`harmony_image.node`).
- **No-JIT & TLS trust**: pure-JS `fetch` polyfill for `--jitless` Node; full TLS verification with Mozilla roots plus optional `extra-ca.pem`.

<a id="office-charts"></a>

**Check charts after export.** In [device tests](VALIDATION.md#office-charts) (Chinese), XLSX and PPTX exports and renders succeeded with blank charts. Conversion and rendering failed for the hand-built DOCX and ODS samples. Recalculation also failed for the XLSX and ODS samples. Check each chart in the output. If you only need its appearance, insert a static image, for example a PNG generated with Pillow.

In chat, Enter inserts a new line by default. Tap Send to send a message. To send with Enter, enable **Send with Enter** under **Settings → General → Interaction and shortcuts**. Shift+Enter still inserts a new line.

## Native Python extensions

Use these modules directly with `python3` in the app terminal. To access bundled packages from a new virtual environment, create it with `python3 -m venv --system-site-packages .venv`.

| Task | Import |
| --- | --- |
| Unicode regex matching and multi-pattern search | `import regex, ahocorasick` (the latter ships as `pyahocorasick`) |
| JSON and MessagePack encoding, decoding and type validation | `import msgspec` |
| Brotli and LZ4 compression | `import brotli, lz4.frame, lz4.block` |
| Fast non-cryptographic hashing | `import xxhash` |
| Data validation and JSON parsing | `import pydantic_core, jiter, msgspec.json` |
| MessagePack | `import msgpack, ormsgpack` |
| Tokenization and fuzzy matching | `import tiktoken, rapidfuzz` |
| Cryptography and C interfaces | `import cryptography, cffi` |
| Process inspection and coroutines | `import psutil, greenlet` |
| YAML and Zstandard | `import yaml, zstandard` (use `yaml.CSafeLoader`) |
| Numerical computing and headless plots | `import numpy as np` and `import matplotlib.pyplot as plt` |
| CSV, Excel, group statistics and time series | `import pandas as pd` |
| Asynchronous HTTP and WebSocket | `import aiohttp, httptools, websockets` |
| URLs, multi-value headers, frozen lists and cached properties | `import yarl, multidict, frozenlist, propcache` |
| Password hashing and digital signatures | `import bcrypt, nacl.signing` (PyNaCl provides `nacl`) |
| File watching, HTML escaping and object wrappers | `import watchfiles, markupsafe, wrapt` |

Matplotlib uses Agg by default. Save a plot with `plt.savefig("chart.png")`. The first use of a preset tiktoken encoding requires network access to download its vocabulary. The app sandbox limits process visibility. On HarmonyOS, `psutil.users()` raises `NotImplementedError`.

Run `python3 -c "import regex; print(regex.findall(r'\p{Han}+', '鸿蒙 OS 6'))"` to extract Chinese characters in the terminal.

Read a spreadsheet with `pd.read_excel("data.xlsx", engine="openpyxl")`. If filesystem events are unavailable, use `watchfiles.watch(".", force_polling=True)`. Watch only the directories you need to limit battery use.

[On-device tests for 0.2.3.1](VALIDATION.md#python-0231) verified numerical assertions with `numpy.testing`, wildcard imports with `from numpy import *`, and code conversion with `lib2to3`. Both `pylab` and `matplotlib.pylab` produced PNGs. Tk windows, `turtle`, and IDLE are unavailable. Use `dbm.dumb` to create a simple local key-value database and `uuid.uuid4()` to generate UUIDs.

Starting with runtime `a4e2a91c8196`, bundled setuptools 84.2.1 no longer provides the top-level `pkg_resources` module. Update scripts that depend on it to use `importlib.metadata.version("numpy")` for package versions and `importlib.resources.files()` for package resources.

<a id="linux-user"></a>

## Run ARM64 Linux programs

In Standard mode, ask the agent to use `pocket-harness-linux` to check whether the installed build can run the ARM64 Linux program `./hello` in your workspace. The skill tells the agent to check for the bundled `linux` launcher first. Chat mode does not load local skills.

ARM64 builds include QEMU. Use `linux ./hello` for a readable, static non-PIE executable. Supply the matching ARM64 loader and libraries for dynamic programs, for example `linux --root ./alpine ./alpine/bin/busybox echo hello`. Only run trusted programs. `--root` supplies a lookup prefix for libraries and guest commands. The working directory and the app’s file and network access stay unchanged.

[Device retests](VALIDATION.md#linux-user-device) passed for static, musl and glibc programs with both launch methods. Executable files also support `./hello` or `IEC_LINUX_ROOT=./alpine ./alpine/bin/busybox echo hello`. Use `linux --clean-env --root ./alpine ./alpine/usr/bin/node --jitless app.js` to omit `NODE_OPTIONS`, `NODE_PATH`, `PYTHONHOME` and `PYTHONPATH` for one invocation. See [examples and limitations](LINUX-USER-MVP.md) (Chinese).

When installing Alpine packages with absolute symlink targets, pass `--link-root "$sdk" --map-root-owner` to `linux`. Use the same directory for `apk --root "$sdk"`. The base directory used to load apk can be different (`linux --root "$base"`). The device test installed 51 packages with `--no-scripts`. Make and GCC LTO in that Alpine environment worked without manual symlink repairs. See [installation, recovery and auditing](LINUX-USER-MVP.md#链接与软件包) (Chinese).

**Interrupting and cancelling tasks** — Press Ctrl+C to interrupt a foreground task. Run `echo $?` as soon as the prompt returns to check its exit status. Use `job_kill` for Harness background jobs. Version 0.2.3.3 passed [on-device tests](VALIDATION.md#iec-termination) for nested scripts, Make recipes and background subprocesses.

<a id="wasm"></a>

## Build and run WebAssembly in the terminal (ARM64)

In Standard mode, ask the agent to run a `.wasm` file in the workspace using the `pocket-harness-wasm` skill. Chat mode offers neither local Wasm execution nor the agent browser. You can still use the terminal yourself.

The [0.2.3.0 on-device tests](VALIDATION.md#v0-2-3-0) covered C17 and multi-file C++20 builds and execution, SIMD, threads, cross-module calls, Python and Node.js. Component testing covered basic calls only. TCP was not tested. On-device retesting confirmed that runtime `aede25e5e44f` eliminated the [`<exec_prefix>` warning](WASM-CC.md#exec-prefix) during compilation.

`wasm` is a standalone WAMR interpreter for wasm32 core modules and WASI Preview 1 programs (e.g. Rust `wasm32-wasip1`). It does not need Node. Try this addition example in an empty directory, or use the [binary example](VALIDATION.md#wasm-smoke-test):

```bash
wasm --version
echo '(module (func (export "add") (param i32 i32) (result i32) local.get 0 local.get 1 i32.add))' > math.wat
wat2wasm math.wat -o math.wasm
wasm --inspect math.wasm
wasm --invoke add math.wasm 10 20            # 30
```

Choose one of `--inspect`, `--features`, `--imports`, `--exports` or `--validate` to load a module with WAMR without instantiating or executing it. `--features` reports memory pages, the start section and SIMD, atomic or bulk memory instructions observed by the loader. Success does not guarantee all imports are available. Execution defaults to `_start`; `--invoke` calls a numeric export (`i32`, `i64`, `f32`, `f64`). **Put interpreter options before the module name.** Anything after it goes to the program.

```bash
wasm --timeout=30s app.wasm --help           # Pass --help to the program
wasm filter.wasm < input.txt > output.txt    # Redirection needs no directory grant
wasm --dir-ro=data --env=LANG=en_US app.wasm data/input.txt
wasm --mapdir-ro=/in::data --mapdir=/out::results app.wasm /in/a.txt /out/b.txt
```

The guest gets standard streams but no host environment, directories or network by default. Repeat `--env=KEY=VALUE` to pass specific values. Use `--dir-ro` for read-only access to an existing directory or `--mapdir-ro=/guest::host` to give it another name. **`--dir`, `--dir-rw` and `--mapdir` allow writes and deletions.** Read-only and writable host directories cannot overlap. Only run trusted modules. See [security boundaries](SECURITY.md).

### Execution limits and diagnostics

| Example | Meaning |
| --- | --- |
| `--timeout=30s` or `--timeout=300ms` | Wall-clock limit for the command. A timeout exits with status 124; check with `echo $?`. |
| `--fuel=1000000` | Counts interpreter dispatches including initialization, not CPU time. Use a timeout for blocking operations. |
| `--max-memory=128M` | Linear memory in multiples of 64 KiB. Default and maximum: 256 MiB. Not a process-wide limit. |
| `--max-module=80M` | Main module file size limit. Default: 64 MiB, maximum: 80 MiB. |
| `--stack-size=2M` | Wasm stack. Default: 512 KiB. Range: 64 KiB to 16 MiB, aligned to 16 bytes. |
| `--max-output=1M` | Total bytes requested via WASI `fd_write` / `fd_pwrite` across all descriptors. Not a disk quota. |
| `--trace`, `--stats` | `--trace` shows a call stack on traps when available; incompatible with `--threads` or `--link`. `--stats` reports elapsed time and memory usage. Diagnostics go to stderr. |

### Choosing a tool or runtime

- [Development tools](WASM-TOOLS.md): Convert formats with `wat2wasm` / `wasm2wat`, validate with WABT's `wasm-validate`, disassemble with `wasm-objdump`, and reduce size or optimize with `wasm-strip` and `wasm-opt`. Without `-o`, `wasm-strip` overwrites the input.
- [Offline C/C++ compilation](WASM-CC.md): `wasm-cc hello.c -o hello.wasm && wasm hello.wasm`. Use `wasm-c++` for C++. These target Wasm only. Keep secrets out of source and include directories.
- [SIMD, threads and libraries](WASM-PROPOSALS.md): Fixed-width SIMD works by default. `--threads=2` allows up to two WASI workers; `--link=math=math.wasm` links a self-contained numeric library. These modes and [outbound TCP](WASM-NET.md) via `--allow-net=HOST:PORT` are mutually exclusive and off by default. TCP requires the `pocket_net_v1` interface and does not provide TLS.
- [Python](WASM-PYTHON.md): `import pocket_wasm` to reuse instances. [Node.js](WASM-NODE.md): `IEC_WASM_NODE=1 node app.js` enables a subset of the `WebAssembly` API for that command. V8 remains `--jitless`. Neither bridge is a general WASI command runner.
- [Experimental components](WASM-COMPONENT.md): Inspect interfaces with `wasm-component --list hello.wasm`, then run with `wasm-component hello.wasm`. This uses the Node bridge for synchronous components and a subset of WASI 0.2, without stdin, filesystem or network access.

## Known Limitations

- The app unpacks the runtime on first launch, when the runtime version changes, or if installation checks fail. Updates limited to native libraries (including the terminal) or shell plugins can reuse the existing runtime. Normal cold start (excluding unpacking) is about 6 s on Mate 80 Pro Max; see the [validation notes](VALIDATION.md) for test coverage.
- `dsh web` binds `127.0.0.1` only; OS-level process sandboxing (bwrap / Landlock) is unavailable on HarmonyOS, so boundaries rely on permission presets and tool switches.
- The default HarmonyOS toolset omits GNU Make and a native HarmonyOS C/C++ compiler. A separately supplied ARM64 Linux environment can run Linux build tools. The bundled `wasm-cc` and `wasm-c++` target Wasm only. Prebuild native extensions for the bundled Python and Node on a build host.
- Background keep-alive uses a location continuous task (requires approximate-location permission; denying it only affects background survival).
- Not included: MCP console, voice, plugin marketplace, and persistent background execution.
