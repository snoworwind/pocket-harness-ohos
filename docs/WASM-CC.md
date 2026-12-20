# 在设备上将 C/C++ 编译为 WASI

`wasm-cc` 和 `wasm-c++` 是随 ARM64 运行时安装的离线命令。编译器和链接器本身就是 Wasm，在设备的 WAMR 解释器中运行；不启动 Node，不使用 JIT，不调用电脑上的编译器，也不生成可在鸿蒙上直接启动的 ELF。

## 终端示例

在**新建的空目录**中执行。编译和运行是两步；新程序不会继承编译器的目录授权。

```sh
wasm-cc --version
cat > hello.c <<'EOF'
#include <stdio.h>
int main(void) { puts("hello from WASI"); }
EOF
wasm-cc -std=c17 -O2 hello.c -o hello.wasm && wasm hello.wasm
# hello from WASI

cat > count.cpp <<'EOF'
#include <iostream>
#include <vector>
int main() { std::vector<int> v{1, 2, 3}; std::cout << v.size() << std::endl; }
EOF
wasm-c++ -std=c++20 count.cpp -o count.wasm && wasm count.wasm
# 3
```

在同一目录准备一个头文件和两个源文件，再分步编译并链接。

```sh
mkdir -p include src
cat > include/add.h <<'EOF'
int add(int x);
EOF
cat > src/add.c <<'EOF'
#include "add.h"
int add(int x) { return x + N; }
EOF
cat > src/main.c <<'EOF'
#include <stdio.h>
#include "add.h"
int main(void) { printf("%d\n", add(40)); return 0; }
EOF
wasm-cc -c -Iinclude -DN=2 src/add.c -o add.o
wasm-cc -Iinclude add.o src/main.c -o app.wasm
wasm app.wasm
# 42
```

- `wasm-cc` 按文件后缀选择 C（`.c`）或 C++（`.cpp`、`.cc`、`.cxx`、`.C`、`.c++`）；`wasm-c++` 将源码视为 C++，链接已有的 C++ `.o` 时也请用它。
- 默认输出 `a.wasm`，`-c` 仅编译单个源文件，默认输出当前目录的同名 `.o`。`-o` 输出文件名必须有对应后缀。正常完成后替换目标，不运行生成物。传入的 `.o` 必须是 Wasm 对象。
- 支持 `-std=`、`-O0` 至 `-O3`、`-Os`、`-Oz`、`-I`、`-D`、`-U`、`-Wall`、`-Wextra`、`-Werror`、`-pedantic`，也接受 `-lm`（数学函数已在 WASI libc 中）。这不是完整的 Clang 命令行；不透传自定义目标、插件、响应文件或任意链接器参数。
- 固定 `wasm32-wasip1`，使用 WASI libc、libc++、libc++abi 和 compiler-rt builtins。无 C++ 异常、原生线程、进程创建及动态链接支持；不能用来编译 Python/Node 原生扩展或鸿蒙应用。需要标准 WASI 命令入口 `main`。

<a id="exec-prefix"></a>

## 真机编译时的 `<exec_prefix>` 警告（已修复）

[0.2.3.0 真机报告](VALIDATION.md#v0-2-3-0)记录了 `Could not find platform dependent libraries <exec_prefix>`。这是启动编译器包装脚本的 CPython 发出的警告，不是 Clang 的编译错误。原包实测 C17 与 C++20 多文件程序均能编译、链接和运行，后者输出 `cpp 42`。

`wasm-cc` 和 `wasm-c++` 使用 `python3 -I`，不读取 `PYTHONHOME`。CPython 会沿 `lib/python3.12` 兼容链接查找 `lib-dynload` 目录以定位平台库前缀。旧打包流程清理动态扩展时连同目录一起删除。修复后保留空目录，扩展仍静态链接，不关闭 `-I`，也不重定向标准错误。使用旧构建缓存时需更新 `python-stdlib.tar` 并重新生成运行时清单和 HAP。

真机从运行时 `6d3526b466a9` 切换到 `aede25e5e44f` 后，Clang 仍为 `21.1.4-3`。版本查询、帮助、C17 与 C++20 编译及运行全程标准错误为空，程序分别输出 `C OK` 和 `C++ OK`。仅凭应用版本 `0.2.3.0` 无法区分这两个构建。

如需排查，第一条命令可额外检查 Python 布局，预期输出 `1 True True`；其余三条应正常显示版本或帮助，不再出现上述警告：

```sh
python3 -I -c 'import os, sys; print(sys.flags.isolated, sys.prefix == sys.exec_prefix, os.path.isdir(os.path.join(sys.exec_prefix, "lib/python3.12/lib-dynload")))'
wasm-cc --version
wasm-c++ --version
wasm-cc --help
```

复测时使用空目录或新输出名，用 `&&` 串联编译、验证与运行，例如 `wasm-cc hello.c -o check.wasm && wasm --validate check.wasm && wasm check.wasm`。核对程序输出，不要把上次留下的文件当作本次编译产物。若命令失败，保留退出码和完整标准错误，不要屏蔽警告。

## 资源与权限

脚本用 IEC 的 `/bin/python3` 启动，逐个源文件调用 `wasm ... llvm.wasm clang -c` 或 `clang++ -c`，最后单独调用 `wasm ... llvm.wasm wasm-ld`。WASI 不需要也没有被赋予派生子进程的能力。

每个编译进程只读映射 sysroot（`/sdk`）、**当前源文件所在目录**（`/src`）及显式 `-I` 目录（`/inc1` 等）。只读不等于保密，预处理器可以读取授权目录中的文件；不要用含密钥的目录。相邻头文件可直接包含，其他目录请用 `-I`，不能通过 `../` 访问未授权目录。链接阶段不挂载源目录。唯一可写映射 `/build` 是临时目录；`TMPDIR` 不应位于源目录或头文件目录下。输出由包装器在成功后写入指定位置。编译器不继承宿主环境，不授予网络访问。请只编译可信来源的工程。

编译器模块为 72,690,007 字节，包装器显式设置 `--max-module=80M`，不改变普通 `wasm` 的 64 MiB 默认限制和 256 MiB 线性内存上限。**线性内存不是整个进程的内存**：解释器还要装载模块和生成内部指令表示。Linux x86_64 基线解释器仅执行编译器版本查询就测得约 324 MiB 进程峰值 RSS。复杂翻译单元、模板及高优化等级可能很慢或耗尽内存；优先使用默认 `-O0` 和小型程序，不要并行启动多个编译器。

## 构建与复测

在 Linux 构建环境执行（Bash、curl、Python 3.12、zstd；运行宿主测试另需已构建的本项目 `wasm`）：

```sh
bash native/iec/scripts/optional/build_wasm_cc.sh
# 或同时对实际归档运行编译、链接、执行、错误与旧输出保护测试
bash native/iec/scripts/optional/build_wasm_cc.sh --host-test native/iec/build/wasm/host/wasm
```

输出为 `native/iec/platform/ohos/har/src/main/resources/rawfile/tools/wasm-cc.tar.zst`，约 19.3 MiB。解包到运行时根后包含 `bin/wasm-cc`、`bin/wasm-c++`、`wasm-cc/llvm.wasm` 与 `wasm-cc/sysroot/`。两个包装器为可执行脚本，IEC 解析 shebang 后转到原有 Python 启动器，无新增 `.so`。部署时须同时提供支持 `--max-module`、`--mapdir` 和 `--mapdir-ro` 的新版 `wasm`，不能只替换归档。真机复测请在应用终端执行上面的两个示例并核对结果；Linux 和 QEMU 的测试不代表鸿蒙已验收。

## 可追溯来源

采用 [YoWASP Clang 21.1.4-3](https://registry.npmjs.org/@yowasp/clang/21.1.4-3) 的 [npm 发布归档](https://registry.npmjs.org/@yowasp/clang/-/clang-21.1.4-3.tgz)，SHA-256 `9c082ea5cac9489966adbe381529bf13bde18646126e98b8b089d83f57fe5e27`。其 [构建脚本](https://github.com/YoWASP/clang/blob/6fefe88ec369f5bc5e2aa12760faa7b2cb47551d/build.sh) 使用 WASI SDK 27，仅启用 LLVM WebAssembly 后端，源码指向 [LLVM](https://github.com/YoWASP/llvm-project/tree/c37f6c36d202f1454181a98a68fda9fb44b45671) 与 [wasi-libc](https://github.com/WebAssembly/wasi-libc/tree/93bd1f6048b163ca9b12336a4758a6f5c11c908c)。

打包只提取 WASI 核心模块、头文件和上述目标库，不执行 npm 脚本、不分发 JS 包装层。将上游 CI 构建路径等长映射到 `/build/`，保留二进制偏移；归档文件的 UID、GID、时间戳均为零。许可和修改说明见 [wasm-cc.txt](../LICENSES/wasm-cc.txt)、[Apache-2.0-LLVM.txt](../LICENSES/Apache-2.0-LLVM.txt) 和 [CC0-1.0.txt](../LICENSES/CC0-1.0.txt)。
