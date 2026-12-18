# 独立解释器：检查、授权与排错

先用 `wasm --version`、`wasm --help` 核对设备能力。`--inspect` 显示 wasm32 核心模块的签名、启动段、线性内存与部分指令特性。只看一项可改用 `--imports`、`--exports`、`--features` 或 `--validate`，五选一。这些模式不实例化，不传程序参数或授权。验证成功不保证导入可用；加载失败可用 `wasm-objdump -x` 检查段。

## 选入口

- Rust `wasm32-wasip1`、Go `wasip1/wasm` 等命令通常用 `wasm --timeout=30s app.wasm --help`。模块名以 `-` 开头时用 `wasm -- -app.wasm`。`_start` 必须无参数、无返回值。
- 库用 `wasm --invoke add math.wasm 10 20`。参数与结果限 `i32`、`i64`、`f32`、`f64`，各最多 128 个，多结果以空格分隔。`--invoke` 仍可能先执行初始化代码。
- `unsupported import`：区分缺少的宿主函数、JS 胶水、显式链接库与 WASI 版本。不要把浏览器模块当独立命令，也不要通过开放目录或网络来消除不相关错误。

## 最小授权

首选标准流 `wasm filter.wasm < input.txt > result.txt`，先确认输出路径可覆盖。二进制输出写文件，不直接打印到对话。需要文件路径时，例如已有 `data` 和空的 `results` 目录：

```sh
wasm --timeout=30s --mapdir-ro=/in::data --mapdir=/out::results \
  --env=LANG=zh_CN app.wasm /in/input.txt /out/result.txt
```

`/in`、`/out` 是模块看到的绝对路径，`::` 后是宿主已存在的目录。只读模式也允许读取其中的敏感文件。`--dir-ro=data` 保留目录名；`--dir`、`--dir-rw`、`--mapdir` 允许写和删除。只读和可写宿主目录不能重叠。环境逐项传 `--env=键=值`，不要传凭据。

## 限制和诊断

```sh
wasm --timeout=5s --fuel=1000000 --max-memory=128M --max-output=1M --stats app.wasm
```

- 超时如 `--timeout=300ms` 退出 124。`--fuel` 统计解释器调度次数，含初始化和工作线程；无法代替阻塞 I/O 超时。
- 线性内存每模块默认及最大 256 MiB，须为 64 KiB 倍数；不是整个进程的上限。主文件默认 64 MiB，最高 `--max-module=80M`。栈默认 512 KiB，`--stack-size=2M` 可调，范围 64 KiB–16 MiB，16 字节对齐。
- `--max-output` 合计所有 WASI `fd_write` / `fd_pwrite` 的请求字节，失败也计入。不是磁盘或网络配额。
- `--stats` 向标准错误报告耗时等；`--trace` 在 trap 时尝试显示调用栈，不能与 `--threads`、`--link` 同用。先看退出码和标准错误；失败不回滚已写出的文件。
