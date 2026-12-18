---
name: pocket-harness-wasm
description: Use when building, inspecting or running WebAssembly on Pocket Harness ARM64, including WAT, C/C++ to Wasm, WASI programs, components and Python or Node.js bindings.
---

# 编译和运行 WebAssembly

优先用已有原生工具（如 LibreOffice），不要另装 Wasm 副本。在工作区用 Shell 操作，只运行用户要求且来源可信的代码，设置外层超时。解释器不是系统沙箱。

- 先用 `wasm --inspect app.wasm` 看导入、导出和签名，不执行模块。组件改用 `wasm-component --list app.wasm`。遇到不支持的导入先核对 ABI，不扩大权限。
- wasm32 / WASI Preview 1：`wasm --timeout=30s app.wasm --help` 调用 `_start`。选项写在模块名前，其后是程序参数。调用数值导出：`wasm --invoke add math.wasm 10 20`，预期 `30`。
- 默认只提供标准流，不继承环境、目录或网络。优先 `--dir-ro=data`。`--dir`、`--dir-rw`、`--mapdir` **允许读写和删除**，仅明确需要时给专用目录，如 `wasm --dir=data --env=LANG=zh_CN app.wasm data/input.txt`。不传密钥。
- Python 和 Node 回调具有宿主权限。Node 保持无 JIT，仅对需要的命令用 `IEC_WASM_NODE=1 node app.js`，不要全局设置。`--threads`、`--link`、`--allow-net` 互斥；联网须用户明确授权目标。

## 按任务查阅

简单调用直接用上面的命令。需要细节时，用文件读取工具相对本技能基目录读取下表对应文件，**不要一次读完全部**。路径不相对工作区；若工具未给出基目录，使用 `$DSH_HOME/skills/pocket-harness-wasm/`。资料缺失时查命令的 `--help`，不要猜测支持范围。

| 任务 | 读取 |
| --- | --- |
| WASI 参数、只读映射、超时、资源上限、trap 排查 | `references/runtime.md` |
| WAT 汇编、反汇编、验证、精简与优化 | `references/tools.md` |
| `wasm-cc` / `wasm-c++` 离线编译、多文件链接 | `references/cc.md` |
| Python `pocket_wasm` 复用实例、读写内存与回调 | `references/python.md` |
| Node `WebAssembly` 导入、扩容和 npm 兼容性 | `references/node.md` |
| SIMD、WASI 线程、显式链接数值库 | `references/proposals.md` |
| `pocket_net_v1` 出站 TCP 授权、ABI 和错误码 | `references/network.md` |
| 同步组件、WIT 参数、实验性 WASI 0.2 子集 | `references/component.md` |
