# 实验性 Wasm 组件运行器（WASI 0.2 子集）

**只适用于同步组件，不是完整的 WASI Preview 2 主机。** 独立的 `wasm` 命令继续运行核心模块和 WASI Preview 1 程序。组件入口使用 Node 的 WAMR 解释器桥解析内嵌模块，按组件声明执行规范 ABI 的升降转换，不抽取或猜测某个内嵌 `_start`。

## 使用

以下命令依赖 ARM64 运行时已装入组件资源和 Node 桥。若没有 `wasm-component` 快捷命令，在应用终端定义同名函数：

```bash
wasm-component() {
  IEC_WASM_NODE=1 node --jitless --disallow-code-generation-from-strings \
    "$IEC_SYSROOT/harmony/component/component.mjs" "$@"
}
```

```bash
wasm-component --list hello.wasm            # JSON 格式的组件导入和导出名
wasm-component hello.wasm                   # 执行 wasi:cli/run@0.2.x 的 run()
wasm-component --invoke add add.wasm 20 22  # 42
wasm-component --invoke echo echo.wasm '"你好，WIT"'
```

`--invoke` 调用顶层 WIT 函数或以 `接口名#方法` 指定导出实例的方法（例如 `--invoke 'demo:math/api@1.0.0#add' api.wasm 21 21`）。每个参数是一个 JSON 值，字符串要保留 JSON 双引号。返回 JSON；BigInt 结果转成十进制字符串。不要用 JSON 数字传递超过 JavaScript 安全整数范围的值。`--list` 会解析组件和加载内嵌模块，不实例化客体，不等于完整的 WIT 验证器。文件名以 `-` 开头时用 `--`。文件名之后的参数不会被当作运行器授权选项。

## 支持范围

| 接口 | 可用部分 |
| --- | --- |
| `wasi:cli/run@0.2.x` | `run() -> result`，`ok` 退出 0，`err` 退出 1 |
| `wasi:cli/environment` | 模块路径与附加参数；环境为空，初始工作目录为无 |
| `wasi:cli/stdout`、`stderr` | 获取仅指向标准输出、标准错误的资源 |
| `wasi:io/streams`、`io/error` | 输出流 `write`、`blocking-write-and-flush`、`check-write`、`flush`、`blocking-flush`；只提供错误资源类型，I/O 异常终止本次运行 |
| `wasi:random/random` | `get-random-u64`、`get-random-bytes`（每次最多 1 MiB） |
| `wasi:clocks/monotonic-clock`、`wall-clock` | `now`、`resolution` |

只绑定显式版本 `@0.2.x` 的上述接口，其他导入在组件实例化之前拒绝。无标准输入、文件系统、网络、HTTP、同步等待、JSPI 或通用宿主函数；不向客体传递宿主环境、目录或任意文件描述符。允许独立的多个核心实例以及它们之间的函数导入，但不支持导入内存、全局或表。不能据此推断一般的 Rust `wasm32-wasip2`、任意 Preview 1 适配器或任意组合组件都能运行。

单个组件文件最多 64 MiB，每次最多实例化 8 个客体核心模块。每个核心实例受 Node 桥内存限制，但**不限制整个 Node 进程的 CPU、总内存或输出**。只运行可信来源的组件，由外层命令设置合理超时。使用固定的 JS 解析器与同步宿主，不转译或执行客体提供的 JS，不生成本机机器码；入口要求 WAMR 标记和 `--disallow-code-generation-from-strings`。不依赖 V8 的 WebAssembly。

## 构建与验证

在 Linux 构建机上，将目标准备目录设置为运行时的 `harmony/component`。使用 Python 3、curl，**不需要 npm 或设备端编译器**：

```bash
bash native/wasm-component/stage.sh "$STAGE/harmony/component"
```

`JSCO_ARCHIVE` 可指定离线缓存。固定依赖 [@pavelsavara/jsco 0.2.0-preview.0](https://registry.npmjs.org/@pavelsavara/jsco/-/jsco-0.2.0-preview.0.tgz)，归档 SHA-256 `bd1fb9e22a0fd6119cffc190a331c12242ad1077b31fca46250df041cb9132de`。打包脚本先验证摘要，再从同一份字节裁剪解析器，删除上游 CLI、URL/文件读取和动态宿主加载，修复此版本压缩改名的 `wasmInstantiate` 钩子。只保留 `createComponent` 导出，连同本项目的 `component.mjs` 和上游 `LICENSE`、`THIRD-PARTY-NOTICES.TXT` 约 134 KiB。依赖许可为 Apache-2.0 WITH LLVM-exception。上游仍是 [预览版本](https://github.com/pavelsavara/jsco/tree/8c64dd7c32d1881f1068667f866fc0fe9008cbca)，升级时需重新审查加载路径、实例数限制和宿主绑定。

宿主回归需要与项目版本匹配的 Linux Node、[wasm-tools](https://github.com/bytecodealliance/wasm-tools/releases/tag/v1.245.1) 及已构建的 `native/wasm-node` 宿主桥。`wasm-tools` 仅用于测试和生成示例，不进入运行时。

```bash
NODE=node WASM_TOOLS=wasm-tools python3 native/wasm-component/test_component.py \
  "$STAGE/harmony/component" native/iec/build/wasm-node/host/wasm-node.cjs

# 在宿主上生成设备复测文件，复制三个 .wasm 到应用工作区即可。
for name in add echo hello; do
  wasm-tools parse "native/wasm-component/examples/$name.wat" -o "$name.wasm"
  wasm-tools validate "$name.wasm"
done
```

[0.2.3.0 真机测试](VALIDATION.md#v0-2-3-0)已验证 `wasm-component` 能识别、加载并调用测试组件。以下 12 组是宿主测试，不代表已在真机逐项验收 WASI 0.2。

2026-12-18 Linux x86_64 隔离容器：Node 26.15.0 `--jitless --disallow-code-generation-from-strings` + WAMR 2.4.6 原生桥，`wasm-tools` 1.245.1 生成并校验组件，12 组测试通过。包括 WIT 加法、版本化接口方法与 UTF-8 字符串、0.2.0 随机数与 CLI 成败、参数和环境隔离、0.2.3 标准输出及错误流、拒绝网络/文件系统和内存导入、实例限制、列表不触发客体 start、非法内嵌模块处理。`hello.wasm` 输出 `hello, WASI 0.2!`。

另以 [wasi-preview1-component-adapter-provider 38.0.0](https://crates.io/crates/wasi-preview1-component-adapter-provider/38.0.0) 的 command 适配器包装只调用 `fd_write` 的核心程序：`--list` 确认生成了 `wasi:cli/run@0.2.6`，但适配器也要求 `wasi:cli/stdin`、`wasi:filesystem/types`、`wasi:filesystem/preopens`，运行时按策略拒绝第一个未支持的 `stdin` 导入。此类程序应直接交给 `wasm` 运行包装前的 Preview 1 核心文件，不应通过扩展目录权限强行兼容。
