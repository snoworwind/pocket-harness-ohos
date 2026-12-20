# Wasm 受控 TCP 客户端

`wasm` 默认不向模块提供网络。只有显式授权时，单模块、单线程程序才能导入 `pocket_net_v1` 的四个函数。WASI 的 `sock_*`、DNS 和别名始终不开放。这不是 POSIX Socket 兼容层，现有网络程序需要适配以下 ABI。

```bash
wasm --allow-net=example.org:443 client.wasm
wasm --allow-net=127.0.0.1:8765 echo-client.wasm
```

`--allow-net=主机:端口` 放在模块名前，最多 16 项。模块名之后的同名参数只是程序参数。授权主机名和十进制端口必须与程序请求完全一致，不接受通配、URL、端口范围、前导零、IPv6、`localhost`、单标签名称或尾点。域名使用小写 ASCII 标签；国际化域名应先转为相应 ASCII 形式。端口范围 1–65535。

## 授权边界

- 仅允许主动连接 IPv4 TCP。回环或私网目标须直接指定规范点分十进制 IP 和端口。不要把本机管理服务、代理、调试端口或凭据服务授权给模块。
- 握手前先逐字节核对目标。对于匹配的域名，宿主使用授权名称加尾点调用系统解析器；不传入模块内存中的字符串，不改系统 DNS 策略。只查 IPv4，结果中含回环、私网、链路本地、运营商共享地址、组播等特殊地址时整次拒绝。首次成功解析后，该授权在本次命令内固定使用首个已检查的地址。模块不能直接发起任意域名查询或获取解析列表。
- 授权约束的是传输层目的地址和端口，不是 HTTPS 来源、HTTP Host、SNI 或 URL。共享 IP、代理转发、NAT、平台路由和服务端行为不由该规则控制。使用 `:443` 不会自动开启 TLS；模块须自行执行协议握手与证书校验。请只授权可信程序和可信服务，并考虑模块能发送其可读的数据。
- 没有监听、UDP、系统文件描述符透传或自动重定向。每次命令最多同时持有 8 个连接、尝试 128 次已授权连接（包括解析或连接失败），单次收发最多 65536 字节。连接和每次读写的就绪等待上限为 5 秒，系统 DNS 解析另计；这不是整个程序的时间上限。命令退出时释放仍打开的连接。

## 模块 ABI

以下函数均为 `i32` 参数、单 `i32` 返回。`ptr` 是模块线性内存偏移，`len` 是字节数；由 WAMR 验证范围，越界会触发异常。

| 导入 | 说明 |
| --- | --- |
| `connect(ptr, len, port)` | 主机字符串不含 `:`、端口或 NUL；成功返回正整数句柄，不能当 WASI fd 使用。 |
| `read(handle, ptr, len)` | 返回收到的字节数；非空缓冲区返回 0 表示对端已结束发送。 |
| `write(handle, ptr, len)` | 返回已发送字节数。读写都可能只完成一部分，模块须自行循环。 |
| `close(handle)` | 成功返回 0，关闭后句柄失效。 |

负数错误码：`-1` 未授权或解析结果被拒绝；`-2` 句柄无效；`-3` 解析失败、超时或 I/O 错误；`-4` 超出资源限制。完全没有授权时，网络导入在实例化前即被拒绝，而不是等运行到 `connect` 才报错。

以下 WAT 仅演示建立和关闭连接。将其保存为 `dial.wat`，在构建机执行 `wat2wasm dial.wat -o dial.wasm`。确保测试机的 `127.0.0.1:8765` 是你自己的测试服务，再运行 `wasm --allow-net=127.0.0.1:8765 --invoke dial dial.wasm`；成功输出 `0`。

```wat
(module
  (import "pocket_net_v1" "connect" (func $connect (param i32 i32 i32) (result i32)))
  (import "pocket_net_v1" "close" (func $close (param i32) (result i32)))
  (memory (export "memory") 1)
  (data (i32.const 0) "127.0.0.1")
  (func (export "dial") (result i32) (local $h i32)
    (local.set $h (call $connect (i32.const 0) (i32.const 9) (i32.const 8765)))
    (if (result i32) (i32.lt_s (local.get $h) (i32.const 0))
      (then (local.get $h)) (else (call $close (local.get $h))))))
```

## Linux 宿主回归

[0.2.3.0 真机测试](VALIDATION.md#v0-2-3-0)未建立 TCP 连接。下述回环与模拟解析测试不能证明真机网络连通或授权策略已在设备上验收。

在 WSL 的全新隔离 Linux 构建容器内，从仓库根目录运行 `bash native/iec/scripts/optional/build_wasm.sh --host-test`。它会构建宿主命令并执行网络回归。单独复测时在同一构建树运行以下命令（需 `cc`、`wat2wasm` 和 Python 3）。测试使用临时回环服务和本地模拟解析器，不访问公网，不修改 DNS 配置。

```bash
BUILD=native/iec/build/wasm/host
python3 native/wasm/network/test_network.py "$BUILD/wasm" "$BUILD/src"
```
