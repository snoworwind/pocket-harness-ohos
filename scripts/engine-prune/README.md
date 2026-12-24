# 引擎裁剪

`../engine-ship-files.txt` 是随应用打包的官方引擎文件清单（路径相对 `node_modules`）。它由 sdk/web profile 的**插件表**反推得到，不是手工挑选，也不是单一包的 import 闭包。

## 为什么不用 import 闭包

早期版本只追 `@deepseek-ai/dsh-sdk-app` 的 import 图，结果漏掉了 `@deepseek-ai/dsh-base`：这个 profile bundle 是按名字解析的，不走 import。宿主侧 `--dump-config` 只剩 14 个插件，并报 `system-prompt`、`session-title-llm`、`hmr`、`tool-plugin-manager` 四个 patch 缺失——引擎能起，但能力残废。

## 现在的流程

1. `scripts/build-all-native-linux.sh` 的 `refresh_engine_ship_list` 在完整依赖树中分别用独立 `DSH_HOME` 导出 `sdk` 和 `web` 的 `--dump-config`。任一导出失败、产生 stderr 或缺少插件记录都会中止。旧的 `dump-full.sh` 只生成 SDK 配置。
2. `regenerate-ship-list.sh` 合并两份导出。`ship-from-dump.mjs` 遍历依赖，按 `filter.mjs` 等规则选择随包文件。生成器按 `node_modules` 相对路径列出文件。
3. `check-ship-list.mjs` 检查已登记包的文件完整性，成功后才替换有差异的清单。打包后再次对照完整树检查两份配置。

应用 0.2.3.4 对应的打包前清单有 640 个顶层包、14,397 行路径。此统计不含后续单独加入的 pnpm 等内容。[DSH 0.3.0-rc.5 验证记录](../../docs/VALIDATION.md#dsh-rc5-validation)中 SDK / Web 配置分别为 126 / 343 项。清单行数与配置项数使用不同口径。

## 校验

- `node scripts/engine-prune/check-ship-list.mjs <node_modules> <ship-list>`：清单里**已登记的包**必须在依赖树里完整（跳过规则与生成器一致）。整包不在清单里（其它平台的可选依赖）不算缺文件——那是「不随包分发」的决定。`pack-native.sh` 在打 tar 之前跑它，缺文件直接失败；
- `bash scripts/engine-prune/scan-binaries.sh` 按文件头检查意外进入清单的 ELF、PE 和 Wasm 二进制。
- `scripts/check-engine-dump.sh` 默认读取 `entry/src/main/resources/rawfile/tools/official-engine.tar.gz`。当 `$NATIVE_ROOT/official-engine/node_modules` 存在时才与完整依赖树做差异比较。核验最终 HAP 时先从包内提取引擎归档到独立目录，再将 `ENGINE_ARCHIVE` 指向提取文件的绝对路径。

```bash
# 在仓库根目录运行。未设置 ENGINE_ARCHIVE 时检查 rawfile 归档。
NODE=node bash scripts/check-engine-dump.sh sdk
NODE=node bash scripts/check-engine-dump.sh web
```

## 换版本时

依赖意外变化时先恢复匹配的锁文件与依赖树。确认要更新后，在已准备好前置阶段的 Linux 构建树中使用兼容的宿主 Node，保持 `NATIVE_ROOT` 一致。

```bash
bash scripts/build-all-native-linux.sh --only-step engine-deps --refresh-ship-list
git diff -- scripts/engine-ship-files.txt
```

检查差异后，按[构建指南](../../docs/BUILD.md)重建受影响的组件并完成 `sync-libs` 和 `pack`。仅在其余产物已匹配时直接运行 `bash scripts/build-all-native-linux.sh --only-step pack`。不要手改清单。

历史上 rc.5 升级 `@earendil-works/pi-ai` 时曾漏掉四个新文件，直到设备加载订阅插件才出现 `ERR_MODULE_NOT_FOUND`。配置核验通过后仍需测试受影响功能。
