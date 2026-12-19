# 在 Pocket Harness 中运行静态 ARM64 Linux 程序：最小执行方案

状态：设计，未构建、未真机验收。首个决策点是 **Linux User + TCI 能否在普通签名、无 JIT 权限的鸿蒙应用中跑通一个静态程序**。此前 Alpine 整机模拟的成功不能代替这项验证。

## 1. 只交付一个命令

```sh
linux ./hello
linux ./busybox echo hello
```

每次显式调用启动一个独立 IEC 命令进程，解释一个可信的 AArch64 小端、静态、非 PIE Linux ELF（ET_EXEC、无 PT_INTERP）。传递参数、当前目录和标准流，返回客户程序退出码。首版只验收单进程、单线程样例，不承诺任意静态 ELF 兼容。不开启自动 ELF 分派，不改已有命令优先级。

不做虚拟机、内核、RootFS、动态链接、交互式 Linux Shell、包管理、容器、网络配置或 JIT 版。**这不是沙箱**：程序可能接触应用可访问的文件和资源。原型仅在开发构建中用于自有测试样例；不向代理默认开放，不运行下载的未知二进制。

## 2. 先验证，再接入

### A. Linux 构建机：证明后端组合成立

1. 优先复用此前移植的 QEMU 源码版本、补丁及 GLib 构建经验，记录提交号、补丁和工具链。先在 Linux 宿主机原生构建模拟器，目标是 AArch64 客户程序，不是把宿主版当鸿蒙产物。
2. 在独立构建目录查看该版本 `configure --help`，核实解释器开关。若该版本支持，执行：

```sh
"${QEMU_SRC:?}/configure" --target-list=aarch64-linux-user \
  --enable-tcg-interpreter --disable-system --disable-docs
ninja qemu-aarch64
```

3. 核对配置摘要及生成配置，确认实际选择 TCI，不允许静默回退到机器码生成。用下面的 `hello` 验证输出和返回值。如果该版本禁止 linux-user 与 TCI 组合，先记录具体限制并评估版本或补丁，不继续打包，也不改用整机模拟。

### B. 最小样例：不依赖 libc 或磁盘镜像

在 Linux 构建机的测试目录将以下内容保存为 `hello.S`。只执行 `write` 和 `exit`，用非零退出码检查 IEC 是否透传。

```asm
.text
.global _start
_start:
    mov x0, #1
    adr x1, msg
    mov x2, #6
    mov x8, #64
    svc #0
    mov x0, #37
    mov x8, #93
    svc #0
msg: .ascii "hello\n"
```

```sh
aarch64-linux-gnu-gcc -nostdlib -static -no-pie -Wl,-e,_start -o hello hello.S
readelf -h -l hello     # AArch64、little endian、EXEC、没有 INTERP
# 在上一步构建目录中运行，hello 位于当前目录
rc=0; ./qemu-aarch64 ./hello >actual || rc=$?
printf 'hello\n' | cmp - actual && test "$rc" -eq 37
```

### C. 鸿蒙原生库：先打通这一条路径

1. 新增独立实验构建脚本 `native/iec/scripts/optional/build_linuxuser.sh`。使用项目 OHOS SDK、ARM64 工具链、PIC 和 `IEC_PREFIX_MAP_FLAGS`。只编译 `aarch64-linux-user` 与必要依赖，不引入 System Mode。按实际报错核对 OHOS 的宿主识别、Linux UAPI、信号布局和线程接口，不把整个 OHOS 环境伪装成标准 Linux。
2. 从同一目标的对象文件链接 `liblinuxuser.so`，将上游程序入口改名并包装为 `int iec_linux_main(int argc, char **argv)`。只导出 IEC 入口；保留 QEMU 初始化和必要注册对象。检查动态依赖、导出符号、架构和 strip 后字节数。不要把普通 PIE 改名当共享库。
3. 入口只接受文件及后续参数，不透传 QEMU 控制选项；忽略外部 QEMU 配置环境变量。拒绝不支持的 ELF，诊断写 stderr。确保客户代码页仅作为数据读取，检查 TCI 缓冲区和客户机映射是否仍请求宿主可执行权限。若普通权限下无法运行，记录失败调用和错误码，停止，不要求额外权限。
4. 在命令子进程中运行，不能在 UI 或常驻 IEC 服务进程内调用 QEMU。审查客户 `execve/execveat`、创建子进程和线程的路径；首版不支持的操作明确返回错误，不回落到宿主直接执行 ELF。验证退出、信号和异常不会影响服务或下一次命令。
5. 参考 [pack-native.sh](../scripts/pack-native.sh) 的 `ARM64_COMMANDS` 和 ARM64 `LIBS` 分支，用同一显式实验开关同时追加 `linux|liblinuxuser.so|iec_linux_main` 和库名。默认关闭，关闭时不引入新依赖；开启但缺库应失败。沿用 `#IECSOv2`，不修改 IEC 通用路由。按项目流程重新打包、同步清单、干净构建并安装调试 HAP。

## 3. 真机验收与停止条件

仅将测试 ELF 作为数据复制到工作目录。先测 `hello`，通过后才加入自编译、静态非 PIE 的 ARM64 musl BusyBox，先核对其 ELF 头及所需 applet。

```sh
rc=0; linux ./hello >actual || rc=$?
printf 'hello\n' | cmp - actual && test "$rc" -eq 37
linux ./busybox echo 'a b' c       # a b c
printf 'pipe\n' | linux ./busybox cat   # pipe
linux ./busybox cat ./actual       # hello（当前目录文件）
linux ./busybox false              # 退出 1
linux ./actual                     # 拒绝非 ELF，stderr 非空，退出非零
linux ./hello                      # 仍输出 hello，退出 37
```

若设备没有 `cmp`，用 `python -c 'from pathlib import Path; assert Path("actual").read_bytes()==b"hello\n"'` 比对，再检查保存的 `rc`。补测缺失文件、错误架构、动态 ELF 和连续启动 30 次。失败时分开记录加载、地址映射、系统调用、信号和退出码问题，每次仅补当前样例必需的适配。

记录首跑及后续 30 次的中位数和 P95、峰值 RSS（可测时）、strip 后库大小、同配置 HAP 增量。用同一终端的原生 `cat` 与模拟 BusyBox `cat` 读取同一文件并重定向到 `/dev/null`，另测一项纯计算任务。不要把启动变快推断为计算变快。若交互延迟不可接受，先定位启动或解释执行瓶颈，不扩展到发行版。

**首版完成条件**：普通权限真机通过上述基础用例，已有命令无回归，结果记入 [VALIDATION.md](VALIDATION.md)。代码变更按仓库验证清单跑测试和发布审计；分发前另核对 QEMU 及依赖许可证、对应源码和构建说明。只有基础结果可接受，才单独评估动态 musl、路径映射和子进程支持。
