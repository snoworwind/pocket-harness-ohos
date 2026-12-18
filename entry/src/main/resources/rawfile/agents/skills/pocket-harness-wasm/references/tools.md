# WAT、检查和优化

工具直接以终端权限读写文件，不接受解释器的目录授权选项。用新目录或未使用的输出名；**`wasm-strip` 省略 `-o` 会原地覆盖**。先留原件，再验证、比较行为。

```sh
cat > answer.wat <<'WAT'
(module
  (func $answer (export "answer") (result i32)
    (i32.add (i32.const 40) (i32.const 2))))
WAT
wat2wasm --debug-names answer.wat -o answer.wasm
wasm-validate answer.wasm
wasm-objdump -x -d answer.wasm
wasm --invoke answer answer.wasm
wasm-strip answer.wasm -o clean.wasm
wasm-opt -Oz clean.wasm -o opt.wasm
wasm-validate opt.wasm
wasm2wat opt.wasm -o opt.wat
wasm --invoke answer opt.wasm
```

两次调用都应输出 `42`。`-x` 看段、导入与导出，`-d` 看指令；原模块有 `i32.add`，优化后通常折叠为 `i32.const 42`。真实程序要用相同输入比较退出码、输出和副作用。大模块不要把反汇编全文送进对话。

- `wat2wasm` 汇编核心模块，不是 WIT 组件打包器。`wasm2wat` 还原文本，不会还原 C/C++ 源码。
- `wasm-validate` 使用 WABT；`wasm --validate` 使用实际运行器。前者通过而后者失败时核查指令特性、模块大小及导入，不要直接执行。
- `wasm-strip` 删除自定义段，调试名称等可能丢失。`wasm-opt -Oz` 偏向体积，不保证更快；显式写 `-o`。默认单线程，设备内存有限时避免并行优化。不要依赖完整 DWARF 重写或 `--outlining`。
