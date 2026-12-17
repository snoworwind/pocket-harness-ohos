window.__ModuleLoader__.load({
	id: "@deepseek-ai/dsh-harmony-compat",
	factory: (require) => {
		var module = { exports: {} };
		// #region harmony-compat: 平台 UI 适配
		// 这些是给鸿蒙壳层用的页面适配：浮层状态上报（返回手势）和
		// 选区「引用文本」浮层位置修正。与终端 tab 无关，放在适配插件里。
		function installHarmonyUiCompat() {
			const bridge = function (op, payload) {
				try {
					if (window.top !== window) return;
					const nonce = window.__dshNonce;
					if (typeof nonce !== 'string' || nonce === '') return;
					console.log('DSH_TERM:' + nonce + ':' + JSON.stringify(Object.assign({ op: op }, payload)));
				} catch (error) { /* 控制台不可用 */ }
			};

			function watchOverlays() {
				if (window.__dshOverlayWatch) return;
				window.__dshOverlayWatch = true;
				let last = '';
				let sampleTimer = 0;
				const isVisibleOverlay = function (el) {
					if (!el || el.hidden || el.getAttribute('aria-hidden') === 'true') return false;
					if (typeof el.closest === 'function' && el.closest('[hidden], [inert], [aria-hidden="true"]')) return false;
					let node = el;
					while (node && node.nodeType === 1) {
						const cs = window.getComputedStyle(node);
						if (cs.display === 'none' || Number(cs.opacity) === 0) return false;
						if (node === el && (cs.visibility === 'hidden' || cs.visibility === 'collapse')) return false;
						node = node.parentElement;
					}
					const r = el.getBoundingClientRect();
					return r.width > 1 && r.height > 1;
				};
				const anyVisible = function (selector, pred) {
					const list = document.querySelectorAll(selector);
					for (let i = 0; i < list.length; i++) {
						if (isVisibleOverlay(list[i]) && (!pred || pred(list[i]))) return true;
					}
					return false;
				};
				const sample = function () {
					try {
						const nav = anyVisible(
							'[role=dialog][aria-label="导航"], [role=dialog][aria-label="Navigation"]',
							function (el) { return el.getAttribute('aria-modal') === 'true'; }
						);
						const dialog = anyVisible(
							'[role=dialog]:not([aria-label="导航"]):not([aria-label="Navigation"]), [role=alertdialog]',
							function (el) {
								return el.getAttribute('role') === 'alertdialog' || el.getAttribute('aria-modal') === 'true';
							}
						);
						const menu = anyVisible('[role=menu]');
						const right = anyVisible('[aria-label="收起右侧边栏"], [aria-label="Collapse right sidebar"]');
						const state = JSON.stringify({ nav: nav, dialog: dialog, menu: menu, right: right });
						if (state !== last) {
							last = state;
							bridge('ui', { nav: nav, dialog: dialog, menu: menu, right: right });
						}
					} catch (error) { /* 页面结构变化时静默 */ }
				};
				const scheduleSample = function () {
					if (sampleTimer) return;
					sampleTimer = window.setTimeout(function () {
						sampleTimer = 0;
						sample();
					}, 50);
				};
				const observer = new MutationObserver(scheduleSample);
				observer.observe(document.documentElement, {
					subtree: true,
					childList: true,
					attributes: true,
					attributeFilter: ['aria-modal', 'aria-expanded', 'aria-hidden', 'class', 'style', 'role'],
				});
				const pollTimer = window.setInterval(function () {
					if (document.hidden) return;
					sample();
				}, 300);
				sample();
				window.__dshOverlayWatchDispose = function () {
					observer.disconnect();
					window.clearInterval(pollTimer);
					if (sampleTimer) { window.clearTimeout(sampleTimer); sampleTimer = 0; }
					window.__dshOverlayWatch = false;
				};
			}

			function installQuoteToolbarFix() {
				if (window.__dshQuoteToolbarFix) return;
				window.__dshQuoteToolbarFix = true;
				let placing = false;
				let observedSurface = null;
				const surfaceObserver = new MutationObserver(function () {
					if (placing) return;
					place();
				});
				const ensureObserved = function (candidate) {
					const surface = candidate || document.querySelector('[data-text-interaction-surface]');
					if (surface === null || surface === observedSurface) return;
					surfaceObserver.disconnect();
					observedSurface = surface;
					surfaceObserver.observe(surface, {
						attributes: true,
						attributeFilter: ['style', 'aria-hidden'],
						childList: true,
					});
				};
				const place = function () {
					if (placing) return;
					try {
						const button = document.querySelector(
							'[data-text-interaction-surface] button[aria-label="引用文本"], '
							+ '[data-text-interaction-surface] button[aria-label="Quote text"], '
							+ 'button[aria-label="引用文本"], '
							+ 'button[aria-label="Quote text"]'
						);
						if (button === null) {
							ensureObserved(null);
							return;
						}
						const surface = button.closest('[data-text-interaction-surface]');
						ensureObserved(surface);
						if (surface !== null && surface.getAttribute('aria-hidden') === 'true') return;
						const selection = window.getSelection();
						if (selection === null || selection.rangeCount === 0 || selection.isCollapsed) return;
						const rect = selection.getRangeAt(0).getBoundingClientRect();
						if (rect.width === 0 && rect.height === 0) return;
						let node = surface || button;
						if (surface === null) {
							while (node !== null && node !== document.body) {
								const style = window.getComputedStyle(node);
								if (style.position === 'fixed' || style.position === 'absolute') break;
								node = node.parentElement;
							}
						}
						if (node === null || node === document.body) return;
						if (window.getComputedStyle(node).visibility === 'hidden') return;
						// 浮层的 top/left 相对 offsetParent（消息列），不能直接用视口坐标。
						const parent = node.offsetParent || node.parentElement;
						if (parent === null) return;
						const parentRect = parent.getBoundingClientRect();
						const width = node.offsetWidth || button.offsetWidth;
						const height = node.offsetHeight || 32;
						const gap = 8;
						let visibleBottom = window.innerHeight;
						const scrollRoot = node.closest('[data-conversation-scroll]');
						const composer = scrollRoot !== null ? scrollRoot.querySelector('[data-composer-seat]') : null;
						if (composer !== null) {
							const composerRect = composer.getBoundingClientRect();
							if (composerRect.height > 0
								&& composerRect.right > parentRect.left
								&& composerRect.left < parentRect.right) {
								visibleBottom = Math.min(visibleBottom, composerRect.top);
							}
						}
						let top;
						if (rect.bottom + gap + height <= visibleBottom) {
							top = rect.bottom + gap - parentRect.top;
						} else {
							top = rect.top - gap - height - parentRect.top;
						}
						let left = rect.left + rect.width / 2 - parentRect.left - width / 2;
						left = Math.max(4, Math.min(parentRect.width - width - 4, left));
						const topPx = Math.round(top) + 'px';
						const leftPx = Math.round(left) + 'px';
						if (node.style.getPropertyValue('top') === topPx
							&& node.style.getPropertyPriority('top') === 'important'
							&& node.style.getPropertyValue('left') === leftPx
							&& node.style.getPropertyPriority('left') === 'important'
							&& node.style.getPropertyValue('bottom') === 'auto'
							&& node.style.getPropertyPriority('bottom') === 'important') {
							return;
						}
						placing = true;
						try {
							node.style.setProperty('top', topPx, 'important');
							node.style.setProperty('left', leftPx, 'important');
							node.style.setProperty('bottom', 'auto', 'important');
							surfaceObserver.takeRecords();
						} finally {
							placing = false;
						}
					} catch (error) { /* 页面结构变化时静默 */ }
				};
				let t60 = 0;
				let t200 = 0;
				const schedulePlace = function (withSecondPass) {
					ensureObserved(null);
					if (t60) window.clearTimeout(t60);
					t60 = window.setTimeout(function () { t60 = 0; place(); }, 60);
					if (withSecondPass) {
						if (t200) window.clearTimeout(t200);
						t200 = window.setTimeout(function () { t200 = 0; place(); }, 200);
					}
				};
				const onDocEvent = function () { schedulePlace(true); };
				const onResize = function () { schedulePlace(false); };
				const docEvents = ['selectionchange', 'mouseup', 'touchend', 'scroll'];
				docEvents.forEach(function (name) {
					document.addEventListener(name, onDocEvent, true);
				});
				window.addEventListener('resize', onResize);
				ensureObserved(null);
				window.__dshQuoteToolbarFixDispose = function () {
					surfaceObserver.disconnect();
					docEvents.forEach(function (name) { document.removeEventListener(name, onDocEvent, true); });
					window.removeEventListener('resize', onResize);
					if (t60) { window.clearTimeout(t60); t60 = 0; }
					if (t200) { window.clearTimeout(t200); t200 = 0; }
					window.__dshQuoteToolbarFix = false;
				};
			}

			watchOverlays();
			installQuoteToolbarFix();
		}
		installHarmonyUiCompat();
		// #endregion
		var exports = module.exports;
		Object.defineProperty(exports, Symbol.toStringTag, { value: "Module" });
		let react_jsx_runtime = require("react/jsx-runtime");
		let _deepseek_ai_dsh_client_ui_primitives = require("@deepseek-ai/dsh-client-ui-primitives");
		//#region @deepseek-ai/dsh-harmony-compat/HarmonyRow.module.css
		const css = ".hmyCmp_row{border-bottom:.5px solid var(--dsw-alias-border-l2);justify-content:space-between;align-items:center;gap:24px;padding:16px 0;display:flex}.hmyCmp_title{color:var(--dsw-alias-label-primary);font-size:14px;font-weight:400;line-height:22px}.hmyCmp_description{color:var(--dsw-alias-label-secondary);margin-top:4px;font-size:12px;line-height:18px}";
		const tagId = "@deepseek-ai/dsh-harmony-compat/HarmonyRow.module.css";
		if (typeof document !== "undefined" && document.querySelector("style[data-plugin-css=" + JSON.stringify(tagId) + "]") === null) {
			const tag = document.createElement("style");
			tag.dataset.plugin = "@deepseek-ai/dsh-harmony-compat";
			tag.dataset.pluginCss = tagId;
			tag.textContent = css;
			document.head.appendChild(tag);
		}
		var HarmonyRow_module_css_default = {
			"description": "hmyCmp_description",
			"row": "hmyCmp_row",
			"title": "hmyCmp_title"
		};
		//#endregion
		//#region @deepseek-ai/dsh-harmony-compat/locales.js
		/** HarmonyOS adaptation copy, Chinese first. */
		const zh = {
			title: "鸿蒙适配 / 后台保活",
			description: "开启后，应用会在后台维持定位连续任务，降低被系统冻结的概率。",
			systemBarsTitle: "显示系统状态栏与底部手势条",
			systemBarsDescription: "关闭沉浸式全屏。开启后可以看到时间、电量与底部手势条，页面内容会整体让开这两条系统栏。",
			browserIntranetTitle: "允许 Agent 浏览器访问内网（不含本机回环）",
			browserIntranetDescription: "允许访问 10.x / 172.16-31.x / 192.168.x / 100.64.x / *.local 等局域网与内网地址，按当前权限预设放行。",
			browserAllPrivateTitle: "允许 Agent 浏览器访问全部内网地址（含本机回环）",
			browserAllPrivateDescription: "允许访问包含 127.0.0.1 / localhost / ::1 在内的全部内网地址（用于预览本机开发服务；仍禁止访问 DSH 自身与中继端口）。"
		};
		/** English copy, checked against the Chinese keys. */
		const en = {
			title: "HarmonyOS adaptation / Background keep-alive",
			description: "Keep location-based continuous tasks running in the background so the system is less likely to freeze the app.",
			systemBarsTitle: "Show system status and navigation bars",
			systemBarsDescription: "Leave immersive full screen. Enabling this shows the clock, battery and gesture bar, and the page is inset below them.",
			browserIntranetTitle: "Allow Agent browser intranet access (excluding loopback)",
			browserIntranetDescription: "Allow 10.x / 172.16-31.x / 192.168.x / 100.64.x / *.local intranet hosts under the active permission preset.",
			browserAllPrivateTitle: "Allow Agent browser all private & loopback addresses",
			browserAllPrivateDescription: "Allow all private addresses including 127.0.0.1 / localhost / ::1 for local dev servers (DSH and relay ports remain blocked)."
		};
		//#endregion
		//#region @deepseek-ai/dsh-harmony-compat/HarmonyRow.js
		/**
		* One settings row: localized title and description on the left, one switch
		* bound to a Host Config boolean field on the right.
		* @param props - copy hook, config-form hook, field name, copy keys, writer.
		* @returns the settings row element tree.
		*/
		function HarmonySwitchRow({ t, useConfig, field, titleKey, descriptionKey, setValue }) {
			const state = useConfig((value) => value);
			return (0, react_jsx_runtime.jsxs)("div", {
				className: HarmonyRow_module_css_default.row,
				children: [(0, react_jsx_runtime.jsxs)("div", { children: [(0, react_jsx_runtime.jsx)("div", {
					className: HarmonyRow_module_css_default.title,
					children: t(titleKey)
				}), (0, react_jsx_runtime.jsx)("div", {
					className: HarmonyRow_module_css_default.description,
					children: t(descriptionKey)
				})] }), (0, react_jsx_runtime.jsx)(_deepseek_ai_dsh_client_ui_primitives.Switch, {
					checked: state.value?.[field] === true,
					label: t(titleKey),
					disabled: state.status !== "ready" || !state.writable,
					onChange: (enabled) => {
						setValue(enabled);
					}
				})]
			});
		}

		/** Keep-alive row (background location continuous task). */
		function HarmonyRow(props) {
			return (0, react_jsx_runtime.jsx)(HarmonySwitchRow, {
				t: props.t,
				useConfig: props.useConfig,
				field: "keepAlive",
				titleKey: "title",
				descriptionKey: "description",
				setValue: props.setKeepAlive
			});
		}

		/** System bars row (leave immersive full screen). */
		function SystemBarsRow(props) {
			return (0, react_jsx_runtime.jsx)(HarmonySwitchRow, {
				t: props.t,
				useConfig: props.useConfig,
				field: "showSystemBars",
				titleKey: "systemBarsTitle",
				descriptionKey: "systemBarsDescription",
				setValue: props.setShowSystemBars
			});
		}

		/** Agent browser intranet access row (LAN / RFC 1918, excluding loopback). */
		function BrowserIntranetRow(props) {
			return (0, react_jsx_runtime.jsx)(HarmonySwitchRow, {
				t: props.t,
				useConfig: props.useConfig,
				field: "browserAllowIntranet",
				titleKey: "browserIntranetTitle",
				descriptionKey: "browserIntranetDescription",
				setValue: props.setBrowserAllowIntranet
			});
		}

		/** Agent browser all private & loopback access row. */
		function BrowserAllPrivateRow(props) {
			return (0, react_jsx_runtime.jsx)(HarmonySwitchRow, {
				t: props.t,
				useConfig: props.useConfig,
				field: "browserAllowAllPrivate",
				titleKey: "browserAllPrivateTitle",
				descriptionKey: "browserAllPrivateDescription",
				setValue: props.setBrowserAllowAllPrivate
			});
		}
		//#endregion
		//#region @deepseek-ai/dsh-harmony-compat/index.js
		/** Services used by the browser companion. */
		const inject = [
			"slots",
			"locale",
			"configForms"
		];
		/**
		* Register the keep-alive row into General settings while its Host
		* namespace is served. The namespace is the profile entry id, because the
		* Host settings document is a projection of active entry Config schemas.
		* @param ctx - browser plugin context.
		*/
		function apply(ctx) {
			ctx.effect(() => {
				installHarmonyUiCompat();
				return () => {
					if (typeof window.__dshOverlayWatchDispose === "function") {
						window.__dshOverlayWatchDispose();
						delete window.__dshOverlayWatchDispose;
					}
					if (typeof window.__dshQuoteToolbarFixDispose === "function") {
						window.__dshQuoteToolbarFixDispose();
						delete window.__dshQuoteToolbarFixDispose;
					}
				};
			}, "harmony-compat: ui compat");
			const locale = "settings.harmony";
			const namespace = "harmony-native";
			ctx.effect(() => ctx.locale.register(locale, {
				zh,
				en
			}), "harmony-compat: settings copy");
			const form = ctx.configForms.get(namespace);
			const face = () => ({
				hooks: { config: form },
				setKeepAlive: (enabled) => {
					void form.set("keepAlive", enabled);
				}
			});
			const systemBarsFace = () => ({
				hooks: { config: form },
				setShowSystemBars: (enabled) => {
					void form.set("showSystemBars", enabled);
				}
			});
			const browserIntranetFace = () => ({
				hooks: { config: form },
				setBrowserAllowIntranet: (enabled) => {
					void form.set("browserAllowIntranet", enabled);
				}
			});
			const browserAllPrivateFace = () => ({
				hooks: { config: form },
				setBrowserAllowAllPrivate: (enabled) => {
					void form.set("browserAllowAllPrivate", enabled);
				}
			});
			ctx.effect(() => ctx.configForms.whileServed([namespace], () => ctx.slots.inject("settings.general.item", () => ctx.slots.register({
				name: "settings.general.item",
				id: namespace,
				order: 95,
				locale,
				inject: face
			}, HarmonyRow))), "harmony-compat: general settings row");
			// 显示状态栏/导航栏：与保活同一命名空间下的另一个开关。
			ctx.effect(() => ctx.configForms.whileServed([namespace], () => ctx.slots.inject("settings.general.item", () => ctx.slots.register({
				name: "settings.general.item",
				id: namespace + "-system-bars",
				order: 96,
				locale,
				inject: systemBarsFace
			}, SystemBarsRow))), "harmony-compat: system bars settings row");
			ctx.effect(() => ctx.configForms.whileServed([namespace], () => ctx.slots.inject("settings.general.item", () => ctx.slots.register({
				name: "settings.general.item",
				id: namespace + "-browser-intranet",
				order: 97,
				locale,
				inject: browserIntranetFace
			}, BrowserIntranetRow))), "harmony-compat: browser intranet settings row");
			ctx.effect(() => ctx.configForms.whileServed([namespace], () => ctx.slots.inject("settings.general.item", () => ctx.slots.register({
				name: "settings.general.item",
				id: namespace + "-browser-all-private",
				order: 98,
				locale,
				inject: browserAllPrivateFace
			}, BrowserAllPrivateRow))), "harmony-compat: browser all private settings row");
		}
		//#endregion
		exports.apply = apply;
		exports.inject = inject;
		return module.exports;
	}
});
