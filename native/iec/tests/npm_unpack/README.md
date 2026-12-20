# npm 解包宿主测试（上游断言待移植）

`run.sh` 将 `harness.cpp` 与 `native/iec/common/archive_extract.cpp` 一同编译，调用 `IecExtractTar()` 后与参考解包树比较。`check.py` 固定断言 npm 10.9.3 和 2,697 个条目。当前 Node 26.15.0 携带 npm 11.21.3，旧断言无法验收当前包。

## 区分两份输入

- **Node 原始产物**　`run.sh` 默认读取 `native/iec/platform/ohos/har/src/main/resources/rawfile/tools/npm.tar.gz`。一键构建的产物位于 `$NATIVE_ROOT/iec/platform/ohos/har/src/main/resources/rawfile/tools/npm.tar.gz`，可用 `NPM_TAR` 指定。
- **应用随包产物**　`entry/src/main/resources/rawfile/tools/npm.tar.gz` 经过 `stage-npm.sh`、tar 规范化和 zstd 压缩，文件名保留历史后缀。两份归档都由构建生成，Git 不跟踪。核对随包版本应按[来源审计](../../../../docs/SOURCES.md)重放打包流程。不要把旧条目数套到随包归档上。

## 在仓库根目录复现旧测试

确认构建目录含原始 npm 归档。以下命令可用于诊断解包行为，固定版本或条目数的断言可能失败。`BSDTAR`、`CXX` 可指定工具路径，`IEC_NPM_TEST_VERBOSE=1` 打开详细日志。

```bash
NATIVE_ROOT=${NATIVE_ROOT:-/var/tmp/deepseek-harmony-native}
NPM_TAR="$NATIVE_ROOT/iec/platform/ohos/har/src/main/resources/rawfile/tools/npm.tar.gz" \
  bash native/iec/tests/npm_unpack/run.sh
```

依赖 `python3`、宿主 libarchive 运行库与 C++17 编译器；`bsdtar` 可选：

```bash
# Ubuntu
sudo apt-get install libarchive-tools libarchive13 python3 g++
# 没有 bsdtar 时会自动用 python3 的 tarfile 作参考解包（结果等价，只是少一个
# 独立实现交叉验证）；装了 bsdtar 则优先用它：
apt-get download libarchive-tools
dpkg-deb -x libarchive-tools_*.deb /tmp/la-tools
# 使用本地提取的工具时，在上面的测试命令前设置 BSDTAR=/tmp/la-tools/usr/bin/bsdtar
```

**不需要 libarchive 头文件**：被测核心与设备一致，是运行期
`dlopen("libarchive.so.13")`，不是链接 `-larchive`。因此宿主只要能加载
`libarchive.so.13`（或 `libarchive.so`）即可，harness 不需要 `libarchive-dev`。
`bsdtar` 只用来产出一棵独立的参考树。

退出码：

| 码 | 含义 |
| --- | --- |
| 0 | 全部 PASS |
| 1 | 有断言失败 |
| 77 | SKIP：缺 python3 / bsdtar / libarchive 运行库 / C++ 编译器（或 tar 不存在以外的环境问题） |

## 上游样本与旧版断言（npm 10.9.3）

| # | 用例 | 断言 |
| --- | --- | --- |
| 1 | 归档条目数 | `npm.tar.gz` 恰好 2697 个条目（目录 559 + 文件 2138） |
| 2 | 顶层结构 | 只有一个顶层目录 `npm/` |
| 3 | package.json | `npm/package.json` 的 `version` 为 `10.9.3` |
| 4 | 入口文件 | `npm/bin/npm-cli.js`、`npm/bin/npx-cli.js` 存在且非空 |
| 5 | 非压缩总量 | 解包后所有普通文件字节数之和 = 归档条目 size 之和（10,715,830 字节） |
| 6 | 参考树 | bsdtar 解出的条目路径集合与归档逐条一致 |
| 7 | 实现树 | harness 调 `IecExtractTar()` 解出的条目集合 / 总字节数与参考树一致 |
| 8 | 逐文件 | 固定种子抽 200 个文件 + 两个入口，与参考树比 sha256 |
| 9 | 完成标记 | 成功路径写出 `npm/.unpack-complete`，内容 `ok\n` |
| 10 | 截断 tar | 取前 1KB 的 tar 返回非 0，且不留 `.unpack-complete` 与 `npm-cli.js` |
| 11 | 只读目标 | 目标目录 `chmod 0555` 时解包返回非 0（root 下跳过） |

## 与现行设备运行时的差异

`harness.cpp` 模拟上游调用方写入和清理 `npm/.unpack-complete`。当前应用由 [NativeRuntime.ensure()](../../../../entry/src/main/ets/platform/NativeRuntime.ets) 并行解包运行时归档并检查整套 `.installed` 记录。宿主用例验证提取核心和旧标记协议，不覆盖 ArkTS 启动流程、设备文件系统或当前归档的安装校验。
