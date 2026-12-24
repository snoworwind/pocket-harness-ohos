import { common } from '@kit.AbilityKit';
import { util } from '@kit.ArkTS';
import { window } from '@kit.ArkUI';
import { pasteboard } from '@kit.BasicServicesKit';
import { inputMethod } from '@kit.IMEKit';
import { KeyCode } from '@kit.InputKit';
import { KeyboardAvoidMode as UIKeyboardAvoidMode } from '@ohos.arkui.UIContext';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { execStart, execPoll, execRelease, execWrite, execResize, execTerminate } from 'iec';
import { NativeRuntime } from '../platform/NativeRuntime';
import { AgentTerminal, AgentTerminalFrame } from '../platform/AgentTerminal';
import terminal from 'libdsh_terminal.so';
import { TerminalSelection } from './TerminalSelection';

interface TerminalNative {
  create(cols: number, rows: number): number;
  destroy(handle: number): void;
  input(handle: number, data: Uint8Array): void;
  resize(handle: number, cols: number, rows: number): void;
  copyScreen(handle: number, buffer: ArrayBuffer): number;
  scrollbackCount(handle: number): number;
  copyScrollback(handle: number, index: number, buffer: ArrayBuffer): number;
  cursor(handle: number): number;
  cellBytes(): number;
  readOutput(handle: number): string;
}

interface CellData {
  ch: string;
  fg: number;
  bg: number;
  attrs: number;
  width: number;
}

const term = terminal as TerminalNative;

const CELL_BYTES = 16;
const FONT_SIZE = 14;
const DEFAULT_FG = '#d6d6d6';
const DEFAULT_BG = '#101113';
const EMPTY_INPUT = new Uint8Array(0);
const POLL_ACTIVE_MS = 25;
const POLL_HIDDEN_MS = 300;

class TerminalSession {
  private id: number = -1;
  private timer: number = -1;
  private pollIntervalMs: number = POLL_ACTIVE_MS;
  private base64 = new util.Base64Helper();
  private encoder = new util.TextEncoder();
  private pending: Uint8Array = EMPTY_INPUT;
  private onOutput: (bytes: Uint8Array) => void;
  private onExit: (code: number) => void;
  ended: boolean = false;

  constructor(command: string, args: string[], cwd: string, env: Record<string, string>,
    onOutput: (bytes: Uint8Array) => void, onExit: (code: number) => void) {
    this.onOutput = onOutput;
    this.onExit = onExit;
    const handle = execStart({ cmd: command, args: args, cwd: cwd, env: env, envReplace: true,
      keepStdinOpen: true, pty: true, cols: 80, rows: 24, timeoutMs: 0, maxOutputBytes: 67108864 });
    this.id = handle.id;
    this.timer = setInterval(() => this.poll(), this.pollIntervalMs);
  }

  setPollInterval(ms: number): void {
    if (this.ended || this.pollIntervalMs === ms) { return; }
    const speedingUp = ms < this.pollIntervalMs;
    this.pollIntervalMs = ms;
    if (this.timer >= 0) { clearInterval(this.timer); this.timer = -1; }
    if (speedingUp) {
      this.poll();
    }
    if (!this.ended) {
      this.timer = setInterval(() => this.poll(), this.pollIntervalMs);
    }
  }

  private poll(): void {
    if (this.ended) return;
    try {
      this.flushInput();
      const chunk = execPoll(this.id, 65536, 65536, 'base64');
      if (chunk.out) this.onOutput(this.base64.decodeSync(chunk.out));
      if (chunk.err) this.onOutput(this.base64.decodeSync(chunk.err));
      if (!chunk.running && chunk.outEof && chunk.errEof) {
        this.ended = true;
        if (this.timer >= 0) { clearInterval(this.timer); this.timer = -1; }
        execRelease(this.id);
        this.onExit(chunk.code);
      }
    } catch (error) {
      this.ended = true;
      if (this.timer >= 0) { clearInterval(this.timer); this.timer = -1; }
      try { execTerminate(this.id, 0); } catch (ignored) { /* 已退出 */ }
      try { execRelease(this.id); } catch (ignored) { /* 已释放 */ }
      this.onExit(-1);
    }
  }

  write(text: string): void {
    if (this.ended || text.length === 0) return;
    const maxPendingBytes = 1048576;
    const data = this.encoder.encodeInto(text);
    const available = maxPendingBytes - this.pending.length;
    if (available <= 0) {
      this.flushInput();
      return;
    }
    const chunk = data.length <= available ? data : data.subarray(0, available);
    if (this.pending.length === 0) {
      this.pending = chunk;
    } else {
      const joined = new Uint8Array(this.pending.length + chunk.length);
      joined.set(this.pending); joined.set(chunk, this.pending.length);
      this.pending = joined;
    }
    this.flushInput();
  }

  private flushInput(): void {
    if (this.pending.length === 0) return;
    const count = execWrite(this.id, this.pending.length <= 16384 ? this.pending : this.pending.subarray(0, 16384));
    if (count < 0 || count >= this.pending.length) this.pending = EMPTY_INPUT;
    else if (count > 0) this.pending = this.pending.subarray(count);
  }

  resize(cols: number, rows: number): void {
    if (!this.ended) execResize(this.id, cols, rows);
  }

  close(): void {
    if (this.ended) return;
    this.ended = true;
    if (this.timer >= 0) { clearInterval(this.timer); this.timer = -1; }
    this.onOutput = () => {};
    this.onExit = () => {};
    try { execTerminate(this.id, 0); } catch (error) { /* 已退出 */ }
    try { execRelease(this.id); } catch (error) { /* 已释放 */ }
  }
}

// 原生 Bash 和 DSH 终端可同时挂载，共享同一窗口的键盘避让设置。
let mountedTerminals: number = 0;
let previousKeyboardMode: UIKeyboardAvoidMode = UIKeyboardAvoidMode.OFFSET;

@Component
export struct TerminalView {
  runtime?: NativeRuntime;
  agent?: AgentTerminal;
  onClose: () => void = () => {};
  // 页面 tab body 的矩形（vp == CSS 像素）与可见性，由 Index 从桥消息里更新。
  // 名字带 stage 前缀：width/height 与组件自身的同名属性方法冲突。
  @Prop stageLeft: number = 0;
  @Prop stageTop: number = 0;
  // 当前会话的工作目录（页面从宿主 API 解析后下发）；空则退回工作区根目录。
  @Prop @Watch('onWorkspaceCwdChange') workspaceCwd: string = '';
  private appliedCwd: string = '';
  @Prop stageWidth: number = 0;
  @Prop stageHeight: number = 0;
  @Prop @Watch('onVisibilityChange') visible: boolean = true;
  @State private status: string = '正在启动终端';
  @State private ready: boolean = false;
  @State private exited: boolean = false;
  @State private reviewing: boolean = false;
  private settings: RenderingContextSettings = new RenderingContextSettings(true);
  private ctx: CanvasRenderingContext2D = new CanvasRenderingContext2D(this.settings);
  private handle: number = 0;
  private session?: TerminalSession;
  private encoder = new util.TextEncoder();
  @State private agentWritable: boolean = false;
  private hostCols: number = 0;
  private hostRows: number = 0;
  private requestedCols: number = 0;
  private requestedRows: number = 0;
  private screenBuf: ArrayBuffer = new ArrayBuffer(0);
  private cellBuf: ArrayBuffer = new ArrayBuffer(0);
  private cols: number = 80;
  private rows: number = 24;
  private cellW: number = 8;
  private cellH: number = 18;
  private cellFont: string = '';
  private fontStyle: number = -1;
  private dirty: boolean = true;
  private timer: number = -1;
  private inputFocused: boolean = false;
  private sbOffset: number = 0;
  private scrollbackCount: number = 0;
  // 保留正在显示的网格；选取时即使 PTY 继续输出，也复制高亮的那一帧。
  private viewport: ArrayBuffer = new ArrayBuffer(0);
  @State private selecting: boolean = false;
  private range: TerminalSelection = new TerminalSelection(this.viewport, 1, CELL_BYTES);
  @State private adjustingStart: boolean = false;
  private dragX: number = 0;
  private dragY: number = 0;
  private dragging: boolean = false;
  private heldWord: boolean = false;
  private downX: number = 0;
  private downY: number = 0;
  private moved: boolean = false;
  private holdTimer: number = -1;
  private lastY: number = 0;
  private viewW: number = 0;
  private viewH: number = 0;
  @State private keyboardHeight: number = 0;
  private win?: window.Window;
  private active: boolean = false;
  private keyboardChanged = (height: number): void => {
    this.keyboardHeight = this.getUIContext().px2vp(height);
    this.sbOffset = 0;
    this.dirty = true;
  };
  private context?: common.UIAbilityContext;
  private root: string = '';

  aboutToAppear(): void {
    this.active = true;
    try { this.context = this.getUIContext().getHostContext() as common.UIAbilityContext; } catch (error) { /* 无上下文 */ }
    if (mountedTerminals++ === 0) {
      previousKeyboardMode = this.getUIContext().getKeyboardAvoidMode();
      this.getUIContext().setKeyboardAvoidMode(UIKeyboardAvoidMode.NONE);
    }
    const context = this.context;
    if (context) window.getLastWindow(context).then((win: window.Window) => {
      if (!this.active) return;
      this.win = win;
      win.on('keyboardHeightChange', this.keyboardChanged);
      this.keyboardChanged(win.getWindowAvoidArea(window.AvoidAreaType.TYPE_KEYBOARD).bottomRect.height);
    }).catch(() => {});
    this.start();
    if (this.visible) {
      this.timer = setInterval(() => this.tick(), 33);
    }
  }

  aboutToDisappear(): void {
    this.active = false;
    this.win?.off('keyboardHeightChange', this.keyboardChanged);
    if (--mountedTerminals === 0) this.getUIContext().setKeyboardAvoidMode(previousKeyboardMode);
    if (this.timer >= 0) { clearInterval(this.timer); this.timer = -1; }
    this.clearSelection();
    this.agent?.close();
    this.session?.close();
    if (this.handle !== 0) { term.destroy(this.handle); this.handle = 0; }
  }

  private tick(): void {
    if (!this.ready || !this.dirty) return;
    this.dirty = false;
    this.draw();
  }

  onVisibilityChange(): void {
    if (this.visible) {
      this.dirty = true;
      if (this.active) {
        this.session?.setPollInterval(POLL_ACTIVE_MS);
        if (this.timer < 0) {
          this.timer = setInterval(() => this.tick(), 33);
        }
      }
      return;
    }
    this.clearSelection();
    if (this.active) {
      if (this.timer >= 0) { clearInterval(this.timer); this.timer = -1; }
      this.session?.setPollInterval(POLL_HIDDEN_MS);
    }
    // 不清空窗口焦点：此时编辑器或弹窗可能已经接管输入。
  }

  // 页面切换到其它会话时，把 shell 跟到新的工作目录（同一个终端会话不重建）。
  onWorkspaceCwdChange(): void {
    const cwd = this.workspaceCwd;
    if (cwd === '' || cwd === this.appliedCwd || !this.session) { return; }
    this.appliedCwd = cwd;
    this.writeCd(cwd);
  }

  // cwd 里的换行/回车/NUL 会把后续内容拼成下一条 shell 命令，直接不发送 cd；
  // 单引号仍按原逻辑转义。exec 的 cwd 不经过 shell 解析，终端仍落在该目录。
  private writeCd(cwd: string): void {
    if (cwd === '' || /[\n\r\u0000]/.test(cwd)) {
      hilog.warn(0, 'DSH_TERM', 'skip cd: cwd contains control characters');
      return;
    }
    this.session?.write("cd '" + cwd.replace(/'/g, "'\\''") + "'\n");
  }

  private createScreen(): void {
    this.handle = term.create(this.cols, this.rows) as number;
    if (this.handle === 0) throw new Error('libghostty-vt 初始化失败');
    this.screenBuf = new ArrayBuffer(this.cols * this.rows * CELL_BYTES);
  }

  private applyAgentFrame(frame: AgentTerminalFrame): void {
    if (!this.active) return;
    if (!this.handle) {
      this.cols = frame.cols;
      this.rows = frame.rows;
      this.createScreen();
    } else if (frame.cols !== this.hostCols || frame.rows !== this.hostRows) {
      this.resizeGrid(frame.cols, frame.rows);
    }
    this.hostCols = frame.cols;
    this.hostRows = frame.rows;
    if (frame.data) {
      term.input(this.handle, this.encoder.encodeInto(frame.data));
      // DSH 持有 PTY。只把用户的操作作为 typed 输入，不能因回放快照或查询光标而接管。
      term.readOutput(this.handle);
    }
    if (frame.initializing) return;
    if (!this.agentWritable && frame.writable) {
      this.requestedCols = frame.cols;
      this.requestedRows = frame.rows;
    }
    this.agentWritable = frame.writable;
    this.status = '';
    this.ready = true;
    this.dirty = true;
  }

  private async start(): Promise<void> {
    if (this.agent) {
      this.status = '正在连接终端';
      this.agent.start((frame: AgentTerminalFrame) => this.applyAgentFrame(frame));
      return;
    }
    const context = this.context;
    if (!context) { this.exited = true; this.status = '没有应用上下文'; return; }
    const runtime = this.runtime;
    if (!runtime) { this.exited = true; this.status = '运行时未就绪'; return; }
    try {
      // 复用 Index 的运行时：probeCaps/startIecServer 已经在 ensure() 里做过。
      hilog.info(0, 'DSH_TERM', 'ensure runtime');
      await runtime.ensure();
      if (!this.active) return;
      this.root = runtime.rootDir;
      if (this.root === '') { this.exited = true; this.status = '运行时目录为空'; return; }
      this.status = '正在启动 bash';
      hilog.info(0, 'DSH_TERM', 'create screen');
      this.createScreen();
      hilog.info(0, 'DSH_TERM', 'screen created: %{public}s', this.handle.toString());
      hilog.info(0, 'DSH_TERM', 'start bash');
      const env: Record<string, string> = {};
      const baseEnv = runtime.environment;
      for (const key of Object.keys(baseEnv)) { env[key] = baseEnv[key]; }
      env['TERM'] = 'xterm-256color';
      env['COLORTERM'] = 'truecolor';
      env['SHELL'] = this.root + '/bin/bash';
      // 终端要落在项目/工作区目录：exec 的 cwd 偶尔会被沙箱改写成根目录，
      // 这里再显式 cd 一次兜底（PWD 也一并设好，避免提示符显示 /）。
      const workspace = this.workspaceCwd !== '' ? this.workspaceCwd : runtime.workspaceDirectory();
      this.appliedCwd = workspace;
      env['PWD'] = workspace;
      this.session = new TerminalSession(this.root + '/bin/bash', ['-i'], workspace, env,
        (bytes: Uint8Array) => {
          term.input(this.handle, bytes);
          const reply = term.readOutput(this.handle);
          if (reply !== '') this.session?.write(reply);
          this.dirty = true;
        },
        (code: number) => {
          this.exited = true;
          this.status = 'bash 已退出（' + code.toString() + '）';
        });
      if (!this.visible) {
        this.session.setPollInterval(POLL_HIDDEN_MS);
      }
      this.writeCd(workspace);
      this.status = '';
      this.exited = false;
      this.ready = true;
      hilog.info(0, 'DSH_TERM', 'bash started');
      this.dirty = true;
    } catch (error) {
      if (this.handle !== 0) {
        try { term.destroy(this.handle); } catch (_ignored) { /* 已销毁 */ }
        this.handle = 0;
      }
      this.exited = true;
      this.status = '终端启动失败：' + (error as Error).message;
    }
  }

  private colorOf(value: number, fallback: string): string {
    if (value === 0xFFFFFFFF) return fallback;
    return '#' + (value & 0xFFFFFF).toString(16).padStart(6, '0');
  }

  private drawCell(x: number, y: number, ch: string, fg: number, bg: number, attrs: number, width: number): void {
    let foreground = this.colorOf(fg, DEFAULT_FG);
    let background = this.colorOf(bg, DEFAULT_BG);
    if ((attrs & 8) !== 0) {
      const swap = foreground; foreground = background; background = swap;
    }
    if (background !== DEFAULT_BG) {
      this.ctx.fillStyle = background;
      this.ctx.fillRect(x, y, this.cellW * width, this.cellH);
    }
    if (ch === '' || ch === '\u0000') return;
    if (ch === ' ' && bg === 0xFFFFFFFF && attrs === 0) return;
    this.ctx.fillStyle = foreground;
    const style = attrs & 5;
    if (style !== this.fontStyle) {
      this.ctx.font = ((style & 4) !== 0 ? 'italic ' : '') + ((style & 1) !== 0 ? 'bold ' : '') + this.cellFont;
      this.fontStyle = style;
    }
    this.ctx.fillText(ch, x, y + this.cellH - 4);
    if ((attrs & 2) !== 0) {
      const w = this.cellW * width;
      this.ctx.fillRect(x, y + this.cellH - 2, w, 1);
    }
    if ((attrs & 32) !== 0) this.ctx.fillRect(x, y + this.cellH / 2, this.cellW * width, 1);
  }

  private decodeCell(view: DataView, index: number): CellData {
    const off = index * CELL_BYTES;
    const code = view.getUint32(off, true);
    const ch = code > 0 && code <= 0x10FFFF ? String.fromCodePoint(code) : '';
    return {
      ch: ch, fg: view.getUint32(off + 4, true), bg: view.getUint32(off + 8, true),
      attrs: view.getUint8(off + 12), width: Math.max(1, view.getUint8(off + 13))
    };
  }

  private resizeGrid(cols: number, rows: number): void {
    if (cols === this.cols && rows === this.rows) return;
    this.clearSelection();
    this.cols = cols;
    this.rows = rows;
    term.resize(this.handle, cols, rows);
    this.sbOffset = 0;
    this.screenBuf = new ArrayBuffer(cols * rows * CELL_BYTES);
  }

  private draw(): void {
    if (this.handle === 0) return;
    // The canvas is the authority on the usable area. Resizing it is reported
    // through onAreaChange while the soft keyboard is up, but the change back
    // when the keyboard closes is not, and a stale height would leave the PTY
    // with the rows it had while the keyboard covered the screen.
    if (this.ctx.width > 0 && this.ctx.height > 0) {
      this.viewW = this.ctx.width;
      this.viewH = this.ctx.height;
    }
    const width = this.viewW;
    const height = this.viewH;
    if (width < 10 || height < 10) { this.dirty = true; return; }
    // 每帧按当前屏幕密度计算一次；连续同字形的单元格复用 Canvas 字体。
    this.cellFont = this.getUIContext().vp2px(FONT_SIZE).toString() + 'px monospace';
    this.ctx.font = this.cellFont;
    this.fontStyle = 0;
    this.ctx.textBaseline = 'alphabetic';
    this.cellW = Math.max(1, this.ctx.measureText('M').width);
    this.cellH = Math.round(FONT_SIZE * 1.35);
    const visibleRows = Math.min(1024, Math.max(1, Math.floor(height / this.cellH)));
    const visibleCols = Math.min(1024, Math.max(2, Math.floor(width / this.cellW)));

    if (visibleCols !== this.cols || visibleRows !== this.rows) {
      this.resizeGrid(visibleCols, visibleRows);
      hilog.info(0, 'DSH_TERM', 'resize view %{public}s x %{public}s -> %{public}d x %{public}d',
        this.viewW.toString(), this.viewH.toString(), this.cols, this.rows);
      this.session?.resize(this.cols, this.rows);
    }
    if (this.agent && this.agentWritable && this.visible &&
      (this.requestedCols !== this.cols || this.requestedRows !== this.rows)) {
      this.agent.resize(this.cols, this.rows);
      this.requestedCols = this.cols;
      this.requestedRows = this.rows;
    }

    // 隐藏时继续处理 PTY 输入和尺寸变化，重新显示后再取最新画面。
    if (!this.visible) return;
    this.ctx.fillStyle = DEFAULT_BG;
    this.ctx.fillRect(0, 0, width, height);
    if (this.selecting) {
      this.drawSelection();
      return;
    }
    const cells = term.copyScreen(this.handle, this.screenBuf) as number;
    if (cells <= 0) return;
    if (this.viewport.byteLength !== this.screenBuf.byteLength) {
      this.viewport = new ArrayBuffer(this.screenBuf.byteLength);
    }
    const frame = new Uint8Array(this.viewport);
    const stride = this.cols * CELL_BYTES;
    this.scrollbackCount = term.scrollbackCount(this.handle) as number;
    if (this.sbOffset > this.scrollbackCount) this.sbOffset = this.scrollbackCount;
    this.reviewing = this.sbOffset > 0;

    if (this.cellBuf.byteLength < this.cols * CELL_BYTES) {
      this.cellBuf = new ArrayBuffer(this.cols * CELL_BYTES);
    }
    let y = 0;
    // 回看区：从最新的一行往前画。
    const sbRows = Math.min(this.sbOffset, Math.floor(height / this.cellH));
    const scrollback = new DataView(this.cellBuf);
    for (let i = 0; i < sbRows; i++) {
      const index = this.scrollbackCount - this.sbOffset + i;
      if ((term.copyScrollback(this.handle, index, this.cellBuf) as number) < 0) break;
      frame.set(new Uint8Array(this.cellBuf, 0, stride), i * stride);
      for (let col = 0; col < this.cols; col++) {
        const cell = this.decodeCell(scrollback, col);
        this.drawCell(col * this.cellW, y, cell.ch, cell.fg, cell.bg, cell.attrs, cell.width);
      }
      y += this.cellH;
    }
    const screenRows = Math.min(this.rows, visibleRows - sbRows);
    frame.set(new Uint8Array(this.screenBuf, 0, screenRows * stride), sbRows * stride);
    const screen = new DataView(this.screenBuf);
    for (let row = 0; row < screenRows; row++) {
      for (let col = 0; col < Math.min(this.cols, visibleCols); col++) {
        const cell = this.decodeCell(screen, row * this.cols + col);
        this.drawCell(col * this.cellW, y, cell.ch, cell.fg, cell.bg, cell.attrs, cell.width);
      }
      y += this.cellH;
    }
    // 光标只在没有滚动时画。
    if (this.sbOffset === 0) {
      const cursor = term.cursor(this.handle) as number;
      const visible = (cursor & 1) !== 0;
      const col = (cursor >> 1) & 0x7FFF;
      const row = (cursor >> 16) & 0xFFFF;
      if (visible && row < screenRows && col < visibleCols) {
        const cy = sbRows * this.cellH + row * this.cellH;
        this.ctx.fillStyle = '#8ab4f8';
        // 插入点留在字符左侧，不遮住正在编辑的字符。
        this.ctx.fillRect(col * this.cellW, cy, 2, this.cellH - 2);
      }
    }
  }

  private send(text: string): void {
    if (!this.visible || !this.active || this.exited || !text) return;
    if (this.agent && !this.agentWritable) return;
    this.clearSelection();
    this.sbOffset = 0;
    if (this.agent) this.agent.write(text);
    else this.session?.write(text);
    this.dirty = true;
  }

  private openKeyboard(): void {
    if (this.exited || !this.visible || (this.agent && !this.agentWritable)) return;
    if (!this.inputFocused) {
      this.getUIContext().getFocusController().requestFocus(this.agent ? this.agent.key : 'term-input');
    } else if (this.keyboardHeight === 0) {
      inputMethod.getController().showTextInput().catch(() => {});
    }
  }

  private clearSelection(): void {
    this.dragging = false;
    this.heldWord = false;
    if (this.holdTimer >= 0) { clearTimeout(this.holdTimer); this.holdTimer = -1; }
    if (this.selecting) { this.selecting = false; this.dirty = true; }
  }

  private cellAt(x: number, y: number): number {
    const col = Math.max(0, Math.min(this.cols - 1, Math.floor(x / this.cellW)));
    const row = Math.max(0, Math.min(this.rows - 1, Math.floor(y / this.cellH)));
    return this.range.lead(row * this.cols + col);
  }

  private handleX(left: boolean): number {
    const col = left ? this.range.start % this.cols : this.range.end % this.cols + this.range.width(this.range.end);
    return Math.max(2, Math.min(this.viewW - 2, col * this.cellW));
  }

  private handleY(left: boolean): number {
    const row = Math.floor((left ? this.range.start : this.range.end) / this.cols);
    return Math.max(7, Math.min(this.viewH - 7, (row + (left ? 0 : 1)) * this.cellH));
  }

  private paintHandle(left: boolean): void {
    const x = this.handleX(left);
    const y = Math.floor((left ? this.range.start : this.range.end) / this.cols) * this.cellH;
    this.ctx.fillStyle = left === this.range.left ? '#77e5fc' : '#8ab4ff';
    this.ctx.fillRect(x - 1, y, 2, this.cellH);
    this.ctx.beginPath();
    this.ctx.arc(Math.max(7, Math.min(this.viewW - 7, x)), this.handleY(left), 6, 0, Math.PI * 2);
    this.ctx.fill();
  }

  private magnify(): void {
    const index = this.range.active();
    const col = index % this.cols;
    const row = Math.floor(index / this.cols);
    const y = row * this.cellH;
    const w = Math.min(166, this.viewW);
    const x = Math.max(0, Math.min(this.viewW - w, col * this.cellW - w / 2));
    const top = y > 82 ? y - 76 : Math.min(this.viewH - 40, y + 56);
    this.ctx.save();
    this.ctx.fillStyle = '#263445';
    this.ctx.fillRect(x, top, w, 40);
    this.ctx.beginPath();
    this.ctx.rect(x, top, w, 40);
    this.ctx.clip();
    this.ctx.font = this.getUIContext().vp2px(20).toString() + 'px monospace';
    const unit = this.ctx.measureText('M').width;
    for (let c = Math.max(0, col - 7); c < Math.min(this.cols, col + 8); c++) {
      const i = row * this.cols + c;
      if (this.range.lead(i) !== i) continue;
      const px = x + w / 2 + (c - col - this.range.width(index) / 2) * unit;
      if (i === index) {
        this.ctx.fillStyle = '#77e5fc';
        this.ctx.fillRect(px, top + 5, unit * this.range.width(i), 30);
      }
      this.ctx.fillStyle = i === index ? '#101113' : '#ffffff';
      this.ctx.fillText(this.range.charAt(i), px, top + 27);
    }
    this.ctx.restore();
  }

  private drawSelection(): void {
    const frame = new DataView(this.viewport);
    const start = this.range.start;
    const end = this.range.end;
    for (let i = 0; i < this.rows * this.cols; i++) {
      const c = this.decodeCell(frame, i);
      const selected = i >= start && i <= end;
      this.drawCell((i % this.cols) * this.cellW, Math.floor(i / this.cols) * this.cellH, c.ch,
        selected ? 0xffffff : c.fg, selected ? 0x305995 : c.bg, selected ? c.attrs & ~8 : c.attrs, c.width);
      if (c.width === 2 && (i + 1) % this.cols !== 0) i++;
    }
    this.paintHandle(true);
    this.paintHandle(false);
    if (this.dragging && this.viewH > 108) this.magnify();
  }

  private updateRange(): void {
    this.adjustingStart = this.range.left;
    this.dirty = true;
  }

  private grab(x: number, y: number): void {
    const a = Math.hypot(x - this.handleX(true), y - this.handleY(true));
    const b = Math.hypot(x - this.handleX(false), y - this.handleY(false));
    const hit = Math.min(a, b) <= 22;
    const i = this.cellAt(x, y);
    this.range.left = hit ? a < b : i - this.range.start < this.range.end - i;
    // Keep the finger-to-character offset so touching the knob never shifts a row.
    const active = this.range.active();
    this.dragX = hit ? (active % this.cols + 0.5) * this.cellW - x : 0;
    this.dragY = hit ? (Math.floor(active / this.cols) + 0.5) * this.cellH - y : 0;
    if (!hit) this.range.move(i);
    this.dragging = true;
    this.updateRange();
  }

  private async copySelection(): Promise<void> {
    const text = this.range.text();
    if (!text) {
      this.getUIContext().getPromptAction().showToast({ message: '选区为空，请调整手柄' });
      return;
    }
    try {
      await pasteboard.getSystemPasteboard().setData(pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, text));
      this.clearSelection();
      this.getUIContext().getPromptAction().showToast({ message: '已复制' });
    } catch (error) {
      this.getUIContext().getPromptAction().showToast({ message: '复制失败' });
    }
  }

  private surfaceTouch(event: TouchEvent): void {
    if (event.type === TouchType.Cancel || event.touches.length > 1 || event.type === TouchType.Up) {
      if (this.holdTimer >= 0) { clearTimeout(this.holdTimer); this.holdTimer = -1; }
      if (event.type === TouchType.Up && !this.moved && !this.selecting) this.openKeyboard();
      this.moved = true;
      this.dragging = false;
      this.heldWord = false;
      this.dirty = true;
      return;
    }
    if (event.touches.length !== 1 || !this.viewport.byteLength) return;
    const x = event.touches[0].x;
    const y = event.touches[0].y;
    if (event.type === TouchType.Down) {
      this.downX = x;
      this.downY = this.lastY = y;
      this.moved = false;
      if (this.selecting) {
        this.grab(x, y);
        return;
      }
      this.holdTimer = setTimeout(() => {
        this.holdTimer = -1;
        this.range = new TerminalSelection(this.viewport, this.cols, CELL_BYTES);
        this.range.word(this.cellAt(x, y));
        this.heldWord = true;
        this.dragX = this.dragY = 0;
        this.selecting = true;
        this.updateRange();
      }, 420);
    } else if (event.type === TouchType.Move) {
      if (this.selecting) {
        if (this.heldWord) {
          if (Math.hypot(x - this.downX, y - this.downY) < 6) return;
          this.range.left = this.cellAt(x, y) < this.cellAt(this.downX, this.downY);
          this.heldWord = false;
          this.dragging = true;
        }
        if (!this.dragging) return;
        this.range.move(this.cellAt(x + this.dragX, y + this.dragY));
        this.updateRange();
        return;
      }
      if (Math.abs(y - this.downY) > 8 || Math.abs(x - this.downX) > 8) {
        this.moved = true;
        this.clearSelection();
      }
      const delta = Math.trunc((y - this.lastY) / 9);
      if (delta !== 0) {
        this.sbOffset = Math.max(0, Math.min(this.scrollbackCount, this.sbOffset + delta));
        this.lastY += delta * 9;
        this.dirty = true;
      }
    }
  }

  private arrowKey(event: KeyEvent): boolean {
    let seq = '';
    switch (event.keyCode) {
      case KeyCode.KEYCODE_DPAD_LEFT: seq = '\u001b[D'; break;
      case KeyCode.KEYCODE_DPAD_RIGHT: seq = '\u001b[C'; break;
      case KeyCode.KEYCODE_DPAD_UP: seq = '\u001b[A'; break;
      case KeyCode.KEYCODE_DPAD_DOWN: seq = '\u001b[B'; break;
      default: return false;
    }
    if (event.type === KeyType.Down) this.send(seq);
    return true;
  }

  build() {
    Stack() {
      Column() {
        Stack() {
          // 仅用空格作为退格锚点，拦截编辑操作，不保存命令或密码。
          TextInput({ text: ' ' })
            .id(this.agent ? this.agent.key : 'term-input')
            .width(1).height(1).opacity(0)
            .hitTestBehavior(HitTestMode.None)
            .focusable(this.visible && !this.exited && (!this.agent || this.agentWritable))
            .enablePreviewText(false)
            .enableAutoFill(false)
            .onFocus(() => { this.inputFocused = true; })
            .onBlur(() => { this.inputFocused = false; })
            .onKeyPreIme((event: KeyEvent) => this.arrowKey(event))
            .onWillInsert((value: InsertValue) => {
              this.send(value.insertValue);
              return false;
            })
            .onWillDelete((value: DeleteValue) => {
              this.send(value.direction === TextDeleteDirection.BACKWARD ? '\u007f' : '\u001b[3~');
              return false;
            })
            .enterKeyType(EnterKeyType.Send)
            .onSubmit((_key: EnterKeyType, event: SubmitEvent) => {
              event.keepEditableState();
              this.send('\r');
            })
          Canvas(this.ctx)
            .width('100%')
            .height('100%')
            .backgroundColor(DEFAULT_BG)
            .onReady(() => {
              if (this.ctx.width > 0) { this.viewW = this.ctx.width; this.viewH = this.ctx.height; }
              this.dirty = true;
            })
            .onAreaChange((_old: Area, area: Area) => {
              this.viewW = Number(area.width);
              this.viewH = Number(area.height);
              this.dirty = true;
            })
            .onTouch((event: TouchEvent) => this.surfaceTouch(event))
        }
        .width('100%')
        .layoutWeight(1)
        Row({ space: 8 }) {
          Text(this.status)
            .fontSize(10)
            .fontColor('#80ff80')
            .layoutWeight(1)
          if (this.exited) {
            Button('关闭')
              .fontSize(11)
              .height(24)
              .backgroundColor('#3a3d42')
              .fontColor('#e8eaed')
              .onClick(() => { this.onClose(); })
          }
        }
        .width('100%')
        .padding({ left: 8, right: 8 })
        if (this.selecting) {
          Row({ space: 4 }) {
            Button('复制').height(34).fontSize(13).focusOnTouch(false)
              .onClick(() => { this.copySelection(); })
            Scroll() {
              Row({ space: 4 }) {
                this.selectionButton(this.adjustingStart ? '调起点' : '调终点', () => {
                  this.range.left = !this.range.left;
                })
                this.selectionButton('←', () => { this.range.step(-1); })
                this.selectionButton('→', () => { this.range.step(1); })
                this.selectionButton('整行', () => { this.range.expand(false); })
                this.selectionButton('整屏', () => { this.range.expand(true); })
              }
            }.scrollable(ScrollDirection.Horizontal).layoutWeight(1).scrollBar(BarState.Off).edgeEffect(EdgeEffect.None)
            Button('取消').height(34).fontSize(13).focusOnTouch(false)
              .backgroundColor('#363940').onClick(() => this.clearSelection())
          }.height(42).width('100%').padding({ left: 4, right: 4 }).backgroundColor('#17181b')
        } else {
          Scroll() {
            Row({ space: 6 }) {
              if (this.reviewing) {
                Button('↓ 底部').height(32).fontSize(12).focusOnTouch(false)
                  .onClick(() => { this.sbOffset = 0; this.dirty = true; })
              }
              this.keyButton('Esc', '\u001b')
              this.keyButton('Tab', '\t')
              this.keyButton('Ctrl-C', '\u0003')
              this.keyButton('←', '\u001b[D')
              this.keyButton('↑', '\u001b[A')
              this.keyButton('↓', '\u001b[B')
              this.keyButton('→', '\u001b[C')
              this.keyButton('Enter', '\r')
              this.keyButton('行首', '\u0001')
              this.keyButton('行尾', '\u0005')
              this.keyButton('Ctrl-L', '\u000c')
              this.keyButton('Ctrl-D', '\u0004')
              this.keyButton('Ctrl-Z', '\u001a')
              Button('键盘')
                .enabled(!this.agent || this.agentWritable)
                .focusOnTouch(false)
                .fontSize(12)
                .height(30)
                .backgroundColor('#26282c')
                .fontColor('#d6d6d6')
                .onClick(() => this.openKeyboard())
            }.padding({ left: 8, right: 8, top: 6, bottom: 6 })
          }
          .scrollable(ScrollDirection.Horizontal)
          .scrollBar(BarState.Off)
          .edgeEffect(EdgeEffect.None)
          .height(42)
          .width('100%')
          .backgroundColor('#17181b')
        }
      }
      .width('100%')
      .height('100%')
      .backgroundColor(DEFAULT_BG)

      if (!this.ready) {
        Column({ space: 10 }) {
          if (!this.exited) {
            LoadingProgress().width(36).height(36)
          }
          Text(this.status).fontSize(13).fontColor('#9aa0a6')
          if (this.exited) {
            Button('关闭')
              .fontSize(13)
              .height(32)
              .backgroundColor('#3a3d42')
              .fontColor('#e8eaed')
              .onClick(() => { this.onClose(); })
          }
        }
        .width('100%')
        .height('100%')
        .justifyContent(FlexAlign.Center)
        .backgroundColor(DEFAULT_BG)
      }
    }
    // The page owns the tab and its geometry: this view is only the surface that
    // fills the rectangle the tab body reported, so the sidebar and the dock
    // around it stay the page's business.
    .width(this.stageWidth)
    .height(this.stageHeight)
    .position({ x: this.stageLeft, y: this.stageTop })
    .visibility(this.visible ? Visibility.Visible : Visibility.Hidden)
    .hitTestBehavior(this.visible ? HitTestMode.Default : HitTestMode.None)
    .focusable(this.visible)
    .accessibilityLevel(this.visible ? 'auto' : 'no-hide-descendants')
    .padding({ bottom: this.keyboardHeight })
    .backgroundColor(DEFAULT_BG)
  }

  @Builder
  selectionButton(label: string, action: () => void) {
    Button(label).height(34).fontSize(13).padding({ left: 10, right: 10 })
      .focusOnTouch(false).backgroundColor('#263445').fontColor('#a4eaff')
      .onClick(() => { action(); this.updateRange(); })
  }

  @Builder
  keyButton(label: string, seq: string) {
    Button(label)
      .enabled(!this.agent || this.agentWritable)
      .focusOnTouch(false)
      .fontSize(12)
      .height(30)
      .backgroundColor('#26282c')
      .fontColor('#d6d6d6')
      .onClick(() => this.send(seq))
  }
}
