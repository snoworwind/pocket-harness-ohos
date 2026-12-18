# 在 Python 中调用 WebAssembly（ARM64）

内置 CPython 3.12 的 `pocket_wasm` 模块直接调用随包 `libwasmcmd.so` 中的 WAMR，不启动子进程。适合反复调用可信的数值计算库、在 Python 与 Wasm 之间传递字节，或者让 Wasm 调用指定的 Python 函数。要运行依赖 WASI、标准流或目录授权的命令行程序，请用[独立 wasm 命令](USAGE.md#wasm)。

## 复用实例

如果 `math.wasm` 导出了 `add(i32, i32) -> i32`，可执行：

```python
import pocket_wasm as wasm

with wasm.load('math.wasm') as m:
    print(m.exports.add(10, 20))   # 30
    print(m.call('add', 3, 4))     # 7
```

`load(path)` 从文件读取，`loads(data)` 接受 `bytes`、`bytearray`、`memoryview` 等缓冲区。一次加载得到一个独立实例；同一实例多次调用保留其全局变量和内存，新实例不共享状态。用 `with` 或显式 `close()` 释放实例。不要在执行期间关闭或递归调用同一实例。

`m.exports.add(...)`、`m.exports['add'](...)` 与 `m.call('add', ...)` 等效。以 `_` 开头或含特殊字符的名称用后两种形式。支持有符号 `i32`、`i64` 和 `f32`、`f64`，最多 128 个参数、128 个结果。没有结果时返回 `None`，单结果返回数字，多结果返回元组。加载、导入、导出或执行失败抛出 `wasm.WasmError`；参数数量不匹配抛出 `TypeError`，数值越界或类型不符可能抛出 `struct.error`。Wasm trap 不会撤销此前的内存写入。

## 字节传递与 Python 回调

以下示例不需要安装编译器或下载模块，可作为设备端复测。模块导入 `env.inc(i32) -> i32`，导出一页线性内存 `memory` 和 `run(i32) -> i32`。`run` 从指定偏移读取一个无符号字节，再调用 `inc`。

```python
import pocket_wasm as wasm

raw = bytes.fromhex(
    '0061736d0100000001060160017f017f020b0103656e7603696e63000003020100'
    '0503010001071002066d656d6f727902000372756e00010a0b01090020002d000010000b'
)
with wasm.loads(raw, imports={'inc': lambda n: n + 1}) as m:
    assert m.memory_size == 65536
    m.write(0, b'A\x00\xff')
    assert m.read(0, 3) == b'A\x00\xff'
    print(m.exports.run(0), m.exports.run(2))  # 66 256
```

- `m.memory_size` 返回当前字节数。`m.write(offset, data)` 将缓冲区复制进模块，`m.read(offset, length)` 返回独立的 `bytes` 副本；不会把可能因 `memory.grow` 失效的原生指针暴露给 Python。未导出名为 `memory` 的内存时不可读写，越界时抛出 `IndexError`。实际程序请按模块约定分配缓冲区，不能假定偏移 0 空闲。
- 只接受通过 `imports={'函数名': 可调用对象}` 显式提供的 `env` 数值函数。回调参数类型由模块声明，每个回调最多一个数值结果，无结果的回调应返回 `None`。Python 回调异常会中止本次调用并传回 Python。回调可通过已有实例的 `read` / `write` 传递字节；使用模块提供的偏移、长度等输入前，还应校验业务范围。
- 实例化期间也可能执行 Wasm 的 start 段或初始化函数，并触发回调。此时 `load` 尚未返回，请不要依赖尚未赋值的实例。不会像独立命令那样自动调用导出函数 `_start`。

## 安全与限制

只加载可信的 wasm32 核心模块。单文件最多 64 MiB，单实例线性内存最多 256 MiB，默认 Wasm 执行栈 512 KiB。不接受 WASI、导入的内存或表、共享内存、线程或其它模块依赖。回调拥有 Python 进程权限，不要将任意文件访问、命令执行等操作开放给模块。

调用在当前 CPython 进程同步执行并持有 GIL，不是运行未知代码的沙箱。内存限制不覆盖整个进程，独立命令的超时、指令预算和输出限制也不会自动应用。需要强制终止长任务时用独立命令。多个实例可以共存；不要并发调用同一实例。仅面向随包 CPython 主解释器，不支持自由线程模式、子解释器以及跨进程复用实例。

## 构建与验证

`build_python.sh` 将 `native/wasm/python/pocket_wasm.py` 放进 ARM64 标准库根目录，便于 venv 复用。原生桥 `native/wasm/python/bridge.c` 通过版本化入口 `iec_wasm_python_v1` 暴露函数表，依赖 WAMR 2.4.6 的解释器内部导入和卸载结构；升级 WAMR 时须重新核对。Python 通过 `dladdr(Py_BytesMain)` 找到同一安装目录下的命令库，不从工作区搜索原生库。两者须配套更新。

Linux 宿主构建出 `libwasmcmd.so` 后，可用 CPython 和 `wat2wasm` 执行：

```bash
python3 native/wasm/python/test_python.py /path/to/libwasmcmd.so -v
```

[0.2.3.0 真机测试](VALIDATION.md#v0-2-3-0)已验证文件与字节加载、连续调用 1000 次、内存读写、回调和越界异常。报告未单独覆盖 venv。宿主测试显式指定共享库；复测设备端自动定位时，在应用终端与新建 venv 中分别执行上面的字节传递示例，检查输出为 `66 256`。
