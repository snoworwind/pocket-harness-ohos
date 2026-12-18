# `pocket_net_v1`：仅限明确授权的 IPv4 出站 TCP

先用 `wasm --imports client.wasm` 核对 ABI。仅在用户明确同意目标、端口和待发送数据后授权。不要开放管理端口、调试服务、代理或凭据服务。模块可发送它能读到的内容，避免同时授予不必要的目录、环境和标准输入。

- `--allow-net=主机:端口` 写在模块名前，最多 16 项；不能与 `--threads` 或 `--link` 同用。仅精确匹配，端口 1–65535，不含前导零。拒绝 URL、通配、范围、IPv6、`localhost` 和尾点。
- 域名须小写 ASCII 且至少两段，解析含私网、回环等特殊地址时拒绝。首次成功解析会在本次命令中固定地址。回环、私网必须单独明确授权规范点分十进制 IP；不要因域名被拒就自行改成 IP。
- 只有 TCP 连接，不校验 HTTP Host、URL 或 SNI；`:443` 不会自动协商 TLS。不得跳过证书验证。没有监听、UDP、通用 WASI `sock_*` 或客体 DNS。普通下载优先用已有原生工具。

## 模块接口

以下导入的模块名都是 `pocket_net_v1`，参数和返回均为 `i32`。`ptr` 是线性内存偏移，`len` 为字节数，越界会 trap。

| 导入 | 结果 |
| --- | --- |
| `connect(ptr, len, port)` | 主机字节不含冒号、端口或 NUL；成功返回正句柄，不是 WASI fd。 |
| `read(handle, ptr, len)` | 已读字节数；非空请求返回 0 表示对端结束发送。 |
| `write(handle, ptr, len)` | 已发字节数。读写均可能只完成一部分，按实际数量推进。 |
| `close(handle)` | 成功为 0，随后句柄失效。 |

`-1` 未授权或地址被拒；`-2` 句柄无效；`-3` 解析失败、超时或 I/O 错误；`-4` 超限。没有任何授权时会在实例化前拒绝导入。每次命令最多 8 个同时打开的连接、128 次已授权连接尝试。单次收发上限 65536 字节，就绪等待最多 5 秒，DNS 另计。另设命令超时。

## 仅连接并关闭的示例

只在用户确认 `127.0.0.1:8765` 是其专用测试服务时运行。将以下内容保存为 `dial.wat`：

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

`wat2wasm dial.wat -o dial.wasm` 只汇编。实际连接用 `wasm --timeout=10s --allow-net=127.0.0.1:8765 --invoke dial dial.wasm`；成功输出 `0`。
