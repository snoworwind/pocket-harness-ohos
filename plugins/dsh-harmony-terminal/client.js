/**
 * 原生终端：DSH 右侧栏里的一个 dock tab，终端画面由鸿蒙壳层绘制。
 *
 * 分工（与 pocket-harness 相同的边界）：
 *  - 本插件只注册 tab、渲染一块透明的 stage，并把 stage 的矩形上报给壳层；
 *  - 壳层在这块矩形上铺自己的终端视图，会话、PTY、键盘都归壳层；
 *  - tab 的 × 触发 close 处理器，壳层据此停止会话。
 *
 * 页面 → 壳层没有 JS 桥对象可用，走
 * `console.log('DSH_TERM:<nonce>:' + json)`，nonce 由壳层在文档起点注入，
 * 壳层用 Web 组件的 onConsole 接收并校验。
 */
window.__ModuleLoader__.load({
  id: '@local/dsh-harmony-terminal',
  factory(require) {
    const React = require('react');
    const h = React.createElement;
    // 诊断标记：CDP 里能直接看出模块是否加载、apply 是否跑完、卡在哪一步。
    window.__dshHarmonyTerminalModule = true;

    const TAB_ID = 'harmony-native-terminal';
    const TAB_KIND = 'terminal-harmony';
    // 壳层只有一路原生终端（一个 PTY + 一块 libghostty-vt 画面），所以所有桥消息
    // 都用固定 owner：标签 id 由页面内核生成，随版本/恢复策略变化，不能当键用。
    const OWNER = TAB_ID;

    function send(op, payload) {
      try {
        // 只允许主框架上报：预览/内置浏览器里的子框架不应驱动壳层终端。
        if (window.top !== window) return;
        // 壳层只接受带本次启动 nonce 的桥消息；nonce 由壳层在文档起点注入。
        const nonce = window.__dshNonce;
        if (typeof nonce !== 'string' || nonce === '') return;
        console.log('DSH_TERM:' + nonce + ':' + JSON.stringify(Object.assign({ op: op }, payload)));
      } catch (error) {
        /* 控制台不可用时静默：终端本身仍然可用 */
      }
    }

    /**
     * 为每次 BrowserStage 挂载分配单调递增的实例标识与代数。
     * 存在 window 上以跨插件重载保持单调，用于壳层丢弃旧 stage 的迟到消息与 cleanup。
     */
    const MAX_STAGE_GENERATION = 1000000;
    const STAGE_GEN_SYMBOL = typeof Symbol === 'function' ? Symbol.for('dsh.browserStageGen') : '__dshBrowserStageGenInternal';
    function currentBrowserStageGeneration() {
      const value = window[STAGE_GEN_SYMBOL];
      return typeof value === 'number' && Number.isSafeInteger(value) && value >= 0 && value <= MAX_STAGE_GENERATION
        ? value : 0;
    }

    function nextBrowserStage() {
      const prev = currentBrowserStageGeneration();
      const generation = prev < MAX_STAGE_GENERATION ? prev + 1 : MAX_STAGE_GENERATION;
      window[STAGE_GEN_SYMBOL] = generation;
      return { stageId: 'bs-' + String(generation), generation: generation };
    }

    function isTabInfoHidden(tabInfo) {
      if (!tabInfo) return false;
      if (tabInfo.tab && typeof tabInfo.tab.visible === 'boolean' && !tabInfo.tab.visible) {
        return true;
      }
      if (tabInfo.sidebar && tabInfo.sidebar.expanded === false &&
        !(tabInfo.panel && tabInfo.panel.isFloating === true)) {
        return true;
      }
      return false;
    }

    function createsFixedContainingBlock(style) {
      if (!style) return false;
      if (style.transform && style.transform !== 'none') return true;
      if (style.filter && style.filter !== 'none') return true;
      if (style.backdropFilter && style.backdropFilter !== 'none') return true;
      if (style.perspective && style.perspective !== 'none') return true;
      if (style.contain && /\b(paint|layout|strict|content)\b/.test(style.contain)) return true;
      return false;
    }

    /**
     * 判断原生浮层 stage（浏览器 / 终端）是否真正对用户可见且未被遮挡。
     * 优先使用 DSH 官方 useTabInfo() 提供的 tab.visible / sidebar.expanded / panel.isFloating，
     * 再结合视口裁剪、祖先样式与分轴溢出裁剪（遇到 position:fixed 暂停祖先裁剪，遇到
     * transform/filter/contain 等包含块后恢复裁剪，始终跳过 html/body），
     * 以及夹紧坐标的 elementFromPoint 命中测试排除弹窗/菜单/浮层遮挡。
     */
    function isStageVisible(element, rect, tabInfo, options) {
      if (!element || element.isConnected === false) return false;
      if (document.visibilityState === 'hidden') return false;
      if (isTabInfoHidden(tabInfo)) return false;
      if (!rect || rect.width <= 1 || rect.height <= 1) return false;
      let visLeft = Math.max(0, rect.left);
      let visTop = Math.max(0, rect.top);
      let visRight = Math.min(window.innerWidth, rect.right);
      let visBottom = Math.min(window.innerHeight, rect.bottom);
      if (visRight - visLeft <= 1 || visBottom - visTop <= 1) return false;
      if (typeof element.closest === 'function' && element.closest('[hidden], [inert]')) return false;
      const getStyle = typeof window.getComputedStyle === 'function'
        ? window.getComputedStyle
        : (typeof getComputedStyle === 'function' ? getComputedStyle : null);
      let node = element;
      let clipStopped = false;
      while (node && (node.nodeType === undefined || node.nodeType === 1)) {
        if (getStyle) {
          const style = getStyle(node);
          if (style) {
            if (style.display === 'none') return false;
            // visibility 为继承属性，子元素可用 visibility:visible 覆盖，因此只检查目标元素本身。
            if (node === element && (style.visibility === 'hidden' || style.visibility === 'collapse')) {
              return false;
            }
            if (style.opacity !== undefined && style.opacity !== '' && Number(style.opacity) === 0) {
              return false;
            }
            if (clipStopped && node !== element && createsFixedContainingBlock(style)) {
              clipStopped = false;
            }
            const isRoot = (document.documentElement !== undefined && node === document.documentElement)
              || (document.body !== undefined && node === document.body);
            if (!clipStopped && node !== element && !isRoot && typeof node.getBoundingClientRect === 'function') {
              const ovX = style.overflowX || style.overflow || '';
              const ovY = style.overflowY || style.overflow || '';
              const clipX = /\b(hidden|clip|scroll|auto)\b/.test(ovX);
              const clipY = /\b(hidden|clip|scroll|auto)\b/.test(ovY);
              if (clipX || clipY) {
                const pRect = node.getBoundingClientRect();
                if (clipX) {
                  visLeft = Math.max(visLeft, pRect.left);
                  visRight = Math.min(visRight, pRect.right);
                }
                if (clipY) {
                  visTop = Math.max(visTop, pRect.top);
                  visBottom = Math.min(visBottom, pRect.bottom);
                }
                if (visRight - visLeft <= 1 || visBottom - visTop <= 1) return false;
              }
            }
            if (style.position === 'fixed') {
              clipStopped = true;
            }
          }
        }
        node = node.parentElement || null;
      }
      if (typeof document.elementFromPoint === 'function') {
        const maxX = Math.max(0, window.innerWidth - 1);
        const maxY = Math.max(0, window.innerHeight - 1);
        const clampX = function (v) { return Math.max(0, Math.min(maxX, v)); };
        const clampY = function (v) { return Math.max(0, Math.min(maxY, v)); };
        const w = visRight - visLeft;
        const h = visBottom - visTop;
        const cx = clampX(visLeft + w / 2);
        const cy = clampY(visTop + h / 2);
        const ix = Math.min(28, w / 4);
        const iy = Math.min(28, h / 4);
        const points = options && options.centerOnly
          ? [[cx, cy]]
          : [
              [cx, cy],
              [clampX(visLeft + ix), clampY(visTop + iy)],
              [clampX(visRight - ix), clampY(visTop + iy)],
              [clampX(visLeft + ix), clampY(visBottom - iy)],
              [clampX(visRight - ix), clampY(visBottom - iy)],
            ];
        for (let i = 0; i < points.length; i++) {
          const hit = document.elementFromPoint(points[i][0], points[i][1]);
          if (!hit || (hit !== element && !(typeof element.contains === 'function' && element.contains(hit)))) {
            return false;
          }
        }
      }
      return true;
    }

    /**
     * 右侧栏的收起/展开是祖先节点的 CSS transform/网格过渡。ResizeObserver
     * 看不到纯位移，300ms 轮询会把动画拆成几次跳变；过渡期间用 rAF 逐帧
     * report（report 内部仍按矩形签名去重），壳层才能平滑移动原生浮层。
     */
    function followAncestorTransitions(element, report) {
      let raf = 0;
      let deadline = 0;
      const frame = function () {
        report();
        if (Date.now() < deadline) {
          raf = window.requestAnimationFrame(frame);
        } else {
          raf = 0;
        }
      };
      const related = function (event) {
        const target = event && event.target;
        if (!target || typeof target !== 'object') return false;
        return target === element || (typeof target.contains === 'function' && target.contains(element));
      };
      const ignoredProps = /^(color|background-color|border-color|outline-color|box-shadow|fill|stroke|text-decoration-color)$/;
      const kick = function (event) {
        if (!related(event)) return;
        if (event && typeof event.propertyName === 'string' && ignoredProps.test(event.propertyName)) return;
        deadline = Date.now() + 1000;
        if (raf === 0) raf = window.requestAnimationFrame(frame);
      };
      const settle = function (event) {
        if (!related(event)) return;
        deadline = Math.min(deadline, Date.now() + 50);
        report();
      };
      document.addEventListener('transitionrun', kick);
      document.addEventListener('transitionstart', kick);
      document.addEventListener('transitionend', settle);
      document.addEventListener('transitioncancel', settle);
      return function () {
        document.removeEventListener('transitionrun', kick);
        document.removeEventListener('transitionstart', kick);
        document.removeEventListener('transitionend', settle);
        document.removeEventListener('transitioncancel', settle);
        if (raf !== 0) { window.cancelAnimationFrame(raf); raf = 0; }
      };
    }

    /** 当前打开的会话 id（DSH 会话视图会把它写在 data-conversation-session 上）。 */
    function activeSessionId() {
      try {
        const el = document.querySelector('[data-conversation-session]');
        return el === null ? '' : (el.getAttribute('data-conversation-session') || '');
      } catch (error) {
        return '';
      }
    }

    /** 拉取会话列表；cwd 就是该会话的工作目录（项目目录）。 */
    async function fetchSessionItems() {
      try {
        const rpcId = (typeof crypto !== 'undefined' && crypto.randomUUID)
          ? crypto.randomUUID()
          : String(Date.now()) + Math.random().toString(16).slice(2);
        const response = await fetch('/api/session/list', {
          method: 'POST',
          headers: { 'content-type': 'application/json' },
          body: JSON.stringify({
            type: 'client-request',
            rpcId: rpcId,
            method: 'session/list',
            payload: { args: { _request: {} } },
          }),
        });
        if (response.ok === false) return [];
        const data = await response.json();
        const items = data && data.result && data.result.value && data.result.value.items;
        return Array.isArray(items) ? items : [];
      } catch (error) {
        return [];
      }
    }

    function cwdOf(item) {
      if (!item) return '';
      return item.cwd
        || (item.projections && item.projections.values && item.projections.values.workingDirectory)
        || '';
    }

    // 首次挂载和会话轮询共享查询状态。切换会话后丢弃迟到的响应。
    let lastSessionId = '';
    let cwdRequest = 0;
    let cwdPending = false;
    async function syncSessionCwd(id) {
      if (cwdPending && id === lastSessionId) return;
      lastSessionId = id;
      cwdPending = true;
      const request = ++cwdRequest;
      const items = await fetchSessionItems();
      if (request !== cwdRequest) return;
      cwdPending = false;
      if (id !== activeSessionId()) { lastSessionId = ''; return; }
      if (items.length === 0) return;
      const match = id === '' ? null : items.find(function (item) { return item.sessionId === id; });
      const hasSessionIds = items.some(function (item) { return item && typeof item.sessionId === 'string' && item.sessionId !== ''; });
      const target = (id !== '' && hasSessionIds)
        ? match
        : (match || items.reduce(function (a, b) {
          return Number(b.updatedAt || 0) > Number(a.updatedAt || 0) ? b : a;
        }));
      const cwd = cwdOf(target);
      if (cwd) send('cwd', { owner: OWNER, cwd: cwd });
    }

    /** 会话/工作区切换时把终端的 cwd 跟过去。 */
    function watchActiveSession() {
      if (window.__dshActiveSessionWatch) return function () {};
      window.__dshActiveSessionWatch = true;
      const timer = window.setInterval(function () {
        const id = activeSessionId();
        if (id === lastSessionId) return;
        if (id === '') { lastSessionId = ''; cwdPending = false; ++cwdRequest; return; }
        syncSessionCwd(id);
      }, 1200);
      return function () {
        window.clearInterval(timer);
        window.__dshActiveSessionWatch = false;
      };
    }

    /** tab 的内容区：一块透明的 stage，矩形变化就回报给壳层。 */
    function Stage(props) {
      const info = props && typeof props.useTabInfo === 'function' ? props.useTabInfo() : null;
      const ownerRef = React.useRef(OWNER);
      ownerRef.current = OWNER;
      const tabInfoRef = React.useRef(info);
      tabInfoRef.current = info;
      const reportRef = React.useRef(null);
      const stage = React.useRef(null);

      React.useEffect(() => {
        const element = stage.current;
        if (element === null) return undefined;
        let active = true;
        let last = '';
        let focusedOnce = false;

        const report = function () {
          if (!active) return;
          const tabInfo = tabInfoRef.current;
          // 收起侧栏或切到其它 tab 时，keepMounted 的终端 body 仍挂载；只发 visible:false
          // 隐藏壳层视图，不发 0x0 矩形避免压扁 Canvas 或提前拉起隐藏 PTY。
          if (document.visibilityState === 'hidden' || isTabInfoHidden(tabInfo)) {
            const signature = 'hidden';
            if (signature === last) return;
            last = signature;
            send('visible', { owner: ownerRef.current, visible: false });
            return;
          }
          const rect = element.getBoundingClientRect();
          const visible = isStageVisible(element, rect, tabInfo, { centerOnly: true });
          const signature = [rect.left, rect.top, rect.width, rect.height, visible ? 1 : 0].join(',');
          // 收起/展开侧栏是「位置变了、尺寸没变」，ResizeObserver 不会触发；
          // 只在签名变化时发，避免每 300ms 刷一条控制台消息。
          if (signature === last) return;
          last = signature;
          send('bounds', {
            owner: ownerRef.current,
            left: rect.left,
            top: rect.top,
            width: rect.width,
            height: rect.height,
            visible: visible,
          });
          if (visible && !focusedOnce) {
            focusedOnce = true;
            send('focus', { owner: ownerRef.current });
          }
        };
        reportRef.current = report;
        const observer = typeof ResizeObserver === 'undefined' ? null : new ResizeObserver(report);
        if (observer !== null) observer.observe(element);
        window.addEventListener('resize', report);
        document.addEventListener('visibilitychange', report);
        if (window.visualViewport) {
          window.visualViewport.addEventListener('resize', report);
          window.visualViewport.addEventListener('scroll', report);
        }
        // 先 open 再报矩形：壳层拿到矩形才把视图铺开，open 只负责建会话。
        send('open', { owner: ownerRef.current, cols: 80, rows: 24 });
        report();
        syncSessionCwd(activeSessionId());
        const timer = window.setInterval(function () {
          if (document.hidden) return;
          report();
        }, 300);
        const stopTransitionFollow = followAncestorTransitions(element, report);
        const raf = window.requestAnimationFrame(report);

        return function () {
          active = false;
          if (reportRef.current === report) reportRef.current = null;
          window.clearInterval(timer);
          window.cancelAnimationFrame(raf);
          stopTransitionFollow();
          if (observer !== null) observer.disconnect();
          window.removeEventListener('resize', report);
          document.removeEventListener('visibilitychange', report);
          if (window.visualViewport) {
            window.visualViewport.removeEventListener('resize', report);
            window.visualViewport.removeEventListener('scroll', report);
          }
          // 跨面板重挂（停靠↔浮动）会触发 React unmount；只隐藏视图，不误杀 PTY，
          // 停止会话统一走 registerCloseHandler(TAB_KIND)。
          send('visible', { owner: ownerRef.current, visible: false });
        };
      }, []);

      const tabVisible = info && info.tab ? info.tab.visible : undefined;
      const sidebarExpanded = info && info.sidebar ? info.sidebar.expanded : undefined;
      const isFloating = info && info.panel ? info.panel.isFloating : undefined;
      const panelId = info && info.panel ? info.panel.id : undefined;
      const tabId = info && info.tab ? info.tab.id : undefined;
      React.useEffect(function () {
        if (typeof reportRef.current === 'function') reportRef.current();
      }, [tabVisible, sidebarExpanded, isFloating, panelId, tabId]);

      return h('div', {
        ref: stage,
        'data-harmony-terminal-stage': '',
        style: { position: 'absolute', inset: 0, overflow: 'hidden' },
      });
    }

    // 浏览器视图由壳层持有；切换 tab、收起侧栏或 stage 卸载仅退到后台，不应销毁或停止 Agent。
    function BrowserStage(props) {
      // Slot 提供的 action 绑定具体 session 和 tab，不能用当前会话的全局导航代替。
      const info = props && typeof props.useTabInfo === 'function' ? props.useTabInfo() : null;
      const actions = React.useRef(info && info.tab ? info.tab.actions : null);
      actions.current = info && info.tab ? info.tab.actions : null;
      const tabInfoRef = React.useRef(info);
      tabInfoRef.current = info;
      const reportRef = React.useRef(null);
      const stage = React.useRef(null);

      React.useEffect(function () {
        const element = stage.current;
        if (!element) return undefined;
        const identity = nextBrowserStage();
        const stageId = identity.stageId;
        const generation = identity.generation;
        let seq = 0;
        let active = true;
        let last = '';
        let scheduledRaf = 0;

        function report() {
          if (!active) return;
          const tabInfo = tabInfoRef.current;
          const floating = Boolean(tabInfo && tabInfo.panel && tabInfo.panel.isFloating);
          // 主 GUI 的会话标签是不可信数据，不是认证凭据；变化也必须上报。
          const sessionId = activeSessionId();
          if (document.visibilityState === 'hidden' || isTabInfoHidden(tabInfo)) {
            const signature = JSON.stringify([0, 0, 0, 0, false, floating, sessionId]);
            if (signature === last) return;
            last = signature;
            send('browserBounds', {
              stageId: stageId,
              generation: generation,
              seq: ++seq,
              left: 0,
              top: 0,
              width: 0,
              height: 0,
              visible: false,
              isFloating: floating,
              sessionId: sessionId,
            });
            return;
          }
          const rect = element.getBoundingClientRect();
          const visible = isStageVisible(element, rect, tabInfo);
          const signature = JSON.stringify([rect.left, rect.top, rect.width, rect.height, visible, floating, sessionId]);
          if (signature === last) return;
          last = signature;
          send('browserBounds', {
            stageId: stageId,
            generation: generation,
            seq: ++seq,
            left: rect.left,
            top: rect.top,
            width: rect.width,
            height: rect.height,
            visible: visible,
            isFloating: floating,
            sessionId: sessionId,
          });
        }
        function scheduleReport() {
          if (!active || scheduledRaf !== 0) return;
          scheduledRaf = window.requestAnimationFrame(function () {
            scheduledRaf = 0;
            report();
          });
        }
        function onKeyDown(event) {
          if (!event) return;
          const key = event.key;
          const target = event.target;
          const tag = target && typeof target.tagName === 'string' ? target.tagName.toUpperCase() : '';
          const editing = tag === 'INPUT' || tag === 'TEXTAREA' || Boolean(target && target.isContentEditable);
          if (key === 'Escape' || key === 'Enter' || event.ctrlKey || event.metaKey || event.altKey ||
            (!editing && (key === 'Tab' || key === ' '))) {
            scheduleReport();
          }
        }
        reportRef.current = report;

        const observer = typeof ResizeObserver === 'undefined' ? null : new ResizeObserver(report);
        if (observer) observer.observe(element);
        window.addEventListener('resize', report);
        document.addEventListener('visibilitychange', report);
        document.addEventListener('pointerdown', scheduleReport, true);
        document.addEventListener('click', scheduleReport, true);
        document.addEventListener('keydown', onKeyDown, true);
        if (window.visualViewport) {
          window.visualViewport.addEventListener('resize', report);
          window.visualViewport.addEventListener('scroll', report);
        }
        const nativeClosed = function () {
          if (actions.current && typeof actions.current.close === 'function') actions.current.close();
        };
        window.__dshBrowserClosed = nativeClosed;
        send('browserOpen', { stageId: stageId, generation: generation, seq: ++seq });
        report();
        const timer = window.setInterval(function () {
          if (document.hidden) return;
          report();
        }, 300);
        const stopTransitionFollow = followAncestorTransitions(element, report);
        const raf = window.requestAnimationFrame(report);
        return function () {
          active = false;
          if (reportRef.current === report) reportRef.current = null;
          window.clearInterval(timer);
          window.cancelAnimationFrame(raf);
          if (scheduledRaf !== 0) { window.cancelAnimationFrame(scheduledRaf); scheduledRaf = 0; }
          stopTransitionFollow();
          if (observer) observer.disconnect();
          window.removeEventListener('resize', report);
          document.removeEventListener('visibilitychange', report);
          document.removeEventListener('pointerdown', scheduleReport, true);
          document.removeEventListener('click', scheduleReport, true);
          document.removeEventListener('keydown', onKeyDown, true);
          if (window.visualViewport) {
            window.visualViewport.removeEventListener('resize', report);
            window.visualViewport.removeEventListener('scroll', report);
          }
          if (window.__dshBrowserClosed === nativeClosed) delete window.__dshBrowserClosed;
          send('browserVisible', { stageId: stageId, generation: generation, seq: ++seq, visible: false, unmounted: true });
        };
      }, []);

      // useTabInfo 变化（切换标签、收起侧栏、浮动/停靠变化）时立即重算可见性。
      const tabVisible = info && info.tab ? info.tab.visible : undefined;
      const sidebarExpanded = info && info.sidebar ? info.sidebar.expanded : undefined;
      const isFloating = info && info.panel ? info.panel.isFloating : undefined;
      const panelId = info && info.panel ? info.panel.id : undefined;
      const tabId = info && info.tab ? info.tab.id : undefined;
      React.useEffect(function () {
        if (typeof reportRef.current === 'function') reportRef.current();
      }, [tabVisible, sidebarExpanded, isFloating, panelId, tabId]);

      return h('div', { ref: stage, 'data-harmony-browser-stage': '',
        style: { position: 'absolute', inset: 0, overflow: 'hidden' } });
    }

    /* ------------------------------------------------------------------ */
    /* 关于（设置里的一个分区）                                             */
    /* ------------------------------------------------------------------ */
    const PROJECT_URL = 'https://github.com/snoworwind/pocket-harness-ohos';
    const DSH_URL = 'https://github.com/deepseek-ai/deepseek-harness';

    function openUrl(url) {
      // 交给壳层用系统浏览器打开：应用内 WebView 不承载外部站点。
      send('openExternal', { url: url });
    }

    function AboutRow(props) {
      return h('button', {
        type: 'button',
        onClick: function () { openUrl(props.url); },
        style: {
          display: 'flex', flexDirection: 'column', alignItems: 'flex-start', gap: 2,
          width: '100%', padding: '10px 12px', marginBottom: 8, textAlign: 'left',
          borderRadius: 10, border: '1px solid var(--dsw-alias-border-l3)',
          background: 'transparent', color: 'var(--dsw-alias-label-primary)',
          font: 'inherit', cursor: 'pointer',
        },
      },
      h('span', { style: { fontSize: 13 } }, props.title),
      h('span', { style: { fontSize: 11, color: 'var(--dsw-alias-label-tertiary)', wordBreak: 'break-all' } }, props.url));
    }

    function AboutSection() {
      const rows = [
        ['本项目仓库', PROJECT_URL],
        ['DeepSeek Harness 仓库', DSH_URL],
        ['第三方软件声明 THIRD_PARTY_NOTICES.md', PROJECT_URL + '/blob/main/THIRD_PARTY_NOTICES.md'],
        ['许可证全文 LICENSES/', PROJECT_URL + '/tree/main/LICENSES'],
        ['GNU Bash 5.3 源码（GPL-3.0 对应源码）', 'https://ftp.gnu.org/gnu/bash/bash-5.3.tar.gz'],
      ];
      return h('div', { style: { display: 'flex', flexDirection: 'column', gap: 4, padding: '4px 0' } },
        h('h2', { style: { margin: '0 0 4px', fontSize: 16, fontWeight: 600 } }, '关于 · 鸿蒙原生版'),
        h('p', { style: { margin: '0 0 10px', fontSize: 12, lineHeight: 1.6, color: 'var(--dsw-alias-label-secondary)' } },
          '本项目由社区维护，与 DeepSeek 没有隶属、赞助或背书关系。界面与引擎来自官方 DeepSeek Harness（MIT）；终端、进程与应用运行时由本项目的鸿蒙原生层提供。'),
        rows.map(function (row) {
          return h(AboutRow, { key: row[1], title: row[0], url: row[1] });
        }),
        h('p', { style: { margin: '8px 0 0', fontSize: 11, lineHeight: 1.6, color: 'var(--dsw-alias-label-tertiary)' } },
          '许可证原文随安装包分发，首次启动后解出到应用沙箱的 files/notices/ 目录；仓库内的同名文件与之一致。第三方组件清单与各自许可见 THIRD_PARTY_NOTICES.md。'));
    }

    return {
      inject: ['slots', 'sidebarRight', 'sidebarRightTabs'],
      apply(ctx) {
        // Validate that a launch request belongs to the currently visible session.
        // Never expand the sidebar, open/select a tab, or disturb the user's active component.
        const openAgentBrowser = window.__dshOpenAgentBrowser = function (sessionId) {
          return typeof sessionId === 'string' && sessionId !== '' && sessionId === activeSessionId();
        };
        // 以下入口只由壳层的用户点击“查看”/关闭标签调用；Agent 启动路径不调用。
        const showAgentBrowser = window.__dshShowAgentBrowser = function (sessionId) {
          if (typeof sessionId !== 'string' || sessionId === '' || sessionId !== activeSessionId()) return false;
          try {
            ctx.sidebarRight.openTabIn(sessionId, 'browser-harmony');
            return true;
          } catch (error) { return false; }
        };
        const closeAgentBrowserTabs = window.__dshCloseAgentBrowserTabs = function (sessionId) {
          if (typeof sessionId !== 'string' || sessionId === '' || sessionId !== activeSessionId()) return false;
          try {
            if (typeof ctx.sidebarRight.tabsIn !== 'function' || typeof ctx.sidebarRight.closeIn !== 'function') return false;
            const tabs = ctx.sidebarRight.tabsIn(sessionId);
            if (!Array.isArray(tabs)) return false;
            for (const tab of tabs) {
              if (tab && tab.kind === 'browser-harmony' && typeof tab.id === 'string' && tab.id !== '') {
                ctx.sidebarRight.closeIn(sessionId, tab.id);
              }
            }
            return true;
          } catch (error) { return false; }
        };
        // 系统返回键由壳层转到页面：收起右侧栏，终端会话不动。用服务判断/收起，
        // 不依赖按语言变化的 aria-label。
        const collapseRightSidebar = window.__dshCollapseRightSidebar = function () {
          try {
            if (ctx.sidebarRight && ctx.sidebarRight.isExpanded && ctx.sidebarRight.isExpanded()) {
              ctx.sidebarRight.toggleExpanded();
              return true;
            }
          } catch (error) { /* 服务未就绪 */ }
          return false;
        };
        ctx.effect(function () {
          window.__dshHarmonyTerminalApply = true;
          window.__dshOpenAgentBrowser = openAgentBrowser;
          window.__dshShowAgentBrowser = showAgentBrowser;
          window.__dshCloseAgentBrowserTabs = closeAgentBrowserTabs;
          window.__dshCollapseRightSidebar = collapseRightSidebar;
          return function () {
            if (window.__dshOpenAgentBrowser === openAgentBrowser) delete window.__dshOpenAgentBrowser;
            if (window.__dshShowAgentBrowser === showAgentBrowser) delete window.__dshShowAgentBrowser;
            if (window.__dshCloseAgentBrowserTabs === closeAgentBrowserTabs) delete window.__dshCloseAgentBrowserTabs;
            if (window.__dshCollapseRightSidebar === collapseRightSidebar) delete window.__dshCollapseRightSidebar;
            delete window.__dshHarmonyTerminalApply;
            delete window.__dshHarmonyTerminalReady;
          };
        }, 'harmony-terminal.globals');
        try {
        ctx.effect(function () {
          return ctx.sidebarRightTabs.register({
            id: TAB_ID,
            kind: TAB_KIND,
            priority: 'extension',
            // 壳层只有一路原生终端：multiple:false 让内核只保留一个 tab，
            // 点「原生终端」只会聚焦已有 tab，不会出现多个标签共用一个画面、
            // 关掉其中一个把另一个也弄没的情况。
            multiple: false,
            // 收起侧栏时保留 tab 的 body：会话要继续跑，只有 × 才停止。
            keepMounted: true,
            title: function () { return '终端'; },
            guide: [{
              id: 'new',
              order: 20,
              title: function () { return '原生终端'; },
              description: function () { return '在侧栏运行 shell，画面由系统原生绘制'; },
            }],
          });
        }, 'harmony-terminal.type');


        // × 关闭 tab：告诉壳层停止会话（这是唯一的停止入口）。
        ctx.effect(function () {
          return ctx.sidebarRight.registerCloseHandler(TAB_KIND, function () {
            send('close', { owner: OWNER });
          });
        }, 'harmony-terminal.close');

        ctx.effect(function () {
          return ctx.slots.inject('sidebar.right.pane.tab', function () {
            return ctx.slots.register({
              name: 'sidebar.right.pane.tab',
              key: TAB_ID,
            }, Stage);
          });
        }, 'harmony-terminal.body');

        ctx.effect(function () {
          return ctx.sidebarRightTabs.register({
            id: 'harmony-native-browser', kind: 'browser-harmony', priority: 'extension',
            multiple: false, keepMounted: false,
            title: function () { return '共享浏览器'; },
            guide: [{ id: 'new', order: 21, title: function () { return '共享浏览器'; },
              description: function () { return '各会话共用同一个原生浏览器和页面'; } }],
          });
        }, 'harmony-browser.type');
        ctx.effect(function () {
          return ctx.slots.inject('sidebar.right.pane.tab', function () {
            return ctx.slots.register({ name: 'sidebar.right.pane.tab', key: 'harmony-native-browser' }, BrowserStage);
          });
        }, 'harmony-browser.body');

        // 设置里的「关于」：仓库、上游、许可证与源码入口。
        ctx.effect(function () {
          return ctx.slots.inject('settings.section', function () {
            return ctx.slots.register({
              name: 'settings.section',
              id: 'harmony-about',
              order: 100,
              label: function () { return '关于'; },
            }, AboutSection);
          });
        }, 'harmony-terminal.about');

        window.__dshHarmonyTerminalReady = true;
        ctx.effect(function () { return watchActiveSession(); }, 'harmony-terminal.cwd');
        } catch (error) {
          window.__dshHarmonyTerminalError = String(error && error.stack || error);
          throw error;
        }
      },
    };
  },
});
