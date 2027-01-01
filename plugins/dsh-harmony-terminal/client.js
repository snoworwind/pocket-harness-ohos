/**
 * 右侧栏的 Bash 和 Agent 终端共用壳层 TerminalView 与 libghostty-vt。
 *
 * 分工（与 pocket-harness 相同的边界）：
 *  - 原生终端渲染一块透明的 stage，并把 stage 的矩形上报给壳层；
 *  - Bash 的 PTY 归壳层，Agent 终端经页面里的 DSH 双向连接收发；
 *  - 原生 tab 的 × 停止 Bash。Agent tab 的 × 只释放订阅。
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
    const AGENT_TAB = 'harmony-agent-terminal';
    const TERMINAL_BUNDLE = '@deepseek-ai/dsh-experimental-terminal-bundle';
    // DSH 的标签 ID 属于会话。重新停靠沿用原 owner，关闭后再打开分配新 owner。
    const shells = new Map();
    let shellSequence = 0;
    const shellKey = (sessionId, tabId) => JSON.stringify([sessionId, tabId]);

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
    async function fetchSessionItems(signal) {
      try {
        const rpcId = (typeof crypto !== 'undefined' && crypto.randomUUID)
          ? crypto.randomUUID()
          : String(Date.now()) + Math.random().toString(16).slice(2);
        const response = await fetch('/api/session/list', {
          method: 'POST',
          signal,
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

    // 路径还会经交互式 PTY 写入，控制字符可能被行编辑器当作按键。
    function usableDirectory(path) {
      return typeof path === 'string' && path.startsWith('/') && !/[\x00-\x1f\x7f]/.test(path);
    }

    function cwdOf(item) {
      if (!item) return '';
      if (usableDirectory(item.cwd)) return item.cwd;
      const directory = item.projections?.values?.workingDirectory;
      return usableDirectory(directory) ? directory : '';
    }

    async function initialDirectory(id, signal) {
      const items = (await fetchSessionItems(signal)).filter(item =>
        item && typeof item === 'object' && !Array.isArray(item));
      if (!items.length) return '';
      // 只有旧版列表完全不含 sessionId 时才按更新时间选目录。
      if (items.some(item => Object.hasOwn(item, 'sessionId'))) {
        return cwdOf(items.find(item => item.sessionId === id));
      }
      function updated(item) {
        const time = Number(item.updatedAt);
        return Number.isFinite(time) ? time : 0;
      }
      return cwdOf(items.reduce((a, b) => updated(b) > updated(a) ? b : a));
    }

    function ensureShell(sessionId, tabId) {
      const key = shellKey(sessionId, tabId);
      if (shells.has(key)) return shells.get(key);
      const shell = { owner: 'shell-' + (++shellSequence), sessionId, tabId, ready: false, report: null };
      shells.set(key, shell);
      // 只在创建时解析 cwd，超时回退工作区，避免向运行中的程序补写 cd。
      function start(cwd) {
        if (shells.get(key) !== shell || shell.ready) return;
        shell.ready = true;
        send('open', { owner: shell.owner, cwd: typeof cwd === 'string' ? cwd : '' });
        if (shell.report) shell.report();
      }
      const controller = new AbortController();
      const timer = setTimeout(() => {
        controller.abort();
        start('');
      }, 2000);
      shell.cancelLookup = () => {
        clearTimeout(timer);
        controller.abort();
      };
      initialDirectory(sessionId, controller.signal).then(start, () => start('')).finally(() => {
        clearTimeout(timer);
        shell.cancelLookup = null;
      });
      return shell;
    }

    /** tab 的内容区：一块透明的 stage，矩形变化就回报给壳层。 */
    function Stage(props) {
      const agent = props && props.agent;
      const info = agent ? { tab: { visible: props.visible } } :
        props && typeof props.useTabInfo === 'function' ? props.useTabInfo() : null;
      const tabId = info && info.tab ? info.tab.id : undefined;
      const sessionId = props && props.sessionId;
      const tabInfoRef = React.useRef(info);
      tabInfoRef.current = info;
      const reportRef = React.useRef(null);
      const stage = React.useRef(null);

      React.useEffect(() => {
        const element = stage.current;
        if (element === null || (!agent && (!sessionId || !tabId))) return undefined;
        const shell = agent ? null : ensureShell(sessionId, tabId);
        let active = true;
        let last = '';
        let focusedOnce = false;

        const report = function () {
          if (!active || (shell && (!shell.ready || shell.report !== report))) return;
          const tabInfo = tabInfoRef.current;
          // 收起侧栏或切到其它 tab 时，keepMounted 的终端 body 仍挂载；只发 visible:false
          // 隐藏壳层视图，不发 0x0 矩形避免压扁 Canvas 或提前拉起隐藏 PTY。
          if (document.visibilityState === 'hidden' || isTabInfoHidden(tabInfo)) {
            const signature = 'hidden';
            if (signature === last) return;
            last = signature;
            if (agent) agent.place(false);
            else send('visible', { owner: shell.owner, visible: false });
            return;
          }
          const rect = element.getBoundingClientRect();
          const visible = isStageVisible(element, rect, tabInfo, { centerOnly: true });
          const signature = [rect.left, rect.top, rect.width, rect.height, visible ? 1 : 0].join(',');
          // 收起/展开侧栏是「位置变了、尺寸没变」，ResizeObserver 不会触发；
          // 只在签名变化时发，避免每 300ms 刷一条控制台消息。
          if (signature === last) return;
          last = signature;
          if (agent) { agent.place(visible, rect); return; }
          send('bounds', {
            owner: shell.owner,
            left: rect.left,
            top: rect.top,
            width: rect.width,
            height: rect.height,
            visible: visible,
          });
          if (visible && !focusedOnce) {
            focusedOnce = true;
            send('focus', { owner: shell.owner });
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
        if (shell) shell.report = report;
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
          if (agent) agent.place(false);
          else if (shell.report === report) {
            shell.report = null;
            if (shell.ready) send('visible', { owner: shell.owner, visible: false });
          }
        };
      }, [agent, sessionId, tabId]);

      const tabVisible = info && info.tab ? info.tab.visible : undefined;
      const sidebarExpanded = info && info.sidebar ? info.sidebar.expanded : undefined;
      const isFloating = info && info.panel ? info.panel.isFloating : undefined;
      const panelId = info && info.panel ? info.panel.id : undefined;
      React.useEffect(function () {
        if (typeof reportRef.current === 'function') reportRef.current();
      }, [tabVisible, sidebarExpanded, isFloating, panelId, tabId]);

      return h('div', {
        ref: stage,
        'data-harmony-terminal-stage': '',
        style: { position: 'absolute', inset: 0, overflow: 'hidden' },
      });
    }

    // terminal-controller 在 Web profile 中常驻，不代表用户启用了「持久终端」。
    // 与上游插件管理页使用相同的访问门禁、变更通知和重连通知。不替用户打开插件。
    function watchTerminalBundle(ctx) {
      ctx.remoteAccess.whenAccess('pluginManager/listBundles', () => {
        let revision = 0;
        let unregister;
        let enabled;
        function closeDisabledTabs() {
          if (enabled !== false) return;
          // 已保存的布局可能仍有这个 tab，仅移除对应视图，不请求关闭终端。
          for (const tab of ctx.sidebarRight.openTabs.getSnapshot()) {
            if (tab.kind === AGENT_TAB) ctx.sidebarRight.closeIn(tab.sessionId, tab.tabId);
          }
        }
        async function refresh() {
          const request = ++revision;
          try {
            const reply = await ctx.remote.pluginManager.listBundles({ names: [TERMINAL_BUNDLE] });
            if (request !== revision || !reply.ok) return;
            enabled = reply.value.some(bundle =>
              bundle.name === TERMINAL_BUNDLE && bundle.enabled === true && !bundle.error);
          } catch (error) { return; } // 临时断线时保留已打开的 tab，重连后重查。
          if (enabled && !unregister) unregister = registerAgentTerminals(ctx);
          closeDisabledTabs();
          if (!enabled && unregister) { unregister(); unregister = undefined; }
        }
        const unmount = ctx.sidebarRight.mounted.subscribe(closeDisabledTabs);
        const changed = ctx.remote.$on('plugin-manager/changed', refresh);
        const reset = ctx.on('connection/reset', refresh);
        void refresh();
        return () => {
          ++revision;
          unmount();
          changed();
          reset();
          if (unregister) unregister();
        };
      });
    }

    // 每次物理连接先取得保留确认。输入、ACK 和输出共享同一条 attach 流，
    // 序号仅在本次连接有效。断线后绝不重发，关闭标签也不关闭 Host 进程。
    function agentTerminalSource(remote, sessionId) {
      const api = remote.terminal;
      return {
        sessionId,
        roster: () => remote.$stream({
          name: 'Agent terminal roster',
          open: signal => api.watch(sessionId, signal),
          ended: () => new Error('终端列表连接已断开'),
        }),
        follow: (id, reconnecting) => remote.$stream({
          name: 'Agent terminal output',
          async *open(signal) {
            const limits = await api.environment(sessionId, signal);
            if (!limits.ok) throw new Error('无法读取终端配置');
            for await (const hold of api.retain(sessionId, id, signal)) {
              if (hold.type !== 'retained' || signal.aborted) return;
              const handle = api.attach(sessionId, id, signal);
              const input = { handle, signal, limits: limits.value };
              for await (const frame of handle) yield { frame, input };
              return;
            }
          },
          carrierFailed: reconnecting,
          ended: () => new Error('终端输出连接已断开'),
        }),
        handBack: (id, confirmed) => api.handBack(sessionId, id, confirmed),
      };
    }

    // 每条 attach 连接一个独立的原生屏幕。控制台只报位置和可读通知，
    // 原始 VT 数据通过主页面脚本返回值分批交给壳层，不进入日志或 React 状态。
    const surfaces = new Map();
    function agentSurface(input, inputWindow, update, fail) {
      const stageId = 'at-' + window.crypto.randomUUID();
      const { signal, handle, limits } = input;
      const encoder = new TextEncoder();
      const pending = [], frames = [];
      let visible = false, disposed = false, writable = false, busy = false;
      let controlRevision = 0, sequence = 0, queuedBytes = 0, buffered = 0, resume;
      let info, inFlight, message = '', confirming = false, returning = false;

      function publish() {
        update({ surface, info, writable, busy, message, confirming, returning });
      }
      function close() {
        if (disposed) return;
        disposed = true;
        surfaces.delete(stageId);
        signal.removeEventListener('abort', close);
        if (resume) resume();
        frames.length = pending.length = 0;
        send('agentClose', { stageId });
      }
      function place(shown, rect) {
        if (disposed) return;
        visible = shown;
        if (!shown) { send('agentHidden', { stageId }); return; }
        send('agentBounds', { stageId, left: rect.left, top: rect.top, width: rect.width, height: rect.height });
      }

      // 快照可能包含整段回滚区。保留主机尺寸直到快照完整送达，避免把
      // 光标定位序列应用到手机网格。按 UTF-16 码点边界拆分，VT 序列由原生核续读。
      function enqueue(data, snapshot = false) {
        if (disposed) return;
        const last = frames[frames.length - 1];
        if (last && !last.snapshot && last.cols === info.cols && last.rows === info.rows && last.data.length < 16384) {
          last.data += data;
        } else {
          frames.push({ data, snapshot, cols: info.cols, rows: info.rows });
        }
        buffered += data.length;
        if (frames.length === 1 && !last) send('agentData', { stageId });
        if (!resume && (buffered >= 262144 || frames.length >= 128)) {
          return new Promise(resolve => { resume = resolve; });
        }
      }
      function read() {
        const frame = frames[0];
        if (!frame) return null;
        let end = Math.min(frame.data.length, 16384);
        if (end < frame.data.length && /[\uD800-\uDBFF]/.test(frame.data[end - 1])) end--;
        const data = frame.data.slice(0, end);
        frame.data = frame.data.slice(end);
        buffered -= end;
        if (!frame.data) frames.shift();
        if (resume && buffered < 131072 && frames.length < 64) { resume(); resume = undefined; }
        return { data, cols: frame.cols, rows: frame.rows, writable: writable && !confirming && !returning,
          initializing: frame.snapshot && !!frame.data, more: frames.length > 0 };
      }

      // 写入和 resize 共用 DSH 的连接内序号。一个 ACK 窗口内可以继续打字，
      // 交还前等待所有已接受的按键落地。重连、失去写权限时不重发。
      function flush() {
        if (disposed || signal.aborted || !writable || inFlight || !pending.length) return;
        inFlight = pending.shift();
        const command = { ...inFlight.command, sequence: ++sequence };
        try { handle.send(command); }
        catch (error) { close(); fail(); }
      }
      function submit(command) {
        if (disposed || signal.aborted || !visible || !writable || confirming || returning) return false;
        let request, bytes = 0;
        if (command.type === 'write' && typeof command.data === 'string' && command.data) {
          bytes = encoder.encode(command.data).byteLength;
          request = { type: 'write', data: command.data, typed: true };
        } else if (command.type === 'resize' && Number.isInteger(command.cols) && Number.isInteger(command.rows)) {
          request = { type: 'resize', cols: Math.max(2, Math.min(limits.maxCols, command.cols)),
            rows: Math.max(1, Math.min(limits.maxRows, command.rows)) };
        } else return false;
        // 新尺寸通过窗口检查后才能替换已接受的尺寸。
        const replace = request.type === 'resize' && pending.at(-1)?.command.type === 'resize';
        const index = replace ? pending.length - 1 : pending.length;
        const size = encoder.encode(JSON.stringify({ ...request, sequence: sequence + index + 1 })).byteLength
          + (inputWindow?.frameOverheadBytes ?? 0);
        if (bytes + queuedBytes > limits.maxInputBytes || size > limits.maxBufferedBytes ||
            size > (inputWindow?.maxBytes ?? Infinity) || index >= 1024) {
          message = '输入过长或发送繁忙，请分段输入';
          publish();
          return false;
        }
        queuedBytes += bytes;
        pending[index] = { command: request, bytes };
        if (!busy || message) { busy = true; message = ''; publish(); }
        flush();
        return true;
      }
      function acknowledge(frame) {
        if (!inFlight || frame.sequence !== sequence) throw new Error('输入确认不连续');
        queuedBytes -= inFlight.bytes;
        inFlight = undefined;
        if (frame.refusal) {
          writable = false;
          pending.length = queuedBytes = 0;
          message = '当前连接已失去输入权';
          enqueue('');
        }
        flush();
        if (!inFlight) { busy = false; publish(); }
      }
      function state(frame) {
        info = frame.info;
        writable = frame.writable === true && info.state === 'running';
        if (!writable) {
          pending.length = 0;
          queuedBytes = inFlight?.bytes ?? 0;
        }
        if (!writable || info.control !== 'user' || info.agentReleased) {
          ++controlRevision;
          confirming = false;
          returning = false;
        }
        message = '';
        publish();
        return enqueue(frame.type === 'snapshot' ? frame.screen : '', frame.type === 'snapshot');
      }
      async function handBack(source, confirmed) {
        if (!visible || disposed || signal.aborted || !writable || busy || returning ||
            info.control !== 'user' || info.agentReleased || confirming !== confirmed) return;
        // 输入权可能在 RPC 返回之前丢失又恢复，旧请求不能再次锁住键盘。
        const revision = controlRevision;
        returning = true;
        message = '';
        publish();
        enqueue('');
        try {
          const result = await source.handBack(info.id, confirmed);
          if (revision !== controlRevision) return;
          confirming = result.ok && result.value === 'needs-confirmation' && writable &&
            info.control === 'user' && !info.agentReleased;
          if (!result.ok || result.value === 'unavailable') message = '无法交还终端，请检查 Agent 状态';
        } catch (error) {
          if (revision === controlRevision) message = '交还失败，请重试';
        } finally {
          // 旧请求结束时，新的输入会话可能已经发起另一次交还。
          if (!disposed && revision === controlRevision) {
            returning = false;
            publish();
            enqueue('');
          }
        }
      }
      const surface = { stageId, close, place, state, enqueue, acknowledge, handBack,
        cancel() { confirming = false; publish(); enqueue(''); },
        exchange(command) {
          if (disposed || signal.aborted) return null;
          if (command.type === 'read') return read();
          if (command.type === 'failed') { close(); fail(); return null; }
          return submit(command);
        } };
      surfaces.set(stageId, surface);
      signal.addEventListener('abort', close, { once: true });
      return surface;
    }

    function AgentScreen({ source, id, visible }) {
      const [status, setStatus] = React.useState('正在连接…');
      const [connection, setConnection] = React.useState(null);
      const [failed, setFailed] = React.useState(false);
      const [attempt, setAttempt] = React.useState(0);
      function reconnect() {
        setConnection(null);
        setStatus('正在连接…');
        setFailed(false);
        setAttempt(value => value + 1);
      }
      React.useEffect(() => {
        let active = true;
        let stream, surface, generation, sequence;
        function reset() {
          if (surface) surface.close();
          surface = undefined;
          if (active) setConnection(null);
        }
        function fail() {
          if (!active) return;
          reset();
          setStatus('终端连接已断开');
          setFailed(true);
          if (stream) void stream.dispose();
        }
        async function read() {
          stream = source.follow(id, () => {
            if (!active) return;
            reset();
            setStatus('正在重连…');
          });
          for await (const item of stream) {
            if (!active) return;
            const { frame, input } = item.value;
            if (input.signal.aborted) continue;
            if (frame.info && (frame.info.id !== id || frame.info.origin !== 'agent')) throw new Error('终端不匹配');
            if (frame.type === 'snapshot') {
              reset();
              generation = item.generation;
              sequence = frame.sequence;
              surface = agentSurface(input, frame.inputWindow, setConnection, fail);
              item.accept();
              setStatus('');
              await surface.state(frame);
            } else if (!surface || generation !== item.generation) {
              throw new Error('缺少终端快照');
            } else if (frame.type === 'ack') {
              surface.acknowledge(frame);
            } else if (frame.type === 'state') {
              await surface.state(frame);
            } else if (frame.type === 'output' && frame.sequence === sequence + 1) {
              sequence = frame.sequence;
              await surface.enqueue(frame.data);
            } else throw new Error('终端输出不连续');
          }
        }
        read().catch(fail);
        return () => {
          active = false;
          reset();
          if (stream) void stream.dispose();
        };
      }, [source.sessionId, id, attempt]);

      const button = (label, onClick, disabled = false) => h('button', {
        type: 'button', disabled, onClick, style: { flexShrink: 0, padding: '4px 8px',
          borderRadius: 6, border: '1px solid currentColor', opacity: disabled ? 0.5 : 1 },
      }, label);
      if (!connection) return h('div', { role: 'status', style: { padding: '6px 12px' } },
        status, failed && button('重试', reconnect));
      const { surface, info, writable, busy, message, confirming, returning } = connection;
      const running = info.state === 'running';
      const canReturn = writable && info.control === 'user' && !info.agentReleased;
      return h(React.Fragment, null,
        running && h('div', { style: { display: 'flex', alignItems: 'center', gap: 6, padding: '0 12px 6px' } },
          h('span', { role: 'status', style: { flex: 1 } }, message || (confirming ?
            '前台可能有程序正在运行，交还后它将直接收到 Agent 的输入。' :
            !writable ? '其他连接持有输入权' : info.control === 'agent' ? '输入后将接管终端' : '你正在控制终端')),
          !writable && button('重新连接', reconnect),
          confirming && button('取消', surface.cancel, returning),
          canReturn && button(confirming ? '确认交还' : '交还 Agent',
            () => surface.handBack(source, confirming), !visible || returning || busy)),
        h('div', { style: { position: 'relative', flex: 1, minHeight: 0, overflow: 'hidden' } },
          h(Stage, { key: surface.stageId, agent: surface, visible })));
    }

    function AgentTerminals({ source, visible }) {
      const [items, setItems] = React.useState(null);
      const [selected, select] = React.useState('');
      // DSH 将最新的 attach 设为可写连接。恢复隐藏标签时先看列表，等用户打开才连接。
      const [viewed, setViewed] = React.useState('');
      // 隐藏时只保留现有连接。列表移除所选终端后，即使同一 ID 再出现也等到显示时再连接。
      React.useEffect(() => {
        setViewed(previous => visible || previous === selected ? selected : '');
      }, [visible, selected]);
      const [failed, setFailed] = React.useState(false);
      const [attempt, setAttempt] = React.useState(0);
      React.useEffect(() => {
        let active = true;
        let stream;
        async function watch() {
          stream = source.roster();
          for await (const item of stream) {
            if (!active) return;
            const agents = item.value.filter(info => info.origin === 'agent' && info.id);
            item.accept();
            setItems(agents);
            select(previous => {
              if (agents.some(info => info.id === previous)) return previous;
              const first = agents.find(info => info.state === 'running') || agents[0];
              return first ? first.id : '';
            });
          }
        }
        watch().catch(() => { if (active) setFailed(true); });
        return () => {
          active = false;
          if (stream) void stream.dispose();
        };
      }, [source.sessionId, attempt]);

      return h('section', { style: { position: 'absolute', inset: 0, display: 'flex',
        flexDirection: 'column', color: 'var(--dsw-alias-label-primary)', fontSize: 13 } },
        failed && h('div', { role: 'alert', style: { padding: 12 } }, '无法更新终端列表 ',
          h('button', { type: 'button', onClick: () => {
            setFailed(false); setAttempt(value => value + 1);
          } }, '重试')),
        !selected && !failed && h('div', { role: 'status', style: { padding: 16 } },
          items === null ? '正在读取终端列表…' : '当前会话暂无 Agent 终端'),
        selected && h('div', { style: { display: 'flex', alignItems: 'center', gap: 10, padding: '8px 12px' } },
          h('select', { 'aria-label': '选择 Agent 终端', value: selected, onChange: event => select(event.target.value),
            style: { minWidth: 0, flex: 1, font: 'inherit', padding: 6, borderRadius: 6 } },
          items.map((info, index) => h('option', { key: info.id, value: info.id },
            (index + 1) + '. ' + (info.title || info.id) + ' · ' +
            (info.state === 'running' ? '运行中' : info.state === 'exited' ? '已退出' : '失败'))))),
        selected && (visible || viewed === selected) && h(AgentScreen, { key: selected, source, id: selected, visible }));
    }

    // 只让这个入口依赖终端服务。裁剪过的 profile 仍能使用原生终端和共享浏览器。
    function registerAgentTerminals(ctx) {
      const exchange = (stageId, command) => {
        const surface = surfaces.get(stageId);
        return surface ? JSON.stringify(surface.exchange(command)) : '';
      };
      window.__dshAgentTerminal = exchange;
      const unregisterType = ctx.effect(() => ctx.sidebarRightTabs.register({
        id: AGENT_TAB, kind: AGENT_TAB, priority: 'extension', multiple: false, keepMounted: true,
        title: () => 'Agent 终端',
        guide: [{ id: 'view', order: 22, title: () => 'Agent 终端',
          description: () => '查看和接管当前会话的持久终端' }],
      }), 'harmony-agent-terminal.type');
      const unregisterBody = ctx.effect(() => ctx.slots.inject('sidebar.right.pane.tab', () => ctx.slots.register({
        name: 'sidebar.right.pane.tab', key: AGENT_TAB,
        inject: sessionId => ({ source: agentTerminalSource(ctx.remote, sessionId) }),
      }, function AgentTab({ source, useTabInfo }) {
        const visible = !isTabInfoHidden(useTabInfo());
        if (!source.sessionId) return null;
        return h(AgentTerminals, { key: source.sessionId, source, visible });
      })), 'harmony-agent-terminal.body');
      return () => {
        if (window.__dshAgentTerminal === exchange) delete window.__dshAgentTerminal;
        for (const surface of surfaces.values()) surface.close();
        unregisterBody();
        unregisterType();
      };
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
          const closeShell = window.__dshCloseShell = owner => {
            for (const shell of shells.values()) {
              if (shell.owner === owner) return ctx.sidebarRight.closeIn(shell.sessionId, shell.tabId);
            }
          };
          window.__dshOpenAgentBrowser = openAgentBrowser;
          window.__dshShowAgentBrowser = showAgentBrowser;
          window.__dshCloseAgentBrowserTabs = closeAgentBrowserTabs;
          window.__dshCollapseRightSidebar = collapseRightSidebar;
          return function () {
            if (window.__dshCloseShell === closeShell) delete window.__dshCloseShell;
            for (const shell of shells.values()) {
              shell.cancelLookup?.();
              send('close', { owner: shell.owner });
            }
            shells.clear();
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
            multiple: true,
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
          return ctx.sidebarRight.registerCloseHandler(TAB_KIND, function (sessionId, tab) {
            const key = shellKey(sessionId, tab.id);
            const shell = shells.get(key);
            if (!shell) return;
            shells.delete(key);
            shell.cancelLookup?.();
            shell.report = null;
            send('close', { owner: shell.owner });
          });
        }, 'harmony-terminal.close');

        ctx.effect(function () {
          return ctx.slots.inject('sidebar.right.pane.tab', function () {
            return ctx.slots.register({
              name: 'sidebar.right.pane.tab',
              key: TAB_ID,
              inject: sessionId => ({ sessionId }),
            }, Stage);
          });
        }, 'harmony-terminal.body');

        ctx.inject(['remote', 'remoteAccess', 'remote:pluginManager', 'remote:terminal'], watchTerminalBundle);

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
        } catch (error) {
          window.__dshHarmonyTerminalError = String(error && error.stack || error);
          throw error;
        }
      },
    };
  },
});
