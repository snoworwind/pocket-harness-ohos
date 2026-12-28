# Pocket Harness 0.3.0.0 升级至 DSH 0.4.0-rc.1

基线为 `main` 的 `2a49faf`，应用 0.2.3.6（31），DSH 0.3.0-rc.5。本次目标为 ARM64、应用 0.3.0.0（32）。[验证记录](VALIDATION.md#dsh-040-rc1)区分了宿主实测和待真机验收的项目。

## 兼容性与组件选择

对照[上游发布说明](https://github.com/deepseek-ai/deepseek-harness/releases/tag/dsh-v0.4.0-rc.1)、[官方 npm 包](https://www.npmjs.com/package/@deepseek-ai/dsh/v/0.4.0-rc.1)内的 `docs/upgrade-guide/v0.4.0-alpha.*/` 和新旧安装锁。以本次安装锁为准，382 个 `@deepseek-ai/dsh*` 包均为 0.4.0-rc.1，Cordis 为 4.3.0，pi-ai 为 1.12.0。

| 组件 | 适配与验证重点 |
| --- | --- |
| 启动与设置 | 保持 Web 主入口、SDK 入口和回环补丁。鸿蒙设置插件 0.1.1 的 Cordis 依赖更新至 `~4.3.0`。设置仍通过 `harmony-native` 和 `loader/volatile-update` 投影。 |
| 侧栏和 Agent 终端 | 终端插件 0.1.1 按新版网关注入 `remote:pluginManager` 和 `remote:terminal`，属性调用保留点号。禁用上游 `ui-sidebar-terminal`，保留 `terminal-controller`。 |
| 浏览器 | 插件 0.0.2 同步 `dsh-tools`。保持原插件名和标记目录，覆盖安装时可刷新受管副本。继续用 `ctx.agents.get` 核验调用方，用实时 Agent 和权限预设隔离聊天模式及未获授权的调用。 |
| 自动审核和辅助模型 | 保留显式开启机制。新版 Web 已提供辅助模型服务及自动审核任务配置，自动审核仍通过 `permissionPresets.registerAuto` 注册。 |
| 会话与工作区 | 随包带入 `session-search-sqlite` 的 SQL 资源和 `unicode-case-folding`。搜索使用 Node SQLite FTS5 和 zstd，索引位于 `$DSH_HOME/cache/session-search/`。壳层不自行迁移 JSONL 会话。 |
| 输入框和附件 | 保留回车偏好与输入法处理，新增停止后点击恢复队列回归。沿用上游图片尺寸重试和取消逻辑，鸿蒙补丁负责编码，保留无编码器时的限制。 |
| PTC | 适配 `scoped-repl` 直接处理顶层 `await` 的输入，保留无 JIT 类型擦除补丁和 IEC 子进程环境。验证 `inspect` 输出。 |
| 原生依赖 | Node 26.15.0 满足上游版本要求。LibreOffice Kit 仍为 0.2.5。node-pty、node-addon-require-builtin、node-addon-system 的源码包摘要未变。校验并复用 6 个 ARM64 扩展和 Office 资源，沿用 pnpm 10.34.9 及现有安全补丁。 |

## 已有配置的处理

升级会替换版本化运行时，保留 `harness-home`。壳层只维护自己的插件和登记行。若用户或第三方插件有以下配置，先备份原配置，再按对应上游指南检查。

- **辅助请求**。标题、时间线和模型翻译的自动选择可能改变接收内容的提供方和费用。需要沿用主模型时，检查各任务的 `config.model` 是否为 `primary`。自定义标题模型、时间线推理等级和旧翻译参数见 `auxiliary-models/guide.zh.md`。不要直接替换整条配置而丢失其它字段。
- **工具和预设**。上游移除了 Workflow 和 Ralph。自定义 patch 若仍引用这些包，需清理对应引用。PTC 不再接受旧的非默认执行模式，移除 `executionMode`、`scriptPersistence`、`replScoped`，用 `inspect()` 输出结果。旧的会话搜索工具参数需按 `session-search-service` 指南改用 `fields`。
- **第三方扩展**。检查 Agent 创建与恢复、`workspace/session-stop` 的会话列表、按 ID 选择工作区、Cordis 监听选项和关联服务键。壳层未调用已移除的 Agent 工厂。自定义压缩阈值需给摘要留出足够的输出空间。

## 构建和验收顺序

1. 在干净目录按[安装锁](../scripts/engine-install-lock.json)执行 `npm ci --ignore-scripts`。用独立的 `DSH_HOME` 导出 SDK 和 Web 配置，按[裁剪流程](../scripts/engine-prune/README.md)生成清单。校验锁、依赖闭包和全部补丁后再同步运行时版本。
2. 按[构建指南](BUILD.md#github-actions)在目标提交运行 Build HAP，核对实际构建计划、归档、原生扩展和资产审计。使用配套调试签名进行覆盖安装。
3. 在测试机保留旧版的会话、工作区、图片、设置和插件开关，停服后备份测试数据。分别验证首次解包和再次启动、旧会话的中英文搜索、多目录工作区、自动审核开关、浏览器权限、侧栏终端切换、队列恢复、截图上传、Office 预览和 PTC。复核日志中的插件错误、索引错误和 UI 阻塞。
4. 回退测试使用旧版应用及升级前的数据副本。保留升级后新增的数据，避免直接用旧引擎打开已迁移的存储或覆盖用户目录。
