# 第三方软件声明

本应用 **pocket-harness-ohos（Pocket Harness，HarmonyOS 原生版）** 是第三方（非官方）项目，与 DeepSeek 没有隶属、
赞助或背书关系。"DeepSeek"、"DeepSeek Harness" 名称及鲸鱼标识归 DeepSeek 所有，本项目仅在
描述所兼容的上游软件时使用它们。

本文件汇总随应用分发的第三方组件及其许可证。许可证全文见 `LICENSES/` 目录，同一份文件也随
HAP 分发（应用内路径 `resources/rawfile/notices/`，首次启动后解出到应用沙箱的 `files/notices/`）。

## 组件清单

| 组件 | 版本 / 来源 | 许可证 | 提示文本 |
| --- | --- | --- | --- |
| DeepSeek Harness（`@deepseek-ai/dsh` 及官方包） | 0.3.0-rc.2，npm 官方发布物 | MIT | `LICENSES/DSH-MIT.txt`。各依赖的许可信息见其 `package.json`、随包许可文件及汇总声明，部分包没有独立的根目录许可文件 |
| 本工程原创代码（ArkTS 壳、IEC 适配、终端插件、浏览器插件、鸿蒙适配插件） | 本仓库 | MIT | `LICENSE` |
| `@local/dsh-harmony-terminal`（原生终端 tab） | `plugins/dsh-harmony-terminal` | MIT | `LICENSE` |
| `@local/dsh-harmony-browser-v7`（Agent 浏览器插件与中继） | `plugins/dsh-harmony-browser` | MIT | `LICENSE` |
| `@deepseek-ai/dsh-harmony-compat`（鸿蒙适配：后台保活、系统栏、返回手势、引用浮层） | `plugins/harmony-compat` | MIT | `LICENSE` |
| GNU Bash | 5.3，<https://ftp.gnu.org/gnu/bash/bash-5.3.tar.gz>，含下述两项补丁 | GPL-3.0 | `LICENSES/GPL-3.0.txt` |
| GNU Git（`libgit.so`、`libgit-remote-http.so`） | 2.56.1，<https://github.com/git/git>，未打补丁 | GPL-2.0 | `LICENSES/GPL-2.0.txt` |
| OpenSSL（静态链接进 `libpython.so`、`libsftpcmd.so` 与 `libopensslcmd.so`；不再链接进 Git） | 3.5.10，<https://github.com/openssl/openssl> | Apache-2.0 | `LICENSES/Apache-2.0-OpenSSL.txt` |
| GnuTLS（静态链接进 `libgit-remote-http.so` 与 `libcurlcmd.so`，含 Nettle 3.10.2、GMP 6.3.0、libtasn1 4.21.0 和 leancrypto 1.9.1） | 3.8.14，<https://www.gnupg.org/ftp/gcrypt/gnutls/v3.8/gnutls-3.8.14.tar.xz> | GnuTLS/libtasn1 为 LGPL-2.1-or-later；Nettle/GMP 选用 GPL-2.0-or-later；leancrypto 项目整体为 GPL-2.0 OR BSD-3-Clause，逐文件条款见聚合许可证 | [gnutls.txt](LICENSES/gnutls.txt)、[LGPL-2.1.txt](LICENSES/LGPL-2.1.txt)、[leancrypto.txt](LICENSES/leancrypto.txt)、[leancrypto-BSD.txt](LICENSES/leancrypto-BSD.txt)、[leancrypto-GPL-2.0.txt](LICENSES/leancrypto-GPL-2.0.txt) |
| GnuTLS 内嵌的 unistring/gnulib 辅助代码（启用 `--with-included-unistring` 时静态编入） | 随 GnuTLS 3.8.14 源码分发，逐文件头部标注 | LGPL-3.0-or-later OR GPL-2.0-or-later | [LGPL-3.0.txt](LICENSES/LGPL-3.0.txt)、[GPL-2.0.txt](LICENSES/GPL-2.0.txt) |
| mbedTLS（可选回退 TLS 后端，默认构建不链接） | 3.6.6 LTS，<https://github.com/Mbed-TLS/mbedtls> | Apache-2.0 OR GPL-2.0-or-later | `LICENSES/mbedtls.txt` |
| libcurl（静态链接进 `libgit-remote-http.so`） | 8.24.0，<https://curl.se/download/curl-8.24.0.tar.gz> | curl | `LICENSES/curl.txt` |
| PCRE2（静态链接进 `libgit.so`） | 10.49，<https://github.com/PCRE2Project/pcre2> | BSD-3-Clause | `LICENSES/pcre2.txt` |
| zlib（静态链接进两个 git 库） | 1.4，<https://zlib.net> | zlib | `LICENSES/zlib.txt` |
| Node.js | v26.15.0，<https://nodejs.org>（源码包） | MIT | `LICENSES/Node-MIT.txt` |
| npm | 11.21.3（Node.js 源码树 `deps/npm`） | Artistic-2.0 | `LICENSES/Artistic-2.0.txt` |
| pnpm（DSH 插件管理器使用） | 10.34.9，npm 发布包 `pnpm@10.34.9` | MIT | 引擎归档内 `node_modules/pnpm/LICENSE` |
| toybox | 0.8.14 | 0BSD | `LICENSES/toybox.txt` |
| libarchive（bsdtar / bsdcpio / unzip / zipcmd） | 3.8.11 | BSD-2-Clause | `LICENSES/libarchive.txt` |
| bzip2 / libbz2（静态链接进 libarchive 前端与 CPython） | 1.0.8，<https://sourceware.org/pub/bzip2/> | bzip2-1.0.8（BSD 风格） | `LICENSES/bzip2.txt` |
| ripgrep | 14.1.1 | Unlicense OR MIT | `LICENSES/ripgrep-UNLICENSE.txt`、`LICENSES/ripgrep-MIT.txt` |
| CPython | 3.12.16，<https://www.python.org> | PSF-2.0 | `LICENSES/Python-PSF.txt` |
| libffi（静态链接进 `libpython.so`） | commit `de7afe7aa9e8ab7ac36429428a7222caae1e7988`，<https://github.com/libffi/libffi> | MIT | 见上游源码树 `LICENSE` |
| pip / setuptools / wheel | 26.3.1 / 84.2.1 / 0.48.0，随 Python 标准库分发 | MIT | `LICENSES/pip.txt`、`LICENSES/setuptools.txt`、`LICENSES/wheel.txt` |
| libxml2（静态链接进 `libpython.so`） | 2.15.4，<https://download.gnome.org/sources/libxml2/2.15/libxml2-2.15.4.tar.xz> | MIT | `LICENSES/libxml2.txt` |
| libxslt / libexslt（静态链接进 `libpython.so`） | 1.1.45，<https://download.gnome.org/sources/libxslt/1.1/libxslt-1.1.45.tar.xz> | MIT | `LICENSES/libxslt.txt` |
| lxml（C 扩展静态编入 `libpython.so`，纯 Python 部分随标准库分发） | 6.2.1，<https://pypi.org/project/lxml/> | BSD-3-Clause | `LICENSES/lxml.txt` |
| python-docx（随 Python 标准库分发） | 1.2.0，<https://pypi.org/project/python-docx/> | MIT | `LICENSES/python-docx.txt` |
| typing_extensions（随 Python 标准库分发） | 4.16.0，<https://pypi.org/project/typing-extensions/> | PSF-2.0 | `LICENSES/typing_extensions.txt` |
| FreeType（静态链接进 `libpython.so`） | 2.14.3，<https://freetype.org> | FTL / GPL-2.0+ | `LICENSES/freetype.txt` |
| Pillow（C 扩展静态编入 `libpython.so`，纯 Python 部分随标准库分发；链入 `libjpeg-turbo`/`libwebp`/`FreeType`/`zlib`） | 13.0.0，<https://pypi.org/project/pillow/> | MIT-CMU | `LICENSES/pillow.txt` |
| openpyxl（随 Python 标准库分发） | 3.1.5，<https://pypi.org/project/openpyxl/> | MIT | `LICENSES/openpyxl.txt` |
| et_xmlfile（随 Python 标准库分发） | 2.0.0，<https://pypi.org/project/et-xmlfile/> | MIT | `LICENSES/et_xmlfile.txt` |
| XlsxWriter（随 Python 标准库分发） | 3.3.5，<https://pypi.org/project/XlsxWriter/> | BSD-2-Clause | `LICENSES/xlsxwriter.txt` |
| python-pptx（随 Python 标准库分发） | 1.0.2，<https://pypi.org/project/python-pptx/> | MIT | `LICENSES/python-pptx.txt` |
| pypdf（随 Python 标准库分发） | 7.3.1，<https://pypi.org/project/pypdf/> | BSD-3-Clause | `LICENSES/pypdf.txt` |
| regex（静态编入 `libpython.so`） | 2026.12.19，<https://pypi.org/project/regex/2026.12.19/> | Apache-2.0 AND CNRI-Python | `LICENSES/regex.txt` |
| pyahocorasick（静态编入 `libpython.so`） | 2.3.1，<https://pypi.org/project/pyahocorasick/2.3.1/> | BSD-3-Clause / Public Domain | `LICENSES/pyahocorasick.txt` |
| msgspec（静态编入 `libpython.so`） | 0.23.0，<https://pypi.org/project/msgspec/0.23.0/> | BSD-3-Clause / MIT / Apache-2.0 | `LICENSES/msgspec.txt` |
| xxhash（静态编入 `libpython.so`） | 4.1.0，<https://pypi.org/project/xxhash/4.1.0/> | BSD-2-Clause | `LICENSES/xxhash.txt` |
| brotli（静态编入 `libpython.so`） | 1.2.1，<https://pypi.org/project/brotli/1.2.1/> | MIT | `LICENSES/brotli.txt` |
| lz4（静态编入 `libpython.so`） | 4.4.5，<https://pypi.org/project/lz4/4.4.5/> | BSD-3-Clause / BSD-2-Clause | `LICENSES/lz4.txt` |
| Python 扩展所用的 Rust 依赖与 C++ 头文件 | 各上游 Cargo.lock、pybind11 2.13.6、cppy 1.3.1 | 各组件许可见原文 | `LICENSES/python-extension-deps.txt` |
| cffi | 2.1.1，<https://pypi.org/pypi/cffi/2.1.1/json> | MIT-0 | `LICENSES/python-extensions.txt` |
| jiter | 0.21.0，<https://pypi.org/pypi/jiter/0.21.0/json> | MIT | `LICENSES/python-extensions.txt` |
| pydantic-core | 2.50.5，<https://pypi.org/pypi/pydantic-core/2.50.5/json> | MIT | `LICENSES/python-extensions.txt` |
| cryptography | 51.0.1，<https://pypi.org/pypi/cryptography/51.0.1/json> | Apache-2.0 OR BSD-3-Clause | `LICENSES/python-extensions.txt` |
| ormsgpack | 1.13.1，<https://pypi.org/pypi/ormsgpack/1.13.1/json> | Apache-2.0 OR MIT | `LICENSES/python-extensions.txt` |
| msgpack | 1.2.4，<https://pypi.org/pypi/msgpack/1.2.4/json> | Apache-2.0 | `LICENSES/python-extensions.txt` |
| tiktoken | 0.14.0，<https://pypi.org/pypi/tiktoken/0.14.0/json> | MIT | `LICENSES/python-extensions.txt` |
| psutil | 7.2.2，<https://pypi.org/pypi/psutil/7.2.2/json> | BSD-3-Clause | `LICENSES/python-extensions.txt` |
| greenlet | 3.5.6，<https://pypi.org/pypi/greenlet/3.5.6/json> | MIT AND PSF-2.0 | `LICENSES/python-extensions.txt` |
| zstandard | 0.26.0，<https://pypi.org/pypi/zstandard/0.26.0/json> | BSD-3-Clause | `LICENSES/python-extensions.txt` |
| rapidfuzz | 4.0.1，<https://pypi.org/pypi/rapidfuzz/4.0.1/json> | MIT | `LICENSES/python-extensions.txt` |
| pyyaml | 6.0.5，<https://pypi.org/pypi/pyyaml/6.0.5/json> | MIT | `LICENSES/python-extensions.txt` |
| numpy | 2.2.6，<https://pypi.org/pypi/numpy/2.2.6/json> | BSD-3-Clause / 内含组件详见原文 | `LICENSES/python-extensions.txt` |
| matplotlib | 3.9.4，<https://pypi.org/pypi/matplotlib/3.9.4/json> | Matplotlib License / PSF / 字体等详见原文 | `LICENSES/python-extensions.txt` |
| kiwisolver | 1.5.1，<https://pypi.org/pypi/kiwisolver/1.5.1/json> | BSD-3-Clause | `LICENSES/python-extensions.txt` |
| contourpy | 1.3.2，<https://pypi.org/pypi/contourpy/1.3.2/json> | BSD-3-Clause | `LICENSES/python-extensions.txt` |
| pycparser | 3.12，<https://pypi.org/pypi/pycparser/3.12/json> | BSD-3-Clause | `LICENSES/python-extensions.txt` |
| cycler | 0.12.1，<https://pypi.org/pypi/cycler/0.12.1/json> | BSD-3-Clause | `LICENSES/python-extensions.txt` |
| fonttools | 4.69.1，<https://pypi.org/pypi/fonttools/4.69.1/json> | MIT | `LICENSES/python-extensions.txt` |
| packaging | 26.4，<https://pypi.org/pypi/packaging/26.4/json> | Apache-2.0 OR BSD-2-Clause | `LICENSES/python-extensions.txt` |
| pyparsing | 3.3.4，<https://pypi.org/pypi/pyparsing/3.3.4/json> | MIT | `LICENSES/python-extensions.txt` |
| python-dateutil | 4.0.0，<https://pypi.org/pypi/python-dateutil/4.0.0/json> | BSD-3-Clause | `LICENSES/python-extensions.txt` |
| tzdata | 2026.6，<https://pypi.org/pypi/tzdata/2026.6/json> | Apache-2.0 | `LICENSES/python-extensions.txt` |
| requests | 2.34.2，<https://pypi.org/pypi/requests/2.34.2/json> | Apache-2.0 | `LICENSES/python-extensions.txt` |
| urllib3 | 2.8.1，<https://pypi.org/pypi/urllib3/2.8.1/json> | MIT | `LICENSES/python-extensions.txt` |
| charset-normalizer | 3.5.3，<https://pypi.org/pypi/charset-normalizer/3.5.3/json> | MIT | `LICENSES/python-extensions.txt` |
| idna | 3.22，<https://pypi.org/pypi/idna/3.22/json> | BSD-3-Clause | `LICENSES/python-extensions.txt` |
| certifi | 2026.11.20，<https://pypi.org/pypi/certifi/2026.11.20/json> | MPL-2.0 | `LICENSES/python-extensions.txt` |
| aiohttp | 3.14.5，<https://pypi.org/pypi/aiohttp/3.14.5/json> | Apache-2.0 AND MIT | `LICENSES/python-extensions.txt` |
| multidict | 7.3.0，<https://pypi.org/pypi/multidict/7.3.0/json> | Apache-2.0 | `LICENSES/python-extensions.txt` |
| frozenlist | 1.8.0，<https://pypi.org/pypi/frozenlist/1.8.0/json> | Apache-2.0 | `LICENSES/python-extensions.txt` |
| yarl | 1.25.1，<https://pypi.org/pypi/yarl/1.25.1/json> | Apache-2.0 | `LICENSES/python-extensions.txt` |
| propcache | 0.5.4，<https://pypi.org/pypi/propcache/0.5.4/json> | Apache-2.0 | `LICENSES/python-extensions.txt` |
| httptools | 0.9.0，<https://pypi.org/pypi/httptools/0.9.0/json> | MIT / 内含组件详见原文 | `LICENSES/python-extensions.txt` |
| websockets | 17.4，<https://pypi.org/pypi/websockets/17.4/json> | BSD-3-Clause | `LICENSES/python-extensions.txt` |
| markupsafe | 3.0.4，<https://pypi.org/pypi/markupsafe/3.0.4/json> | BSD-3-Clause | `LICENSES/python-extensions.txt` |
| wrapt | 2.5.2，<https://pypi.org/pypi/wrapt/2.5.2/json> | BSD-2-Clause | `LICENSES/python-extensions.txt` |
| pynacl | 1.6.2，<https://pypi.org/pypi/pynacl/1.6.2/json> | Apache-2.0 / 内含组件详见原文 | `LICENSES/python-extensions.txt` |
| bcrypt | 5.1.0，<https://pypi.org/pypi/bcrypt/5.1.0/json> | Apache-2.0 | `LICENSES/python-extensions.txt` |
| watchfiles | 1.3.0，<https://pypi.org/pypi/watchfiles/1.3.0/json> | MIT | `LICENSES/python-extensions.txt` |
| pandas | 3.1.2，<https://pypi.org/pypi/pandas/3.1.2/json> | BSD-3-Clause / 内含组件详见原文 | `LICENSES/python-extensions.txt` |
| aiohappyeyeballs | 2.7.1，<https://pypi.org/pypi/aiohappyeyeballs/2.7.1/json> | PSF-2.0 | `LICENSES/python-extensions.txt` |
| aiosignal | 1.4.0，<https://pypi.org/pypi/aiosignal/1.4.0/json> | Apache-2.0 | `LICENSES/python-extensions.txt` |
| attrs | 26.1.0，<https://pypi.org/pypi/attrs/26.1.0/json> | MIT | `LICENSES/python-extensions.txt` |
| anyio | 4.16.0，<https://pypi.org/pypi/anyio/4.16.0/json> | MIT | `LICENSES/python-extensions.txt` |
| libyaml | 0.2.5，<https://pyyaml.org/download/libyaml/yaml-0.2.5.tar.gz> | MIT | `LICENSES/python-extensions.txt` |
| qhull | 8.0.2，<https://codeload.github.com/qhull/qhull/tar.gz/refs/tags/v8.0.2> | Qhull | `LICENSES/python-extensions.txt` |
| curl（命令行，`libcurlcmd.so`） | 8.24.0，同 libcurl | curl | `LICENSES/curl.txt` |
| OpenSSL（命令行，`libopensslcmd.so`） | 3.5.10 | Apache-2.0 | `LICENSES/Apache-2.0-OpenSSL.txt` |
| jq / oniguruma | jq 1.8.2 / oniguruma 6.9.9 | MIT / BSD-2-Clause | `LICENSES/jq.txt`、`LICENSES/oniguruma.txt` |
| QEMU Linux User（ARM64 `libqemu-aarch64.so`，含本项目 IEC 和 TCI 适配） | [11.2.0](https://download.qemu.org/qemu-11.2.0.tar.xz) · [补丁与入口](native/iec/scripts/optional/linuxuser/) · [构建说明](docs/LINUX-USER-MVP.md#build-linuxuser) | 模拟器整体按 GPL-2.0 发布，文件级声明见上游 `LICENSE` 和源文件 | `LICENSES/GPL-2.0.txt`、`LICENSES/qemu.txt` |
| QEMU 构建依赖 | GLib 2.80.5、libffi 3.4.6、PCRE2 10.44、proxy-libintl 0.4，见[源码与摘要](native/iec/scripts/optional/linuxuser/sources.sh) | 上游分别提供 LGPL 2.1、MIT、BSD、GNU Library GPL 2.0 许可文本，具体条款见各源文件 | `LICENSES/LGPL-2.1.txt`、`LICENSES/qemu.txt` |
| WebAssembly Micro Runtime（WAMR，ARM64 下分别编入 `wasm` 与 Python 共用的 `libwasmcmd.so` 和 Node 兼容层 `harmony_wasm.node`，仅前者含 `libc-wasi`） | 2.4.6，<https://github.com/wasm-micro-runtime/wasm-micro-runtime/releases/tag/WAMR-2.4.6>，含本项目补丁 | Apache-2.0 WITH LLVM-exception；内嵌代码另含 Apache-2.0、BSD-2-Clause、CC0-1.0 | `LICENSES/wamr.txt`、`LICENSES/Apache-2.0-LLVM.txt`、`LICENSES/CC0-1.0.txt` |
| SIMDe（`libwasmcmd.so` 的定宽 SIMD 实现） | 0.8.2，<https://github.com/simd-everywhere/simde/tree/v0.8.2> | MIT；部分辅助头文件为 CC0-1.0 | `LICENSES/simde.txt`、`LICENSES/CC0-1.0.txt` |
| WebAssembly Binary Toolkit（WABT，`libwasmtools.so` 的汇编、反汇编、验证与段处理工具） | 1.0.42，<https://github.com/WebAssembly/wabt/tree/ff0ef7e0009402740c805a9744c09b05be063e48> | Apache-2.0 | `LICENSES/wabt.txt` |
| Binaryen（`libwasmtools.so` 内的裁剪版 `wasm-opt`，含 FP16） | version_134.a，<https://github.com/WebAssembly/binaryen/tree/96cb28d3fa8d8a3cb2165579b1543f8f19eeea5f> | Apache-2.0；FP16 为 MIT | `LICENSES/binaryen.txt`、`LICENSES/binaryen-FP16.txt` |
| YoWASP Clang（`wasm-cc` / `wasm-c++` 的 LLVM、Clang、LLD 和 Wasm 目标库，含 wasi-libc、libc++、libc++abi、compiler-rt） | [`@yowasp/clang` 21.1.4-3](https://registry.npmjs.org/@yowasp/clang/21.1.4-3)，选取 Wasm 模块及 sysroot，重映射构建路径 | Apache-2.0、Apache-2.0 WITH LLVM-exception；各子组件另含 MIT、BSD、CC0-1.0 等 | `LICENSES/wasm-cc.txt`、`LICENSES/Apache-2.0-LLVM.txt`、`LICENSES/CC0-1.0.txt` |
| `@pavelsavara/jsco`（`wasm-component` 的组件解析器，移除上游 CLI、外部读取和动态宿主加载，修正实例化钩子） | [0.2.0-preview.0](https://registry.npmjs.org/@pavelsavara/jsco/0.2.0-preview.0) | Apache-2.0 WITH LLVM-exception；内嵌依赖另见上游声明 | 随 `wasm-bridge.tar.zst` 分发，见运行时 `harmony/component/LICENSE`、`harmony/component/THIRD-PARTY-NOTICES.TXT` |
| GNU bc | 1.07.1，<https://ftp.gnu.org/gnu/bc/> | GPL-3.0 | `LICENSES/GPL-3.0.txt` |
| GNU grep（`grep`/`egrep`/`fgrep`，`libgrepcmd.so`，静态链 PCRE2） | 3.12，<https://ftp.gnu.org/gnu/grep/grep-3.12.tar.xz>，未打补丁 | GPL-3.0 | `LICENSES/GPL-3.0.txt`、`LICENSES/pcre2.txt` |
| Dropbear SSH（`ssh`/`scp`/`ssh-keygen` 等） | 源码，<https://github.com/mkj/dropbear> | MIT；libtomcrypt/libtommath 为 public domain | `LICENSES/dropbear.txt`、`LICENSES/libtomcrypt.txt`、`LICENSES/libtommath.txt` |
| OpenSSH sftp | 10.6p2，<https://www.openssh.com> | BSD-style | `LICENSES/openssh.txt` |
| less | 668，<https://www.greenwoodsoftware.com/less/> | Less License（BSD 风格） | `LICENSES/less.txt` |
| GNU Readline / ncurses | 8.2 / 6.4 | GPL-3.0 / MIT-style | `LICENSES/GPL-3.0.txt`、`LICENSES/ncurses.txt` |
| Vim | 9.2.1547，tiny/small 构建 | Vim License | `LICENSES/vim.txt` |
| tree | 2.2.1，<https://github.com/Old-Man-Programmer/tree> | GPL-2.0 | `LICENSES/tree.txt` |
| SQLite | 3.55.0 amalgamation | Public domain | `LICENSES/sqlite.txt` |
| rsync / popt | 3.5.2 / bundled popt | GPL-3.0 / MIT | `LICENSES/rsync.txt`、`LICENSES/popt.txt` |
| XZ Utils / liblzma | 5.8.5 | 0BSD | `LICENSES/xz.txt` |
| zstd | 1.5.7，<https://github.com/facebook/zstd> | BSD-3-Clause | `LICENSES/zstd.txt` |
| bzip2 命令行（bzip2 / bunzip2 / bzcat） | 1.0.8，<https://sourceware.org/pub/bzip2/> | bzip2-1.0.8 | `LICENSES/bzip2.txt` |
| shfmt | 3.10.0，<https://github.com/mvdan/sh/tree/v3.10.0> | BSD-3-Clause | `LICENSES/shfmt.txt` |
| yq | 4.44.6，<https://github.com/mikefarah/yq/tree/v4.44.6> | MIT | `LICENSES/yq.txt` |
| bat | 0.25.0，<https://github.com/sharkdp/bat/tree/v0.25.0> | MIT OR Apache-2.0 | `LICENSES/bat-MIT.txt`、`LICENSES/bat-Apache-2.0.txt` |
| GitHub CLI（`gh`） | 源码，<https://github.com/cli/cli> | MIT | `LICENSES/gh.txt` |
| Git LFS | 源码，<https://github.com/git-lfs/git-lfs> | MIT | `LICENSES/git-lfs.txt` |
| Go runtime（gh/git-lfs 静态链接） | 随 Go 工具链 | BSD-3-Clause | `LICENSES/Go-BSD.txt` |
| diff / nc / hexdump 命令 | 本仓库 `native/iec/scripts` | MIT | `LICENSE` |
| libghostty-vt（静态链接进 `libdsh_terminal.so`） | 1.1.0，<https://lib.ghostty.org/vt/>（源码包 SHA-256 `e6bc7f1299b57c74c61fbf8d8a05cc102974d0a848731dae568bb7a362eee570`） | MIT | `LICENSES/libghostty-vt.txt` |
| libghostty-vt 随源码/依赖包的第三方代码（Highway 1.2.0、simdutf 9.0.0、uucode 0.2.0、Wuffs 0.4.0-alpha.10、translate_c 2.0.0） | 随 libghostty-vt 1.1.0 发布包；Highway 为 Apache-2.0 OR BSD-3-Clause，simdutf/Wuffs 为 Apache-2.0 OR MIT，uucode 为 MIT AND Unicode-3.0，translate_c 为 MIT（仅构建期使用） | 见左（部分依赖可按构建选项裁剪） | 上游 `deps/libghostty-vt-third-party.json` 及依赖包内 `LICENSE` |
| libc++（`libc++_shared.so`） | DevEco Studio SDK 自带 | Apache-2.0 WITH LLVM-exception | `LICENSES/Apache-2.0-LLVM.txt` |
| LibreOffice（headless 运行时，`libsofficeapp.so` 等） | 27.2.0.0.alpha0+（core `4f8889f928840ed79f608083640e178becc96292`） | MPL-2.0 | `LICENSES/MPL-2.0.txt`；运行时内另带 LibreOffice 自带的 `LICENSE`/`NOTICE` |
| IEC / Bettersh | 本仓库 `native/iec` | MIT | `native/iec/LICENSE`、`native/BETTERSH-LICENSE` |
| Guncat | 本仓库 `native/iec`（参考衍生部分） | Apache-2.0 | `native/GUNCAT-LICENSE` |
| node-pty（`pty.node`） | 1.2.0-beta.15 源码 | MIT | 见上游 `LICENSE` |
| `@deepseek-ai/node-addon-system`（`system.node`） | 官方源码 | BSD-3-Clause | 见上游 `LICENSE` |
| `@deepseek-ai/dsh-node-addon-require-builtin` | 官方源码 | MIT | 见上游 `LICENSE` |
| `@pocket-harness/harmony-image`（`harmony_image.node`） | 本仓库 `native/image-addon/`（静态链入下列图像库与 `zlib 1.4`） | MIT | `LICENSE` |
| `libjpeg-turbo`（静态链入 `harmony_image.node`） | 3.2.1，<https://github.com/libjpeg-turbo/libjpeg-turbo> | IJG / BSD-3-Clause / Zlib | `LICENSES/libjpeg-turbo.txt` |
| `libpng`（静态链入 `harmony_image.node`） | 1.6.59，<https://downloads.sourceforge.net/project/libpng/libpng16/1.6.59/> | libpng-2.0 | `LICENSES/libpng.txt` |
| `libwebp`（静态链入 `harmony_image.node`） | 1.6.0，<https://storage.googleapis.com/downloads.webmproject.org/releases/webp/libwebp-1.6.0.tar.gz> | BSD-3-Clause | `LICENSES/libwebp.txt` |
| `stb`（`stb_image.h` / `stb_image_resize2.h`，编入 `harmony_image.node`） | commit `6b5799bae8a1fe3792691ef4b72ae26434c3e799`，<https://github.com/nothings/stb> | MIT OR Unlicense | `LICENSES/stb.txt` |
| `@vscode/ripgrep` 兼容包 | 本工程重写 | MIT | `LICENSE` |
| Mozilla CA 根证书集（`cacert.pem`） | Mozilla，纯数据 | MPL-2.0（数据本身为公开证书） | <https://www.mozilla.org/MPL/2.0/> |
| Carlito / Caladea / Liberation Fonts（Office 度量兼容字体） | LibreOffice 外部字体包（`fetch-fonts.sh` SHA-256 校验） | SIL OFL 1.1 | 随引擎归档附带对应 `LICENSE`/`COPYING`/`OFL` |
| OpenSymbol（`opens___.ttf`） | LibreOffice Core `extras/source/truetype/symbol/` | MPL-2.0 | `LICENSES/MPL-2.0.txt` |
| Microsoft Playwright（浏览器插件适配片段：`observe.js` Shadow DOM 穿透命中检测、`inert`/`fieldset` 禁用继承、安全无障碍名称与 `activeElement` 穿透） | <https://github.com/microsoft/playwright> | Apache-2.0 | `LICENSES/playwright-Apache-2.0.txt` |
| Vercel Labs agent-browser（浏览器插件适配片段：`observe.js` 关联 `<label>` 点击命中关系与滚入视口后遮挡判定） | <https://github.com/vercel-labs/agent-browser> | Apache-2.0 | `LICENSES/agent-browser-Apache-2.0.txt` |
| Browser-Use（浏览器插件适配片段：`observe.js` `dom_idle` 动画样式节流与无变化属性写入过滤） | <https://github.com/browser-use/browser-use> | MIT | `LICENSES/browser-use-MIT.txt` |
| 可选附加 CA（`extra-ca.pem`） | 用户自行提供（不随仓库分发） | 由提供者负责 | 用于会拦截 HTTPS 的开发环境 |

## GNU Bash 的对应源码

分发的 `libbash.so` 由 GNU Bash 5.3 源码叠加仓库内补丁交叉编译得到：

- `native/patches/bash-5.3-fifo-enoent.patch`：未打开读取端而被回收的 FIFO 进程替换静默退出；
- `native/patches/bash-5.3-tty-read.patch`：避免 `read` 在虚拟终端预读下一行命令；

- 源码包：<https://ftp.gnu.org/gnu/bash/bash-5.3.tar.gz>，构建脚本会记录其 SHA-256；
- 编译参数与工具链见本仓库 `native/build-bash.sh`；
- 与该二进制一起链接的 IEC shim 源码在本仓库 `native/iec`（MIT）；
- 如果上述地址不可用，可通过本仓库的 Issue 向维护者索取对应源码。

GPL-3.0 全文见 `LICENSES/GPL-3.0.txt`。

## GNU grep 的对应源码

分发的 `libgrepcmd.so` 由 GNU grep 3.12 的**原样源码**交叉编译得到，没有修改上游源码：

- 源码包：<https://ftp.gnu.org/gnu/grep/grep-3.12.tar.xz>，SHA-256 `2649b27c0e90e632eadcd757be06c6e9a4f48d941de51e7c0f83ff76408a07b9`；
- 编译脚本与入口封装见本仓库 `native/iec/scripts/optional/build_grep.sh` 与 `native/iec/scripts/optional/grep_entry.c`；
- 同时静态链接的依赖源码：PCRE2（许可证原文见 `LICENSES/pcre2.txt`）；
- 与该二进制一起链接的 IEC shim 源码在本仓库 `native/iec`（MIT）；
- 如果上述地址不可用，可通过本仓库的 Issue 向维护者索取对应源码。

GPL-3.0 全文见 `LICENSES/GPL-3.0.txt`。

## GNU Git 的对应源码

分发的 `libgit.so` 与 `libgit-remote-http.so` 由 GNU Git 2.56.1 的**原样源码**交叉编译得到，
没有修改上游源码：

- 源码包：<https://github.com/git/git/archive/refs/tags/v2.56.1.tar.gz>；
- 编译脚本：`native/iec/scripts/optional/build_git.sh`（把 Git 编成导出 `iec_git_main` 的共享库，`libgit.so` 启用 `NO_OPENSSL=YesPlease`，`libgit-remote-http.so` 默认采用 `GIT_TLS_BACKEND=gnutls`，完全不链接 OpenSSL）；
- 同时静态链接的依赖源码：PCRE2 10.49、zlib 1.4（`libgit.so`）以及 libcurl 8.24.0 与 GnuTLS 3.8.14（含 Nettle 3.10.2、GMP 6.3.0、libtasn1 4.21.0 和 leancrypto 1.9.1，支持后量子混合 TLS 1.3，`libgit-remote-http.so`），
  下载地址见上表；许可证原文在 `LICENSES/`；
- 与该二进制一起链接的 IEC shim 源码在本仓库 `native/iec`（MIT）；
- 如果上述地址不可用，可通过本仓库的 Issue 向维护者索取对应源码。

GPL-2.0 全文见 `LICENSES/GPL-2.0.txt`。

## GNU bc 的对应源码

分发的 `libbccmd.so` 由 GNU bc 1.07.1 的**原样源码**交叉编译得到，没有修改上游源码：

- 源码包：<https://ftp.gnu.org/gnu/bc/bc-1.07.1.tar.gz>，SHA-256 `62adfca89b0a1c0164c2cdca59ca210c1d44c3ffc46daf9931cf4942664cb02a`；
- 编译脚本：`native/iec/scripts/optional/build_bc.sh`（导出 `iec_bc_main`）；
- 与该二进制一起链接的 IEC shim 源码在本仓库 `native/iec`（MIT）；
- 如果上述地址不可用，可通过本仓库的 Issue 向维护者索取对应源码。

GPL-3.0 全文见 `LICENSES/GPL-3.0.txt`。

## GNU Readline 的对应源码

静态链接进 `libpython.so` 的 Readline 由 GNU Readline 8.2 的**原样源码**交叉编译得到，没有修改上游源码：

- 源码包：<https://ftp.gnu.org/gnu/readline/readline-8.2.tar.gz>，SHA-256 `3feb7171f16a84ee82ca18a36d7b9be109a52c04f492a053331d7d1095007c35`；
- 编译脚本：`native/iec/scripts/optional/build_python.sh`；
- 同时链接的依赖源码：ncurses 6.4（许可证原文见 `LICENSES/ncurses.txt`）；
- 与该二进制一起链接的 IEC shim 源码在本仓库 `native/iec`（MIT）；
- 如果上述地址不可用，可通过本仓库的 Issue 向维护者索取对应源码。

GPL-3.0 全文见 `LICENSES/GPL-3.0.txt`。

## rsync 的对应源码

分发的 `librsynccmd.so` 由 rsync 3.5.2（含内置 popt）的**原样源码**交叉编译得到，没有修改上游源码：

- 源码包：<https://download.samba.org/pub/rsync/src/rsync-3.5.2.tar.gz>，SHA-256 `a10d591825251e070f74c98df3daad195def4ed81b4a2de16169026aea33f6c8`；
- 编译脚本：`native/iec/scripts/optional/build_rsync.sh`；
- 内置 popt 许可证原文见 `LICENSES/popt.txt`；
- 与该二进制一起链接的 IEC shim 源码在本仓库 `native/iec`（MIT）；
- 如果上述地址不可用，可通过本仓库的 Issue 向维护者索取对应源码。

GPL-3.0 全文见 `LICENSES/rsync.txt` 与 `LICENSES/GPL-3.0.txt`。

## tree 的对应源码

分发的 `libtreecmd.so` 由 tree 2.2.1（commit `d501b58ff9cbfd64272c8cbcad0bda36a3fada06`）的**原样源码**交叉编译得到，没有修改上游源码：

- 源码包：<https://github.com/Old-Man-Programmer/tree/archive/d501b58ff9cbfd64272c8cbcad0bda36a3fada06.tar.gz>，SHA-256 `6daa27cd1f01f1b2d806f1c71b3cb78f896987e197d4215ea834f09373ff5fdf`；
- 编译脚本：`native/iec/scripts/optional/build_tree.sh`；
- 与该二进制一起链接的 IEC shim 源码在本仓库 `native/iec`（MIT）；
- 如果上述地址不可用，可通过本仓库的 Issue 向维护者索取对应源码。

GPL-2.0 全文见 `LICENSES/tree.txt`。

## LibreOffice 的对应源码

随引擎归档与 HAP 原生库目录分发的 LibreOffice 运行时由 LibreOffice core `4f8889f928840ed79f608083640e178becc96292`
的源码交叉编译得到：

- 源码包：<https://codeload.github.com/LibreOffice/core/tar.gz/4f8889f928840ed79f608083640e178becc96292>，
  SHA-256 `bbdf40253c7789cf6847aceb4638cbd4339a12a392ec171fd5972bfd48ef4575`；
- 应用的上游补丁：Harmony-LibreOffice `3c4c0a9a2b79879704d6f7ba1b40c3b05ad6a93c`、
  dsh-libreoffice-kit `103dba4b8ac104f1fed096b6adc534057419f56a`；
- 本仓库的 Core 补丁按 `native/libreoffice/build.sh` 应用，worker 和 Kit 改动分别见 `native/libreoffice/worker-ohos.patch` 和 `scripts/engine-patch/libreoffice-ohos.mjs`；
- 随包开源字体（Carlito、Caladea、Liberation Fonts，SIL OFL 1.1）由 `native/libreoffice/fetch-fonts.sh` 校验下载，OpenSymbol（`opens___.ttf`）来自 Core 源码树；
- 构建步骤：`docs/LIBREOFFICE-OHOS-BUILD.md`；
- 如果上述地址不可用，可通过本仓库的 Issue 向维护者索取对应源码。

MPL-2.0 全文见 `LICENSES/MPL-2.0.txt`。

## 对上游 DSH 的修改

本应用在打包 `@deepseek-ai/dsh` `0.3.0-rc.2` 引擎归档与配置 profile 时做了以下调整：

1. 在 profile 里新增客户端/宿主插件：
   - `@local/dsh-harmony-terminal`：把右侧栏终端交给系统原生 libghostty-vt 渲染；
   - `@deepseek-ai/dsh-harmony-compat`：提供后台保活、系统栏切换、内网访问开关、返回手势浮层状态上报与引用浮层定位；
   - `@local/dsh-harmony-browser-v7`（`plugins/dsh-harmony-browser`）：提供隔离 ArkWeb 的 Agent 浏览器工具与中继；
2. 在 profile 补丁里禁用自带 Web 终端插件（`ui-sidebar-terminal`），因为它依赖的常规 PTY 在鸿蒙沙箱内不可用；
3. 打包引擎时，`scripts/pack-native.sh` 对以下三个组件应用补丁。
   - `scripts/engine-patch/attachment-pure-js.mjs`（含 `attachment-pure-js.epilogue.js`）：为附件与图片处理提供纯 JS 及原生 `harmony_image.node` 适配路径；
   - `scripts/engine-patch/boot-perf-cache.mjs`：优化冷启动配置与模块加载缓存；
   - `scripts/engine-patch/composer-enter.mjs`：适配会话输入框的回车换行设置。
4. 另有两个按构建内容启用的补丁。
   - 提供 `OFFICE_NATIVE_INSDIR` 时，`scripts/engine-patch/libreoffice-ohos.mjs` 适配 HarmonyOS ARM64 LibreOffice 无头运行时与 Worker 启动路径。
   - 引擎包含 PTC Node 运行时入口时，`scripts/engine-patch/ptc-ohos.mjs` 适配鸿蒙沙箱下的进程与环境约束。

DSH 采用 MIT 许可，上述修改与再分发均在许可范围内。
