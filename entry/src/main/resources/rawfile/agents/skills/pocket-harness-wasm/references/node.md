# Node：按命令使用 WebAssembly 兼容层

保留 `--jitless` 和现有预加载配置，不全局导出变量。用 `IEC_WASM_NODE=1 node -p 'WebAssembly.wamrVersion'` 检查解释器桥。只处理可信模块；回调有宿主权限。Promise API 也在当前线程计算，不是 CPU 隔离。

## 内存与函数导入

在空目录保存以下代码为 `demo.cjs`，执行 `IEC_WASM_NODE=1 node demo.cjs`。内嵌模块从指定偏移读取一个字节并调用 `env.inc`。

```js
const W = WebAssembly;
const bytes = Buffer.from(
  '0061736d0100000001060160017f017f020b0103656e7603696e63000003020100' +
  '0503010001071002066d656d6f727902000372756e00010a0b01090020002d000010000b', 'hex');
const mod = new W.Module(bytes);
console.log(W.Module.imports(mod));
const { memory, run } = new W.Instance(mod, { env: { inc: n => n + 1 } }).exports;
new Uint8Array(memory.buffer)[0] = 41;
console.log(run(0)); // 42
memory.grow(1);
const view = new Uint8Array(memory.buffer); // 扩容后重取视图
console.log(view[0], view.length); // 41 131072
```

实际文件用 `require('node:fs').readFileSync('lib.wasm')`。按声明提供导入；实例化可能执行 start。模块内部也可能扩容，调用后重新获取 `memory.buffer`，不要跨线程转移。示例偏移 0 只对该模块有效。

## npm 包排查

- 支持 `validate`、`Module`、`Instance`、`compile`、`instantiate`、导入导出与自定义段检查。流式 API 要求成功的 `application/wasm` 响应，实际先缓冲再加载。优先直接传本地字节。
- 数值 `i64` 用 BigInt。JS 导入函数最多一个数值结果；可导入不可变数值全局和单个非共享 `Memory`。导出 funcref 表仅支持 `length/get`，不能导入表、`grow/set`。单模块 64 MiB、内存 256 MiB。
- `CompileError` 先查指令特性；`LinkError` 先看 `Module.imports` 和签名；`RuntimeError` 核查越界及 trap。此桥不提供 SIMD、线程、WASI、GC、Memory64，不支持 V8 专属 `node:wasi` 或 `.wasm` ESM 加载。
- 宿主验证过 `xxhash-wasm`、`hash-wasm` 和 `sql.js` 基本读写，不表示预装或全 API 兼容。已有原生命令能满足需求时直接用，例如普通 SQL 用 `sqlite3`，不要再装一份 Wasm 引擎。
