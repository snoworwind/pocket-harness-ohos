# 实验性同步组件与 WASI 0.2

仅用于已编译的组件。普通 wasm32 核心模块和 WASI Preview 1 命令用 `wasm`；不要从组件里抽出一个内嵌模块猜测入口。组件包装器已按命令启用无 JIT Node 桥，无需修改环境。只运行可信组件，由外层 Shell 设置超时。

## 查看接口再调用

以下各例假定已有对应组件。先用 `--list` 检查实际导入和导出，按组件提供的 WIT 确定参数类型；它只解析并加载，不实例化，也不是完整 WIT 验证器。

```sh
wasm-component --list hello.wasm
wasm-component hello.wasm
wasm-component --invoke add add.wasm 20 22
wasm-component --invoke echo echo.wasm '"你好，WIT"'
wasm-component --invoke 'demo:math/api@1.0.0#add' api.wasm 21 21
```

默认执行 `wasi:cli/run@0.2.x` 的 `run()`，`ok` 退出 0、`err` 退出 1，文件名之后是程序参数。`--invoke` 接收顶层函数名或 `接口名#方法`，每个实参是一个 JSON 值，字符串保留内层双引号。加法示例应返回 `42`。BigInt 结果以十进制字符串返回；不要用 JSON 数字传超出 JS 安全整数范围的值。

## 哪些导入可用

- 仅部分显式 `@0.2.x` 接口：CLI 参数、空环境、无初始工作目录、标准输出和标准错误、输出流写入与刷新、随机数和时钟。随机字节每次最多 1 MiB。
- 不支持标准输入、目录、网络、HTTP、通用宿主函数、JSPI 或异步等待。不能用独立解释器的 `--dir` 或 `--allow-net` 补齐缺失导入。
- 组件文件最多 64 MiB，最多实例化 8 个核心模块。允许实例间函数导入，不支持导入内存、表或全局。不是所有 Rust `wasm32-wasip2` 产物或 Preview 1 适配器都兼容。若仅需要普通 WASI 命令，优先选择已有 `wasm32-wasip1` 产物。
