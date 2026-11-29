import { webview } from '@kit.ArkWeb';

// Agent 浏览器运行在 ArkWeb 的 incognito 容器里：cookie、localStorage、IndexedDB
// 与 DSH Web GUI 的默认 profile 隔离。清理时必须显式传 true，否则会清掉 GUI 的
// 同名数据（GUI 的登录 cookie 就在默认 profile 里）。
//
// 当前 ArkWeb SDK 没有命名 profile / storage partition 接口，无法同时保留多个
// 会话各自的容器；宿主在会话切换和关闭时调用本函数，保证下一个会话看不到上一个
// 会话的数据。会话内需要立即清理时也走这里。
export function clearAgentBrowserData(): void {
  try {
    webview.WebCookieManager.clearAllCookiesSync(true);
  } catch (error) { /* Web 尚未 attach 时忽略 */ }
  try {
    webview.WebStorage.deleteAllData(true);
  } catch (error) { /* Web 尚未 attach 时忽略 */ }
}
