# 参考与差异

调研快照：2026-11-15。三个参考项目只用来确定方向：端侧执行核、能力隔离、移动端会话交互。本工程的 Agent Loop 不再自实现，改用官方 DeepSeek Harness。

| 参考项目 | 借鉴点 | 本工程取舍 |
| --- | --- | --- |
| [Guncat Work for hmos](https://github.com/zhubowen-bot/Guncat-Work-for-hmos) | ArkTS/ArkUI 工作台、端侧 IEC 执行核（Bettersh）、HAR 接入方式 | 复用其 IEC HAR（见 `native/iec`，保留上游 LICENSE），界面与业务代码本工程自写 |
| [Pocket Harness](https://github.com/snoworwind/pocket-harness) | 宿主能力边界、授权收口、运行状态恢复 | 不引入 Android WebView、Termux、Shizuku；审批与提问走官方 SDK 的宿主请求 |
| [DSH Go](https://github.com/ccch1mneyyy/dsh-Go) | 移动端会话、工具审批、任务停止 | 不移植 Flutter 与远程协议；停止语义按官方「无单轮取消」实现 |

## 与官方引擎的关系

以上表格记录 2026-11-15 的调研。应用 0.2.3.4 使用 npm 的 `@deepseek-ai/dsh@0.3.0-rc.5`，以 `--profile web` 启动。主界面由 ArkWeb 加载引擎输出的本地地址。仓库保留的 [JSON-RPC 适配](../entry/src/main/ets/core/OfficialRpc.ts)用于宿主测试与旧链路。

打包脚本会按 SDK 和 Web 配置裁剪依赖，并适配附件、启动缓存和输入框。引擎包含对应组件时还会处理 PTC 和 LibreOffice。修改明细见[第三方声明](../THIRD_PARTY_NOTICES.md#对上游-dsh-的修改)。

## 原生工具链

- HarmonyOS SDK / NDK：DevEco Studio 自带 `sdk/default/openharmony`（API 24，sysroot 与 CMake）。
- 一般工具使用 OpenHarmony clang。Node 26.15.0 及其原生插件使用 LLVM 22 和 libc++ 22 头文件，ABI 命名空间与 SDK 运行库的 `__n1` 对齐，见[工具链说明](../native/toolchain/README.md)。
- BetterSH 参考脚本在本仓库的 `native/iec/scripts/` 下，现行版本和固定摘要见[来源清单](SOURCES.md)。

## 许可

完整组件清单及各包许可证位置见[第三方声明](../THIRD_PARTY_NOTICES.md)。项目原创代码见 [LICENSE](../LICENSE)，执行核上游许可见 [BetterSH](../native/BETTERSH-LICENSE) 和 [Guncat](../native/GUNCAT-LICENSE)。再分发时还需按各组件许可提供相应源码和声明。
