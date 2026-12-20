---
name: pocket-harness-linux
description: Use to inspect or run ARM64 Linux ELF programs in Pocket Harness with QEMU, choose a library root, or troubleshoot musl and glibc dependencies.
---

# 运行 ARM64 Linux 程序

用户只问能否运行时，静态检查 ELF 并说明还缺什么，不启动程序。只执行用户要求且来源可信的程序，使用可信依赖。程序能访问应用可用的文件、环境和网络，`--root` 不提供沙箱隔离。

## 选择运行方式

运行前在应用 Shell 中确认 `linux` 指向内置启动器。检查失败时停止执行，检查 `IEC_SYSROOT` 和 `PATH`，不要改用外部同名命令。

```sh
test -n "$IEC_SYSROOT" && test -f "$IEC_SYSROOT/bin/linux" && test "$(command -v linux)" = "$IEC_SYSROOT/bin/linux"
```

优先用 `linux`，程序文件只需可读。参数写在程序路径之后，命令会传回程序的退出码。

- 静态非 PIE 程序用 `linux ./hello`，无需另备运行库。
- 动态程序（PIE 或非 PIE）用 `linux --root ./glibc-root ./tools/hello 'a b'`。此例假设程序使用 glibc。

`--root DIR` 指定 Linux 加载器、库和客户命令的查找前缀。上例中，程序路径是 `./tools/hello`，加载器路径是 `./glibc-root/lib/ld-linux-aarch64.so.1`。两个相对路径都从当前工作目录解析，运行时工作目录不变。

程序有执行权限时，也可用 `IEC_LINUX_ROOT=./glibc-root ./tools/hello 'a b'` 让 IEC 自动分派。`linux` 同样读取 `IEC_LINUX_ROOT`，命令行的 `--root` 优先。选一种方式执行，避免重复产生副作用。

## 准备动态依赖

应用内置 QEMU，Linux 程序所需的 musl 或 glibc 需另备。用 `readelf -h -l ./tools/hello` 查架构和解释器，用 `readelf -d ./tools/hello` 查 `NEEDED`。没有 `readelf` 时可用 Python 读取 ELF 头和程序头表。按 `PT_INTERP` 选择加载器，目录名可自定。

| ELF 指定的解释器 | `--root` 示例 | 该目录内的基础文件 |
| --- | --- | --- |
| `/lib/ld-musl-aarch64.so.1` | `./musl-root` | `lib/ld-musl-aarch64.so.1` |
| `/lib/ld-linux-aarch64.so.1` | `./glibc-root` | `lib/ld-linux-aarch64.so.1` 和配套的 `lib/libc.so.6` |

优先复用工作区中匹配的库。需要下载时，从同一发行版和版本的官方源获取 ARM64 包，按可信清单校验后解包到工作区。分开存放 musl 和 glibc，不改 `IEC_SYSROOT` 或全局库路径。

## 安装 Linux 软件包

用已有的 Alpine 基础目录 `$base` 启动 apk，另建可写目录 `$sdk` 存放文件和包数据库。将 `$repo` 设为与基础目录匹配的官方仓库地址，沿用发行版公钥。仅首次在空目录安装时加 `--initdb`。

```sh
SSL_CERT_FILE="$base/etc/ssl/certs/ca-certificates.crt" \
  linux --root "$base" --map-root-owner --link-root "$sdk" "$base/sbin/apk" \
    --root "$sdk" --keys-dir "$base/etc/apk/keys" --repository "$repo" \
    --initdb --no-scripts add make busybox-binsh
```

- `--link-root` 与 **apk 的** `--root` 指向同一目录。包内 `/bin/busybox` 等绝对链接目标按该目录解析。升级、修复和审计时沿用这两个参数。
- `--map-root-owner` 将包的 root 属主映射到应用用户和组，不授予 root 权限。核对退出码、错误输出、实际文件和链接。运行装好的工具时换用 `linux --root "$sdk"`。
- 离线安装后保留原包和对应的签名索引。首次直接切在线仓库执行 `fix` 可能丢失包记录。只读查询沿用目标目录参数，省略 `--initdb` 和 `--no-scripts`。
- 逐项查看 `apk audit --system --details` 输出。apk-tools 2.14 的 `x` 表示扩展属性差异，另加 `--check-permissions` 核对权限和属主。保留系统安全属性。

### 离线修复 Alpine 的 /bin/sh

在独立副本上操作。把 `$sdk` 指向副本，`$index` 指向对应版本 main/aarch64 的原始签名 APKINDEX.tar.gz，`$package` 指向索引中与已安装版本一致的 busybox-binsh-版本.apk，均用绝对路径。为 apk 同时准备架构目录和 noarch 包路径。若数据库已缺记录，在新副本中把下面首次查询和 fix 两行换成 `repair_apk --no-scripts add "$package"`。

```sh
(
  set -eu
  localrepo=$(mktemp -d "$PWD/apk-repair.XXXXXX")
  mkdir "$localrepo/aarch64" "$localrepo/noarch"
  cp "$index" "$localrepo/aarch64/APKINDEX.tar.gz"
  cp "$package" "$localrepo/aarch64/"
  cp "$package" "$localrepo/noarch/"
  repair_apk() {
    linux --root "$base" --link-root "$sdk" --map-root-owner "$base/sbin/apk" \
      --root "$sdk" --keys-dir "$base/etc/apk/keys" --no-network \
      --repository "$localrepo" "$@"
  }
  repair_apk verify "$package"
  repair_apk info -e busybox-binsh
  repair_apk --no-scripts fix --reinstall busybox-binsh
  repair_apk info -e busybox-binsh
  linux --root "$sdk" "$sdk/bin/sh" -c "echo shell-ok"
)
```

确认包记录存在且输出 `shell-ok`，再使用副本。失败时保留原目录。

## 子进程与环境

- 客户程序访问 `/bin/sh`、`/usr/bin/env` 时，分别在 `DIR/bin/sh`、`DIR/usr/bin/env` 准备配套的 ARM64 ELF 或指向它的相对链接。Make 配方需要 Shell 时也可用 `make SHELL="$PWD/tools/sh"` 指定可用的 Linux Shell。
- Linux 版 Node 或 Python 受到宿主配置干扰时，用 `linux --clean-env --root DIR ./program`。仅本次启动移除 `NODE_OPTIONS`、`NODE_PATH`、`PYTHONHOME`、`PYTHONPATH`，保留 `PATH` 和 IEC 通信配置。检查进程最终退出码。若 `node --jitless` 的 Fetch 报缺少 WebAssembly，可改用 `node:http` 或 `node:https`。

优先用内置原生 npm。必须用 Alpine Node 安装无依赖的本地包时，在项目目录用独立 HOME，关闭脚本、命令链接和联网操作。需要安装脚本或 CLI 链接的包不适用。

```sh
npmhome=$(mktemp -d "$PWD/npm-home.XXXXXX") &&
HOME="$npmhome" linux --clean-env --root "$sdk" "$sdk/usr/bin/node" --jitless \
  "$sdk/usr/lib/node_modules/npm/bin/npm-cli.js" install --offline --ignore-scripts \
  --no-bin-links --no-audit --no-fund ./answer.tgz
```

## 排查失败

- `expected AArch64` 表示需检查架构和文件类型。仅支持小端 AArch64 ELF，排除静态 PIE、普通共享库和脚本。
- `missing or invalid AArch64 loader` 时按上表检查路径。`DIR` 不能为 `/`，加载器解析符号链接后必须仍在 `DIR` 内。
- 若缺少某个共享库，在 `DIR/lib/` 或 `DIR/usr/lib/` 检查实际库文件和同目录的相对链接。使用正常库名，勿手工编辑 `.IEC_SYMLINK`。
- 多线程程序直接 `execve` 可能返回 `EBUSY`，可先 `fork` 再由子进程执行。排查系统调用限制时可对单次调用设置 `IEC_SIGSYS_TRACE=1` 并查看 stderr。
