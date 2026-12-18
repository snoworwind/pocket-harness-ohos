# 在 `wasm` 命令中使用 SIMD、WASI 线程和显式链接

以下能力面向独立的 `wasm` 命令。运行时仍是 WAMR 2.4.6 的快速解释器，不生成可执行代码，不加载来宾指定的原生库。命令选项都写在主模块名之前。线程和显式链接默认关闭，两者不能同时开启。

## 固定宽度 SIMD

包含 `v128` 指令的模块直接执行，不需要额外授权。解释器通过 SIMDe 0.8.2 实现固定宽度 SIMD，不支持 Relaxed SIMD。`--invoke` 的边界保持为标量数值；在模块内部对向量计算，再提取标量返回。

```wat
;; vector.wat
(module
  (func (export "run") (result i32)
    v128.const i32x4 5 13 20 3
    i32.const 22 i32x4.splat i32x4.add
    i32x4.extract_lane 2))
```

```sh
wat2wasm vector.wat -o vector.wasm
wasm --invoke run vector.wasm  # 42
```

## WASI 线程

```sh
wasm --threads=2 worker.wasm
```

`--threads=N` 允许主线程之外最多 **N 个同时存活的工作线程**，范围 1–8。适用 ABI 是 `wasi.thread-spawn(i32) -> i32`，模块导出 `wasi_thread_start(i32, i32)`，接收线程标识和启动参数。需要共享线性内存，可由模块声明，也可从 `env.memory` 导入。共享内存由解释器创建，不是映射宿主进程地址。没有显式授权时拒绝共享内存和线程导入。仅开启线程不能运行依赖 JavaScript Worker 的网页程序。

线程共享该程序的线性内存和 WASI 授权。创建失败（包括超出并发上限、在实例初始化函数中请求创建工作线程）返回负值。程序正常返回时通知其余线程退出；不要依赖退出时继续完成后台工作。阻塞的宿主 I/O 不保证立即退出，处理外部输入时应为整个命令设置超时。

## 显式链接纯计算库

将以下两个模块分别保存为 `math.wat` 和 `app.wat`：

```wat
;; math.wat
(module (func (export "add") (param i32 i32) (result i32)
  local.get 0 local.get 1 i32.add))
```

```wat
;; app.wat
(module
  (import "math" "add" (func $add (param i32 i32) (result i32)))
  (func (export "run") (result i32) i32.const 19 i32.const 23 call $add))
```

```sh
wat2wasm math.wat -o math.wasm
wat2wasm app.wat -o app.wasm
wasm --link=math=math.wasm --invoke run app.wasm  # 42
```

- 每个 `--link=NAME=FILE` 指定一个独立 Wasm 库，最多 8 个。`NAME` 为 1–63 个 ASCII 字母、数字、下划线或连字符，不可重复，不能覆盖 `env`、`wasi`、`wasi_unstable` 或 `wasi_snapshot_preview1`。不按模块内的字符串搜索磁盘；同目录存在 `math.wasm` 也不会自动加载它。
- 库不允许导入任何函数、内存、表或全局变量，不允许共享内存或 `start` 段。库不能直接访问主模块的 WASI 接口、目录、网络或内存。主模块可以通过函数参数传数据给库，请只加载可信模块。
- 仅链接签名一致的数值函数（`i32`、`i64`、`f32`、`f64`）。这不是 Emscripten 动态链接器，不提供跨模块指针、共享表、传递依赖或 JavaScript 胶水。各模块分别占用内存，单模块上限不是整个进程的内存上限。

## 构建与验证

按[构建说明](BUILD.md)使用 Linux 宿主测试环境；`wat2wasm` 需支持 `--enable-threads`。使用 `build_wasm.sh` 取得校验过的 SIMDe 头文件，CMake 只读取本地头文件。独立回归命令为：

```sh
python3 native/wasm/proposals/test_proposals.py /path/to/host/wasm
```

宿主用例覆盖 SIMD 运算与越界、线程传参及原子等待/唤醒、并发上限、初始化保护、授权拒绝、双库调用、签名检查与异常传播。

[0.2.3.0 真机测试](VALIDATION.md#v0-2-3-0)中，128 位 SIMD 运算返回 `42`，跨模块函数调用成功。工作线程与主线程通过共享内存传值，原子读写及等待/唤醒正常，线程用例连续运行 10 次通过。此次没有测试并发上限或长时间负载。
