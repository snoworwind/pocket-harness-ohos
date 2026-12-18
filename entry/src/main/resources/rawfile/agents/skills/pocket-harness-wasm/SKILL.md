---
name: pocket-harness-wasm
description: Use when running or troubleshooting .wasm files, WASI Preview 1 programs, or numeric WebAssembly exports with the built-in wasm command on Pocket Harness ARM64.
---

# 运行 WebAssembly

在工作区用 Shell 调用独立的 `wasm` 命令，不用 Node 的 `WebAssembly`。`wasm --version` 检查可用性，`wasm --help` 查看解释器选项。只运行用户要求且来源可信的模块；解释器不是系统沙箱，执行时设置合理的超时。

## 选择入口

- 运行程序：`wasm app.wasm --help` 调用 `_start`，文件名之后的参数原样交给程序。模块名以 `-` 开头时用 `wasm -- -app.wasm`。
- 调用库函数：若模块导出 `add(i32, i32) → i32`，执行 `wasm --invoke add math.wasm 10 20`，预期输出 `30`。按已知签名传入数值（`i32`、`i64`、`f32`、`f64`），多个返回值以空格分隔。

## 传入数据与排错

- 默认提供标准流，不继承宿主环境或目录，不支持网络。优先用管道或重定向，例如 `wasm filter.wasm < input.txt > output.txt`，先确认输出不会覆盖已有文件。检查退出码和标准错误，不把二进制输出直接打印到对话。
- 确需文件访问时，按任务授权最小的专用子目录，例如 `wasm --dir=data --env=LANG=zh_CN app.wasm data/input.txt`。`--dir` 允许读写和删除，不要默认开放整个工作区。`--env` 只传必要的非敏感值。两者均可重复，必须放在模块名前。
- 缺少 `_start` 时核对导出函数；遇到 `unsupported import` 时先核对编译目标，不要扩大目录权限。支持 wasm32 核心模块和 WASI Preview 1（如 Rust `wasm32-wasip1`、Go `wasip1/wasm`），不支持依赖 JS 胶水的模块、Preview 2 组件、SIMD 或线程。单文件上限 64 MiB，线性内存上限 256 MiB。
