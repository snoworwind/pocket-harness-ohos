# Python：复用实例、字节传递、回调

用随包 `python3` 的 `pocket_wasm`，无需 pip。仅加载可信 wasm32 计算模块；回调拥有 Python 进程权限，不能向模块开放任意命令或文件访问。调用同步持有 GIL，CLI 的超时、指令和输出限制不生效。WASI 命令请另用 `wasm`。

## 文件与函数

若 `math.wasm` 导出 `add(i32, i32) -> i32`：

```python
import pocket_wasm as w
with w.load('math.wasm') as m:
    print(m.exports.add(10, 20))  # 30
    print(m.call('add', 3, 4))    # 7
```

同一实例保留内存和全局状态。特殊名称用 `m.exports['名字']` 或 `m.call`。参数和结果限 `i32/i64/f32/f64`，各最多 128 个；无返回值为 `None`，多返回值为元组。

## 可直接运行的回调示例

下面内嵌的模块导出一页 `memory` 及 `run(offset)`，读一个无符号字节后调用 `env.inc`。无需外部文件。

```python
import pocket_wasm as w
raw = bytes.fromhex(
    '0061736d0100000001060160017f017f020b0103656e7603696e63000003020100'
    '0503010001071002066d656d6f727902000372756e00010a0b01090020002d000010000b'
)
with w.loads(raw, imports={'inc': lambda n: n + 1}) as m:
    assert m.memory_size == 65536
    m.write(0, b'A\x00\xff')
    assert m.read(0, 3) == b'A\x00\xff'
    print(m.exports.run(0), m.exports.run(2))  # 66 256
```

- `read` 返回副本，越界抛 `IndexError`。要求导出名为 `memory` 的内存。只有示例保证偏移 0 可用；实际按模块分配约定写入，校验偏移和长度。
- 只接受显式 `env` 数值函数导入，每次回调最多一个结果，无结果返回 `None`。回调异常传回 Python。初始化时可能已触发回调，此时不能依赖尚未返回的实例。不会自动调用导出 `_start`。
- 模块最多 64 MiB，线性内存最多 256 MiB。不支持导入内存、表或共享内存。不要并发、递归调用同一实例或在调用中关闭。使用 `with` 或 `close()`；`w.WasmError` 不代表此前写入已回滚。
