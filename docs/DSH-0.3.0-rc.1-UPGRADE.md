# Pocket Harness 升级至 DSH 0.3.0-rc.1

2026-12-13 · 已完成 Node `26.15.0` + DSH `0.3.0-rc.1` 升级构建（应用 `0.2.0.0` / `versionCode` 15，运行时 `0.3.0-rc.1-732496f7a5fc`），全量宿主回归、产物审计与真机覆盖安装启动均已通过，详见[验证记录](VALIDATION.md)。基线为 `5223c02`（应用 `0.1.2.3`，运行时 `0.2.2-rc.5-8e1e5ca42124`）。首轮以 ARM64 真机为准，保留 Web 主入口和 SDK 兼容链路。

## 升级前的评估与计划（2026-12-13）

下文保留当时的评估、候选方案和实施顺序。文中的基线指 `5223c02`，完成情况以[rc.1 验收记录](VALIDATION.md#dsh-rc1-validation)为准。后续版本见[rc.2 升级记录](VALIDATION.md#dsh-rc2-validation)。

当时计划先验证 Node 26.15.0，再切换引擎。[官方发布说明](https://github.com/deepseek-ai/deepseek-harness/releases/tag/dsh-v0.3.0-rc.1)覆盖基线之后的变更。[目标 npm 包](https://www.npmjs.com/package/@deepseek-ai/dsh/v/0.3.0-rc.1)要求 Node `^24.22.3 || >=26.13.1`。基线的 Node 24.22.1 和调查时的 Windows Node 26.5.0 均未满足要求。WSL 宿主验证与 OHOS 交叉编译选用同一版本，Windows HAP 工具继续用其兼容版本。

### Node 选型

按 2026-12-13 的[官方版本列表](https://nodejs.org/en/download)和[支持时间表](https://github.com/nodejs/Release/blob/main/schedule.json)，26 是活跃 LTS，24 已进入维护期，27 尚处于 Alpha。两个 LTS 分支均在 12 月 9 日发布安全更新。24.22.3 是 DSH 对 24 系列的最低要求。优先验证 26 可多获得约一年的支持，也能减少下一次迁移的工作。

| 用途 | 版本 | 计划支持至 | 官方源码包 SHA-256 |
| --- | --- | --- | --- |
| 首选 | [26.15.0](https://nodejs.org/en/blog/release/v26.15.0) | 2029-04-30 | `8f9969be7f77b5814ac1981cd1f1c1b5bb1dce45f48f9d7632670f41611c648c` |
| 兼容备选 | [24.24.0](https://nodejs.org/en/blog/release/v24.24.0) | 2028-04-30 | `df65a3fd8b2fb1a1b17f6d5dcc20c17345f702794784f41f1ca531273c893180` |

[Node 26](https://nodejs.org/en/blog/release/v26.0.0) 引入新版 V8 和 Undici。对照两个候选版本的官方源码，仓库 `node-ohos/patches/` 的 0003–0005 原文上下文均匹配，0001 的部分上下文及 0002 的上下文有变化。选型时仅完成逐段文本比对，补丁试打与编译安排在后续构建阶段。若 26 在 OHOS 编译、重链、子进程或关键功能上遇到阻塞，用独立构建目录对照 24.24.0。只有确认问题特属于 26 且 24.24.0 通过同一套验收时，才采用备选方案。

## 已核实的差异

抽查了 npm 关键包并按发布元数据校验完整性，使用仓库的附件和两项启动缓存补丁函数在内存中试配。迁移指南位于目标包的 `docs/upgrade-guide/`，应在裁剪前查阅。

升级前的 Windows 基线有 263 项通过、64 项跳过、0 失败，fetch 补丁、重定向（含 HTTPS 降级端到端用例）、敏感信息和运行时清单检查均通过。这组结果仅覆盖旧基线。rc.1 的 HAP 构建和真机覆盖安装启动随后完成。

| 位置 | 目标版本与升级前基线的差异 | 实施决定 |
| --- | --- | --- |
| `native/toolchain/build-node24.sh`、`native/iec/scripts/optional/build_node.sh` | 外层脚本还试图替换旧的 v22 字符串，内层已经写死 v24.22.1 和对应摘要 | 统一版本和校验值，避免外层替换静默失效。重编 `libnode.so` 并生成配套 npm 归档 |
| `scripts/pack-native.sh`、`scripts/engine-patch/libreoffice-ohos.mjs` | `dsh-office-kit` 锁定 `libreoffice-kit@0.2.5`，脚本只接受 0.2.3。新版 `lib/index.js` 和 `lib/cli.js` 的字体函数增加了 platform 参数，旧 `nativePreview` 和 `legacyInputPath` 匹配点已变化 | 重做两处入口的 OHOS 适配，保留匹配次数断言。先测 worker 协议，再决定是否重编 LibreOffice |
| `scripts/engine-patch/attachment-pure-js.epilogue.js` | 5 个函数名仍能匹配，但 `createRequestImage` 新增 `policy, signal`，请求目标改为 `imageTargetBytes` 和 `maxImageBytes`。旧覆盖函数仍读 `target.maxBytes` | 保留上游缩小重试、取消和硬上限逻辑，优先只替换图像编码层。归一化阶段的 `policy.maxBytes` 仍有效，不能全局替换 |
| `scripts/engine-patch/boot-perf-cache.mjs` | 上游调整了同名包解析，两个缓存补丁仍能追加 | 保留启动缓存，分别核对关闭缓存、首次启动、命中缓存时的解析路径和插件集合 |
| `scripts/engine-patch/dedup-zod.mjs` | RC.1 候选树只含一份根级 Zod，旧脚本未改动文件。另已复现同版本不同内容的副本被误合并，见[验证记录](VALIDATION.md#zod-030-rc1) | 已移除旧脚本及 `scripts/pack-native.sh` 中的调用，改为只读脚本 `scripts/engine-patch/check-nested-deps.mjs` 报告嵌套副本及版本；移除后已重新对照 SDK 和 Web 配置（一致） |
| `NativeRuntime.ets`、`core/WebOrigin.ts` | `lib/bin.js` 仍在。Web 按 `webserver/entry-url` 事件输出多条候选地址，令牌插件仍提供 `dsh web` 标签 | 保留原启动参数做实测。只接受完整的本机回环登录 URL，验证分块输出、端口复用与脱敏 |
| `plugins/` 与 rawfile 副本 | 浏览器插件锁定旧 `dsh-tools`，兼容插件声明 Cordis `~4.1.0`，目标 DSH 依赖 `@deepseek-ai/cordis ~4.2.0`。React 19 和前端动态插件影响加载顺序 | 对照真实依赖调整 peer 范围，按下文逐项验收。保留现有新增设置行使用的 `settings.general.item`，上游仍支持此用法 |

## 当时的实施顺序

### 1. 冻结基线，建立隔离环境

- 保存旧版依赖锁、已验证的 HAP、原生库 ZIP、四份运行时归档及其摘要。保留旧 WSL 构建树，在单独的构建根准备候选版，导出指向同一绝对路径的 `NATIVE_BASE` 和 `NATIVE_ROOT`。先准备 OHOS SDK、LLVM 22、宿主 Node、其余命令库、LibreOffice 和 pnpm 等打包输入。跨系统同步使用 LF，排除 `build-cmake/`。
- 在旧版创建测试数据，覆盖长对话、图片、草稿、工作区、插件开关、权限预设和用户自定义 patch。停服后备份完整 `filesDir/harness-home/`、端口记录及相关偏好，记录 ArkWeb 原始 origin。只用副本测试，备份留在受控本地，禁止提交凭据、日志或会话内容。
- 在候选构建根用目标宿主 Node 安装干净的依赖树。保留锁文件与来源，后续用 `npm ci --ignore-scripts` 重现。不要在应用仓库根安装 DSH。

```bash
# WSL，NATIVE_ROOT 指向新的候选构建根，PATH 优先使用目标宿主 Node
set -eu
node -v
mkdir -p "${NATIVE_ROOT:?}/official-engine"
(
  cd "$NATIVE_ROOT/official-engine"
  npm init -y
  npm install --ignore-scripts --save-exact @deepseek-ai/dsh@0.3.0-rc.1
  npm ls @deepseek-ai/dsh @deepseek-ai/cordis @deepseek-ai/libreoffice-kit undici
)
```

### 2. 单独验证 Node 运行时

1. 按上表校验 `node-v26.15.0.tar.gz`。将 `native/toolchain/build-node24.sh` 和内层构建脚本的版本、校验值、源码和输出目录统一参数化，覆盖 `build-addons.sh`、`native/image-addon/build.sh`、`scripts/pty/build-node-pty.sh`、重链及 x86 构建脚本。检查实际使用的 WSL 源码和头文件版本。
2. 在干净源码树逐个试打补丁，区分已应用、需要移植和可移除三种情况。基线脚本会把试打失败统一记为 skipped，必要补丁未生效时应停止构建。优先核实 0002，真机检查 `process.execPath` 能经 IEC 启动子 Node，避免指向宿主 appspawn。保留 libc++ 22、`__n1`、IEC shim 与 `--jitless`。确认 `node_relink.py` 正确解析新版 Ninja 链接规则后，用改造后的构建脚本执行 `all`。更新打包脚本的 Node 版本，检查 `libnode.so` 入口符号及同次构建生成的 `npm.tar.gz`。先在基线构建副本里只替换这两个产物及 Node 版本声明，用旧引擎快照和旧清单做一次对照启动，隔离 Node 回归。
3. 切到新依赖树后核对 `require_builtin.node`、`system.node`、`pty.node`、`harmony_image.node` 的版本、路径、架构及加载结果。若使用通用 `build-addons.sh`，随后必须用专用 `scripts/pty/build-node-pty.sh` 覆盖暂存的 PTY，检查 `forkpty/openpty/posix_openpt/execvp` 均经 `--wrap`。确认设备端 Node 版本、npm、pnpm、子进程、终端输入和退出正常。

### 3. 重建 SDK 与 Web 文件清单

在仓库根执行以下步骤。先用独立空目录获取未裁剪配置，再用旧 profile 副本单独验证升级。宿主 dump 只检查配置解析，不能证明 OHOS 插件可加载。

```bash
set -eu
export NODE="$NATIVE_ROOT/host-node/bin/node"
export NM="$NATIVE_ROOT/official-engine/node_modules"
work="$(mktemp -d)"
for profile in sdk web; do
  mkdir -p "$work/$profile"
  ( cd "$NATIVE_ROOT/official-engine" &&
    DSH_HOME="$work/$profile" "$NODE" --jitless "$NM/@deepseek-ai/dsh/lib/bin.js" \
      --profile "$profile" --dump-config >"$work/$profile.yml" 2>"$work/$profile.err" )
  test -s "$work/$profile.yml"
  cat "$work/$profile.err"
done
bash scripts/engine-prune/regenerate-ship-list.sh "$work/sdk.yml" "$work/web.yml"
bash scripts/engine-prune/scan-binaries.sh
```

- 检查 `ship-from-dump.mjs` 对单引号 `name` 行的假设，若输出格式改变则改为结构化读取。核对实际解析的嵌套依赖、非可选 peer、前端 JS/CSS、语言包、`assets/office/SKILL.md` 和延迟加载的模型适配器。生成器与 `check-ship-list.mjs` 使用相同过滤规则，禁止手改清单。
- 逐一解释缺失依赖，排除平台预编译包、无扩展名 ELF 和不适用的 Linux glibc Office 后端。要求清单无缺失或过期文件、扫描无外来可执行文件。另比对完整树和最终归档的插件 ID、包名、启用状态及顺序。旧版的插件数只作参考，检查脚本无法发现整包漏列。

### 4. 移植补丁和壳层插件

**文档与图片**

- 将 `ENGINE_VERSION` 固定为 `0.3.0-rc.1`，同步 Office Kit 校验。检查 `lib/index.js`、`lib/cli.js` 的解析和辅助进程调用逻辑，确保均通过 `$IEC_SYSROOT/bin/dsh-office-worker` 进入 IEC，保留字体、可定位输入文件、无头渲染和错误诊断。以无图表的 DOCX、PPTX、含公式 XLSX 和 PDF 验证转换、渲染、重算与中文字体。保留已知 chart2 限制。
- 按上游 `office-tools-renamed-document` 指南检查旧配置的 `tool-office` 行及 `dsh-tool-office`，目标为 `tool-document` 和 `dsh-tool-document`。更新随包全局说明模板 `entry/src/main/resources/rawfile/agents/AGENTS.md` 中的用法，保留 `office` 技能，改用 `document_convert`、`document_render`、`document_recalculate`。不改用户工作区规则，遇到用户自定义覆盖时提示迁移。
- 对真实 RC.1 代码测试 EXIF 旋转、透明图、多图上传、缩小重试、取消和沙箱边界 fsync。覆盖软目标与硬上限不同的输入，原生插件缺失时仅允许合规原图透传，超限必须明确报错。

**Web 与三个壳层插件**

- 继续使用 `--profile web --port <port> --no-open` 和持久化端口。只监听 `127.0.0.1`，不自动启用远程配对、语音或额外权限。检查登录换 cookie、重连、端口冲突回退、超时错误和日志均不泄露登录凭据。使用 rawfile 的 `runtime-preload.cjs`、`fetch-polyfill.cjs` 验证真实 `import("undici")`。RC.1 的 `dsh-web-fetch-http` 依赖 `undici@8.12.4`，需实测 Web 抓取、SSE、取消和重定向。
- `harmony-compat` 验证设置表单、volatile 更新、保活和系统栏的持久化、返回手势与引用浮层。`dsh-harmony-terminal` 验证右侧栏插槽、终端和浏览器互切、原生覆盖位置、中文输入、关闭释放及主框架 nonce。新版 Web 仍有 `ui-sidebar-terminal` 行，继续按 ID 禁用，防止双终端。
- `dsh-harmony-browser` 保留仍存在的 `defineTool` 和 `ctx.tools.register`，用真实 Native 与 PTC 注册表分别测试调用和取消。PTC 下从 `run_code` 测试。缺少调用 agent、失效会话、未授权预设、权限查询异常或中途降权时拒绝操作。仅 `auto` 与 `danger-full-access` 可用，拒绝路径断言零取凭据、零连接。新安装默认不启用 auto-review，升级保留既有选择。
- 同步 `plugins/` 和 `entry/src/main/resources/rawfile/tools/harmony-{compat,terminal,browser}/` 中的对应文件。验证 `NativeRuntime.ets` 写入的 `profiles/web/cordis.patch.yml` 可重复执行且插件只加载一次，用户配置仍可编辑。检查旧 profile 自定义 Session、工具执行器和权限行，按 `session-store-package`、`tool-registry-roots` 指南处理，禁止整目录重置。

### 5. 打包和验收

1. 先修复 `scripts/check-engine-{archive,dump,web}.sh` 和有关审计脚本中强制 gzip 的读取逻辑。现有 `official-engine.tar.gz` 实际为 zstd，按魔数识别，兼容旧 gzip。让检查传递解包和 dump 的退出码，使用候选构建根和 `--jitless`。按实际 OHOS 插件核对 `audit-binaries.sh` 白名单，包含图片插件。
2. 执行完整 `bash scripts/pack-native.sh`，确认四个原生插件、pnpm、ripgrep 兼容包及锁文件齐全。由脚本同步运行时版本，禁止手改 `runtime-manifest.json` 的 `version`。执行 SDK/Web 归档对照，再从最终 HAP 抽取验证归档摘要一致。
3. 在 Windows 和 Linux/WSL 跑宿主回归，确认 Linux 执行 Windows 跳过的 POSIX 用例。Windows 使用 DevEco 命令行构建，WSL 运行 IEC 测试及产物审计。

```bash
node scripts/test.cjs
node scripts/test-fetch-polyfill.cjs
node tests/fetch-redirect.cjs
npm run secrets:scan
node scripts/runtime-manifest.mjs check
# WSL
bash native/iec/scripts/test_iec_native_host.sh
# Windows
node scripts/build.mjs --clean --strict-runtime-manifest
# WSL，在 HAP 构建后
bash scripts/audit-binaries.sh
bash scripts/audit-sources.sh
```

4. 用 debug 签名包在测试机分别跑全新安装、旧版覆盖安装、二次冷启动、回退四条路径。用 `hdc install -r` 覆盖安装，强停后启动 `EntryAbility`，检查 `IEC_LOGGER`、`DSH_TERM`、`THREAD_BLOCK`、`APP_FREEZE`。确认升级只重解包一次，Web 可用，会话可续聊，配置与工作区不丢失，授权边界不变。实测一次模型流式对话、审批与取消、文件编辑、rg、终端、图片、Office、浏览器及插件启停。记录未签名包体、解包和冷启动耗时，与[现有验证记录](VALIDATION.md)的约 3.27 秒解包、约 6 秒普通冷启动分开比较。

## 当时的回滚和发布条件

- **默认 JSONL** 先在副本上验证旧会话打开、续聊、重启、再次读取。保留升级前快照，回退前另存 RC 期间新增数据，避免覆盖新消息。不要假设旧引擎能读取新增事件。
- **显式启用 SQLite** 按目标包 `docs/upgrade-guide/v0.2.3-alpha.2/sqlite-event-rows/guide.zh.md`，旧库首次打开会从 schema 1 升到 3，旧引擎无法打开新版库。停服后备份整套数据库及相关文件，检查已移除的 `frameEvents` 配置。没有可恢复备份时阻止该 profile 首次迁移。
- **回退演练** 停服，保留失败现场，使用同签名、系统允许覆盖安装的版本号重建旧引擎与旧原生库配套 HAP。在启动旧引擎前恢复升级前数据副本，验证历史、设置、登录和工具。旧 runtime 会被清理，不能依赖目录切换。禁止以卸载清数据代替回退。
- **放行条件** 归档与完整树无未解释差异，宿主及真机关键路径全部通过，权限拒绝有效，回退成功。未通过则继续保留 `0.2.2-rc.5`。按实测结果更新 `docs/VALIDATION.md`、来源、架构、双语 README、第三方声明及 rawfile 副本。发版时再递增应用版本，执行 `node .githooks/secret-scan.mjs --history`。本次需重建原生库 ZIP 和未签名 ARM64 HAP，分别记录 SHA-256。
