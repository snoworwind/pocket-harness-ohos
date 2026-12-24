# 在 Pocket Harness 中运行 ARM64 Linux 程序

ARM64 版默认内置 QEMU 11.2.0 Linux User，使用 TCI 解释执行，无需 JIT 或独立 Linux 内核。应用不附带客户程序的 musl、glibc 或完整发行版。x86_64 模拟器包不包含该命令。

[第十三轮真机复测](VALIDATION.md#qemu-r13)确认带源码指纹的 QEMU 能通过 `linux` 命令和直接执行两种方式运行静态、musl、glibc 程序，四并发混合测试 48/48 通过。原生库随 HAP 加载，单独更新它不会改变运行时目录名。

如果 glibc 程序英文正常、中文参数却报字符转换错误，请检查客户环境是否具备匹配的 UTF-8 locale 数据。第十三轮中，Debian GNU Hello 在补齐同版本发行版的 locale 数据后通过了中文测试。

[第五轮真机复测](VALIDATION.md#linux-user-device)中，启用 `--link-root` 和 `--map-root-owner`、禁用安装脚本后，Alpine apk 在独立目录安装了 51 个包。默认 Shell 配方、C/C++ 增量构建和 GCC LTO 均通过。

## 1. 运行程序

只运行来源可信的程序及其配套库。**QEMU 与应用共享文件访问权限，`--root` 提供客户库和命令的查找前缀，工作目录保持不变。** 客户程序能读写当前工作目录，也可能接触应用可访问的其他文件、环境和网络。没有单独的内存、线程或进程数配额。

```sh
# 静态非 PIE 程序只需可读
linux ./hello
linux ./static/bin/busybox echo 'a b'

# 动态程序使用配套的加载器和库
linux --root ./alpine ./alpine/bin/busybox uname -sm
linux --root ./debian ./debian/bin/hello
```

目标为小端 AArch64 Linux ELF。支持静态非 PIE（ET_EXEC，无 PT_INTERP 和 PT_DYNAMIC）、动态 PIE（ET_DYN）和动态非 PIE（ET_EXEC）。程序参数放在路径之后，带空格的参数加引号。当前目录、标准流和退出码会传给调用方。静态 PIE、共享库、脚本和其他架构不作为客户程序启动。

### 动态链接

从同一发行版和版本取得匹配的 ARM64 二进制与依赖，核对官方校验值，在工作区内按目录解包。用 `readelf -l ./program` 查看 PT_INTERP，用 `readelf -d ./program` 查看 NEEDED。`--root DIR` 优先于 `IEC_LINUX_ROOT`。相对路径按调用者当前目录解析，程序路径也从当前目录读取。

| PT_INTERP | DIR 内需准备的文件 |
| --- | --- |
| `/lib/ld-musl-aarch64.so.1` | `lib/ld-musl-aarch64.so.1`，可用配套 musl 的 libc.so 实体文件 |
| `/lib/ld-linux-aarch64.so.1` | `lib/ld-linux-aarch64.so.1` 和同版本的 `lib/libc.so.6` |

加载器须为 DIR 内的 AArch64 ET_DYN，解析链接后的文件也必须在 DIR 内。不要把 DIR 设为 `/`，也不要改动 IEC 自身的 `IEC_SYSROOT`。其他依赖放在 DIR 的 `lib`、`usr/lib`、`lib/aarch64-linux-gnu` 或 `usr/lib/aarch64-linux-gnu`。不同 libc 分目录存放。真机测试的 Debian pigz 还需要 `libm.so.6`、`libpthread.so.0` 和 `libz.so.1`。

启动动态程序时清除继承的 `LD_*` 配置并为客户设置库搜索路径。客户加载器处理依赖、重定位及 dlopen。未指定 DIR 或加载器无效时，入口会直接报错。若已进入加载器，按 stderr 里缺失的文件名补齐依赖。QEMU 会优先查找 DIR 下已有的绝对路径。对 `/lib/`、`/usr/lib/`、`/usr/local/lib/`、加载器配置以及 `/bin/`、`/usr/bin/` 下的路径，指定 DIR 后固定加此前缀。程序自身的入口路径仍相对当前目录解析。其他路径仍可能访问宿主文件。

### 链接与软件包

从宿主和客户程序都使用正常的链接名。比如保留 `usr/lib/libz.so.1 -> libz.so.1.3.1` 即可。新建链接使用相对目标，目标留在所属的客户目录或工作目录内。已有的 IEC 绝对链接仅在 DIR 内按客户路径解读，例如 Alpine 的 `bin/sh -> /bin/busybox`。链接循环会报错。保持宿主文件名和内部标记由 IEC 管理。

在独立临时目录安装已验签的包时，可以为本次命令显式加 `--map-root-owner`。它只把客户 `chown` 请求中的 UID 0 和 GID 0 分别映射到应用的有效用户和组，并传递给经 IEC 启动的客户子进程。已有属主匹配时省去重复设置。进程身份、文件属性查询和其他属主请求不变，权限不足仍会失败。该选项作用于整个命令，请在单独的安装目录使用。

#### 安装含绝对目标链接的包

默认拒绝创建绝对目标链接。要安装此类包，先建一个独立的可写目录，再给 `linux` 传入 `--link-root`。三个路径各有用途。

| 参数 | 用途 |
| --- | --- |
| `linux --root "$base"` | 从现有基础环境加载 apk 和它的依赖 |
| `linux --link-root "$db"` | 把包内绝对链接目标解释为安装目录中的路径 |
| `apk --root "$db"` | 写入软件包文件和数据库，必须与上面的链接目录一致 |

`--link-root` 不能为 `/`。它只对安装目录中的链接生效，允许目标以 `/bin/`、`/sbin/`、`/lib/`、`/lib64/` 或 `/usr/` 开头，也接受双斜杠开头的同类目标。路径中不能有空分量、`.` 或 `..`。例如 `bin/sh → /bin/busybox` 在安装目录中保存为 `bin/sh → busybox`。GCC 的 `//usr/libexec/…` 同样按安装目录解析。这个选项会传给客户子进程，不限制程序对其他文件的访问。

以下示例假定已有来自同一 Alpine 分支的 ARM64 基础目录、发行版公钥和本地包。只在全新的临时目录使用 `--initdb`。

```sh
base="$PWD/alpine"
db="$(mktemp -d "$PWD/apk-test.XXXXXX")" || exit 1
guest_apk() {
  linux --map-root-owner --link-root "$db" --root "$base" "$base/sbin/apk" \
    --root "$db" --keys-dir "$base/etc/apk/keys" --no-network "$@"
}
guest_apk verify "$PWD"/packages/musl-1*.apk "$PWD"/packages/make-*.apk &&
guest_apk --initdb --no-scripts add "$PWD"/packages/musl-1*.apk "$PWD"/packages/make-*.apk &&
guest_apk audit --system &&
linux --root "$base" "$db/usr/bin/gmake" --version
```

检查标准错误、安装目录及链接。测试完成后用 `guest_apk --no-scripts del make musl` 卸载。

要从官方仓库新建工具链目录，可用以下独立示例。基础环境使用 Alpine 3.22 ARM64，并包含相应的 CA 证书和发行版公钥。

```sh
base="$PWD/root"
sdk="$(mktemp -d "$PWD/sdk.XXXXXX")" || exit 1
sdk_apk() {
  SSL_CERT_FILE="$base/etc/ssl/certs/ca-certificates.crt" \
    linux --root "$base" --link-root "$sdk" --map-root-owner "$base/sbin/apk" \
      --root "$sdk" --keys-dir "$base/etc/apk/keys" \
      --repository https://dl-cdn.alpinelinux.org/alpine/v3.22/main "$@"
}
sdk_apk --initdb --no-scripts --timeout 25 add gcc g++ make musl-dev busybox nodejs python3 vim &&
sdk_apk info -e make busybox-binsh gcc g++ nodejs python3 vim &&
linux --root "$sdk" "$sdk/bin/sh" -c 'echo ready'
```

示例用 `--no-scripts` 跳过安装脚本与触发器。普通用户在容器内执行 BusyBox 脚本时，`chroot` 被拒。真机尚未验证脚本、触发器和实际跨版本升级。设备节点、挂载和完整发行版也未验收。

#### 修复与审计

后续操作沿用安装时的基础目录、安装目录、映射参数和可信包来源。在线安装的环境缺少 Shell 链接时，可用 `sdk_apk --no-scripts fix --reinstall busybox-binsh`。离线安装的目录即使能正常启动，切到在线仓库执行首次 `fix` 仍可能丢失数据库记录，原链接却继续存在。预先 `update` 也不能保证成功。先在独立目录用已验签的原始本地包重建，再分别检查 `sdk_apk info -e busybox-binsh`、链接目标和实际 Shell 启动。避免在唯一可用的目录盲目重试。详见 [#67](https://github.com/snoworwind/pocket-harness-ohos/issues/67)。

在 [apk-tools 2.14.9](https://github.com/alpinelinux/apk-tools/blob/v2.14.9/src/database.c#L600-L632) 中，离线安装的 busybox-binsh 可能按数据库里的 `noarch` 查找包，而仓库只在 `aarch64` 提供文件。可在独立副本上用本地仓库重装。将原始签名索引放在 `aarch64/APKINDEX.tar.gz`，将索引对应的原版包同时放入 `aarch64/` 和 `noarch/`，指定本地仓库并加 `--no-network`。记录已丢失时改用本地原包执行 `add`。见[内置技能中的完整命令](../entry/src/main/resources/rawfile/agents/skills/pocket-harness-linux/SKILL.md#离线修复-alpine-的-binsh)。

用 `sdk_apk audit --system --details /bin /usr/lib/bfd-plugins` 抽查两处链接。路径须为客户绝对目录，传相对路径可能被跳过且仍返回 0。全量检查用 `sdk_apk audit --system --details`，逐行查看差异。apk-tools 2.14.9 的 `x` 表示扩展属性校验差异。加 `--check-permissions` 再检查权限和属主，另行核对内容摘要与链接目标。不要为消除审计差异移除 SELinux 或 ACL 属性。详见 [#68](https://github.com/snoworwind/pocket-harness-ohos/issues/68)。

apk 会比对链接目标的原始字符串。文件系统支持用户扩展属性时，`--link-root` 会让客户的 `readlink` 和 `lstat` 保留包内写法，包括开头的双斜杠。仅当原文与磁盘上的相对目标仍然一致时才这样显示。缺少扩展属性、复制时丢失属性或省略该参数时，链接仍按相对路径工作，审计可能报告 `U`。遇到差异请核对实际目标。

### Make 与语言运行时

- Make 的复杂配方默认找 `/bin/sh`。在 DIR 中准备 `bin/sh` 和需要的 `usr/bin/env`，使用相应的 ARM64 ELF 或链接。也可以显式传 `make SHELL="$PWD/tools/sh"`。GCC 的 `--sysroot` 单独指定编译时的头文件和库。
- 默认继承宿主的 Node 和 Python 设置。用 `linux --clean-env --root ./alpine ./alpine/usr/bin/node --jitless app.js` 或 `linux --clean-env --root ./alpine ./alpine/usr/bin/python3 -I -B app.py`，仅为本次启动移除 `NODE_OPTIONS`、`NODE_PATH`、`PYTHONHOME`、`PYTHONPATH`。保留 `PATH`、工作目录和 IEC 通信配置。请核对最终退出码。这个选项不提供 WebAssembly，Linux Node.js 22 的 `--jitless` 模式下内置 Fetch 仍可能失败，可改用 `node:http` 或 `node:https`。

### BusyBox Shell 和管道

以下命令需要 Alpine ARM64 的 BusyBox、musl 加载器和 scanelf。真机上 `uname -sm` 返回 `HarmonyOS aarch64`，保留宿主系统名。仅根据 `uname -s` 判断 Linux 的脚本可能需要调整。

```sh
linux --root ./alpine ./alpine/bin/busybox sh -c 'echo 测试OK > guest.txt'
printf 'hello pipe\n123\n' | linux --root ./alpine ./alpine/bin/busybox cat - ./guest.txt
linux --root ./alpine ./alpine/bin/busybox sh -c \
  'exec ./alpine/usr/bin/scanelf -i ./alpine/bin/busybox'
```

软 PTY 上的标准终端属性、前台进程组和窗口尺寸通过 IEC 服务处理，普通管道与内核终端仍使用宿主接口。0.2.3.3 起，IEC 沿替身进程所在的进程组查找前台组，并将中断和终止信号转发到经校验的执行进程组。普通嵌套脚本和 Make 配方中断已通过[真机核心用例](VALIDATION.md#iec-termination)。启动竞态、强杀、跨会话取消和阻塞 read 的边界见[后续回归](VALIDATION.md#iec-r7-r9)。Rust 单文件编译链接已验证，Cargo 和第三方 crate 未验收。

### 直接执行

有执行权限时，也可直接调用程序。显式运行不要求执行位。以下三种入口均已通过真机复测。

```sh
chmod +x ./static/bin/busybox ./alpine/bin/busybox ./debian/bin/hello
./static/bin/busybox echo auto-static
IEC_LINUX_ROOT=./alpine ./alpine/bin/busybox echo hello
IEC_LINUX_ROOT=./debian ./debian/bin/hello
```

[ResolveKind](../native/iec/exec/exec_route.cpp) 保留脚本、IEC 启动器及 sidecar 检查。ARM64 鸿蒙应用遇到普通 AArch64 ELF 时直接选择 `kQemu_aarch64`，不受 exec 和 JIT 探测值影响。[SpawnQemu](../native/iec/exec/exec_qemu.cpp) 在 fork 子进程加载 `libqemu-aarch64.so` 并调用 `qemu_entry`，用 `-0` 保留原始 argv[0]。显式命令由 `#IECSOv2` 调用同一库的 `iec_linux_main`。两条入口共用 ELF 与加载器检查。

旧包若出现 `[exec] loader`、地址冲突、重定位错误或退出 139，先确认此前执行有无副作用。可改用显式入口验证可信样例，避免自动重复执行写操作。

### 线程与子进程

直接运行程序即可，不需要额外开关。QEMU 的 Linux User 路径用宿主线程执行客户线程，维护各线程的客户 CPU 状态、TLS 和 futex。普通 fork 经 QEMU 的派生前后同步处理，父进程可用管道通信并用 waitpid 回收。允许工作线程仍存活时派生子进程。

客户 execve 先检查目标 ELF 及所需的加载器。通过后，私有链接的 IEC 执行桥只请求启动原运行时的 `$IEC_SYSROOT/bin/linux`，由新的命令进程重新检查、解释目标文件。内部 `--argv0` 传递调用者指定的程序名。子程序继承库目录和工作目录，传递参数、普通环境变量与可转交的文件描述符。IEC_JOB 和 IEC_SYSROOT 取自原命令环境。客户提供的 LD_*、QEMU_* 和 IEC_* 不用于控制新的宿主进程。

兼容范围如下。

- 有多个存活客户线程时，直接替换整个进程返回 EBUSY。先 fork，再由子进程 execve。实测 musl 和 glibc 的 posix_spawn 都可启动另一个 ELF。
- clone3 返回 ENOSYS，支持回退的 libc 可改走 clone。vfork 按 QEMU 的 fork 语义处理。execveat 仅处理 flags 为 0 且路径为绝对路径或 dirfd 为 AT_FDCWD 的情况。
- 执行桥通过代理进程等待并转交退出状态。不能假设跨 exec 的进程号、信号和所有描述符行为与 Linux 内核完全一致。不会直接在宿主执行客户 ELF，不提供脚本解释器或任意宿主命令分派。
- 当前没有进程数量、线程数量、内存或网络配额。只运行可信且资源消耗可控的程序。

把 `hello`、`musl-root` 和 `musl-workers` 放在同一目录，进入目录后运行：

```sh
linux --root ./musl-root ./musl-workers exec
# hello
# threads=4 count=4000 fork=23 exec=42
echo "$?"  # 0
```

[测试程序](../tests/linux-user/workers.c)组合检查线程同步、线程局部存储、并发 fork、waitpid、管道、execve 和 posix_spawn。省略末尾的 `exec` 可单独排查线程与 fork。解压测试包后也可直接运行 `sh smoke.sh`。

### 受限系统调用

参照 [IEC 上游的信号兼容处理](https://github.com/panedioic/iec/blob/7b843cc680e0c735ef1ba4b4e61de42f2369e0d7/exec/exec_loader.cpp#L116-L167)，在 fork 出的命令进程进入 QEMU、共享库或 ELF 加载器之前安装 SIGSYS 处理器。原生子进程（NCP）路径只对 `iec_linux_main` 启用。服务进程、应用主进程和内核原生 exec 路径保持原有信号处理。

仅把宿主 seccomp TRAP 产生的 SIGSYS 转为 ENOSYS，由程序自行决定是否回退。系统禁止的调用仍然被拒绝。QEMU 初始化信号表后继续区分宿主限制和普通客户信号。此处理无法恢复系统直接终止进程的情况，也不把 EPERM 等错误统一改写成 ENOSYS。

默认无输出。排查时可以运行 `IEC_SIGSYS_TRACE=1 linux ./hello`，发生相应限制时 stderr 显示宿主系统调用号。

<a id="build-linuxuser"></a>

## 2. 构建与打包

[全量 ARM64 构建](BUILD.md)中的 `linuxuser` 阶段默认运行[隔离构建](../native/iec/scripts/optional/build_linuxuser.sh)，将库安装到 `NATIVE_ROOT` 下的 ARM64 输入目录，随后由 `sync-libs` 和 `pack` 检查。仅更新 QEMU 时可从 `--from-step linuxuser` 续跑。库中嵌入的 SHA-256 指纹覆盖 QEMU 版本、构建脚本、补丁和 IEC 适配源码。QEMU 和其他原生库共用 [OHOS 工具链默认配置](../native/iec/scripts/lib/ohos-toolchain.sh)，指纹包含编译器、目标、sysroot 与路径映射的定义。隔离容器不读取通用的 `env.sh.example` 或宿主的 `env.sh`，调整其他命令的版本、下载地址和宿主编译参数不会触发 QEMU 重编。预编译库和分阶段打包同样检查该指纹。旧库无指纹或指纹不符时应重新构建。指纹用于判断源码是否一致，不能验证发布者身份或 SDK 版本。

如果全量构建在无 Docker 的容器内运行，先在外层用同一 Linux 版 SDK 执行以下命令。将生成的 `libqemu-aarch64.so` 复制或只读挂载到全量构建容器内，并用 `LINUXUSER_PREBUILT` 指向容器内该文件。无需共享 Docker socket。

```sh
export OHOS_SDK=/path/to/sdk
export LINUXUSER_OUT="$(mktemp -d)"
JOBS=12 bash native/iec/scripts/optional/build_linuxuser.sh
```

### 在 WSL 中运行扩展回归

可运行 `LINUXUSER_TEST_ALPINE=1 bash scripts/build-all-native-linux.sh --only-step linuxuser`。显式开启时即使已有完成标记也会重跑。指定 `LINUXUSER_PREBUILT` 或跳过该阶段时不能同时开启此选项。无 Docker 的内层构建请在外层完成以下测试后再传入预编译库。

改动 QEMU、进程回收、终端或文件映射时，可在同一次隔离构建中运行真实 ARM64 工具。以下命令从仓库根目录执行。SDK 路径指向包含 `native/` 的 Linux SDK 目录。

```sh
export OHOS_SDK=/path/to/sdk
export LINUXUSER_OUT="$(mktemp -d)"
LINUXUSER_TEST_ALPINE=1 JOBS=8 bash native/iec/scripts/optional/build_linuxuser.sh
```

默认构建已经覆盖静态 ELF、musl 和 glibc、线程、子进程、信号、软 PTY、链接及权限映射。额外开启的[应用测试](../tests/linux-user/alpine-tools.sh)使用单独的 Alpine 3.22.2 容器从 v3.22 的 main 和 community 获取带签名的 ARM64 软件包，禁用安装脚本。仓库修订号随时间变化，复测时保留安装日志。客户程序在已断网的 Ubuntu 构建容器中以普通用户身份运行。测试 SDK 和临时 HOME 不进入 HAP。

- [进程测试](../tests/linux-user/alpine-cancel.py)通过 IEC 启动 Linux Shell，覆盖启动时取消、就绪后强杀及 Go 冷构建期间取消。等待返回后才创建标记，检查程序有无继续写入。
- [工具测试](../tests/linux-user/alpine-tools.py)覆盖并发管道、二进制输入输出、中文路径、符号链接、压缩、SQLite WAL、回环网络、Git、Python 和 Node 子进程、本地 npm 包、Make、C/C++ 和 Go。Go 冷构建单独留出 900 秒。失败时按用例输出退出状态和错误信息，构建命令返回非零。
- 测试执行的是同一份补丁生成的 Linux 宿主版 QEMU 共享库，通过 TCI 运行 ARM64 ELF。另行交叉编译并检查 OHOS 共享库。鸿蒙应用权限、实际打包后的原生库、GUI 按键与后台调度仍需真机抽查。

### 更新打包输入

已有完整打包输入时，也可以手动更新该库并打包。

```sh
install -Dm644 "$LINUXUSER_OUT/libqemu-aarch64.so" \
  "${NATIVE_ROOT:?}/iec/platform/ohos/har/libs/arm64-v8a/libqemu-aarch64.so"
bash scripts/pack-native.sh
node scripts/runtime-manifest.mjs check
```

[打包脚本](../scripts/pack-native.sh)在覆盖 ARM64 输出前检查 ELF 架构和两个入口，`--partial` 也要求 QEMU 库有效。清单包含 `linux|libqemu-aarch64.so|iec_linux_main`。x86_64 路径不打包该库或命令。设备测试数据单独复制到工作区。

### 来源与构建约束

- 固定使用 [QEMU 11.2.0](https://download.qemu.org/qemu-11.2.0.tar.xz)，版本和 SHA-256 见 [linuxuser-source.sh](../native/iec/scripts/lib/linuxuser-source.sh)。可设 `QEMU_ARCHIVE` 使用本地同摘要源码包。构建脚本新建 Ubuntu 24.04 容器，只读挂载 SDK，校验依赖后断网编译。输出目录须为空。
- [补丁](../native/iec/scripts/optional/linuxuser/qemu.patch)和 [IEC 入口](../native/iec/scripts/optional/linuxuser/iec_linux.c)仅应用在容器内的源码副本上。目标为 `aarch64-linux-user`，必须启用 `CONFIG_TCG_INTERPRETER`。TCI 工作区设为读写，客户执行页按宿主可读页处理。构建保留 PIC 和 `IEC_PREFIX_MAP_FLAGS`。
- `libqemu-aarch64.so` 仅导出 `iec_linux_main` 和 `qemu_entry`。原有的 `native/iec/scripts/build_qemu.sh` 不提供这一对入口。Docker 同时独立编译 `libiec_server.so` 和 `libncploader.so` 供验证。HAP 通过 HAR 提供这两项，避免向 entry 重复复制。分发前核对 QEMU 及依赖声明、对应源码和构建说明。

## 3. 复测清单

1. 将 Docker 输出的 `hello`、`musl-root`、`musl-pie`、`musl-no-pie`、`musl-workers` 和 [smoke.sh](../tests/linux-user/smoke.sh) 放在同一工作目录，运行 `sh smoke.sh`。示例包只含自编译的 musl 测试库和许可证。宿主回归另有 glibc 样例。
2. 确认静态程序打印 `hello`、动态程序保留带空格参数并退出 37。无库目录时，动态程序应报 `IEC_LINUX_ROOT` 并退出 1。再测错误架构、普通文本和缺少加载器，确认后续命令仍可运行。
3. 用上文三种真机样例分别比较显式和直接执行的 stdout、stderr 与退出码。确认不再进入旧 Loader，检查主应用和下一条命令仍可用。
4. 在独立目录用相对链接测试宿主和客户双向访问，确认枚举不暴露内部标记。按上面的工具链示例从空目录安装，不手工补链接。检查退出码、错误日志、`bin/sh`、`usr/lib/bfd-plugins/liblto_plugin.so` 和审计输出。用默认 Shell 跑含 `&&` 与重定向的 Make 配方，再用 GCC 的 `-flto` 构建并运行样例。复测升级、修复及卸载，检查数据库与实际文件。
5. 同一软 PTY 下检查 `isatty`、`tcgetattr`、尺寸和 `SIGWINCH`，复测 Vim 和退出后终端恢复。按 [#66](https://github.com/snoworwind/pocket-harness-ohos/issues/66) 对比内建命令、外部命令和直接 SIGINT，核对 trap 退出码，再测连续前台任务。固定脚本与参数，分别比较四个宿主变量的影响。
6. 分开记录短命令端到端耗时和持续计算性能。将真机测试结果及尚未覆盖的范围写入[验证记录](VALIDATION.md#linux-user-device)。
