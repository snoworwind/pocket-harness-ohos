# 离线编译 C / C++ 到 WASI Preview 1

使用内置 `wasm-cc`、`wasm-c++`，不用下载 SDK。编译器本身在解释器中运行，只生成 `wasm32-wasip1`，不能生成鸿蒙 ELF、Python 或 Node 原生扩展。只处理可信工程，选无密钥的目录：编译器可读当前源文件所在目录及每个 `-I` 目录。临时目录不要放在这些目录内。输出成功后会替换同名文件。

## 从零验证多文件 C++20

在空目录执行。先编译一个翻译单元，再把对象与主程序链接；只有最后一步运行程序。

```sh
cat > sum.cpp <<'CPP'
#include <numeric>
#include <vector>
int sum() {
    std::vector<int> xs{10, 12, 20};
    return std::accumulate(xs.begin(), xs.end(), 0);
}
CPP
cat > main.cpp <<'CPP'
#include <iostream>
int sum();
int main() { std::cout << sum() << '\n'; }
CPP
wasm-c++ -std=c++20 -c sum.cpp -o sum.o &&
wasm-c++ -std=c++20 main.cpp sum.o -o app.wasm &&
wasm --timeout=10s app.wasm
```

预期 `42`。编译失败不要运行上次遗留的输出。若为已有 C 项目，例如有 `include/` 和 `src/`：

```sh
wasm-cc -std=c17 -Iinclude -DN=2 -Wall -c src/add.c -o add.o &&
wasm-cc -std=c17 -Iinclude src/main.c add.o -o calc.wasm &&
wasm --timeout=10s calc.wasm
```

- `-c` 每次一个源文件，输出 `.o`；不加时链接含 `main` 的程序，输出 `.wasm`，默认 `a.wasm`。输入 `.o` 必须是 Wasm 对象。`wasm-cc` 按后缀分语言；仅链接 C++ 对象时用 `wasm-c++`。混编 C 与 C++ 时单独编译 C，并注意 `extern "C"`。
- 支持 `-std=`、`-I`、`-D`、`-U`、`-Wall`、`-Wextra`、`-Werror`、`-pedantic`、`-lm`、`-O0` 至 `-O3`、`-Os`、`-Oz`。不透传任意 Clang/链接器参数。无 C++ 异常、进程创建或动态链接。
- 缺头文件时检查 `-I` 与文件名大小写。不要把整个用户目录映射进去。编译慢或内存不足时用默认 `-O0`，拆小文件、串行执行，给外层 Shell 留足时间。编译权限不会传给生成物。
