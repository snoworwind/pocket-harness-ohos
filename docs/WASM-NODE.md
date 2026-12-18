# Node.js 无 JIT WebAssembly 兼容层（ARM64）

仅在需要 Wasm 的 Node 命令上启用。普通 Node、npm 和应用引擎仍按原配置运行。不要在整个应用环境里永久设置开关。

```sh
IEC_WASM_NODE=1 node -p 'WebAssembly.wamrVersion'  # 2.4.6
IEC_WASM_NODE=1 node -e '
const bytes = Buffer.from("0061736d0100000001070160027f7f017f030201000707010361646400000a09010700200020016a0b", "hex");
const mod = new WebAssembly.Module(bytes);
console.log(new WebAssembly.Instance(mod).exports.add(10, 20));'  # 30
```

如果自行启动 Node、未沿用应用的预加载配置，请在原有 fetch、TypeScript 兼容层**之后**增加 `-r "$IEC_SYSROOT/harmony/wasm-node.cjs"`。开关只控制 JS 全局对象安装，不限制有代码执行权的用户直接加载原生扩展。

## 实现与边界

- Node 26.15.0 的 V8 源码含 DrumBrake，但当前 GYP 构建未启用 `V8_ENABLE_DRUMBRAKE`，`wasm_jitless` 是只读的 false。Linux x64 同版本 Node 执行 `node --jitless --wasm-jitless -p 'typeof WebAssembly'` 返回 `undefined`。本项目不为此更改 Node 编译选项，也不启用 JIT 或可写可执行内存。
- `harmony_wasm.node` 是 N-API v9 模块，静态链接 WAMR 2.4.6 快速解释器。JS 包装层仅在 `IEC_WASM_NODE=1` 且原有 `WebAssembly` 不存在时安装。不替换 V8 内部绑定、Node 内置模块或 `.wasm` 的 ESM 加载器。`node:wasi` 等要求 V8 原生对象的 API 不在兼容范围。
- 可用 `validate`、`Module`、`Instance`、`compile`、`instantiate`、`Module.imports/exports/customSections`。`compileStreaming`、`instantiateStreaming` 接收成功的 `application/wasm` 响应，先缓冲完整响应再解释，不是增量编译。Promise API 仍在调用线程上做计算。检查模块时不运行 start 段；每次实例化独立加载字节副本，隔离导入回调。实例化时只自动执行模块内定义的 start 函数，其他初始化导出由 JS 显式调用；直接指定导入函数为 start 会抛出 `LinkError`。导入模块名、字段名或导出名含 NUL 会抛出 `CompileError`。
- 调用导出数值函数支持 i32、i64（BigInt）、f32、f64 与多返回值，每个方向最多 128 个值。JS 函数导入支持数值参数与零或一个数值返回值。支持数值全局变量导出、不可变数值全局变量导入、只读导出 funcref 表的 `length` 和 `get()`。不支持导入表、动态 `Table.grow/set`、跨边界引用类型或导入可变全局变量。
- 支持单个非线程 `Memory` 创建、导入、导出、跨实例复用、读写和 `grow`。原生端为线性内存保留固定地址空间，按需开放读写，不引入可执行页；导入与导出引用同一块内存。扩容后应重新获取 `memory.buffer`，不要把缓冲区转移到其他线程。页面大小 64 KiB，最多 4096 页（256 MiB），单模块最多 64 MiB，默认解释栈 512 KiB。
- 未启用 SIMD、线程、GC、Memory64、AOT、原生 libc 或 WASI 导入。需要 WASI 文件和目录授权的命令行程序优先用独立 `wasm`。这里的 JS 回调具有调用方的权限，**不是沙箱**，不能靠它隔离不可信的模块或限制 CPU 时间。批量任务请复用实例，原生资源的回收依赖 GC 与事件循环。

## 构建与验证

在独立 Ubuntu 24.04 构建环境里运行。依赖与独立 `wasm` 相同，另需匹配当前 Node 版本的源码头文件和 Linux 宿主 Node。脚本复用 `native/iec/build/wasm/wamr-2.4.6.tar.gz` 下载缓存并核对 SHA-256，解包至独立构建目录；不要与独立 `wasm` 同时首次下载。`WAMR_ARCHIVE` 可指定已缓存的归档，`WASM_NODE_WORK` 可覆盖输出根目录。

```sh
source native/iec/scripts/lib/node-version.sh
export IEC_NODE_SRC="${NATIVE_ROOT:-/var/tmp/deepseek-harmony-native}/node-v$NODE_VERSION"
# HOST_NODE 可指向同版本 Linux Node 的绝对路径，默认使用 PATH 中的 node。
bash native/wasm-node/build.sh --host-test
# 指定 Linux 版 OHOS_SDK 后交叉编译
bash native/wasm-node/build.sh
```

交叉编译产物位于 `native/iec/build/wasm-node/ohos/`，`harmony_wasm.node` 与 `wasm-node.cjs` 必须成对更新。单独复测实际 npm 包时，使用仓库外的临时目录，不把包或测试依赖打入运行时：

```sh
repo=$PWD
work=$(mktemp -d)
cd "$work"
npm install --ignore-scripts --no-audit --no-fund xxhash-wasm@1.1.0 hash-wasm@4.12.0 sql.js@1.13.0
IEC_WASM_NODE=1 "${HOST_NODE:-node}" --jitless --disallow-code-generation-from-strings \
  -r "$repo/native/iec/build/wasm-node/host/wasm-node.cjs" "$repo/tests/wasm-node/npm.cjs"
```

[0.2.3.0 真机测试](VALIDATION.md#v0-2-3-0)：以 `IEC_WASM_NODE=1 node app.js` 按命令启用兼容层，验证同步实例化、异步编译与实例化、JS 回调、内存扩容和 BigInt。未在真机上测试下列 npm 包。

2026-12-18：Linux x86_64 Node 26.15.0 的宿主套件通过，覆盖开关、数值与多返回值、JS 回调及异常、跨实例内存、增长与视图失效、GC、表读取、流式 API。三包实测通过：`xxhash-wasm` 的 64 位哈希、`hash-wasm` 的 SHA-256、`sql.js` 的建表、插入、导出、重开与聚合查询；同时加载原有 fetch 和 TypeScript 补丁也通过。`sql.js` 的 `create_function` 依赖动态表扩容，目前不可用。OHOS ARM64 交叉编译通过，动态依赖仅 `libc.so`，N-API 符号与现有 `libnode.so` 核对通过。
