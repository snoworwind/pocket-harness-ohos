# Wasm 开发工具（ARM64）

`wat2wasm` 把 WebAssembly 文本格式（WAT）汇编成二进制模块；`wasm2wat` 做反向转换。`wasm-validate` 检查模块，`wasm-objdump` 显示段、导入导出和反汇编，`wasm-strip` 删除自定义段，`wasm-opt` 运行 Binaryen 优化流程。它们是独立的原生命令，不依赖 Node、浏览器或 JIT。运行模块仍用 [wasm](USAGE.md#wasm)。

## 在终端验证

在空目录里执行，避免覆盖同名文件：

```bash
cat > answer.wat <<'WAT'
(module
  (func $answer (export "answer") (result i32)
    (i32.add (i32.const 40) (i32.const 2))))
WAT
wat2wasm --debug-names answer.wat -o answer.wasm
wasm-validate answer.wasm
wasm-objdump -x -d answer.wasm
wasm-strip answer.wasm -o clean.wasm
wasm-opt -Oz clean.wasm -o opt.wasm
wasm-validate opt.wasm
wasm2wat opt.wasm
wasm --invoke answer opt.wasm
```

预期：两次验证均返回 0；反汇编中能看到 `i32.add`，优化后的 WAT 含 `i32.const 42`，最后输出 `42`。只需验证文本时也可用 `wat2wasm answer.wat -o - | wasm-validate -`。

- `wasm-strip` 不写 `-o` 时会**原地覆盖**输入；示例显式指定新文件。`wasm-opt` 不写 `-o` 时默认不生成文件。各命令的选项以 `--help` 为准。
- 验证通过只说明模块符合该工具启用的规范特性，不表示当前解释器一定支持其指令、导入或资源需求。工具不执行 WASI 程序，也不接受运行器的 `--dir` 或 `--env` 授权；原生命令按当前终端权限读写文件。
- `wasm-opt` 保留原版优化级别与主要转换流程。为节约空间，不含完整 LLVM DWARF 重写、依赖 LLVM 的 `--outlining`、模糊测试、额外命令执行和测试包装代码生成。默认 `BINARYEN_CORES=1`，可显式覆盖。大模块的优化可能比运行模块消耗更多内存。

## 构建与集成

在独立 Ubuntu 24.04 容器中准备 CMake ≥ 3.20、C/C++20 编译器、Make、Python 3、curl 和 tar，源码按 LF 同步。宿主回归不依赖 OHOS SDK 或预装的 WABT/Binaryen：

```bash
JOBS=3 bash native/iec/scripts/optional/build_wasm_tools.sh --host-test
```

宿主测试在单独子进程中逐个加载同一 DSO 的六个 IEC 入口，核对版本、管道和二进制往返、段删除、反汇编、常量折叠及错误退出。[0.2.3.0 真机测试](VALIDATION.md#v0-2-3-0)另行验证了六个工具的基本操作：WAT 双向转换、验证、反汇编、精简和优化。

交叉编译在全量构建的 `node` 阶段之后进行，复用 `NATIVE_ROOT` 下的 LLVM 22、目标 compiler-rt 和 `libcxx22-n1`（`__n1` ABI），以及 SDK 自带的 `libc++_shared.so`。`__hash_memory` 复用项目内已有的兼容实现，不另发 C++ 运行库。

```bash
NATIVE_ROOT=/var/tmp/deepseek-harmony-native OHOS_SDK=/build/ohos/sdk \
  WASM_TOOLS_JOBS=3 bash native/iec/scripts/optional/build_wasm_tools.sh
```

`WASM_TOOLS_JOBS` 默认使用 `JOBS`，内存紧张时建议降低。若容器只读挂载的 LLVM 编译器软链接失效，可用 `WASM_TOOLS_CC`、`WASM_TOOLS_CXX` 和 `WASM_TOOLS_RESOURCE` 指向独立 Clang 22 与含 OHOS compiler-rt 的 Clang 资源目录。构建目录位于 `native/iec/build/wasm-tools/{host,ohos}`，更换工具链请使用新构建目录。

输出 `native/iec/platform/ohos/har/libs/arm64-v8a/libwasmtools.so`。六个 `#IECSOv2` 启动器共用一份库，各自指定 `iec_<命令名中的连字符换成下划线>_main`，arity 为 2。构建脚本核对导出清单与 C++ ABI，拒绝引入外部命令执行符号。不要在同一进程中当作可重入 API 使用这些入口；上游工具拥有自己的全局状态，并可能直接退出进程。

## 固定上游

构建脚本下载以下提交归档并校验 SHA-256，不拉取子模块。

| 组件 | 固定归档 | SHA-256 | 许可 |
| --- | --- | --- | --- |
| WABT 1.0.42 | [ff0ef7e](https://codeload.github.com/WebAssembly/wabt/tar.gz/ff0ef7e0009402740c805a9744c09b05be063e48) | `08d1fe7f64b7eb1473dfcb4b312afabdaafaa8753b5176d95682bea674396e1e` | [Apache-2.0](../LICENSES/wabt.txt) |
| Binaryen version_134.a | [96cb28d](https://codeload.github.com/WebAssembly/binaryen/tar.gz/96cb28d3fa8d8a3cb2165579b1543f8f19eeea5f) | `edd6a6357608db31ab2f001e742acfa041b2482fa1ecd4461b808e38295f60c7` | [Apache-2.0](../LICENSES/binaryen.txt)、[FP16 MIT](../LICENSES/binaryen-FP16.txt) |

WABT 的五个上游前端分别重命名 `main` 和 `ProgramMain`，共用解析、验证和读写实现。Binaryen 按固定源码标记裁剪前端并禁用 LLVM 相关代码；升级版本时须复核 `native/wasm-tools/trim_opt.py` 及 CMake 中的源码筛选，再跑以上验证。
