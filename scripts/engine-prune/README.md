# 引擎裁剪

`../engine-ship-files.txt` 是随应用打包的官方引擎文件清单（路径相对 `node_modules`）。它由 sdk/web profile 的**插件表**反推得到，不是手工挑选，也不是单一包的 import 闭包。

## 为什么不用 import 闭包

早期版本只追 `@deepseek-ai/dsh-sdk-app` 的 import 图，结果漏掉了 `@deepseek-ai/dsh-base`：这个 profile bundle 是按名字解析的，不走 import。宿主侧 `--dump-config` 只剩 14 个插件，并报 `system-prompt`、`session-title-llm`、`hmr`、`tool-plugin-manager` 四个 patch 缺失——引擎能起，但能力残废。

## 现在的流程

1. `dump-full.sh`：在完整依赖树上跑 `dsh --profile sdk --dump-config`，得到 111 个插件（110 个包 + dsh 自身）；
2. `ship-from-dump.mjs`：以这些插件包为根，沿每个包 `package.json` 的 `dependencies` 递归取并集（peer/optional 也算），然后按规则列文件——跳过 `.d.ts`、`.map`、`.ts`、文档、locale、测试、`prebuilds/` 与真实二进制（`.node`/`.so`/`.dll`/`.exe`），保留全部 `package.json`；
3. `grow-ship-list.sh`：反复「打包 → 解到临时目录 → 宿主 Node 跑 dump」，把报错里缺失的包加入根集合，直到 `--dump-config` 退出码 0、插件数 ≥ 100、无 `cannot resolve` / `patch: entry not found`。

当前结果：584 个包 / 31342 个文件（rc.5，pi-ai 1.7.0），sdk 115 个插件、web 299 个插件，`--dump-config` stderr 为空。

## 校验

- `node scripts/engine-prune/check-ship-list.mjs <node_modules> <ship-list>`：清单里**已登记的包**必须在依赖树里完整（跳过规则与生成器一致）。整包不在清单里（其它平台的可选依赖）不算缺文件——那是「不随包分发」的决定。`pack-native.sh` 在打 tar 之前跑它，缺文件直接失败；
- `bash scripts/engine-prune/scan-binaries.sh`：按文件头判断，清单里没有 ELF/PE（`bin/` 下都是 JS 脚本）；
- `bash scripts/check-engine-dump.sh`：直接验证 **HAP 里那份归档**，而不是工作目录里的中间产物。

## 换版本时

升级 `@deepseek-ai/dsh`（或任何被裁剪包的依赖版本）后：

```bash
bash scripts/engine-prune/dump-full.sh          # 生成 sdk dump
bash scripts/engine-prune/regenerate-ship-list.sh <sdk-dump.yml> <web-dump.yml>
bash scripts/pack-native.sh                     # 内含清单一致性校验
```

`regenerate-ship-list.sh` 生成完会立刻用 `check-ship-list.mjs` 自检。不要手工改清单。

**教训**：清单是静态快照。rc.5 把 `@earendil-works/pi-ai` 从 1.5.2 升到 1.7.0，但清单没重生成，四个新文件没进归档；打包、启动都不报错，直到设备上加载 `llm-pi-ai` / codex / kimi 订阅插件才 `ERR_MODULE_NOT_FOUND`。漏包的表现只有两种：dump 告警/插件数下降，或者清单校验失败。
