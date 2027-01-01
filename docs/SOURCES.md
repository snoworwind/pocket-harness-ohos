# 随包组件的来源

规则：**HAP 里的鸿蒙原生二进制（含 `.so`、`.node`）要么来自华为官方 SDK，要么来自 DeepSeek 官方发布物，要么在本机从源码编译。** 不引入其它第三方预编译原生库。

ARM64 的 [Wasm 编译工具链](WASM-CC.md) 使用上游预编译的 **Wasm 字节码及 wasm32 目标库**，不是本机从源码构建。该例外仅限下表固定摘要的 YoWASP Clang 包中选取的编译器和 sysroot；编译器由本机编译的 WAMR 解释执行，不含鸿蒙原生可执行文件。

`bash scripts/audit-sources.sh` 解包 HAP，核对二进制集合、引擎原生插件和 `official-engine.sha256`，并检查 ELF 的 RELRO / BIND_NOW / NX / stack canary。npm 比对先解开 HAP 中的 zstd 归档，再用 `stage-npm.sh` 从 Node 原始产物重放依赖调整，按打包规则规范化 tar 后逐字节比较。找不到 `$NATIVE_ROOT` 下对应的 Node 构建产物时，此项会跳过，需检查审计输出。`bash scripts/audit-binaries.sh` 可独立审计引擎、npm 归档与 HAP 内的 ELF。

## 来源固定与校验（M-03）

IEC 脚本共用 `native/iec/scripts/lib/common.sh` 中的校验函数。

- `iec_fetch_verified <url> <dest> <sha256|UNPINNED> [label]`：`curl -fL` 下载到 `.part`，按 SHA-256 校验，不匹配立即退出；已有文件先校验再决定是否重下。
- `iec_clone_if_missing <dir> <url> [ref] [commit]` 在指定 commit 时校验检出的 `HEAD`。校验值可按脚本提供的环境变量覆盖，复现时应记录所用值。
- 传入 `UNPINNED` 时，普通构建给出警告，严格模式或 CI 会拒绝。这个检查只覆盖使用该机制的下载。

一键构建脚本还有三类需要单独核对的来源。

- `REQUIRE_BUILTIN_REF` 和 `NODE_ADDON_API_REF` 在 [构建脚本](../scripts/build-all-native-linux.sh) 中分别锁定到 [require-builtin 源码提交](https://github.com/deepseek-ai/dsh-node-addon-require-builtin/commit/a58d3599a2e551d7d706d1ff796c9fd4bbaff63c) 和 [node-addon-api v8.9.2](https://github.com/nodejs/node-addon-api/commit/2faf3294972dfcb3707fd5e28d451485f19e3dad)。复用源码目录时也检查提交和工作树。上游原生源码与 npm 加载器独立锁定，当前源码仓库的 JS 入口标称 0.1.9，分发的 JS 加载器为 0.1.10。升级后需在设备核对加载行为。
- CI 使用[安装锁](../scripts/engine-install-lock.json)和 npm 覆盖规则安装 DSH 0.4.0-rc.2 与 `@deepseek-ai/libreoffice-kit@0.3.1`。打包脚本按[安全依赖清单](../scripts/security-deps.json)中的 SHA-512 校验替换包。更新安装锁和裁剪清单的步骤见[构建指南](BUILD.md)。
- `pnpm@10.34.10` 默认由 `npm pack` 获取，下载后和打包前均核对 [engine-versions.sh](../scripts/engine-versions.sh) 固定的 SHA-256。升级时先用 npm 官方 `dist.integrity` 核对原始 tgz，再同步更新 `PNPM_VER` 和 `PNPM_SHA256`。

### Python 扩展构建

ARM64 交叉编译在全新隔离的 Ubuntu 24.04 Docker 容器内进行。全量脚本的 `python-and-editors` 阶段会为宿主工具创建 Python 3.12 虚拟环境。单独执行 `build_python.sh` 时也要在容器内激活已安装 [build-requirements.txt](../native/iec/scripts/optional/python-ohos/build-requirements.txt) 的宿主环境，提供 Clang/LLD 22、Ninja、pkg-config、项目的 `libcxx22-n1` 头文件（`LIBCXX22_INCLUDE`）以及带 `aarch64-unknown-linux-ohos` 目标的 Rust 工具链。构建机的 NumPy 只提供构建工具和头文件。设备端 NumPy 用随源码分发的 LAPACK，Matplotlib 使用 Agg 和已有的 FreeType，保留 DejaVu 字体。

[packages.lock](../native/iec/scripts/optional/python-ohos/packages.lock) 固定扩展源码、必要的纯 Python 运行依赖和摘要。Rust 依赖使用各源码包自带的 Cargo.lock，tiktoken 使用仓库内的 [tiktoken.lock](../native/iec/scripts/optional/python-ohos/tiktoken.lock)。各扩展单独链接并只保留对应的 Python 初始化入口为全局符号。目标归档仅含 Python 代码、元数据与资源，扩展全部静态注册到 `libpython.so`。可在应用终端中运行 `python3 tests/python-native-extensions.py` 做离线功能验证。

Pandas 使用交叉编译产出的 NumPy 头文件。PyNaCl 使用源码包附带的 libsodium，宿主 CFFI 只负责生成绑定源码。`aiohttp` 和 `httptools` 分别编译各自的 llhttp 版本，只导出对应的 Python 入口，避免同名符号相互覆盖。

### A. 上游提供可核对的 SHA-256 或 commit

| 组件 | 版本 | 固定值 | 依据 URL |
| --- | --- | --- | --- |
| libghostty-vt 源码包 | 1.1.0 | `e6bc7f1299b57c74c61fbf8d8a05cc102974d0a848731dae568bb7a362eee570` | <https://release.files.ghostty.org/libghostty-vt/1.1.0/SHA256SUMS> |
| libghostty-vt 离线 Zig 依赖包 | 1.1.0 | `a4165a3ad16193a0740eb77d1b1379d43cfd90f42d42a89bf74ce21794eb5ac8` | <https://release.files.ghostty.org/libghostty-vt/1.1.0/SHA256SUMS> |
| Node.js 源码包 | v26.15.1（与随包 `libnode.so` 一致） | `3808a6e303b9b02b02e559560489b21ea4e893defa0fbe2e99340ca551b928aa` | <https://nodejs.org/dist/v26.15.1/SHASUMS256.txt> |
| CPython 源码包 | 3.12.16 | `b5796915dc45ff745cfb4e990a7e7c93d6f546328a102ce31448d69ebc37575c` | <https://www.python.org/downloads/release/python-31216/> |
| libxml2（Python `lxml` 依赖） | 2.15.4 | `98087fd181d9070724f3fbc65c7377db03038eb92bd882374daff44940138821` | <https://download.gnome.org/sources/libxml2/2.15/libxml2-2.15.4.sha256sum> |
| libxslt（Python `lxml` 依赖） | 1.1.45 | `9acfe68419c4d06a45c550321b3212762d92f41465062ca4ea19e632ee5d216e` | <https://download.gnome.org/sources/libxslt/1.1/libxslt-1.1.45.sha256sum> |
| lxml | 6.2.1 | `6cb01e7459e7a99d0e446ef323ec4e2c50549407d606756d1ed5f3e0dc82b8c6` | <https://pypi.org/pypi/lxml/6.2.1/json> |
| python-docx | 1.2.0 | `3fd478f3250fbbbfd3b94fe1e985955737c145627498896a8a6bf81f4baf66c7` | <https://pypi.org/pypi/python-docx/1.2.0/json> |
| typing-extensions | 4.16.0 | `481caa481374e813c1b176ada14e97f1f67a4539ce9cfeb3f350d78d6370c2e8` | <https://pypi.org/pypi/typing-extensions/4.16.0/json> |
| FreeType（Python `Pillow` 依赖） | 2.14.3 | `36bc4f1cc413335368ee656c42afca65c5a3987e8768cc28cf11ba775e785a5f` | <https://downloads.sourceforge.net/project/freetype/freetype2/2.14.3/freetype-2.14.3.tar.xz> |
| Pillow | 13.0.0 | `cdcd1ba258178f7356d74170c9a81ba4eab6a5d55748bc402a5a2a6fe6be3510` | <https://pypi.org/pypi/pillow/13.0.0/json> |
| openpyxl | 3.1.5 | `5282c12b107bffeef825f4617dc029afaf41d0ea60823bbb665ef3079dc79de2` | <https://pypi.org/pypi/openpyxl/3.1.5/json> |
| et_xmlfile | 2.0.0 | `7a91720bc756843502c3b7504c77b8fe44217c85c537d85037f0f536151b2caa` | <https://pypi.org/pypi/et-xmlfile/2.0.0/json> |
| XlsxWriter | 3.3.8 | `a7c8cf88c9037346e01d669fafed2af75b9def42d562b51cefa58eff39921475` | <https://pypi.org/pypi/XlsxWriter/3.3.8/json> |
| python-pptx | 1.0.2 | `160838e0b8565a8b1f67947675886e9fea18aa5e795db7ae531606d68e785cba` | <https://pypi.org/pypi/python-pptx/1.0.2/json> |
| pypdf | 7.4.2 | `50c057d2928b337757944aff50d9da4f72666381f9f94f3684f490f1380bd3f7` | <https://pypi.org/pypi/pypdf/7.4.2/json> |
| regex | 2026.12.31 | `b6ff5c559a38a51b30680c00c267e80c79ab358ab81efb012ed6f58d4ae6e8a4` | <https://pypi.org/pypi/regex/2026.12.31/json> |
| pyahocorasick | 2.3.1 | `9d0f6bb522237ed7f111ed59c9e8baea7d1e75813587b6773babd43bda35db9f` | <https://pypi.org/pypi/pyahocorasick/2.3.1/json> |
| msgspec | 0.23.0 | `a0d57d3ca7734542eb6861e72d974ab051e6cf73ea6b01b263f77170593362be` | <https://pypi.org/pypi/msgspec/0.23.0/json> |
| xxhash | 4.1.0 | `c9b288e4c1f5dae54417bc8a05e6f6daf505783d916b4783f4dd2f2e7d5db486` | <https://pypi.org/pypi/xxhash/4.1.0/json> |
| brotli | 1.2.1 | `02b2f7b5a83485efe448a44ddf7983def05c3bb1dcf917d4f7154070260e13de` | <https://pypi.org/pypi/brotli/1.2.1/json> |
| lz4 | 4.4.5 | `5f0b9e53c1e82e88c10d7c180069363980136b9d7a8306c4dca4f760d60c39f0` | <https://pypi.org/pypi/lz4/4.4.5/json> |
| cffi | 2.1.1 | `dd31f52ea1086513bb9df30f8fcee9b8918323ae067a3d5b78bc826a000712be` | <https://pypi.org/pypi/cffi/2.1.1/json> |
| jiter | 0.21.0 | `7c16b3907517644790b72a5c1616096caf355a018ef4431273b15493ce0b1eb8` | <https://pypi.org/pypi/jiter/0.21.0/json> |
| pydantic-core | 2.50.5 | `1e740886083ff95530d694e6a3f09ed914bcf92a496d16acd307c6c3484fc36d` | <https://pypi.org/pypi/pydantic-core/2.50.5/json> |
| cryptography | 51.0.1 | `1f763c5bcb70bd3edcf94ba085ea576de3e1f8ca77703b7c06838a67762d7483` | <https://pypi.org/pypi/cryptography/51.0.1/json> |
| ormsgpack | 1.13.1 | `803143ae0ab68e55baa14967595332e5c372b7f27f1ddf1b5b115329b17ccc41` | <https://pypi.org/pypi/ormsgpack/1.13.1/json> |
| msgpack | 1.2.4 | `475c44e12f2a5de766a8448783f149c9b33f3f49b88953c6cd739a77d93c732c` | <https://pypi.org/pypi/msgpack/1.2.4/json> |
| tiktoken | 0.14.0 | `231dec90efcdccf1b565a1416107736f1e09b1a08fe736ef9d6363e626d03874` | <https://pypi.org/pypi/tiktoken/0.14.0/json> |
| psutil | 7.2.2 | `0746f5f8d406af344fd547f1c8daa5f5c33dbc293bb8d6a16d80b4bb88f59372` | <https://pypi.org/pypi/psutil/7.2.2/json> |
| greenlet | 3.5.6 | `8e67c43bdfc88d5fee6db0d3e40175b362fc95fb85f0412d233b9b203c53a575` | <https://pypi.org/pypi/greenlet/3.5.6/json> |
| zstandard | 0.26.0 | `f8512a3ab00919f3a0352a02478b342bf33f6e71909a07e68a30a87b16c96471` | <https://pypi.org/pypi/zstandard/0.26.0/json> |
| rapidfuzz | 4.0.1 | `e8605966c19d216f498e28e8f52ff9f9446dfb2df75666869bf5a8140d50216a` | <https://pypi.org/pypi/rapidfuzz/4.0.1/json> |
| pyyaml | 6.0.5 | `0a4ff1cc504d5eb9d6b29df2b701379809d9a98a6d30c09a0ae135feb9b3b5f4` | <https://pypi.org/pypi/pyyaml/6.0.5/json> |
| numpy | 2.2.6 | `e29554e2bef54a90aa5cc07da6ce955accb83f21ab5de01a62c8478897b264fd` | <https://pypi.org/pypi/numpy/2.2.6/json> |
| matplotlib | 3.9.4 | `1e00e8be7393cbdc6fedfa8a6fba02cf3e83814b285db1c60b906a023ba41bc3` | <https://pypi.org/pypi/matplotlib/3.9.4/json> |
| kiwisolver | 1.5.1 | `f1303ef2eec81262a4b708c3e858afe58d7c75ad91c1c05266eda7673369859a` | <https://pypi.org/pypi/kiwisolver/1.5.1/json> |
| contourpy | 1.3.2 | `b6945942715a034c671b7fc54f9588126b0b8bf23db2696e3ca8328f3ff0ab54` | <https://pypi.org/pypi/contourpy/1.3.2/json> |
| pycparser | 3.12 | `a076f3f489b39b43ed13563a1dafe42447445bec2e294154ec5c57fcdda4c85e` | <https://pypi.org/pypi/pycparser/3.12/json> |
| cycler | 0.12.1 | `85cef7cff222d8644161529808465972e51340599459b8ac3ccbac5a854e0d30` | <https://pypi.org/pypi/cycler/0.12.1/json> |
| fonttools | 4.69.1 | `20e9dfac71694d9eeae48bb53c877bdf43b914794d69a769940728a1929cc835` | <https://pypi.org/pypi/fonttools/4.69.1/json> |
| packaging | 26.4 | `81383611a09c1bc0b08b76e0fd5829d7c6824c65b27a6aee339da133f4233ea2` | <https://pypi.org/pypi/packaging/26.4/json> |
| pyparsing | 3.3.4 | `908d480b884e4c8418067f47abf4c4a90ac920b2b4e9436d6ca18080337b2dac` | <https://pypi.org/pypi/pyparsing/3.3.4/json> |
| python-dateutil | 4.0.0 | `a5e246f79eb80475e691bf93862cead98decd8a498cf53ba0516fcdc0f50dc1c` | <https://pypi.org/pypi/python-dateutil/4.0.0/json> |
| tzdata | 2026.6 | `0a10eec6e13ef16b627fabed9a5f2ba61a62b1c67f327305f4e7e412a70b4aec` | <https://pypi.org/pypi/tzdata/2026.6/json> |
| requests | 2.34.2 | `2a0d60c172f83ac6ab31e4554906c0f3b3588d37b5cb939b1c061f4907e278e0` | <https://pypi.org/pypi/requests/2.34.2/json> |
| urllib3 | 2.8.1 | `12e17a1ecf5a4b92c85b50e43c624b039033bf0ffadb98f77cd8e53fa57b0435` | <https://pypi.org/pypi/urllib3/2.8.1/json> |
| charset-normalizer | 3.5.3 | `96e268b0cbda016ac519513294fcd17032264085b600abaac58b93049477e132` | <https://pypi.org/pypi/charset-normalizer/3.5.3/json> |
| idna | 3.22 | `31a31af1332d71003834bba75d6ace36b5c68932a27e803d745d3fb0e78988e4` | <https://pypi.org/pypi/idna/3.22/json> |
| certifi | 2026.11.20 | `7422df25243767b9877031a2248cb14d09ddac9beee846f4cef3d5c9191d488f` | <https://pypi.org/pypi/certifi/2026.11.20/json> |
| aiohttp | 3.14.5 | `5558a7f5a05af9ecf744af91e5baefc436f93c9333e656c27ec253f9a6bbe178` | <https://pypi.org/pypi/aiohttp/3.14.5/json> |
| multidict | 7.3.0 | `585b872616cf8b13fb406ade703174f8adc7787e947e2819ce7558cb6e56ae1c` | <https://pypi.org/pypi/multidict/7.3.0/json> |
| frozenlist | 1.8.0 | `3ede829ed8d842f6cd48fc7081d7a41001a56f1f38603f9d49bf3020d59a31ad` | <https://pypi.org/pypi/frozenlist/1.8.0/json> |
| yarl | 1.25.1 | `03dd38de09bc213e9a8b29761eec33ee1d5318dac0e49d8af36e4d27830e23a7` | <https://pypi.org/pypi/yarl/1.25.1/json> |
| propcache | 0.5.4 | `ff6b113f50bc066a698db5d944d2c6dc7507168dd3341e255a8892fd0715a558` | <https://pypi.org/pypi/propcache/0.5.4/json> |
| httptools | 0.9.0 | `d484ebb7e3a3f3597b0f645fbd1b85633674ca808c1f5ba11c2caf7c66f5c8b6` | <https://pypi.org/pypi/httptools/0.9.0/json> |
| websockets | 17.4 | `09d3939b70df0c8ad2da145ebd50978bccaee1d565e838b0e7921a34d38571eb` | <https://pypi.org/pypi/websockets/17.4/json> |
| markupsafe | 3.0.4 | `2e9ad7dd851bf45fab9f75cbff4cb493fee9979e8d8c7c9c3ee119022518edd6` | <https://pypi.org/pypi/markupsafe/3.0.4/json> |
| wrapt | 2.5.2 | `551cb49e88b3722faad780303833bc4fa70685fb1773270fb98b40d39d9fddbf` | <https://pypi.org/pypi/wrapt/2.5.2/json> |
| pynacl | 1.6.2 | `018494d6d696ae03c7e656e5e74cdfd8ea1326962cc401bcf018f1ed8436811c` | <https://pypi.org/pypi/pynacl/1.6.2/json> |
| bcrypt | 5.1.0 | `2af663381d5f8846b05b05b375ec6f86f6d483990f4b902e95cf287ed86a8e77` | <https://pypi.org/pypi/bcrypt/5.1.0/json> |
| watchfiles | 1.3.0 | `99aee4a07847c06820765fd7b1b49ceac4f3f711ccb7d104655a33231de1c207` | <https://pypi.org/pypi/watchfiles/1.3.0/json> |
| pandas | 3.1.2 | `66c6613dbc2b5e47c1e716d8b74e78849e19ec8ef61b60d4752e725bf61e758b` | <https://pypi.org/pypi/pandas/3.1.2/json> |
| aiohappyeyeballs | 2.7.1 | `9243213661e29250eb41368e5daa826fc017156c3b8a11440826b2e3ed376472` | <https://pypi.org/pypi/aiohappyeyeballs/2.7.1/json> |
| aiosignal | 1.4.0 | `053243f8b92b990551949e63930a839ff0cf0b0ebbe0597b0f3fb19e1a0fe82e` | <https://pypi.org/pypi/aiosignal/1.4.0/json> |
| attrs | 26.2.0 | `8ce5fc34601b12750c76ec11f80e940ae90a292b2f881d7f20a2a5a7a6a5f410` | <https://pypi.org/pypi/attrs/26.2.0/json> |
| anyio | 4.17.0 | `211f4001d0faeb9c51acbb0555f063aa074a1b19f93ae577af258c1a4b6db765` | <https://pypi.org/pypi/anyio/4.17.0/json> |
| libyaml | 0.2.5 | `c642ae9b75fee120b2d96c712538bd2cf283228d2337df2cf2988e3c02678ef4` | <https://pyyaml.org/download/libyaml/yaml-0.2.5.tar.gz> |
| qhull | 8.0.2 | `8774e9a12c70b0180b95d6b0b563c5aa4bea8d5960c15e18ae3b6d2521d64f8b` | <https://codeload.github.com/qhull/qhull/tar.gz/refs/tags/v8.0.2> |
| libarchive 源码包 | 3.8.12 | `eee4c0cd98fd69ca77fa1d8aaca8fc5ecbb93551f3f577ab4fa81cee86faa950` | <https://libarchive.org/downloads/libarchive-3.8.12.tar.xz.sums.txt> |
| zstd 源码包 | 1.5.7 | `eb33e51f49a15e023950cd7825ca74a4a2b43db8354825ac24fc1b7ee09e6fa3` | <https://github.com/facebook/zstd/releases/download/v1.5.7/zstd-1.5.7.tar.gz.sha256> |
| git | 2.98.0 | commit `dec13ab65fd1479d0d70a320aeac692fd289dcf2` | <https://api.github.com/repos/git/git/commits/v2.98.0> |
| PCRE2 | 10.50 | commit `0553d50c83f3862d5100518110f83ff7f7fe3e49` | <https://api.github.com/repos/PCRE2Project/pcre2/commits/pcre2-10.50> |
| PCRE2（QEMU） | 10.50 | `7fab184d17d8f24f52deb4eb3782af7484541913cbc75295c5d292b1cf9e1a1d` | <https://github.com/PCRE2Project/pcre2/releases/download/pcre2-10.50/pcre2-10.50.tar.bz2> |
| GLib（QEMU） | 2.90.3 | `03210c169b2e5f122fd7e12070c7423f4fbf9139cecdeb9c6a11ef4d46773574` | <https://download.gnome.org/sources/glib/2.90/glib-2.90.3.sha256sum> |
| proxy-libintl（GLib） | 0.5 | `f7a1cbd7579baaf575c66f9d99fb6295e9b0684a28b095967cfda17857595303` | <https://codeload.github.com/frida/proxy-libintl/tar.gz/refs/tags/0.5> |
| toybox | master（审查基线） | commit `6a0c0ef5eeb2c43e4feef9781398c1718b8bddcb` | <https://api.github.com/repos/landley/toybox/commits/master> |
| GitHub CLI | v2.100.0 | commit `45437bc7eeeb3359bbfddd1742f79de7652fd3e2` | <https://api.github.com/repos/cli/cli/commits/v2.100.0> |
| Git LFS | [v3.8.1](https://github.com/git-lfs/git-lfs/releases/tag/v3.8.1) | commit `a662a6dbfedf706cfa9fc7a5b7bcc7ba2e2c8a65` | <https://github.com/git-lfs/git-lfs/commit/a662a6dbfedf706cfa9fc7a5b7bcc7ba2e2c8a65> |
| ncurses（Python 依赖） | master（审查基线） | commit `87c2c84cbd2332d6d94b12a1dcaf12ad1a51a938` | <https://api.github.com/repos/mirror/ncurses/git/ref/heads/master> |
| libffi（Python 依赖） | master（审查基线） | commit `de7afe7aa9e8ab7ac36429428a7222caae1e7988` | <https://api.github.com/repos/libffi/libffi/git/ref/heads/master> |
| mksh | OpenHarmony 镜像 master | commit `8947a4decf46c535f439d866bcf7d2f74d71f519` | <https://gitcode.com/openharmony/third_party_mksh>（`git ls-remote`，2026-11 基线） |

### B. 上游无 SHA-256 文件：按官方下载地址计算的可复现基线

这些项目只发布 PGP 签名或 SHA-512/SHA3 校验，没有机器可读的 SHA-256。下表的值由脚本**实际使用的官方 URL** 下载后计算，已写入对应构建脚本；上游发布物变化时校验会立刻失败，需要人工复核。GitHub tag/commit 归档（codeload）不是官方 checksum，只保证与固定 commit 的字节一致。

| 组件 | 版本/归档 | 固定 SHA-256 | 来源 |
| --- | --- | --- | --- |
| libffi（QEMU） | 3.4.6 | `b0dea9df23c863a7a50e825440f3ebffabd65df1497108e5d437747843895a4e` | <https://github.com/libffi/libffi/releases/download/v3.4.6/libffi-3.4.6.tar.gz> |
| GNU Bash | 5.3 | `0d5cd86965f869a26cf64f4b71be7b96f90a3ba8b3d74e27e8e9d9d5550f31ba` | <https://ftp.gnu.org/gnu/bash/bash-5.3.tar.gz> |
| GnuTLS | 3.8.14 | `7e2d258071f5db9620aa7ff34259331d004f7beafa3eb18560cfaf60acfbf02a` | <https://www.gnupg.org/ftp/gcrypt/gnutls/v3.8/gnutls-3.8.14.tar.xz> |
| Nettle（GnuTLS） | 3.10.2 | `fe9ff51cb1f2abb5e65a6b8c10a92da0ab5ab6eaf26e7fc2b675c45f1fb519b5` | <https://ftp.gnu.org/gnu/nettle/nettle-3.10.2.tar.gz> |
| GMP（GnuTLS） | 6.3.0 | `a3c2b80201b89e68616f4ad30bc66aee4927c3ce50e33929ca819d5c43538898` | <https://ftp.gnu.org/gnu/gmp/gmp-6.3.0.tar.xz> |
| libtasn1（GnuTLS） | 4.21.0 | `1d8a444a223cc5464240777346e125de51d8e6abf0b8bac742ac84609167dc87` | <https://ftp.gnu.org/gnu/libtasn1/libtasn1-4.21.0.tar.gz> |
| leancrypto（GnuTLS） | 1.9.1 | `1b1d8af38dbcaac35b839773a25202990b93378568c31dab8799d8f10310d64b` | <https://codeload.github.com/smuellerDD/leancrypto/tar.gz/65eb4e7e84e3a5499460a66b1623ccf6c59628b1> |
| zlib | 1.4 | `02dd159783677a749c04adbdd02b55b8a2bcc7e054f51b76b549199a916ad584` | <https://github.com/madler/zlib/releases/tag/v1.4> |
| libjpeg-turbo | 3.2.2 | `6d47c2b56790451c118a7a5d6a905c7a0f0ca51ba7adeaf5321f576d95ed385a` | <https://github.com/libjpeg-turbo/libjpeg-turbo/releases/tag/3.2.2> |
| libpng | 1.6.59 | `d80dd2a38a37f803cb9b6ac7b14bd6e74ddc3b654780a8380bdf93523fdb4389` | <https://downloads.sourceforge.net/project/libpng/libpng16/1.6.59/> |
| libwebp | 1.6.0 | `e4ab7009bf0629fd11982d4c2aa83964cf244cffba7347ecd39019a9e38c4564` | <https://storage.googleapis.com/downloads.webmproject.org/releases/webp/libwebp-1.6.0.tar.gz> |
| stb (`stb_image.h` / `stb_image_resize2.h`) | commit `6b5799bae8a1fe3792691ef4b72ae26434c3e799` | `dfc2aadda6295f67f677587773f25e5bf8c8ad427ed0db7c518525c91e72e020` / `771c1eb7193fe0682f7cadd6040e906ce625d32cba311e2274c6b09a2875179e` | <https://github.com/nothings/stb/tree/6b5799bae8a1fe3792691ef4b72ae26434c3e799> |
| bzip2 | 1.0.8 | `ab5a03176ee106d3f0fa90e381da478ddae405918153cca248e682cd0c4a2269` | <https://sourceware.org/pub/bzip2/> |
| XZ Utils | 5.8.5 | `7393bd41ebac79c9817547f27b599a55db5574978f5902453f5a9e6665fec789` | <https://tukaani.org/xz/> |
| curl | 8.24.0 | `879678355aba249bff88332d297dae28c606dbd435720faa52d166c2abf15ef4` | <https://curl.se/download/curl-8.24.0.tar.gz> |
| SQLite | 3.55.0（autoconf） | `1d9c4569215c99f8e8e1c4a8aa405a89105de45bb1ce010a6bfba9dfa74049e8` | <https://sqlite.org/2026/sqlite-autoconf-3550000.tar.gz> |
| jq | 1.8.2（tag 归档） | `188d03d029e8242a366d2286f07638924afe997120f6057e606f3c7a33984312` | <https://github.com/jqlang/jq/releases/tag/jq-1.8.2> |
| oniguruma | 6.9.10（tag 归档） | `ad92309d0d13eebc27f6592e875f3efbfa3dda2bf6da5952e00f0a2120c921a8` | <https://github.com/kkos/oniguruma/releases/tag/v6.9.10> |
| QEMU Linux User | 11.2.0 | `baae6eac4a6dbeffaff194e23f0fe7f72514480071bb2d0f0e9b70c3b4aaded5` | <https://download.qemu.org/qemu-11.2.0.tar.xz>，依赖源码与摘要见 [sources.sh](../native/iec/scripts/optional/linuxuser/sources.sh) |
| WAMR | 2.4.6（commit 归档） | `b88e781ec4b27fc568de0f758a87dd1be13e8b275efaa32bcf9d5046493dc9e7` | <https://codeload.github.com/wasm-micro-runtime/wasm-micro-runtime/tar.gz/0fa421193212b3fb45c7f59ec53662cc2851fcc7> |
| SIMDe | 0.8.2（tag 归档） | `ed2a3268658f2f2a9b5367628a85ccd4cf9516460ed8604eed369653d49b25fb` | <https://codeload.github.com/simd-everywhere/simde/tar.gz/refs/tags/v0.8.2> |
| WABT | 1.0.42（commit 归档） | `08d1fe7f64b7eb1473dfcb4b312afabdaafaa8753b5176d95682bea674396e1e` | <https://codeload.github.com/WebAssembly/wabt/tar.gz/ff0ef7e0009402740c805a9744c09b05be063e48> |
| Binaryen（含 FP16） | version_134.a（commit 归档） | `edd6a6357608db31ab2f001e742acfa041b2482fa1ecd4461b808e38295f60c7` | <https://codeload.github.com/WebAssembly/binaryen/tar.gz/96cb28d3fa8d8a3cb2165579b1543f8f19eeea5f> |
| YoWASP Clang | `@yowasp/clang` 21.1.4-3（npm 归档） | `9c082ea5cac9489966adbe381529bf13bde18646126e98b8b089d83f57fe5e27` | <https://registry.npmjs.org/@yowasp/clang/-/clang-21.1.4-3.tgz> |
| jsco | `@pavelsavara/jsco` 0.2.0-preview.0（npm 归档） | `bd1fb9e22a0fd6119cffc190a331c12242ad1077b31fca46250df041cb9132de` | <https://registry.npmjs.org/@pavelsavara/jsco/-/jsco-0.2.0-preview.0.tgz> |
| less | 668 | `2819f55564d86d542abbecafd82ff61e819a3eec967faa36cd3e68f1596a44b8` | <https://www.greenwoodsoftware.com/less/> |
| Vim 源码包 | 9.2.1547（commit 归档） | `3214c91fd050e9e6865919a0167920bc2c111832725e2d911929b9db583469b5` | <https://github.com/vim/vim/tree/6b6f60a920896c753b02666209c2482f744f6c58> |
| rsync | 3.5.3 | `5e7bf581746e89bceb8f07ee0737e8e507ce8502a939354a24da1411c4dc8446` | <https://download.samba.org/pub/rsync/src/> |
| bc | 1.07.1 | `62adfca89b0a1c0164c2cdca59ca210c1d44c3ffc46daf9931cf4942664cb02a` | <https://ftp.gnu.org/gnu/bc/> |
| GNU grep | 3.12 | `2649b27c0e90e632eadcd757be06c6e9a4f48d941de51e7c0f83ff76408a07b9` | <https://ftp.gnu.org/gnu/grep/> |
| tree 源码包 | 2.2.1（commit 归档） | `6daa27cd1f01f1b2d806f1c71b3cb78f896987e197d4215ea834f09373ff5fdf` | <https://github.com/Old-Man-Programmer/tree/tree/d501b58ff9cbfd64272c8cbcad0bda36a3fada06> |
| OpenSSH Portable | 10.7p1 | `16f91007ae0b9730bafaa2d5f2ecf085e03e815d2c4283c325b4bfbb20d12460` | <https://cdn.openbsd.org/pub/OpenBSD/OpenSSH/portable/> |
| readline | 8.2 | `3feb7171f16a84ee82ca18a36d7b9be109a52c04f492a053331d7d1095007c35` | <https://ftp.gnu.org/gnu/readline/> |
| OpenSSL | 3.5.10（commit 归档） | commit `938b2b47eb2a7c2d12fd0f23aa14b560249883ca` / `d02b6e969838d102887af8f3956e2710472dae2a070b4d943f5c76d1885a5672` | <https://github.com/openssl/openssl/tree/938b2b47eb2a7c2d12fd0f23aa14b560249883ca> |
| Carlito（字体数据，SIL OFL 1.1） | 20130920 | `4bd12b6cbc321c1cf16da76e2c585c925ce956a08067ae6f6c64eff6ccfdaf5a` | <https://dev-www.libreoffice.org/src/c74b7223abe75949b4af367942d96c7a-crosextrafonts-carlito-20130920.tar.gz> |
| Caladea（字体数据，SIL OFL 1.1） | 20130214 | `c48d1c2fd613c9c06c959c34da7b8388059e2408d2bb19845dc3ed35f76e4d09` | <https://dev-www.libreoffice.org/src/368f114c078f94214a308a74c7e991bc-crosextrafonts-20130214.tar.gz> |
| Liberation Fonts（字体数据，SIL OFL 1.1） | 2.1.5 | `7191c669bf38899f73a2094ed00f7b800553364f90e2637010a69c0e268f25d0` | <https://github.com/liberationfonts/liberation-fonts/files/7261482/liberation-fonts-ttf-2.1.5.tar.gz> |

引擎与 npm 归档的完整性：

- `pack-native.sh` 打包 `official-engine.tar.gz` 时生成归档内 `ENGINE-MANIFEST.sha256`（逐文件 SHA-256；若 `official-engine/package-lock.json` 存在也一并归档），并在 `rawfile/tools/official-engine.sha256` 写入归档自身的 SHA-256。
- `scripts/runtime-manifest.mjs` 核对 `official-engine.sha256`，按随包字节计算版本。打包机用 `node scripts/runtime-manifest.mjs check`。仅无构建产物的 CI 使用 `check --allow-missing`，所有必需归档均缺失时才允许跳过。部分缺失或校验不符仍会失败。
- `npm.tar.gz` 改为构建产物：`.gitignore` 已忽略 `native/iec/platform/ohos/har/src/main/resources/rawfile/tools/npm.tar.gz`；`pack-native.sh` 只接受本次 Node 构建产出的归档，缺失即失败，不再回退到旧副本（`--partial` 只对缺失的原生库生效）。

审计脚本的路径均可配置：`HAP`、`WORKDIR`、`NATIVE_ROOT`、`READELF`、`T`、`N`；不再写死 `/mnt/d` 或 `/var/tmp`。


## 二进制

| 包里文件 | 上游源码 | 本机怎么来的 | 许可 |
| --- | --- | --- | --- |
| `libnode.so` | Node.js v26.15.1 源代码包（nodejs.org，SHA-256 校验） | `native/toolchain/build-node24.sh` → `build_node.sh`，OHOS sysroot + LLVM 22 驱动编译（含 `0006-cares-ohos-no-getservbyport-r.patch` 等补丁） | MIT |
| `libbash.so` | GNU Bash 5.3（ftp.gnu.org） | `native/build-bash.sh`，`--host=aarch64-linux-ohos`，`bash_cv_dev_fd=absent` + `bash_cv_sys_named_pipes=present`，叠加 `native/patches/bash-5.3-fifo-enoent.patch` 和 `native/patches/bash-5.3-tty-read.patch` | GPL-3.0 |
| `libtoybox.so` | toybox（按上表提交应用 IEC 补丁） | `native/iec/scripts/build_toybox.sh` | 0BSD |
| `libbsdtar.so`、`libbsdcpio.so`、`libbsdunzip.so`、`libzipcmd.so` | libarchive 3.8.12 | `native/iec/scripts/build_libarchive.sh`；zlib/bzip2/xz/zstd 四个编解码器静态链入（`build_bzip2.sh`、`build_xz.sh`、`build_zstd.sh` 提供 `libbz2.a`/`liblzma.a`/`libzstd.a`），所以 `tar -j/-J/--zstd` 无需调用外部压缩命令；`unzip -v` 由 `unzip_entry.c` 补上，`zip -v` 由 `zip_entry.c` 补上 | BSD-2-Clause |
| `libarchive.so.13` | libarchive 3.8.12 | 同上脚本的 `--enable-shared` 产物（链 `fs/shim.c`，只依赖 `libc.so`）；`scripts/pack-native.sh` 复制进 `entry/libs`，供 `archive_extract.cpp` 在运行期 `dlopen` 解包引擎与 npm | BSD-2-Clause |
| `libiec_server.so`、`libncploader.so` | `native/iec` 源码（Bettersh/Guncat，随仓库） | hvigor 的 `externalNativeOptions` 用 DevEco NDK 现场编译 | 见 `native/BETTERSH-LICENSE`、`native/GUNCAT-LICENSE` |
| `libc++_shared.so` | DevEco Studio SDK（华为官方） | hvigor 从 SDK 拷贝 | LLVM Apache-2.0-with-LLVM-exception |
| `libdsh_terminal.so`（侧栏终端） | 本仓库 `native/terminal/terminal_napi.cpp`、`terminal_core.cpp`；静态链接 libghostty-vt 1.1.0（源码包 SHA-256 见上表） | `scripts/build-terminal-libghostty-vt-docker.sh` 在 WSL 的全新 Ubuntu 24.04 Docker 容器内用 Zig 0.17.1 编译 `libghostty-vt.a`（`aarch64-linux-musl` / `x86_64-linux-musl`，`ReleaseSmall` + baseline CPU，`-Dvt-features=-all,+render-state,+grid-introspection`），产物不入库；HAR CMake 用 DevEco NDK 编译 `terminal_napi.cpp`、`terminal_core.cpp` 并静态链接该库 | MIT（Ghostty）；随源码/依赖包的第三方代码见 `THIRD_PARTY_NOTICES.md` |
| `require_builtin.node` | `github.com/deepseek-ai/dsh-node-addon-require-builtin`（DeepSeek 官方，按 `REQUIRE_BUILTIN_REF` 固定提交） | `native/toolchain/build-addons.sh`，NAPI_VERSION=9 | MIT |
| `system.node` | `@deepseek-ai/node-addon-system` 包内 `src/flock.c`（DeepSeek 官方） | 同上脚本编译 | BSD-3-Clause |
| `pty.node` | node-pty 1.2.0-beta.15 源码里的 `src/unix/pty.cc`（微软，MIT） | `native/toolchain/build-addons.sh` 用 OHOS 工具链 + node-addon-api 编译成 NAPI 插件，加载路径为 `node-pty/build/Release/pty.node` | MIT |
| `harmony_image.node` | 本仓库 `native/image-addon/`（静态链接 zlib 1.4 + libjpeg-turbo 3.2.2 + libpng 1.6.59 + libwebp 1.6.0 + stb） | `native/image-addon/build.sh`（经 `build-addons.sh` 触发），纯 C NAPI_VERSION=9（仅依赖 `libc.so`），由 `attachment-pure-js.epilogue.js` 优先加载 | MIT / IJG / BSD-3-Clause / libpng-2.0 / Zlib |
| `librg.so` | [ripgrep 14.1.1](https://github.com/BurntSushi/ripgrep/tree/14.1.1)（静态链接 PCRE2 10.50，见[真机版本核验](VALIDATION.md#pcre2-version)） | `scripts/rg/build-ripgrep.sh`，cargo 目标 `aarch64-unknown-linux-ohos`，编译成导出 `iec_rg_main` 的 cdylib；入口用启动器传入的 `_argc/_argv` 重建参数（dlopen 后 `std::env::args()` 拿到的是宿主 argv，会导致 `rg` 永远“没有 pattern”），`llvm-strip --strip-unneeded` 后 4.9 MB | Unlicense OR MIT |
| `libgit.so` | Git 2.98.0 源码（github.com/git/git） | `native/iec/scripts/optional/build_git.sh`：`-fPIC` 编译 git.o + builtin + libgit.a，`llvm-objcopy --redefine-sym main=iec_git_main`，再链 IEC shim 与静态 zlib/PCRE2 成共享库（启用 `NO_OPENSSL=YesPlease`，不链接 OpenSSL/libcurl）；只导出 `iec_git_main` | GPL-2.0 |
| `libgit-remote-http.so` | Git 2.98.0 的 `remote-curl.c` + `http.c` + `http-walker.c` | 同上脚本，入口 `iec_git_remote_http_main`；同时供 `git-remote-http` 与 `git-remote-https` 两个启动器使用，静态链 libcurl/GnuTLS 3.8.14/Nettle 3.10.2/GMP 6.3.0/zlib（默认 `GIT_TLS_BACKEND=gnutls`，支持后量子混合 TLS 1.3） | GPL-2.0；静态依赖见 `LICENSES/curl.txt`、`LICENSES/gnutls.txt`、`LICENSES/zlib.txt` |
| `libpython.so` | CPython 3.12.16 | `native/iec/scripts/optional/build_python.sh`，静态扩展转为共享对象，入口 `Py_BytesMain` / `iec_pip_main`；`_bz2` 来自本机编译的 `libbz2.a`，`lxml`（`etree`/`_elementpath`/`builder`/`objectify`/`sax`）静态链入 `libxml2.a`/`libxslt.a`/`libexslt.a`，`Pillow`（`_imaging`/`_imagingft`/`_imagingmath`/`_imagingmorph`/`_webp`）静态链入 `libjpeg.a`/`libwebp*.a`/`libfreetype.a`，另由 [extensions.sh](../native/iec/scripts/optional/python-ohos/extensions.sh) 从源码静态编入 `regex`、`pyahocorasick`、`msgspec`、`xxhash`、`brotli` 和 `lz4`，其余原生扩展与运行依赖见 [packages.lock](../native/iec/scripts/optional/python-ohos/packages.lock)，标准库保留 `ensurepip` 并补 `_bundled` pip wheel，且内置 `lxml`/`typing_extensions`/`python-docx`/`Pillow`/`openpyxl`/`et_xmlfile`/`XlsxWriter`/`python-pptx`/`pypdf`（`python3 -m venv` 可用，且清掉 macOS 的 `._*` 文件） | PSF-2.0 |
| `libcurlcmd.so` | curl 8.24.0 命令行 | `native/iec/scripts/optional/build_curlcmd.sh`，复用 libcurl + GnuTLS 3.8.14 静态库 | curl / LGPL-2.1-or-later |
| `libopensslcmd.so` | OpenSSL 3.5.10 CLI | `native/iec/scripts/optional/build_opensslcmd.sh`；`build_openssl.sh` 把 `--openssldir` 固定为 `/etc/ssl`（曾经编进构建机的 `/Users/...`，导致 `openssl req`/`ca` 找不到配置），运行时的真实配置由 `rawfile/harmony/openssl.cnf` 落到 `<sysroot>/certs/openssl.cnf`，`OPENSSL_CONF` 指向它 | Apache-2.0 |
| `libjqcmd.so` | jq 1.8.2 + oniguruma 6.9.10 | `native/iec/scripts/optional/build_jq.sh` | MIT / BSD-2-Clause |
| `libqemu-aarch64.so`（ARM64 的 `linux` 命令和 ELF 自动分派） | QEMU 11.2.0，GLib 2.90.3、libffi 3.4.6、PCRE2 10.50、proxy-libintl 0.5 | [隔离构建](../native/iec/scripts/optional/build_linuxuser.sh)应用 [Linux User 补丁](../native/iec/scripts/optional/linuxuser/qemu.patch)并链接 IEC 入口，仅启用 TCI。musl 测试数据不随 HAP 安装 | QEMU 整体 GPL-2.0，各依赖见[第三方声明](../THIRD_PARTY_NOTICES.md) |
| `libwasmcmd.so`（`wasm`，仅 `arm64-v8a`） | WAMR 2.4.6、SIMDe 0.8.2 | `native/iec/scripts/optional/build_wasm.sh` 静态编入快速解释器、`libc-wasi`（WASI Preview 1）、SIMDe 头文件和本项目 Python 桥；补丁见 `native/wasm/`。启用定宽 SIMD、WASI 线程与多模块支持，不启用 JIT、AOT、`libc-builtin` 或 WAMR Socket 扩展；受控 TCP 由本项目单独实现 | Apache-2.0 WITH LLVM-exception、MIT、CC0-1.0 等，见 `LICENSES/wamr.txt`、`LICENSES/simde.txt` |
| `harmony_wasm.node`（仅 `arm64-v8a`） | WAMR 2.4.6 与 `native/wasm-node/` | `native/wasm-node/build.sh` 复用并校验同一 WAMR 源码包，单独应用 `wasm-node.patch`，用匹配的 Node 头文件编译 C N-API v9 插件；仅用解释器，不链接 `libc-wasi`，不使用 V8 的 Wasm 引擎 | MIT / Apache-2.0 WITH LLVM-exception，见 `LICENSES/wamr.txt` |
| `libwasmtools.so`（仅 `arm64-v8a`） | WABT 1.0.42、Binaryen version_134.a（含 FP16） | `native/iec/scripts/optional/build_wasm_tools.sh` 从源码编译，`native/wasm-tools/` 提供 IEC 入口和裁剪脚本；`wat2wasm`、`wasm2wat`、`wasm-validate`、`wasm-objdump`、`wasm-strip` 和 `wasm-opt` 共用一份库，详见 [WASM-TOOLS.md](WASM-TOOLS.md) | Apache-2.0 / MIT，见 `LICENSES/wabt.txt`、`LICENSES/binaryen.txt`、`LICENSES/binaryen-FP16.txt` |
| `libbccmd.so` | GNU bc 1.07.1 | `native/iec/scripts/optional/build_bc.sh` | GPL-3.0 |
| `libgrepcmd.so` | GNU grep 3.12（静态链 PCRE2 10.50） | `native/iec/scripts/optional/build_grep.sh`，入口 `iec_grep_main` / `iec_egrep_main` / `iec_fgrep_main` | GPL-3.0；静态依赖见 `LICENSES/pcre2.txt` |
| `libnc.so`、`libhexdump.so`、`libdiff.so` | 本仓库 `native/iec/scripts/optional/cmd_*.c` | `native/iec/scripts/build_extra_commands.sh` | MIT |
| `libopenssh.so` | OpenSSH Portable 10.7p1（`ssh`、`scp`、`sftp`、`ssh-keygen`、`ssh-agent`、`ssh-add`、`ssh-keyscan`） | `native/iec/scripts/optional/build_openssh.sh`，每个命令独立入口，共享静态链接的 libcrypto 和 zlib | BSD-style |
| `liblesscmd.so` | less 668 | `native/iec/scripts/optional/build_less.sh`，静态链 ncursesw | Less License |
| `libvimcmd.so` | Vim 9.2.1547（small） | `native/iec/scripts/optional/build_vim.sh`，入口 `iec_vim_main`，运行时单独打包 | Vim License |
| `libtreecmd.so` | tree 2.2.1 | `native/iec/scripts/optional/build_tree.sh` | GPL-2.0 |
| `libsqlite3cmd.so` | SQLite 3.55.0 | `native/iec/scripts/optional/build_sqlite3.sh` | Public domain |
| `librsynccmd.so` | rsync 3.5.3（bundled popt） | `native/iec/scripts/optional/build_rsync.sh` | GPL-3.0 / MIT |
| `libxzcmd.so` | XZ Utils 5.8.5 | `native/iec/scripts/optional/build_xz.sh` | Public domain / LGPL-2.1+ |
| `libzstdcmd.so` | zstd 1.5.7 | `native/iec/scripts/optional/build_zstd.sh` | BSD-3-Clause |
| `libbzip2cmd.so` | bzip2 1.0.8 | `native/iec/scripts/optional/build_bzip2cmd.sh` | bzip2-1.0.8 |
| `libshfmtcmd.so` | shfmt 3.10.0（commit `392da98b03853d889822bc2f62d61f4f92f37fa4`） | `native/iec/scripts/optional/build_shfmt.sh` | BSD-3-Clause |
| `libyqcmd.so` | yq 4.44.6（commit `4839dbbf80445070a31c7a9c1055da527db2d5ee`） | `native/iec/scripts/optional/build_yq.sh` | MIT |
| `libbatcmd.so` | bat 0.25.0（commit `25f4f96ea3afb6fe44552f3b38ed8b1540ffa1b3`） | `native/iec/scripts/optional/build_bat.sh`，cargo `--locked` | MIT OR Apache-2.0 |
| OpenHarmony Go 工具链 | [Go 1.27.5 官方源码](https://go.dev/dl/go1.27.5.src.tar.gz)（SHA-256 `72b8bac669666b1a72706f0703babf8936f316183afd4cdc479adb2a59b34779`） | `native/iec/scripts/optional/fetch_go_ohos.sh` 校验源码并应用[本地补丁](../native/iec/scripts/optional/go-ohos/)，供 gh、git-lfs、shfmt 和 yq 使用。升级时先移走旧的 `native/iec/build/go-ohos`，再运行 `go-ohos` 阶段。 | BSD-3-Clause |
| `libghcmd.so` | GitHub CLI 源码 | `native/iec/scripts/optional/build_gh.sh`，Go c-shared，入口 `iec_gh_main`；必须用 OpenHarmony Go 工具链（`GOOS=openharmony`，见 `fetch_go_ohos.sh`）产出 TLSDESC，stock Go 的 initial-exec TLS 会被鸿蒙 musl 拒绝 dlopen | MIT / Go BSD-3-Clause |
| `libgitlfscmd.so` | Git LFS 源码 | `native/iec/scripts/optional/build_gitlfs.sh`，Go c-shared，入口 `iec_gitlfs_main`；同样要求 OpenHarmony Go 工具链（TLSDESC） | MIT / Go BSD-3-Clause |

> `libgit.so` 静态链接了 zlib 1.4 与 PCRE2 10.50（启用 `NO_OPENSSL=YesPlease`，不链接 OpenSSL/libcurl）；`libgit-remote-http.so` 额外静态链接了 libcurl 8.24.0 与 GnuTLS 3.8.14（含 Nettle 3.10.2、GMP 6.3.0、libtasn1 4.21.0 和 leancrypto 1.9.1，支持后量子混合 TLS 1.3，不再链接 OpenSSL）。构建 leancrypto 需在宿主上安装 Meson 和 Ninja。它们不单独随包分发；组件来源及许可见 `LICENSES/gnutls.txt`，LGPL、leancrypto 聚合/BSD/GPLv2 及其他引用的许可证全文均已随包提供在 `LICENSES/`。

## 数据归档

| 包里文件 | 来源 | 说明 |
| --- | --- | --- |
| `official-engine.tar.gz` | `@deepseek-ai/dsh@0.4.0-rc.2`，npm 官方发布物 | 按 `scripts/engine-ship-files.txt` 裁剪并加入鸿蒙原生插件。执行引擎的宿主 Node 须满足 `^24.22.3` 或 `>=26.13.1`。已验证宿主 Node 26.15.1 下 `--jitless` 的 SDK / Web 配置分别为 132 / 347 项。目标 Node 另由 `native/iec/scripts/lib/node-version.sh` 指定。 |
| `npm.tar.gz` | Node.js v26.15.1 源码树里的 `deps/npm`（npm 11.21.3） | `build_node.sh` 打包；**构建产物，不进入版本库**。`pack-native.sh` 缺少本次构建产物时直接失败，不再复用仓库旧副本；审计时按上文规则比较整理后的 tar，缺源产物时跳过 |
| `python-stdlib.tar` 内的 `pocket_wasm.py`（ARM64） | 本仓库 `native/wasm/python/`（MIT） | `build_python.sh` 安装纯 Python 绑定，以 `ctypes` 调用 `libwasmcmd.so`，没有另附原生扩展或 WAMR 副本，见 [WASM-PYTHON.md](WASM-PYTHON.md) |
| `wasm-bridge.tar.zst`（ARM64） | 上述 `harmony_wasm.node`、本仓库的 `wasm-node.cjs`、组件命令与 jsco 0.2.0-preview.0（Apache-2.0 WITH LLVM-exception） | `native/wasm-component/stage.py` 校验 npm 归档，裁剪出仅接受字节的 `jsco.mjs`，移除 CLI、外部读取和动态宿主加载，修正 `wasmInstantiate`；上游 `LICENSE` 与 `THIRD-PARTY-NOTICES.TXT` 原样保留在 `harmony/component/`。见 [Node 兼容层](WASM-NODE.md) 和 [组件运行器](WASM-COMPONENT.md) |
| `wasm-cc.tar.zst`（ARM64） | YoWASP Clang 21.1.4-3；LLVM、wasi-libc 对应提交及许可见 [WASM-CC.md](WASM-CC.md) 和 [wasm-cc.txt](../LICENSES/wasm-cc.txt) | `native/iec/scripts/optional/build_wasm_cc.sh` 校验 npm 归档，`native/wasm-cc/package.py` 只取 `llvm.core.wasm`（改名 `llvm.wasm`）、头文件、`crt1.o`、libc、libc++、libc++abi 和 compiler-rt builtins，等长重映射上游构建路径，配本仓库的 Python 驱动 `wasm-cc` / `wasm-c++`；不打包上游 JS 或运行 npm 脚本 |
| `node_modules/@vscode/ripgrep` | 本工程自写的兼容包（MIT） | 上游包只做「找到 rg 路径」这一件事，且会 require 平台预编译包；这里换成把 `rgPath` 指向 `<sysroot>/bin/rg` 的 8 行模块 |
| `assets/cacert.pem` | Mozilla CA 根证书集 | 纯数据，编译进 `libiec_server.so` |
| `node_modules/@deepseek-ai/dsh-harmony-compat` | 本仓库 `plugins/harmony-compat`（MIT） | 内容与 `entry/src/main/resources/rawfile/tools/harmony-compat/` 一致：随 HAP rawfile 分发、启动时优先同步进 profile（旧引擎归档里的副本只当兜底，仅用于兼容旧包）。`scripts/pack-native.sh` 已不再把插件复制进引擎归档，避免插件改动改变归档字节、进而换运行时版本 |
| `node_modules/@local/dsh-harmony-terminal` | 本仓库 `plugins/dsh-harmony-terminal`（MIT） | 原生终端 tab 插件，随 HAP rawfile 分发、启动时同步进 profile |
| `node_modules/@local/dsh-harmony-browser-v7` | 本仓库 `plugins/dsh-harmony-browser` | 浏览器插件，启动时由 `NativeRuntime.installBrowserPlugin` 从 `tools/harmony-browser/` 同步到 Web profile，桥接限制见 [BROWSER.md](BROWSER.md) |
| `entry/src/main/resources/rawfile/harmony/extra-ca.pem` | 用户自行提供，**不随仓库分发** | 可选附加 CA，用于会拦截 HTTPS 的开发环境；公开构建保持缺省 |

## 构建工具（不随包分发）

以下工具用于构建、宿主测试或审计，不进入 HAP。

- [TypeScript](https://www.npmjs.com/package/typescript) 由 [package.json](../package.json) 固定。宿主测试用 `createProgram` 检查核心模块，用 `transpileModule` 加载桥接代码。升级时核对这两个接口和 CommonJS 输出目录。
- [Grype](https://github.com/anchore/grype) 的版本与 Linux x86_64 归档摘要固定在 [scan-sbom.sh](../scripts/scan-sbom.sh)，用于扫描 CycloneDX 清单。
- Actions 构建 HAP 使用的 DevEco Command Line Tools 和 HarmonyOS SDK 版本分别由 [sdk.json](../scripts/ci/sdk.json) 的 `tools` 和 `sdk` 固定。下载时校验分片、归档和华为签名，构建时核对 SDK 版本、API 和 Release 状态。两项版本均进入 SBOM 的 `pocket:build`。
- OpenHarmony clang 15 工具链与 sysroot（华为官方，`repo.huaweicloud.com` 与 DevEco SDK）；
- LLVM 22 驱动、libc++ 22 头文件（Ubuntu 26.04 的 `clang-22`、`libc++-22-dev` 等包）；
- 宿主机 GCC 15、CMake、Ninja、Python、Node（只在 WSL 里跑脚本）。
- WSL 中的 Docker 与全新 `ubuntu:24.04` 容器内由脚本下载、SHA-256 校验的 Zig `0.17.1`：仅用于构建 libghostty-vt 静态库，不随包分发（见 `native/terminal/libghostty-vt/README.md`）。

关于 libc++：编译 `libnode.so` 与三个 `.node` 插件用的是 **libc++ 22 的头文件，并把 `_LIBCPP_ABI_NAMESPACE` 设为 `__n1`**（V8 需要 `<ranges>`；随包的 `libc++_shared.so` 只导出 `std::__n1` 符号）。头文件与运行库的命名空间必须一致：用默认 `__1` 头文件编出来的产物，在真机上 `dlopen` 会报 `_ZNSt3__119__shared_weak_count14__release_weakEv: symbol not found`。没有链接任何非官方 libc++ 库文件。

### LibreOffice 运行时（构建产物，不进入版本库）

- 源码：LibreOffice core `4f8889f928840ed79f608083640e178becc96292`，源码包 SHA-256 `bbdf40253c7789cf6847aceb4638cbd4339a12a392ec171fd5972bfd48ef4575`；
- 移植补丁：Harmony-LibreOffice `3c4c0a9a2b79879704d6f7ba1b40c3b05ad6a93c`；worker 与 core 补丁：dsh-libreoffice-kit `103dba4b8ac104f1fed096b6adc534057419f56a`；
- 本仓库的 Core 补丁按 `native/libreoffice/build.sh` 中的顺序应用。worker 和内嵌 Kit 分别使用 `native/libreoffice/worker-ohos.patch` 和 `scripts/engine-patch/libreoffice-ohos.mjs`；
- 工具链与步骤：`native/libreoffice/`，说明见 [LIBREOFFICE-OHOS-BUILD.md](LIBREOFFICE-OHOS-BUILD.md)；
- 许可证：MPL-2.0（`LICENSES/MPL-2.0.txt`），运行时目录内含 LibreOffice 自带的 `LICENSE`/`NOTICE`。

## 已知未纳入的组件

- 其余第三方原生库没有随包；后续新增组件同样必须从源码编译，并同步更新本表与 `scripts/audit-sources.sh`。

### 运行时安全补丁

- CPython 3.12.16 的补丁按 [cpython-security.lock](../native/iec/scripts/optional/python-ohos/cpython-security.lock) 顺序从上游提交下载并校验 SHA-256。只应用 `Lib`、`Modules`、`Python` 的运行时代码，补丁副本和编译目录按锁文件摘要隔离。libxslt 1.1.45 另应用 [GNOME MR 77](https://gitlab.gnome.org/GNOME/libxslt/-/merge_requests/77)，与 Debian 1.1.45-0.1 的 77.diff 摘要一致。
- [security-deps.json](../scripts/security-deps.json) 锁定 npm、pnpm 与引擎随包依赖的版本和 SHA-512。打包在临时树中校验原版本、下载并校验 npm 官方归档，随后适配 tar 8 的 Web Streams 接口，再生成引擎逐文件清单。npm 的打包和来源审计都用 [stage-npm.sh](../scripts/stage-npm.sh) 从同一份 Node 源码产物重放这些步骤。
- 更新原生依赖时使用新的构建目录和 sysroot，避免复用旧的静态库或阶段完成标记。V8 自带的私有 zlib 和 Node 主库的 zlib 分别核对，不能用 IEC 的版本号推断两者。
