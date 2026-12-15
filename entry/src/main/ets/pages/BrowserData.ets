import { webview } from '@kit.ArkWeb';

// Agent 浏览器运行在 ArkWeb 的 incognito 容器里：cookie、localStorage、IndexedDB
// 与 DSH Web GUI 的默认 profile 隔离。清理时必须显式传 true，否则会清掉 GUI 的
// 同名数据（GUI 的登录 cookie 就在默认 profile 里）。
//
// 当前 ArkWeb SDK 没有命名 profile / storage partition 接口，无法同时保留多个
// 会话各自的容器；切换会话默认保留页面与数据（方便切对话查看），宿主在关闭浏览器
// 或用户点击「清数据」时调用本函数清空 incognito 容器。
export function clearAgentBrowserData(): void {
  try {
    webview.WebCookieManager.clearAllCookiesSync(true);
  } catch (error) { /* Web 尚未 attach 时忽略 */ }
  try {
    webview.WebStorage.deleteAllData(true);
  } catch (error) { /* Web 尚未 attach 时忽略 */ }
}
