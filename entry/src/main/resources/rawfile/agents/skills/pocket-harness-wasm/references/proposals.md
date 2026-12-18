# 固定宽度 SIMD、WASI 线程和数值库

下面是独立 `wasm` 命令的能力，不代表 Node 兼容层也支持。用空目录，先检查 `wasm --features app.wasm` 的指令和内存信息。`--threads`、`--link`、`--allow-net` 三选一；线程和链接均不能与 `--trace` 同用。

## SIMD

固定宽度 `v128` 指令直接可用，不支持 Relaxed SIMD。`--invoke` 只传标量；在模块内部计算后取出一个分量。保存为 `vector.wat`：

```wat
(module (func (export "run") (result i32)
  v128.const i32x4 5 13 20 3
  i32.const 22 i32x4.splat i32x4.add i32x4.extract_lane 2))
```

`wat2wasm vector.wat -o vector.wasm && wasm --invoke run vector.wasm` 应输出 `42`。

## WASI 线程

`--threads=N` 允许主线程外最多 1–8 个并发工作线程。模块须声明共享内存或导入共享 `env.memory`。工作线程共享线性内存和 WASI 授权。下面的 `worker.wat` 让工作线程写入参数，主线程最多等待两秒：

```wat
(module
  (import "wasi" "thread-spawn" (func $spawn (param i32) (result i32)))
  (memory 1 2 shared)
  (func (export "wasi_thread_start") (param $tid i32) (param $arg i32)
    (i32.atomic.store (i32.const 0) (local.get $arg))
    (drop (memory.atomic.notify (i32.const 0) (i32.const 1))))
  (func (export "run") (result i32)
    (if (i32.lt_s (call $spawn (i32.const 42)) (i32.const 1)) (then unreachable))
    (drop (memory.atomic.wait32 (i32.const 0) (i32.const 0) (i64.const 2000000000)))
    (i32.atomic.load (i32.const 0))))
```

```sh
wat2wasm --enable-threads worker.wat -o worker.wasm &&
wasm --timeout=5s --threads=1 --invoke run worker.wasm
```

预期 `42`。超出上限或在初始化中请求创建线程会返回负值。主程序退出会通知工作线程退出，不能依靠后台继续运行。不是 JS Worker。

## 显式链接

仅链接签名一致的 `i32/i64/f32/f64` 函数。最多 8 个叶子库，禁止库自身有导入、共享内存或 start 段。各模块有各自内存，不能跨模块传指针，不自动搜索依赖。

```sh
echo '(module (func (export "add") (param i32 i32) (result i32) local.get 0 local.get 1 i32.add))' > math.wat
echo '(module (import "math" "add" (func $add (param i32 i32) (result i32))) (func (export "run") (result i32) i32.const 19 i32.const 23 call $add))' > app.wat
wat2wasm math.wat -o math.wasm && wat2wasm app.wat -o app.wasm &&
wasm --link=math=math.wasm --invoke run app.wasm
```

预期 `42`。授权名 `math` 要与导入模块名一致，限 1–63 个 ASCII 字母、数字、下划线或连字符，不重复，不覆盖 `env`、`wasi`、`wasi_unstable` 或 `wasi_snapshot_preview1`。
