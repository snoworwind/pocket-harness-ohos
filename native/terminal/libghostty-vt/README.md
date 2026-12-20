# libghostty-vt（终端内核）

- 上游：<https://github.com/ghostty-org/ghostty>（独立发布的 C 库，文档 <https://lib.ghostty.org/vt/>）
- 版本：`1.1.0`
- 许可证：MIT（见仓库 `LICENSES/libghostty-vt.txt`）；随源码/依赖包带入的第三方代码见 `THIRD_PARTY_NOTICES.md`
- 源码包：`https://release.files.ghostty.org/libghostty-vt/1.1.0/libghostty-vt-1.1.0.tar.gz`
  - SHA-256：`e6bc7f1299b57c74c61fbf8d8a05cc102974d0a848731dae568bb7a362eee570`
- 离线 Zig 依赖包：`https://release.files.ghostty.org/libghostty-vt/1.1.0/libghostty-vt-1.1.0-deps.tar.gz`
  - SHA-256：`a4165a3ad16193a0740eb77d1b1379d43cfd90f42d42a89bf74ce21794eb5ac8`
- 构建工具：Zig `0.17.1`（libghostty-vt 1.1.0 强制要求 Zig 0.17.x）

## 为什么用 `aarch64-linux-musl` 目标

OHOS 的 libc 是 musl 系，但 Zig 0.17 不内置 `aarch64-linux-ohos` 的 libc。
`zig build -Dtarget=aarch64-linux-musl -Dcpu=baseline` 生成静态库后，用 OHOS SDK 的
`clang++ --target=aarch64-linux-ohos` 链接进 `libdsh_terminal.so`；链接时只依赖
`libace_napi.z.so`、`libc++_shared.so`、`libc.so`，已在构建脚本中通过
`-Wl,--no-undefined -Wl,-z,defs` 验证。`x86_64-linux-musl` 同理供模拟器 ABI 使用。

## 构建（必须在 WSL 的全新 Docker 容器里）

在 WSL 仓库根目录检查 `docker info`，并确认 Linux 版 OHOS SDK 的 `native/llvm/bin/clang++` 可执行。`OHOS_SDK` 默认为 `/build/ohos/sdk`，可在 WSL 中导出其他路径。新检出没有预编译文件，可从匹配构建同步完整 `prebuilt/` 目录。仅当产物缺失、不可用，或原生终端源码、依赖版本、编译参数发生变化时重建。

```bash
bash scripts/build-terminal-libghostty-vt-docker.sh
```

脚本每次都会启动一个全新的 `ubuntu:24.04` 容器（结束后自动删除），在容器里安装
依赖、下载并校验固定版本的 Zig 与 libghostty-vt、并行构建三个目标、跑宿主自测，
再用挂载进来的 OHOS SDK 做交叉链接验证。不会使用 Windows/WSL 宿主机工具链。

- 默认构建参数：`ReleaseSmall`、`-Dsimd=true`、`-Dcpu=baseline`、
  `-Dvt-features=-all,+render-state,+grid-introspection`
  （只保留终端渲染状态与网格读取；不编入搜索、选择、Kitty 图形等未使用特性）。
- 输出目录 `native/terminal/libghostty-vt/prebuilt/`（被 `.gitignore` 忽略，不入库）：
  - `include/ghostty/vt.h` 等 C 头文件
  - `lib/arm64-v8a/libghostty-vt.a`
  - `lib/x86_64/libghostty-vt.a`
  - `verify/<abi>/libdsh_terminal.so`（脚本内交叉链接验证产物）
  - `BUILDINFO`

HAP 构建（`node scripts/build.mjs`）里的 `libdsh_terminal.so` 由 HAR 的 CMake 编译
`terminal_napi.cpp` 与 `terminal_core.cpp`，并静态链接这里的 `libghostty-vt.a`；
`build.mjs` 先检查 ARM64 静态库，CMake 再检查目标 ABI 的静态库和头文件。
