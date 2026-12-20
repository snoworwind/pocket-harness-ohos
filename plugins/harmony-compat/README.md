# @deepseek-ai/dsh-harmony-compat

DeepSeek Harness（当前适配 `0.3.0-rc.2`，沿用 `0.2.2-rc.1` 起的 volatile 设置投影机制）的鸿蒙适配插件（Host 半 + Web Client 半）。

## 提供的开关与能力

Host 半在设置页注册四个布尔开关（全部默认 `false`）：

- **鸿蒙适配 / 后台保活**（`keepAlive`，默认 `false`）；
- **显示系统状态栏与底部手势条**（`showSystemBars`，默认 `false`，即保持沉浸式全屏）；
- **允许 Agent 浏览器访问局域网/内网地址**（`browserAllowIntranet`，默认 `false`）；
- **允许 Agent 浏览器访问全部私有地址**（`browserAllowAllPrivate`，默认 `false`）。

Client 半同时提供鸿蒙交互适配：上报当前浮层状态以配合系统返回手势优先级处理，以及调整选区引用浮层位置避让原生工具栏。

Host 把开关值镜像到 `$DSH_HOME/harmony-native.json`。`Index.ets` 定期通过 `NativeRuntime.readUiFlags()` 一次读取 `keepAlive` 和 `showSystemBars`，缺失时均按 `false` 处理。开启保活后才请求定位权限并尝试启动连续任务，关闭时停止任务。系统栏开关仅改变状态栏和导航栏的可见性，窗口保持全屏。浏览器网络开关由 `readBrowserNetworkFlags()` 单独读取。

## 文件镜像

| 项 | 值 |
| --- | --- |
| 路径 | `$DSH_HOME/harmony-native.json`（应用里是 `filesDir/harness-home/harmony-native.json`） |
| 内容 | `{"keepAlive":false,"showSystemBars":false,"browserAllowIntranet":false,"browserAllowAllPrivate":false}`，单行 JSON；其它字段（如 `autoReview`、`browserAgent`）原样保留 |
| 时机 | 插件挂载时写一次；之后每次 Loader 提交这些字段的新值都重写 |
| 原子性 | 先写同目录 `<file>.<pid>.<rand>.tmp`，再 `rename` 覆盖目标文件 |
| 失败 | 仅 `ctx.logger.warn`，不阻塞设置写入 |

Host 用 `@deepseek-ai/dsh-home-paths` 的 `dshHomePath()` 解析 home：
`$DSH_HOME`（空/全空白视为未设置）优先，否则 `~/.dsh`。

## 设置如何注册（与最初设想的差异）

DSH 没有 `settings.register(namespace, schema)` 这样的 API。真实实现是：

- `@deepseek-ai/dsh-settings` 的 `SettingsForms.describe()` 遍历当前 profile 的每个
  活动 entry，取 `entry.fiber.runtime.Config` 里带 `.volatile()` 的字段投影成表单；
- 命名空间就是 `entry.options.id`（`@deepseek-ai/dsh-settings/lib/index.js:436-451`）；
- 只有带 `.volatile()` 的字段会出现在表单里（`volatileForm()`，同文件 `:122-131`），
  解析后该字段变成一个冻结的 `{ get() }` 引用（schemastery `lib/index.mjs:235-238`、`:265-275`；
  cosmokit `lib/index.js:102-109`）；
- 值变化由 Loader 原地提交并 `emit("loader/volatile-update", paths)`
  （`@deepseek-ai/cordis-plugin-loader/lib/index.js:523-556`，事件在 `:553`）。

因此：

- Host 的 `Config = z.object({ keepAlive: z.boolean().default(false).volatile(), showSystemBars: z.boolean().default(false).volatile(), browserAllowIntranet: z.boolean().default(false).volatile(), browserAllowAllPrivate: z.boolean().default(false).volatile() })`；
- **profile entry id 必须叫 `harmony-native`**，命名空间才会是 `harmony-native`；
- Client 用 `ctx.configForms.get("harmony-native")`、`form.set(...)` 读写上述字段。

包名为 `@deepseek-ai/dsh-harmony-compat`。壳层插入行、插件自带的 `cordis.patch.yml` 和 `lib/client.js` 使用同一个设置命名空间 `harmony-native`。

Host 还调用了 `settings.configure({ auto: false }, ctx.fiber)`，避免设置页同时
再生成一份自动配置页（与 `dsh-client-locale`、`dsh-client-ui-settings` 的 Host 半一致）。

## 应用如何激活插件

1. `NativeRuntime.installHarmonyPlugin()` 在启动时从 `rawfile/tools/harmony-compat/` 同步包文件到 `$DSH_HOME/profiles/web/node_modules/@deepseek-ai/dsh-harmony-compat/`。仅当 rawfile 同步不可用时才尝试旧引擎归档中的副本。
2. 壳层清理 profile 中旧的 bundles 登记，并在 `$DSH_HOME/profiles/web/cordis.patch.yml` 中补入可编辑的插件配置。

```yaml
- insert:
    - id: harmony-native
      name: '@deepseek-ai/dsh-harmony-compat'
```

`dsh-client-modules` 读取包的 `dsh.client.platform` 和 `exports["./client"]`，向 Web 提供 `/plugins/@deepseek-ai/dsh-harmony-compat/client.js`。

维护时同步更新 `plugins/harmony-compat/` 和 `entry/src/main/resources/rawfile/tools/harmony-compat/`，在仓库根目录运行 `node --test tests/harmony-plugin-rawfile.cjs`。独立调试时确保 web profile 可以按包名解析插件，并使用上面的插入行。无需修改引擎依赖清单或额外传入引擎归档里的补丁路径。

`dsh.client.inject` 声明了 `@deepseek-ai/dsh-client-locale`、`@deepseek-ai/dsh-client-ui-settings`、
`@deepseek-ai/dsh-client-ui-settings-general`，保证 `locale`/`configForms` 服务与
`settings.general.item` 槽位在本模块之前就绪（`ctx.slots.inject` 本身也会等槽位声明）。

## 文件

| 文件 | 作用 |
| --- | --- |
| `package.json` | ESM 包清单；`exports["./client"]` + `dsh.client` |
| `cordis.patch.yml` | profile 插入行 |
| `lib/index.js` | Host：`Config`、`loader/volatile-update` 监听、原子镜像 |
| `lib/client.js` | 浏览器模块：locale 字典、`settings.general.item` 开关、返回手势浮层状态与引用浮层适配 |

## 验证

```bash
node --check lib/index.js
node --check lib/client.js
```

浏览器端只能在真实 Web UI 里验证：设置 → 通用应出现对应开关项；
切换后 `$DSH_HOME/harmony-native.json` 内容跟随变化，应用与浏览器策略层据此生效。
