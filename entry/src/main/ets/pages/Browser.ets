import { webview } from '@kit.ArkWeb';
import { url, util } from '@kit.ArkTS';
import { image } from '@kit.ImageKit';
import { fileIo as fs } from '@kit.CoreFileKit';
import { common } from '@kit.AbilityKit';
import { clearAgentBrowserData } from './BrowserData';
import { BROWSER_CLICK_INDEX_PLACEHOLDER, BROWSER_CLICK_SCRIPT_TEMPLATE, BROWSER_INDEX_PLACEHOLDER,
  BROWSER_INPUT_SCRIPT_TEMPLATE, BROWSER_KEY_PLACEHOLDER, BROWSER_MODE_PLACEHOLDER,
  BROWSER_OBSERVE_SCRIPT, BROWSER_OBSERVE_SCRIPT_TEMPLATE,
  BROWSER_OBSERVE_VIEWPORT_ONLY_PLACEHOLDER, BROWSER_OBSERVE_SCOPE_INDEX_PLACEHOLDER,
  BROWSER_PRESS_SCRIPT_TEMPLATE, BROWSER_SELECT_SCRIPT_TEMPLATE,
  BROWSER_TEXT_PLACEHOLDER, BROWSER_ALLOWED_KEYS, BROWSER_ALLOWED_WAIT_MODES, BROWSER_HOVER_SCRIPT_TEMPLATE,
  BROWSER_TEXT_SCRIPT_TEMPLATE, BROWSER_TEXT_OFFSET_PLACEHOLDER, BROWSER_TEXT_LIMIT_PLACEHOLDER,
  BROWSER_DBLCLICK_SCRIPT_TEMPLATE, BROWSER_CHECK_SCRIPT_TEMPLATE, BROWSER_CHECKED_PLACEHOLDER,
  BROWSER_DRAG_SCRIPT_TEMPLATE, BROWSER_FROM_INDEX_PLACEHOLDER, BROWSER_TO_INDEX_PLACEHOLDER,
  BROWSER_SCROLL_ELEMENT_SCRIPT_TEMPLATE, BROWSER_SCROLL_OFFSET_PLACEHOLDER,
  BROWSER_WAIT_PROBE_SCRIPT_TEMPLATE, BROWSER_WAIT_MODE_PLACEHOLDER,
  BROWSER_CLICK_AT_SCRIPT_TEMPLATE, BROWSER_X_PLACEHOLDER, BROWSER_Y_PLACEHOLDER,
  BROWSER_SET_VALUE_SCRIPT_TEMPLATE, BROWSER_UPLOAD_FILES_SCRIPT_TEMPLATE,
  BROWSER_FILES_PLACEHOLDER } from './BrowserObserveScript';

// Chrome/ArkWeb 的「历史操作干预」会让 controller.backward()/forward() 跳过
// 没有用户手势产生的历史项（Agent 的 loadUrl 与 el.click() 都属于此类），
// 表现为一次后退直接跳过多页；页面内的 history.back()/forward() 不受该干预。
// 这里只执行固定脚本，不拼接任何 Agent 或网页输入。
const BROWSER_HISTORY_BACK_SCRIPT: string =
  '(function(){try{window.history.back();return true;}catch(e){return false;}})()';
const BROWSER_HISTORY_FORWARD_SCRIPT: string =
  '(function(){try{window.history.forward();return true;}catch(e){return false;}})()';
const BROWSER_WEB_COMPONENT_ID: string = 'ph-agent-browser-web';
const BROWSER_UPLOAD_MAX_BYTES: number = 4 * 1024 * 1024;

function parseIPv6(host: string): number[] | null {
  if (host.indexOf('%') >= 0) { return null; }
  const halves = host.split('::');
  if (halves.length > 2) { return null; }
  const parsePart = (part: string, allowV4: boolean): number[] | null => {
    if (part === '') { return []; }
    const segs = part.split(':');
    const out: number[] = [];
    for (let i = 0; i < segs.length; i++) {
      const seg = segs[i];
      if (allowV4 && i === segs.length - 1 && seg.indexOf('.') >= 0) {
        if (!/^\d{1,3}\.\d{1,3}\.\d{1,3}\.\d{1,3}$/.test(seg)) { return null; }
        const octs = seg.split('.').map((n: string) => parseInt(n, 10));
        if (octs.some((n: number) => !Number.isFinite(n) || n < 0 || n > 255)) { return null; }
        out.push((octs[0] << 8) | octs[1]);
        out.push((octs[2] << 8) | octs[3]);
      } else {
        if (!/^[0-9a-f]{1,4}$/i.test(seg)) { return null; }
        out.push(parseInt(seg, 16));
      }
    }
    return out;
  };
  if (halves.length === 1) {
    const groups = parsePart(halves[0], true);
    return groups !== null && groups.length === 8 ? groups : null;
  }
  const left = parsePart(halves[0], false);
  const right = parsePart(halves[1], true);
  if (left === null || right === null) { return null; }
  const missing = 8 - (left.length + right.length);
  if (missing < 1) { return null; }
  const groups = left.slice();
  for (let i = 0; i < missing; i++) { groups.push(0); }
  for (let i = 0; i < right.length; i++) { groups.push(right[i]); }
  return groups;
}

// 仅供宿主持有；调用者负责先完成用户授权。代数随实例、可见性和导航变化失效。
export interface BrowserObservation {
  generation: number;
  title: string;
  url: string;
}

const SENSITIVE_UPLOAD_DIRS: string[] = [
  '.ssh', '.gnupg', '.aws', 'harness-home', 'browser-managed', 'logs'
];
const SENSITIVE_UPLOAD_FILES: string[] = [
  'state.json', 'harmony-native.json', 'ready.json', '.git-credentials', '.netrc', '.npmrc'
];

function isSensitiveUploadPath(p: string): boolean {
  const segs = p.replace(/\/+/g, '/').toLowerCase().split('/').filter((s: string) => s.length > 0);
  if (segs.length === 0) { return false; }
  if (segs[0] === 'proc') { return true; }
  for (let i = 0; i < segs.length; i++) {
    if (SENSITIVE_UPLOAD_DIRS.indexOf(segs[i]) >= 0) { return true; }
  }
  const last = segs[segs.length - 1];
  return SENSITIVE_UPLOAD_FILES.indexOf(last) >= 0;
}

export interface BrowserDownloadEntry {
  guid: string;
  fileName: string;
  path: string;
  status: string;
  percentComplete: number;
  receivedBytes: number;
  totalBytes: number;
}

interface ScreenshotPayload {
  path: string;
  mimeType: string;
  bytes: number;
  imageWidth: number;
  imageHeight: number;
  viewportWidth?: number;
  viewportHeight?: number;
}

interface ViewportSizeResult {
  w?: number;
  h?: number;
  hidden?: boolean;
}

interface DownloadsPayload {
  downloads: BrowserDownloadEntry[];
}

interface BrowserUploadFile {
  name: string;
  type: string;
  base64: string;
}

export class BrowserControl {
  private generation: number = 0;
  private attached: boolean = false;
  private visible: boolean = false;
  private pendingNavigation: boolean = false;
  private beginUrl: string = '';
  private endedGeneration: number = -1;
  private isHostVisible: () => boolean = () => false;
  private openPage: (target: string) => boolean = () => false;
  private readPage: () => BrowserObservation | null = () => null;
  private runSnapshot: (viewportOnly?: boolean, scopeRef?: string) => Promise<string> = async () => { throw new Error('Browser unavailable'); };
  private scrollPage: (offset: number) => Promise<string> = async () => { throw new Error('Browser unavailable'); };
  private runClick: (ref: string) => Promise<string> = async () => { throw new Error('Browser unavailable'); };
  private runInput: (ref: string, base64: string, mode: string) => Promise<string> = async () => { throw new Error('Browser unavailable'); };
  private runPress: (key: string) => Promise<string> = async () => { throw new Error('Browser unavailable'); };
  private runSelect: (ref: string, base64: string) => Promise<string> = async () => { throw new Error('Browser unavailable'); };
  private runHover: (ref: string) => Promise<string> = async () => { throw new Error('Browser unavailable'); };
  private runText: (offset: number, limit: number) => Promise<string> = async () => { throw new Error('Browser unavailable'); };
  private navigatePage: (action: string) => boolean = () => false;
  private resetView: () => void = () => {};
  private runDblClick: (ref: string) => Promise<string> = async () => { throw new Error('Browser unavailable'); };
  private runCheck: (ref: string, checked: boolean) => Promise<string> = async () => { throw new Error('Browser unavailable'); };
  private runDrag: (fromRef: string, toRef: string) => Promise<string> = async () => { throw new Error('Browser unavailable'); };
  private runScrollElement: (ref: string, offset: number) => Promise<string> = async () => { throw new Error('Browser unavailable'); };
  private runWaitProbe: (mode: string, base64: string) => Promise<string> = async () => { throw new Error('Browser unavailable'); };
  private runClickAt: (x: number, y: number) => Promise<string> = async () => { throw new Error('Browser unavailable'); };
  private runSetValue: (ref: string, base64: string) => Promise<string> = async () => { throw new Error('Browser unavailable'); };
  private runUpload: (ref: string, paths: string[]) => Promise<string> = async () => { throw new Error('Browser unavailable'); };
  private runScreenshot: () => Promise<string> = async () => { throw new Error('Browser unavailable'); };
  private runDownloads: () => Promise<string> = async () => { throw new Error('Browser unavailable'); };
  private diagnostics: string[] = [];

  attach(isHostVisible: () => boolean, openPage: (target: string) => boolean,
    readPage: () => BrowserObservation | null,
    runSnapshot: (viewportOnly?: boolean, scopeRef?: string) => Promise<string> = async () => { throw new Error('Browser unavailable'); },
    scrollPage: (offset: number) => Promise<string> = async () => { throw new Error('Browser unavailable'); },
    runClick: (ref: string) => Promise<string> = async () => { throw new Error('Browser unavailable'); },
    runInput: (ref: string, base64: string, mode: string) => Promise<string> = async () => { throw new Error('Browser unavailable'); },
    runPress: (key: string) => Promise<string> = async () => { throw new Error('Browser unavailable'); },
    runSelect: (ref: string, base64: string) => Promise<string> = async () => { throw new Error('Browser unavailable'); },
    runHover: (ref: string) => Promise<string> = async () => { throw new Error('Browser unavailable'); },
    runText: (offset: number, limit: number) => Promise<string> = async () => { throw new Error('Browser unavailable'); },
    navigatePage: (action: string) => boolean = () => false,
    resetView: () => void = () => {},
    runDblClick: (ref: string) => Promise<string> = async () => { throw new Error('Browser unavailable'); },
    runCheck: (ref: string, checked: boolean) => Promise<string> = async () => { throw new Error('Browser unavailable'); },
    runDrag: (fromRef: string, toRef: string) => Promise<string> = async () => { throw new Error('Browser unavailable'); },
    runScrollElement: (ref: string, offset: number) => Promise<string> = async () => { throw new Error('Browser unavailable'); },
    runWaitProbe: (mode: string, base64: string) => Promise<string> = async () => { throw new Error('Browser unavailable'); },
    runClickAt: (x: number, y: number) => Promise<string> = async () => { throw new Error('Browser unavailable'); },
    runSetValue: (ref: string, base64: string) => Promise<string> = async () => { throw new Error('Browser unavailable'); },
    runUpload: (ref: string, paths: string[]) => Promise<string> = async () => { throw new Error('Browser unavailable'); },
    runScreenshot: () => Promise<string> = async () => { throw new Error('Browser unavailable'); },
    runDownloads: () => Promise<string> = async () => { throw new Error('Browser unavailable'); }): void {
    this.generation++;
    this.pendingNavigation = false;
    this.beginUrl = '';
    this.endedGeneration = -1;
    this.attached = true;
    this.visible = false;
    this.isHostVisible = isHostVisible;
    this.openPage = openPage;
    this.readPage = readPage;
    this.runSnapshot = runSnapshot;
    this.scrollPage = scrollPage;
    this.runClick = runClick;
    this.runInput = runInput;
    this.runPress = runPress;
    this.runSelect = runSelect;
    this.runHover = runHover;
    this.runText = runText;
    this.navigatePage = navigatePage;
    this.resetView = resetView;
    this.runDblClick = runDblClick;
    this.runCheck = runCheck;
    this.runDrag = runDrag;
    this.runScrollElement = runScrollElement;
    this.runWaitProbe = runWaitProbe;
    this.runClickAt = runClickAt;
    this.runSetValue = runSetValue;
    this.runUpload = runUpload;
    this.runScreenshot = runScreenshot;
    this.runDownloads = runDownloads;
    this.diagnostics = [];
  }

  detach(): void {
    this.generation++;
    this.pendingNavigation = false;
    this.beginUrl = '';
    this.endedGeneration = -1;
    this.attached = false;
    this.visible = false;
    this.isHostVisible = () => false;
    this.openPage = () => false;
    this.readPage = () => null;
    this.runSnapshot = async () => { throw new Error('Browser unavailable'); };
    this.scrollPage = async () => { throw new Error('Browser unavailable'); };
    this.runClick = async () => { throw new Error('Browser unavailable'); };
    this.runInput = async () => { throw new Error('Browser unavailable'); };
    this.runPress = async () => { throw new Error('Browser unavailable'); };
    this.runSelect = async () => { throw new Error('Browser unavailable'); };
    this.runHover = async () => { throw new Error('Browser unavailable'); };
    this.runText = async () => { throw new Error('Browser unavailable'); };
    this.navigatePage = () => false;
    this.resetView = () => {};
    this.runDblClick = async () => { throw new Error('Browser unavailable'); };
    this.runCheck = async () => { throw new Error('Browser unavailable'); };
    this.runDrag = async () => { throw new Error('Browser unavailable'); };
    this.runScrollElement = async () => { throw new Error('Browser unavailable'); };
    this.runWaitProbe = async () => { throw new Error('Browser unavailable'); };
    this.runClickAt = async () => { throw new Error('Browser unavailable'); };
    this.runSetValue = async () => { throw new Error('Browser unavailable'); };
    this.runUpload = async () => { throw new Error('Browser unavailable'); };
    this.runScreenshot = async () => { throw new Error('Browser unavailable'); };
    this.runDownloads = async () => { throw new Error('Browser unavailable'); };
    this.diagnostics = [];
  }

  setVisible(visible: boolean): void {
    if (this.visible !== visible) {
      this.generation++;
      this.visible = visible;
      this.pendingNavigation = false;
      this.beginUrl = '';
      this.endedGeneration = -1;
    }
  }

  navigationChanged(): void {
    this.generation++;
    this.beginUrl = '';
    this.endedGeneration = -1;
  }

  // Arm immediately before submitting an approved open. Manual navigation and
  // every subsequent main-frame begin invalidate previously observed ends.
  armRebind(generation: number): boolean {
    if (this.currentGeneration() !== generation) { return false; }
    this.pendingNavigation = true;
    this.beginUrl = '';
    this.endedGeneration = -1;
    return true;
  }

  pageBegin(pageUrl: string): void {
    this.navigationChanged();
    if (this.pendingNavigation && this.currentGeneration() !== null) { this.beginUrl = pageUrl; }
  }

  pageEnd(pageUrl: string): void {
    if (this.pendingNavigation && this.beginUrl !== '' &&
      (this.beginUrl === pageUrl || /^https?:\/\//i.test(pageUrl)) &&
      this.currentGeneration() !== null) {
      this.beginUrl = pageUrl;
      this.endedGeneration = this.generation;
    }
  }

  rebindPage(): BrowserObservation | null {
    const generation = this.currentGeneration();
    if (!this.pendingNavigation || generation === null || this.endedGeneration !== generation) { return null; }
    const page = this.observe(generation);
    if (page === null || page.url !== this.beginUrl || !/^https?:\/\//i.test(page.url) ||
      this.endedGeneration !== generation || this.currentGeneration() !== generation) { return null; }
    return page;
  }

  consumeRebind(): void {
    this.pendingNavigation = false;
    this.beginUrl = '';
    this.endedGeneration = -1;
  }

  currentGeneration(): number | null {
    return this.attached && this.visible && this.isHostVisible() ? this.generation : null;
  }

  // 必须传入授权时取得的代数；导航开始即撤销该代数。
  open(generation: number, target: string): boolean {
    if (this.currentGeneration() !== generation) { return false; }
    return this.openPage(target);
  }

  observe(generation: number): BrowserObservation | null {
    if (this.currentGeneration() !== generation) { return null; }
    const result = this.readPage();
    if (this.currentGeneration() !== generation || result === null) { return null; }
    result.generation = generation;
    return result;
  }

  scroll(generation: number, direction: string): Promise<string> {
    if (this.currentGeneration() !== generation || (direction !== 'up' && direction !== 'down')) {
      throw new Error('Browser binding changed');
    }
    return Promise.resolve(this.scrollPage(direction === 'up' ? -400 : 400)).then((result: string): string => {
      if (this.currentGeneration() !== generation) { throw new Error('Browser binding changed'); }
      return result;
    });
  }

  // The caller must have consumed native approval and must validate the session
  // and URL/title again after awaiting. No retry on errors or binding changes.
  async snapshot(generation: number, viewportOnly?: boolean, scopeRef?: string): Promise<string> {
    if (this.currentGeneration() !== generation) { throw new Error('Browser binding changed'); }
    if (scopeRef !== undefined) { this.validRefIndex(scopeRef); }
    const result = await this.runSnapshot(viewportOnly === true, scopeRef);
    if (this.currentGeneration() !== generation) { throw new Error('Browser binding changed'); }
    return result;
  }

  // A reference is only meaningful for the snapshot that produced it and may be
  // stale. The program is fixed; only a bounded integer index is substituted.
  // A returned 'clicked' means the click was dispatched, not that the page
  // reacted, navigated or stayed stable.
  async click(generation: number, ref: string): Promise<string> {
    if (this.currentGeneration() !== generation) { throw new Error('Browser binding changed'); }
    this.validRefIndex(ref);
    const result = await this.runClick(ref);
    if (this.currentGeneration() !== generation) { throw new Error('Browser binding changed'); }
    return result;
  }

  async clickAt(generation: number, x: number, y: number): Promise<string> {
    if (this.currentGeneration() !== generation) { throw new Error('Browser binding changed'); }
    if (!Number.isInteger(x) || x < 0 || x > 10000 || !Number.isInteger(y) || y < 0 || y > 10000) {
      throw new Error('Invalid coordinates');
    }
    const result = await this.runClickAt(x, y);
    if (this.currentGeneration() !== generation) { throw new Error('Browser binding changed'); }
    return result;
  }

  private validRefIndex(ref: string): number {
    if (typeof ref !== 'string' || !/^e\d{1,3}$/.test(ref)) { throw new Error('Invalid element reference'); }
    const index = Number(ref.slice(1));
    if (!Number.isSafeInteger(index) || index < 0 || index >= 80) { throw new Error('Invalid element reference'); }
    return index;
  }

  private validBase64(value: string): string {
    if (typeof value !== 'string' || value.length > 2048 || value.length % 4 !== 0 ||
      !/^[A-Za-z0-9+/]*={0,2}$/.test(value)) {
      throw new Error('Invalid encoded text');
    }
    return value;
  }

  // Text arrives base64-encoded; the page program decodes it. No agent or page
  // text is ever concatenated into executable source.
  async input(generation: number, ref: string, base64: string, mode: string): Promise<string> {
    if (this.currentGeneration() !== generation) { throw new Error('Browser binding changed'); }
    this.validRefIndex(ref);
    this.validBase64(base64);
    if (mode !== 'fill' && mode !== 'type') { throw new Error('Invalid input mode'); }
    const result = await this.runInput(ref, base64, mode);
    if (this.currentGeneration() !== generation) { throw new Error('Browser binding changed'); }
    return result;
  }

  async setValue(generation: number, ref: string, base64: string): Promise<string> {
    if (this.currentGeneration() !== generation) { throw new Error('Browser binding changed'); }
    this.validRefIndex(ref);
    this.validBase64(base64);
    const result = await this.runSetValue(ref, base64);
    if (this.currentGeneration() !== generation) { throw new Error('Browser binding changed'); }
    return result;
  }

  async upload(generation: number, ref: string, paths: string[]): Promise<string> {
    if (this.currentGeneration() !== generation) { throw new Error('Browser binding changed'); }
    this.validRefIndex(ref);
    if (!Array.isArray(paths) || paths.length < 1 || paths.length > 5) {
      throw new Error('Invalid upload paths');
    }
    for (let i = 0; i < paths.length; i++) {
      const p = paths[i];
      if (typeof p !== 'string' || !p.startsWith('/') || p.length > 512 ||
        /[\u0000-\u001f\u007f]/.test(p) || p.split('/').indexOf('..') >= 0 ||
        isSensitiveUploadPath(p)) {
        throw new Error('Invalid upload path');
      }
    }
    const result = await this.runUpload(ref, paths.slice());
    if (this.currentGeneration() !== generation) { throw new Error('Browser binding changed'); }
    return result;
  }

  async screenshot(generation: number): Promise<string> {
    if (this.currentGeneration() !== generation) { throw new Error('Browser binding changed'); }
    const result = await this.runScreenshot();
    if (this.currentGeneration() !== generation) { throw new Error('Browser binding changed'); }
    return result;
  }

  async downloads(generation: number): Promise<string> {
    if (this.currentGeneration() !== generation) { throw new Error('Browser binding changed'); }
    const result = await this.runDownloads();
    if (this.currentGeneration() !== generation) { throw new Error('Browser binding changed'); }
    return result;
  }

  async press(generation: number, key: string): Promise<string> {
    if (this.currentGeneration() !== generation) { throw new Error('Browser binding changed'); }
    if (typeof key !== 'string' || BROWSER_ALLOWED_KEYS.indexOf(key) < 0) { throw new Error('Unsupported key'); }
    const result = await this.runPress(key);
    if (this.currentGeneration() !== generation) { throw new Error('Browser binding changed'); }
    return result;
  }

  async select(generation: number, ref: string, base64: string): Promise<string> {
    if (this.currentGeneration() !== generation) { throw new Error('Browser binding changed'); }
    this.validRefIndex(ref);
    this.validBase64(base64);
    const result = await this.runSelect(ref, base64);
    if (this.currentGeneration() !== generation) { throw new Error('Browser binding changed'); }
    return result;
  }

  // Hover dispatches pointer-hover events so menus that open on mouseenter can
  // be observed. Synthetic hover does not move the real cursor; 'hovered' only
  // attests dispatch, not that any menu actually opened.
  async hover(generation: number, ref: string): Promise<string> {
    if (this.currentGeneration() !== generation) { throw new Error('Browser binding changed'); }
    this.validRefIndex(ref);
    const result = await this.runHover(ref);
    if (this.currentGeneration() !== generation) { throw new Error('Browser binding changed'); }
    return result;
  }

  // Readable text is a read-only operation, but it still needs the same
  // generation checks: a navigation mid-read must not return another page.
  async text(generation: number, offset: number, limit: number): Promise<string> {
    if (this.currentGeneration() !== generation) { throw new Error('Browser binding changed'); }
    if (!Number.isSafeInteger(offset) || offset < 0 || offset > 200000) { throw new Error('Invalid text offset'); }
    if (!Number.isSafeInteger(limit) || limit < 1 || limit > 8000) { throw new Error('Invalid text limit'); }
    const result = await this.runText(offset, limit);
    if (this.currentGeneration() !== generation) { throw new Error('Browser binding changed'); }
    return result;
  }

  // History navigation is native-only (no page script). It invalidates every
  // outstanding reference because the document changes.
  navigate(generation: number, action: string): void {
    if (this.currentGeneration() !== generation) { throw new Error('Browser binding changed'); }
    if (action !== 'back' && action !== 'forward' && action !== 'refresh') { throw new Error('Invalid navigation action'); }
    this.navigationChanged();
    if (!this.navigatePage(action)) { throw new Error('Navigation unavailable'); }
  }

  async dblclick(generation: number, ref: string): Promise<string> {
    if (this.currentGeneration() !== generation) { throw new Error('Browser binding changed'); }
    this.validRefIndex(ref);
    const result = await this.runDblClick(ref);
    if (this.currentGeneration() !== generation) { throw new Error('Browser binding changed'); }
    return result;
  }

  async check(generation: number, ref: string, checked: boolean): Promise<string> {
    if (this.currentGeneration() !== generation) { throw new Error('Browser binding changed'); }
    this.validRefIndex(ref);
    if (typeof checked !== 'boolean') { throw new Error('Invalid checked state'); }
    const result = await this.runCheck(ref, checked);
    if (this.currentGeneration() !== generation) { throw new Error('Browser binding changed'); }
    return result;
  }

  async drag(generation: number, fromRef: string, toRef: string): Promise<string> {
    if (this.currentGeneration() !== generation) { throw new Error('Browser binding changed'); }
    this.validRefIndex(fromRef);
    this.validRefIndex(toRef);
    const result = await this.runDrag(fromRef, toRef);
    if (this.currentGeneration() !== generation) { throw new Error('Browser binding changed'); }
    return result;
  }

  async scrollElement(generation: number, ref: string, direction: string): Promise<string> {
    if (this.currentGeneration() !== generation || (direction !== 'up' && direction !== 'down')) {
      throw new Error('Browser binding changed');
    }
    this.validRefIndex(ref);
    const result = await this.runScrollElement(ref, direction === 'up' ? -400 : 400);
    if (this.currentGeneration() !== generation) { throw new Error('Browser binding changed'); }
    return result;
  }

  async waitFor(generation: number, mode: string, base64: string, timeoutMs: number): Promise<string> {
    if (this.currentGeneration() !== generation) { throw new Error('Browser binding changed'); }
    if (BROWSER_ALLOWED_WAIT_MODES.indexOf(mode) < 0) { throw new Error('Invalid wait mode'); }
    this.validBase64(base64);
    if (!Number.isSafeInteger(timeoutMs) || timeoutMs < 200 || timeoutMs > 15000) { throw new Error('Invalid wait timeout'); }
    const deadline = Date.now() + timeoutMs;
    while (true) {
      if (this.currentGeneration() !== generation) { throw new Error('Browser binding changed'); }
      const remaining = deadline - Date.now();
      if (remaining <= 0) { return 'timeout'; }
      let probeTimer: number = -1;
      const probeTimeout = new Promise<string>((resolve: (v: string) => void) => {
        probeTimer = setTimeout(() => resolve('timeout'), remaining);
      });
      let raw: string;
      try {
        raw = await Promise.race([this.runWaitProbe(mode, base64), probeTimeout]);
      } finally {
        if (probeTimer !== -1) { clearTimeout(probeTimer); }
      }
      if (this.currentGeneration() !== generation) { throw new Error('Browser binding changed'); }
      if (raw === 'timeout') { return 'timeout'; }
      let status: string = raw;
      if (typeof raw === 'string' && raw.startsWith('"')) {
        try { status = JSON.parse(raw) as string; } catch (_error) { status = 'error'; }
      }
      if (status === 'ready' || status === 'error') { return status; }
      const sleepMs = Math.min(150, deadline - Date.now());
      if (sleepMs <= 0) { return 'timeout'; }
      await new Promise<void>((resolve: () => void) => { setTimeout(() => resolve(), sleepMs); });
    }
  }

  recordDiagnostic(entry: string): void {
    const clean = entry.replace(/[\u0000-\u001f]/g, ' ').trim().slice(0, 200);
    if (clean === '') { return; }
    this.diagnostics.push(clean);
    if (this.diagnostics.length > 20) { this.diagnostics.shift(); }
  }

  getDiagnostics(): string[] {
    return this.diagnostics.slice();
  }

  takeDiagnostics(): string[] {
    const out = this.diagnostics.slice(-10);
    this.diagnostics = [];
    return out;
  }

  // 关闭浏览器只清数据和重置页面，不卸载隐藏 Web：后台重新唤起时仍有已
  // attach 的实例可用（后台无法新挂载并 attach 一个 BrowserView）。
  reset(): void {
    try { this.resetView(); } catch (_error) { /* Web 未 attach */ }
  }
}

// 地址栏输入只接受 http(s)，但允许省略协议：`example.com`、`https:example.com`
// 都补成 `https://example.com`。显式写出的其它协议（file:、javascript:、data:…）
// 一律拒绝——这里只做补全，不做协议猜测。
export function normalizeBrowserAddress(raw: string): string {
  const text = typeof raw === 'string' ? raw.trim() : '';
  if (text === '') { return ''; }
  const full = /^([A-Za-z][A-Za-z0-9+.-]*):\/\//.exec(text);
  if (full !== null) {
    return /^(https?)$/i.test(full[1]) ? text : '';
  }
  const sloppy = /^(https?):/i.exec(text);
  if (sloppy !== null) {
    const rest = text.slice(sloppy[0].length).replace(/^\/+/, '');
    return sloppy[1].toLowerCase() + '://' + rest;
  }
  // `host:port` 的冒号后面是数字，不是协议名，按无协议地址补全。
  if (/^[A-Za-z][A-Za-z0-9+.-]*:(?!\d)/.test(text)) { return ''; }
  return 'https://' + text;
}

// 独立 Web 实例：不注册 DSH 的 javascriptProxy、文档脚本或 console 桥。
@Component
export struct BrowserView {
  @Prop stageLeft: number = 0;
  @Prop stageTop: number = 0;
  @Prop stageWidth: number = 0;
  @Prop stageHeight: number = 0;
  @Prop presented: boolean = false;
  @Prop floating: boolean = false;
  @Prop hostForeground: boolean = true;
  onSurfaceReady: (ready: boolean) => void = () => {};
  private controllerReady: boolean = false;
  private webHasArea: boolean = false;
  @Prop dark: boolean = false;
  @Watch('visibilityChanged') @Prop active: boolean = false;
  // 切换会话默认保留 incognito 页面与数据；清理由关闭浏览器或点击「清数据」触发。
  @Watch('sessionChanged') @Prop sessionId: string = '';
  control: BrowserControl = new BrowserControl();
  isHostVisible: () => boolean = () => false;
  // 只关闭侧栏浏览器标签，不停止后台浏览器；真正停止由主界面状态条调用。
  onClose: () => void = () => {};
  // 通知宿主：自动导航没有触发新的页面结束事件，而是转成了下载。
  onDownloadStarted: () => void = () => {};
  onStartAgent: () => void = () => {};
  onStopAgent: () => void = () => {};
  onConfirmPage: () => void = () => {};
  onNavigationFailure: () => void = () => {};
  @Prop agentMessage: string = '';
  @Prop agentConnected: boolean = false;
  @Prop allowIntranet: boolean = false;
  @Prop allowAllPrivate: boolean = false;
  @Prop blockedLocalPort: number = 0;
  @State private notice: string = '';
  private lastSessionId: string = '';
  private uploadBase64: util.Base64Helper = new util.Base64Helper();
  private downloadDelegate: webview.WebDownloadDelegate = new webview.WebDownloadDelegate();
  private downloadDelegateAttached: boolean = false;
  private screenshotSeq: number = 0;
  private downloadItems: BrowserDownloadEntry[] = [];

  aboutToAppear(): void {
    this.lastSessionId = this.sessionId;
    this.control.attach(this.isHostVisible, (target: string): boolean => this.openAuthorized(target),
      (): BrowserObservation | null => this.observePage(),
      (viewportOnly?: boolean, scopeRef?: string): Promise<string> => {
        if (!viewportOnly && !scopeRef) {
          return this.controller.runJavaScript(BROWSER_OBSERVE_SCRIPT);
        }
        const scopeIdx = scopeRef ? String(Number(scopeRef.slice(1))) : '-1';
        const script = BROWSER_OBSERVE_SCRIPT_TEMPLATE
          .replace(BROWSER_OBSERVE_VIEWPORT_ONLY_PLACEHOLDER, () => viewportOnly === true ? 'true' : 'false')
          .replace(BROWSER_OBSERVE_SCOPE_INDEX_PLACEHOLDER, () => scopeIdx);
        return this.controller.runJavaScript(script);
      },
      (offset: number): Promise<string> => {
        // 真机上 controller.scrollBy() 会出现报告成功但页面不动；页面脚本
        // scrollTo 已实测可滚动，且 offset 只来自内部的 ±400，不拼接页面输入。
        // 显式 instant 绕过页面 CSS scroll-behavior:smooth，避免观察时还在动画中。
        return this.controller.runJavaScript(
          '(function(){var y=Math.max(0,(window.scrollY||0)+(' + String(offset) + '));' +
          'try{window.scrollTo({left:0,top:y,behavior:"instant"});}catch(e){window.scrollTo(0,y);}return String(window.scrollY);})()'
        );
      },
      (ref: string): Promise<string> => {
        const index = Number(ref.slice(1));
        const script = BROWSER_CLICK_SCRIPT_TEMPLATE.replace(BROWSER_CLICK_INDEX_PLACEHOLDER, () => String(index));
        return this.controller.runJavaScript(script);
      },
      (ref: string, base64: string, mode: string): Promise<string> => {
        const index = Number(ref.slice(1));
        const script = BROWSER_INPUT_SCRIPT_TEMPLATE.replace(BROWSER_INDEX_PLACEHOLDER, () => String(index))
          .replace(BROWSER_TEXT_PLACEHOLDER, () => base64).replace(BROWSER_MODE_PLACEHOLDER, () => mode);
        return this.controller.runJavaScript(script);
      },
      (key: string): Promise<string> => {
        return this.controller.runJavaScript(BROWSER_PRESS_SCRIPT_TEMPLATE.replace(BROWSER_KEY_PLACEHOLDER, () => key));
      },
      (ref: string, base64: string): Promise<string> => {
        const index = Number(ref.slice(1));
        const script = BROWSER_SELECT_SCRIPT_TEMPLATE.replace(BROWSER_INDEX_PLACEHOLDER, () => String(index))
          .replace(BROWSER_TEXT_PLACEHOLDER, () => base64);
        return this.controller.runJavaScript(script);
      },
      (ref: string): Promise<string> => {
        const index = Number(ref.slice(1));
        const script = BROWSER_HOVER_SCRIPT_TEMPLATE.replace(BROWSER_CLICK_INDEX_PLACEHOLDER, () => String(index));
        return this.controller.runJavaScript(script);
      },
      (offset: number, limit: number): Promise<string> => {
        const script = BROWSER_TEXT_SCRIPT_TEMPLATE
          .replace(BROWSER_TEXT_OFFSET_PLACEHOLDER, () => String(offset))
          .replace(BROWSER_TEXT_LIMIT_PLACEHOLDER, () => String(limit));
        return this.controller.runJavaScript(script);
      },
      (action: string): boolean => {
        if (action === 'back' || action === 'forward') { return this.historyGo(action); }
        try {
          this.controller.refresh();
          return true;
        } catch (error) { return false; }
      },
      (): void => { this.clearSessionData(false); },
      (ref: string): Promise<string> => {
        const index = Number(ref.slice(1));
        const script = BROWSER_DBLCLICK_SCRIPT_TEMPLATE.replace(BROWSER_INDEX_PLACEHOLDER, () => String(index));
        return this.controller.runJavaScript(script);
      },
      (ref: string, checked: boolean): Promise<string> => {
        const index = Number(ref.slice(1));
        const script = BROWSER_CHECK_SCRIPT_TEMPLATE
          .replace(BROWSER_INDEX_PLACEHOLDER, () => String(index))
          .replace(BROWSER_CHECKED_PLACEHOLDER, () => checked ? 'true' : 'false');
        return this.controller.runJavaScript(script);
      },
      (fromRef: string, toRef: string): Promise<string> => {
        const fromIndex = Number(fromRef.slice(1));
        const toIndex = Number(toRef.slice(1));
        const script = BROWSER_DRAG_SCRIPT_TEMPLATE
          .replace(BROWSER_FROM_INDEX_PLACEHOLDER, () => String(fromIndex))
          .replace(BROWSER_TO_INDEX_PLACEHOLDER, () => String(toIndex));
        return this.controller.runJavaScript(script);
      },
      (ref: string, offset: number): Promise<string> => {
        const index = Number(ref.slice(1));
        const script = BROWSER_SCROLL_ELEMENT_SCRIPT_TEMPLATE
          .replace(BROWSER_INDEX_PLACEHOLDER, () => String(index))
          .replace(BROWSER_SCROLL_OFFSET_PLACEHOLDER, () => String(offset));
        return this.controller.runJavaScript(script);
      },
      (mode: string, base64: string): Promise<string> => {
        const script = BROWSER_WAIT_PROBE_SCRIPT_TEMPLATE
          .replace(BROWSER_WAIT_MODE_PLACEHOLDER, () => mode)
          .replace(BROWSER_TEXT_PLACEHOLDER, () => base64);
        return this.controller.runJavaScript(script);
      },
      (x: number, y: number): Promise<string> => {
        const script = BROWSER_CLICK_AT_SCRIPT_TEMPLATE
          .replace(BROWSER_X_PLACEHOLDER, () => String(x))
          .replace(BROWSER_Y_PLACEHOLDER, () => String(y));
        return this.controller.runJavaScript(script);
      },
      (ref: string, base64: string): Promise<string> => {
        const index = Number(ref.slice(1));
        const script = BROWSER_SET_VALUE_SCRIPT_TEMPLATE
          .replace(BROWSER_INDEX_PLACEHOLDER, () => String(index))
          .replace(BROWSER_TEXT_PLACEHOLDER, () => base64);
        return this.controller.runJavaScript(script);
      },
      (ref: string, paths: string[]): Promise<string> => this.uploadFiles(ref, paths),
      (): Promise<string> => this.captureScreenshot(),
      (): Promise<string> => Promise.resolve(this.listDownloads()));
    this.control.setVisible(this.active);
  }

  aboutToDisappear(): void {
    this.controllerReady = false;
    this.webHasArea = false;
    this.onSurfaceReady(false);
    this.downloadDelegateAttached = false;
    this.downloadItems = [];
    this.control.detach();
    // 关闭浏览器即丢弃本会话的 Agent 浏览器数据；只清 incognito，不碰 DSH。
    clearAgentBrowserData();
  }
  private visibilityChanged(): void { this.control.setVisible(this.active); }

  private sessionChanged(): void {
    if (this.sessionId === this.lastSessionId) { return; }
    this.lastSessionId = this.sessionId;
    // 切会话只是「换个对话看看」：页面、cookie、localStorage 全部保留，不重置页面，
    // 也不清数据。清理由状态栏「清数据」或关闭浏览器显式触发。
    // Agent 中继仍由 Index 在会话变化时停掉；新会话要操作需重新建立连接。
    this.notice = '';
  }

  private getCacheDir(): string {
    try {
      const ctx = this.getUIContext().getHostContext() as common.UIAbilityContext | undefined;
      return ctx && typeof ctx.cacheDir === 'string' ? ctx.cacheDir : '';
    } catch (_error) {
      return '';
    }
  }

  private fileBaseName(path: string): string {
    const slash = path.lastIndexOf('/');
    const name = slash >= 0 ? path.slice(slash + 1) : path;
    if (name === '' || name === '.' || name === '..') { throw new Error('Invalid upload file name'); }
    return name;
  }

  private uploadContentType(name: string): string {
    const dot = name.lastIndexOf('.');
    const ext = dot >= 0 ? name.slice(dot + 1).toLowerCase() : '';
    if (ext === 'txt' || ext === 'md' || ext === 'csv' || ext === 'log') { return 'text/plain'; }
    if (ext === 'html' || ext === 'htm') { return 'text/html'; }
    if (ext === 'json') { return 'application/json'; }
    if (ext === 'xml') { return 'application/xml'; }
    if (ext === 'png') { return 'image/png'; }
    if (ext === 'jpg' || ext === 'jpeg') { return 'image/jpeg'; }
    if (ext === 'gif') { return 'image/gif'; }
    if (ext === 'webp') { return 'image/webp'; }
    if (ext === 'pdf') { return 'application/pdf'; }
    if (ext === 'zip') { return 'application/zip'; }
    return 'application/octet-stream';
  }

  private getUploadSandboxRoots(): string[] {
    const roots: string[] = [];
    try {
      const ctx = this.getUIContext().getHostContext() as common.UIAbilityContext | undefined;
      if (ctx) {
        const candidates: string[] = [ctx.filesDir, ctx.cacheDir, ctx.tempDir];
        for (let i = 0; i < candidates.length; i++) {
          const raw = candidates[i];
          if (typeof raw === 'string' && raw.length > 0) {
            const norm = raw.replace(/\/+/g, '/').replace(/\/+$/, '');
            if (norm.length > 0 && roots.indexOf(norm) < 0) {
              roots.push(norm);
            }
          }
        }
      }
    } catch (_error) {
      // 测试环境下 UIContext 不可用时返回空列表
    }
    return roots;
  }

  private readUploadFiles(paths: string[]): BrowserUploadFile[] {
    const files: BrowserUploadFile[] = [];
    const sandboxRoots = this.getUploadSandboxRoots();
    let total = 0;
    for (let i = 0; i < paths.length; i++) {
      const path = paths[i].replace(/\/+/g, '/');
      if (isSensitiveUploadPath(path)) {
        throw new Error('Upload path targets a sensitive location');
      }
      let exists = false;
      try { exists = fs.accessSync(path); } catch (_error) { exists = false; }
      if (!exists) { throw new Error('Upload file does not exist'); }
      let matchedRoot = '';
      for (let r = 0; r < sandboxRoots.length; r++) {
        const candidate = sandboxRoots[r];
        if (path.startsWith(candidate + '/') && candidate.length > matchedRoot.length) {
          matchedRoot = candidate;
        }
      }
      if (matchedRoot !== '') {
        const rel = path.slice(matchedRoot.length + 1);
        const segments = rel.split('/').filter((seg: string) => seg.length > 0);
        let current = matchedRoot;
        for (let j = 0; j < segments.length; j++) {
          current += '/' + segments[j];
          if (isSensitiveUploadPath(current)) {
            throw new Error('Upload path targets a sensitive location');
          }
          const segStat = fs.lstatSync(current);
          if (segStat.isSymbolicLink()) {
            throw new Error('Upload path must not traverse symbolic links');
          }
          if (j < segments.length - 1 && !segStat.isDirectory()) {
            throw new Error('Upload path parent is not a directory');
          }
        }
      } else {
        const segments = path.split('/').filter((seg: string) => seg.length > 0);
        let current = '';
        for (let j = 0; j < segments.length - 1; j++) {
          current += '/' + segments[j];
          if (isSensitiveUploadPath(current)) {
            throw new Error('Upload path targets a sensitive location');
          }
          let segStat: fs.Stat | undefined = undefined;
          try { segStat = fs.lstatSync(current); } catch (_error) { segStat = undefined; }
          if (segStat !== undefined) {
            if (segStat.isSymbolicLink()) {
              throw new Error('Upload path must not traverse symbolic links');
            }
            if (!segStat.isDirectory()) {
              throw new Error('Upload path parent is not a directory');
            }
          }
        }
      }
      const stat = fs.lstatSync(path);
      if (stat.isSymbolicLink() || !stat.isFile()) { throw new Error('Upload path must be a regular file'); }
      if (stat.size > BROWSER_UPLOAD_MAX_BYTES || total + stat.size > BROWSER_UPLOAD_MAX_BYTES) {
        throw new Error('Upload files exceed the 4 MiB total limit');
      }
      const name = this.fileBaseName(path);
      const file = fs.openSync(path, fs.OpenMode.READ_ONLY);
      let buffer: ArrayBuffer;
      try {
        const fdStat = fs.statSync(file.fd);
        if (!fdStat.isFile()) { throw new Error('Upload path must be a regular file'); }
        if (fdStat.ino !== stat.ino) { throw new Error('Upload file changed during read'); }
        if (fdStat.size > BROWSER_UPLOAD_MAX_BYTES || total + fdStat.size > BROWSER_UPLOAD_MAX_BYTES) {
          throw new Error('Upload files exceed the 4 MiB total limit');
        }
        total += fdStat.size;
        buffer = new ArrayBuffer(fdStat.size);
        let offset = 0;
        while (offset < fdStat.size) {
          const part = new ArrayBuffer(fdStat.size - offset);
          const count = fs.readSync(file.fd, part);
          if (count <= 0 || count > fdStat.size - offset) { throw new Error('Upload file read failed'); }
          new Uint8Array(buffer).set(new Uint8Array(part, 0, count), offset);
          offset += count;
        }
      } finally {
        fs.closeSync(file);
      }
      files.push({
        name: name,
        type: this.uploadContentType(name),
        base64: this.uploadBase64.encodeToStringSync(new Uint8Array(buffer))
      });
    }
    return files;
  }

  private async uploadFiles(ref: string, paths: string[]): Promise<string> {
    const files = this.readUploadFiles(paths);
    const index = Number(ref.slice(1));
    const script = BROWSER_UPLOAD_FILES_SCRIPT_TEMPLATE
      .split(BROWSER_INDEX_PLACEHOLDER).join(String(index))
      .split(BROWSER_FILES_PLACEHOLDER).join(JSON.stringify(files));
    return this.controller.runJavaScript(script);
  }

  private sanitizeFileName(raw: string): string {
    const base = raw.replace(/[\\/]/g, '_').replace(/[\u0000-\u001f\u007f]/g, '').replace(/\.\./g, '_').trim();
    if (base === '' || base === '.') { return 'download-' + String(Date.now()); }
    return base.slice(0, 120);
  }

  private findDownloadEntry(webDownloadItem: webview.WebDownloadItem): BrowserDownloadEntry | null {
    const guid = webDownloadItem.getGuid() || '';
    if (guid !== '') {
      for (let i = 0; i < this.downloadItems.length; i++) {
        if (this.downloadItems[i].guid === guid) { return this.downloadItems[i]; }
      }
    }
    let fullPath = '';
    try { fullPath = webDownloadItem.getFullPath() || ''; } catch (_e) {}
    if (fullPath !== '') {
      for (let i = this.downloadItems.length - 1; i >= 0; i--) {
        if (this.downloadItems[i].path === fullPath || this.downloadItems[i].guid === fullPath) {
          return this.downloadItems[i];
        }
      }
    }
    let suggested = '';
    try { suggested = this.sanitizeFileName(webDownloadItem.getSuggestedFileName() || ''); } catch (_e) {}
    if (suggested !== '') {
      for (let i = this.downloadItems.length - 1; i >= 0; i--) {
        if (this.downloadItems[i].status === 'downloading' && this.downloadItems[i].fileName === suggested) {
          return this.downloadItems[i];
        }
      }
    }
    return null;
  }

  private findOrCreateDownloadEntry(guid: string, fileName: string, targetPath: string): BrowserDownloadEntry {
    for (let i = 0; i < this.downloadItems.length; i++) {
      if (this.downloadItems[i].guid === guid) { return this.downloadItems[i]; }
    }
    const entry: BrowserDownloadEntry = {
      guid: guid,
      fileName: fileName,
      path: targetPath,
      status: 'downloading',
      percentComplete: 0,
      receivedBytes: 0,
      totalBytes: 0
    };
    this.downloadItems.push(entry);
    if (this.downloadItems.length > 20) { this.downloadItems.shift(); }
    return entry;
  }

  private attachDownloadDelegate(): void {
    if (this.downloadDelegateAttached) { return; }
    this.downloadDelegateAttached = true;
    try {
      this.downloadDelegate.onBeforeDownload((webDownloadItem: webview.WebDownloadItem) => {
        try {
          const cacheDir = this.getCacheDir();
          if (cacheDir === '') {
            webDownloadItem.cancel();
            return;
          }
          const dir = cacheDir + '/browser-downloads';
          try { if (!fs.accessSync(dir)) { fs.mkdirSync(dir); } } catch (_e) { try { fs.mkdirSync(dir); } catch (_e2) {} }
          const safeName = this.sanitizeFileName(webDownloadItem.getSuggestedFileName() || '');
          const targetPath = dir + '/' + String(Date.now()) + '-' + safeName;
          const guid = webDownloadItem.getGuid() || targetPath;
          this.findOrCreateDownloadEntry(guid, safeName, targetPath);
          webDownloadItem.start(targetPath);
          try { this.onDownloadStarted(); } catch (_error) {}
          this.notice = '开始下载：' + safeName;
          this.control.recordDiagnostic('download:started ' + safeName);
        } catch (_error) {
          try { webDownloadItem.cancel(); } catch (_e) {}
        }
      });
      this.downloadDelegate.onDownloadUpdated((webDownloadItem: webview.WebDownloadItem) => {
        try {
          const entry = this.findDownloadEntry(webDownloadItem);
          if (entry !== null) {
            entry.percentComplete = webDownloadItem.getPercentComplete();
            entry.receivedBytes = webDownloadItem.getReceivedBytes();
            entry.totalBytes = webDownloadItem.getTotalBytes();
          }
        } catch (_error) {}
      });
      this.downloadDelegate.onDownloadFinish((webDownloadItem: webview.WebDownloadItem) => {
        try {
          const entry = this.findDownloadEntry(webDownloadItem);
          const fullPath = webDownloadItem.getFullPath();
          if (entry !== null) {
            entry.status = 'finished';
            entry.percentComplete = 100;
            if (fullPath) { entry.path = fullPath; }
            this.notice = '下载完成：' + entry.fileName;
            this.control.recordDiagnostic('download:finished ' + entry.fileName);
          }
        } catch (_error) {}
      });
      this.downloadDelegate.onDownloadFailed((webDownloadItem: webview.WebDownloadItem) => {
        try {
          const entry = this.findDownloadEntry(webDownloadItem);
          if (entry !== null) {
            entry.status = 'failed';
            this.control.recordDiagnostic('download:failed ' + entry.fileName);
          }
        } catch (_error) {}
      });
      this.controller.setDownloadDelegate(this.downloadDelegate);
    } catch (_error) {
      this.downloadDelegateAttached = false;
    }
  }

  private listDownloads(): string {
    const payload: DownloadsPayload = { downloads: this.downloadItems.slice() };
    return JSON.stringify(payload);
  }

  // ComponentSnapshot captures the composited frame; when the app is backgrounded
  // or the Web is hidden behind another native layer that frame may be stale.
  // webPageSnapshot asks ArkWeb for the renderer's current drawing instead.
  private async capturePageSnapshot(): Promise<image.PixelMap | null> {
    return new Promise<image.PixelMap | null>((resolve) => {
      let settled = false;
      let timer = -1;
      const finish = (value: image.PixelMap | null): void => {
        if (settled) {
          if (value !== null) { try { value.release(); } catch (_e) {} }
          return;
        }
        settled = true;
        clearTimeout(timer);
        resolve(value);
      };
      timer = setTimeout(() => { finish(null); }, 2500);
      try {
        this.controller.webPageSnapshot({
          id: 'browser-page-snapshot',
          size: { width: '100%', height: '100%' }
        }, (error, result) => {
          if (error || !result || result.status === false || !result.imagePixelMap) {
            finish(null);
            return;
          }
          finish(result.imagePixelMap);
        });
      } catch (_error) { finish(null); }
    });
  }
  private async captureScreenshot(): Promise<string> {
    const cacheDir = this.getCacheDir();
    if (cacheDir === '') { throw new Error('Cache directory unavailable'); }
    const dir = cacheDir + '/browser-screenshots';
    try { if (!fs.accessSync(dir)) { fs.mkdirSync(dir); } } catch (_e) { try { fs.mkdirSync(dir); } catch (_e2) {} }
    let viewport: ViewportSizeResult = {};
    try {
      const rawVp: string = await this.controller.runJavaScript(
        '(function(){return JSON.stringify({w:Math.round(window.innerWidth||0),h:Math.round(window.innerHeight||0),hidden:document.visibilityState==="hidden"});})()'
      );
      let vpText: string = rawVp;
      try {
        const parsedOuter: Object = JSON.parse(rawVp) as Object;
        if (typeof parsedOuter === 'string') { vpText = parsedOuter; }
      } catch (_e) { /* raw JSON object */ }
      viewport = JSON.parse(vpText) as ViewportSizeResult;
    } catch (_e) { /* fall back to the component snapshot below */ }
    let pixelMap: image.PixelMap | null = null;
    if (!this.presented || !this.hostForeground || viewport.hidden === true) {
      pixelMap = await this.capturePageSnapshot();
      if (pixelMap !== null) {
        let wrongSize = false;
        try {
          const info: image.ImageInfo = await pixelMap.getImageInfo();
          const vw = typeof viewport.w === 'number' ? viewport.w : 0;
          const vh = typeof viewport.h === 'number' ? viewport.h : 0;
          if (info.size.width <= 1 || info.size.height <= 1 || (vw > 0 && vh > 0 &&
            Math.abs(info.size.width / info.size.height - vw / vh) > 0.04)) { wrongSize = true; }
        } catch (_e) { wrongSize = true; }
        if (wrongSize) { try { await pixelMap.release(); } catch (_e) {} pixelMap = null; }
      }
    }
    if (pixelMap === null) {
      pixelMap = await this.getUIContext().getComponentSnapshot().get(
        BROWSER_WEB_COMPONENT_ID, { scale: 0.5, waitUntilRenderFinished: true });
    }
    const packer: image.ImagePacker = image.createImagePacker();
    try {
      const packOpts: image.PackingOption = { format: 'image/jpeg', quality: 65 };
      const data: ArrayBuffer = await packer.packToData(pixelMap, packOpts);
      const filePath = dir + '/shot-' + String(Date.now()) + '-' + String(++this.screenshotSeq) + '.jpg';
      const file = fs.openSync(filePath, fs.OpenMode.CREATE | fs.OpenMode.WRITE_ONLY | fs.OpenMode.TRUNC);
      try {
        fs.writeSync(file.fd, data);
      } finally {
        fs.closeSync(file);
      }
      // Retain only the 5 most recent screenshots to keep cache bounded.
      try {
        const names = fs.listFileSync(dir).filter((n: string) => n.startsWith('shot-') && n.endsWith('.jpg')).sort();
        while (names.length > 5) {
          const old = names.shift();
          if (old) { try { fs.unlinkSync(dir + '/' + old); } catch (_e) {} }
        }
      } catch (_e) {}
      let imageWidth = 0;
      let imageHeight = 0;
      try {
        const info: image.ImageInfo = await pixelMap.getImageInfo();
        imageWidth = info.size.width;
        imageHeight = info.size.height;
      } catch (_e) {}
      const payload: ScreenshotPayload = {
        path: filePath,
        mimeType: 'image/jpeg',
        bytes: data.byteLength,
        imageWidth,
        imageHeight
      };
      if (typeof viewport.w === 'number' && viewport.w > 0 && typeof viewport.h === 'number' && viewport.h > 0) {
        payload.viewportWidth = viewport.w;
        payload.viewportHeight = viewport.h;
      }
      return JSON.stringify(payload);
    } finally {
      try { await packer.release(); } catch (_e) {}
      try { if (pixelMap !== null) { await pixelMap.release(); } } catch (_e) {}
    }
  }

  // 清空 Agent 浏览器自己的 incognito cookie/storage，并把页面退回空白页，
  // 避免上一个会话的页面继续显示给下一个会话。
  private clearCacheSubdir(subDir: string): void {
    const cacheDir = this.getCacheDir();
    if (cacheDir === '') { return; }
    const dir = cacheDir + '/' + subDir;
    try {
      if (!fs.accessSync(dir)) { return; }
      const names = fs.listFileSync(dir);
      for (let i = 0; i < names.length; i++) {
        try { fs.unlinkSync(dir + '/' + names[i]); } catch (_e) {}
      }
    } catch (_e) {}
  }

  private clearSessionData(showNotice: boolean): void {
    this.downloadItems = [];
    this.clearCacheSubdir('browser-screenshots');
    this.clearCacheSubdir('browser-downloads');
    clearAgentBrowserData();
    this.resetPage();
    if (showNotice) {
      this.notice = '已清除本会话的 Cookie、localStorage 等浏览器数据；不影响 DSH。';
    }
  }

  private resetPage(): void {
    this.address = '';
    this.error = '';
    this.title = '';
    this.loading = false;
    this.progress = 0;
    this.currentUrl = 'about:blank';
    this.control.navigationChanged();
    // 只操作 Agent 浏览器自己的 controller：历史/SSL/客户端证书缓存都不能把
    // 上一个会话的页面留在后退栈里。removeCache 是应用级接口，会连 GUI 一起清，
    // 这里刻意不用。
    try { this.controller.clearHistory(); } catch (error) { /* Web 未 attach */ }
    try { this.controller.clearSslCache(); } catch (error) { /* Web 未 attach */ }
    try { this.controller.clearClientAuthenticationCache(); } catch (error) { /* Web 未 attach */ }
    try { this.controller.loadUrl('about:blank'); } catch (error) { /* Web 未 attach */ }
  }

  private openAuthorized(target: string): boolean {
    const normalized = target.trim();
    if (!this.allowed(normalized)) { return false; }
    this.notice = '';
    this.control.navigationChanged();
    try {
      this.currentUrl = normalized;
      this.loading = true;
      this.progress = 5;
      this.controller.loadUrl(normalized);
      return true;
    } catch (error) { return false; }
  }

  private observePage(): BrowserObservation | null {
    try {
      const current = this.controller.getUrl();
      // about:blank is only eligible for an approved open, never observe.
      if (current !== 'about:blank' && !this.allowed(current)) { return null; }
      return { generation: 0, title: this.controller.getTitle(), url: current };
    } catch (error) { return null; }
  }
  @State private address: string = '';
  @State private error: string = '';
  @State private title: string = '';
  @State private currentUrl: string = 'about:blank';
  @State private loading: boolean = false;
  @State private progress: number = 0;
  private controller: webview.WebviewController = new webview.WebviewController();

  private hasPage(): boolean {
    return this.currentUrl !== '' && this.currentUrl !== 'about:blank';
  }

  private displayHost(): string {
    try {
      const parsed = new url.URL(this.currentUrl);
      return parsed.hostname !== '' ? parsed.hostname : '新标签页';
    } catch (error) { return '新标签页'; }
  }

  private mutedColor(): string { return this.dark ? '#9AA0A6' : '#697078'; }
  private surfaceColor(): string { return this.dark ? '#26282C' : '#F7F8FA'; }
  private pageColor(): string { return this.dark ? '#1E1F22' : '#FFFFFF'; }
  private lineColor(): string { return this.dark ? '#3A3D42' : '#E3E6EA'; }
  private textColor(): string { return this.dark ? '#E8EAED' : '#1F2328'; }
  private accentColor(): string { return this.dark ? '#7FB0FF' : '#2563EB'; }

  private classifyHost(hostname: string): string {
    let host = hostname.toLowerCase().trim();
    if (host.startsWith('[') && host.endsWith(']')) { host = host.slice(1, -1); }
    host = host.replace(/\.+$/, '');
    if (host === '') { return 'invalid'; }
    if (host === 'localhost' || host.endsWith('.localhost')) { return 'loopback'; }
    if (host.endsWith('.local') || host.endsWith('.internal')) { return 'intranet'; }
    if (host.indexOf(':') >= 0) {
      const g = parseIPv6(host);
      if (g === null) { return 'invalid'; }
      const allZero = (from: number, to: number): boolean => {
        for (let i = from; i < to; i++) { if (g[i] !== 0) { return false; } }
        return true;
      };
      if (allZero(0, 7) && (g[7] === 0 || g[7] === 1)) { return 'loopback'; }
      if (allZero(0, 6)) { return 'invalid'; }
      if (allZero(0, 5) && g[5] === 0xffff) {
        const hi = g[6];
        const lo = g[7];
        const mapped = this.classifyHost(((hi >> 8) & 0xff) + '.' + (hi & 0xff) + '.' + ((lo >> 8) & 0xff) + '.' + (lo & 0xff));
        return mapped === 'public' ? 'invalid' : mapped;
      }
      if ((allZero(0, 4) && g[4] === 0xffff && g[5] === 0) || (allZero(0, 3) && g[3] === 0xffff && g[4] === 0 && g[5] === 0)) { return 'invalid'; }
      if (g[0] === 0x0064 && g[1] === 0xff9b && allZero(2, 6)) { return 'invalid'; }
      if (g[0] === 0x0064 && g[1] === 0xff9b && g[2] === 0x0001) { return 'invalid'; }
      if (g[0] === 0x2001 && g[1] === 0x0000) { return 'invalid'; }
      if (g[0] === 0x2002) { return 'invalid'; }
      if (g[0] === 0x0100 && allZero(1, 4)) { return 'invalid'; }
      if ((g[0] & 0xfe00) === 0xfc00) { return 'intranet'; }
      if ((g[0] & 0xffc0) === 0xfe80) { return 'loopback'; }
      if ((g[0] & 0xffc0) === 0xfec0) { return 'invalid'; }
      if ((g[0] & 0xff00) === 0xff00) { return 'invalid'; }
      return 'public';
    }
    if (/^(?:0x[0-9a-f]+|0[0-7]+|\d+)$/i.test(host)) { return 'invalid'; }
    const parts = host.split('.');
    const isNum = (part: string): boolean => /^(?:0x[0-9a-f]+|0[0-7]+|\d+)$/i.test(part);
    if (parts.length >= 2 && parts.length <= 3 && parts.every(isNum)) { return 'invalid'; }
    if (parts.length === 4 && parts.every(isNum)) {
      const octets: number[] = parts.map((part: string) => {
        if (/^0x/i.test(part)) { return parseInt(part, 16); }
        if (part.length > 1 && part.startsWith('0')) { return /^0[0-7]+$/.test(part) ? parseInt(part, 8) : NaN; }
        return parseInt(part, 10);
      });
      if (octets.some((n: number) => !Number.isFinite(n) || n < 0 || n > 255)) { return 'invalid'; }
      const a = octets[0], b = octets[1];
      if (a === 0 || a === 127 || (a === 169 && b === 254)) { return 'loopback'; }
      if (a === 10 || (a === 100 && b >= 64 && b <= 127) ||
        (a === 172 && b >= 16 && b <= 31) || (a === 192 && b === 168)) { return 'intranet'; }
      if (a >= 224) { return 'invalid'; }
    }
    return 'public';
  }

  private allowed(target: string): boolean {
    try {
      const parsed = new url.URL(target);
      const protocol = parsed.protocol.toLowerCase().replace(/:$/, '');
      if (!(protocol === 'http' || protocol === 'https')) { return false; }
      if (parsed.username !== '' || parsed.password !== '') { return false; }
      const kind = this.classifyHost(parsed.hostname);
      if (kind === 'public') { return true; }
      if (kind === 'intranet') { return this.allowIntranet || this.allowAllPrivate; }
      if (kind === 'loopback') {
        if (!this.allowAllPrivate) { return false; }
        const reqPort = parsed.port !== '' ? Number(parsed.port) : (protocol === 'https' ? 443 : 80);
        if (this.blockedLocalPort > 0 && reqPort === this.blockedLocalPort) { return false; }
        return true;
      }
      return false;
    } catch (error) { return false; }
  }

  // A user-initiated navigation is not the approved relay open and must not
  // supply its completion evidence or leave that relay bound to another page.
  private manualNavigation(): void {
    this.control.consumeRebind();
    this.onNavigationFailure();
    this.control.navigationChanged();
  }

  // 用页面内的 history.back()/forward() 绕开 ArkWeb 的历史干预；accessBackward
  // 仍用于判断是否还有历史可退，避免把永远等不到 pageEnd 的请求发给 Bridge。
  private historyGo(action: string): boolean {
    try {
      const available = action === 'back' ? this.controller.accessBackward() : this.controller.accessForward();
      if (!available) { return false; }
      const script = action === 'back' ? BROWSER_HISTORY_BACK_SCRIPT : BROWSER_HISTORY_FORWARD_SCRIPT;
      this.controller.runJavaScript(script).catch(() => {});
      return true;
    } catch (error) { return false; }
  }

  private navigate(): void {
    const target = normalizeBrowserAddress(this.address);
    if (target === '' || !this.allowed(target)) {
      this.error = '请输入网址，例如 example.com（默认使用 https://）';
      return;
    }
    this.error = '';
    this.address = target;
    this.notice = '';
    this.manualNavigation();
    this.currentUrl = target;
    this.loading = true;
    this.progress = 5;
    this.title = '';
    try { this.controller.loadUrl(target); } catch (error) { this.error = '无法打开地址'; this.loading = false; }
  }

  @Builder
  private emptyState() {
    Column({ space: 10 }) {
      Stack() {
        Circle().width(58).height(58).fill(this.dark ? '#2C3648' : '#E8F0FE')
        Text('🌐').fontSize(26)
      }.width(58).height(58)
      Text('浏览器已就绪').fontSize(16).fontWeight(FontWeight.Medium).fontColor(this.textColor())
      Text('Agent 可以在这里打开网页；你也可以直接输入地址。')
        .fontSize(12).fontColor(this.mutedColor()).textAlign(TextAlign.Center)
        .maxLines(2).padding({ left: 28, right: 28 })
      Row({ space: 8 }) {
        Button(this.agentConnected ? '断开 Agent' : '连接 Agent')
          .fontSize(12).height(32).backgroundColor(this.accentColor()).fontColor('#FFFFFF')
          .onClick(() => {
            if (this.agentConnected) { this.onStopAgent(); } else { this.onStartAgent(); }
          })
        Button('确认当前页面').fontSize(12).height(32)
          .backgroundColor(this.dark ? '#303238' : '#ECEEF1').fontColor(this.textColor())
          .onClick(() => { this.onConfirmPage(); })
      }
    }
    .width('100%').height('100%')
    .justifyContent(FlexAlign.Center)
    .backgroundColor(this.pageColor())
  }

  build() {
    Column() {
      // 地址栏：与侧栏其余内容共用同一套明暗配色，避免深色主题下出现白块。
      Row({ space: 2 }) {
        // 用形状而不是 ‹ › 字形：字形受字体与 Button 默认内边距影响，会被裁成一条
        // 细缝；矢量折线在任何字体、任何主题下都完整可见。
        Button({ type: ButtonType.Normal }) {
          Polyline()
            .width(12).height(18)
            .points([[9, 3], [3, 9], [9, 15]])
            .fillOpacity(0)
            .stroke(this.textColor())
            .strokeWidth(1.8)
            .strokeLineCap(LineCapStyle.Round)
            .strokeLineJoin(LineJoinStyle.Round)
        }
        .width(34).height(32).padding(0).borderRadius(8)
        .backgroundColor(Color.Transparent)
        .onClick(() => {
          try {
            if (this.controller.accessBackward()) {
              this.manualNavigation();
              this.historyGo('back');
            }
          } catch (error) {}
        })
        Button({ type: ButtonType.Normal }) {
          Polyline()
            .width(12).height(18)
            .points([[3, 3], [9, 9], [3, 15]])
            .fillOpacity(0)
            .stroke(this.textColor())
            .strokeWidth(1.8)
            .strokeLineCap(LineCapStyle.Round)
            .strokeLineJoin(LineJoinStyle.Round)
        }
        .width(34).height(32).padding(0).borderRadius(8)
        .backgroundColor(Color.Transparent)
        .onClick(() => {
          try {
            if (this.controller.accessForward()) {
              this.manualNavigation();
              this.historyGo('forward');
            }
          } catch (error) {}
        })
        Text(this.currentUrl.indexOf('https://') === 0 ? '🔒' : '🌐')
          .fontSize(12).width(18).textAlign(TextAlign.Center).fontColor(this.mutedColor())
        TextInput({ text: this.address, placeholder: '输入网址或搜索' })
          .layoutWeight(1)
          .height(32).fontSize(12).borderRadius(16)
          .padding({ left: 12, right: 12 })
          .fontColor(this.textColor())
          .placeholderColor(this.mutedColor())
          .backgroundColor(this.dark ? '#303238' : '#ECEEF1')
          .onChange((value: string) => { this.address = value; })
          .onSubmit(() => { this.navigate(); })
        Button('刷新').width(52).height(32).fontSize(11).fontColor(this.textColor())
          .padding(0).backgroundColor(Color.Transparent).borderRadius(8)
          .onClick(() => {
            this.manualNavigation();
            this.loading = true;
            this.progress = 5;
            try { this.controller.refresh(); } catch (error) {}
          })
        Button('关闭').width(52).height(32).fontSize(11).fontColor(this.textColor())
          .padding(0).backgroundColor(Color.Transparent).borderRadius(8)
          .onClick(() => { this.onClose(); })
      }
      .width('100%').height(46)
      .padding({ left: 4, right: 4, top: 7, bottom: 7 })
      .backgroundColor(this.surfaceColor())

      // 细进度条：加载时显示，不额外占用高度。
      Stack({ alignContent: Alignment.Start }) {
        Row().width('100%').height(2).backgroundColor(this.lineColor())
        Row().width(this.loading ? Math.max(4, this.progress) + '%' : '0%')
          .height(2).backgroundColor(this.accentColor())
      }.width('100%').height(2)

      // 页面身份与 Agent 状态：一眼能看出当前网页和 Agent 是否接通。
      Row({ space: 6 }) {
        Text(this.hasPage() ? (this.title !== '' ? this.title : this.displayHost()) : '新标签页')
          .fontSize(11).fontColor(this.mutedColor()).maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis }).layoutWeight(1)
        Circle().width(6).height(6)
          .fill(this.agentConnected ? '#34A853' : (this.dark ? '#5F6368' : '#A8AEB6'))
        Text(this.agentConnected ? 'Agent 已连接' : 'Agent 未连接')
          .fontSize(10).fontColor(this.agentConnected ? this.textColor() : this.mutedColor())
        Button(this.agentConnected ? '断开' : '连接')
          .fontSize(10).height(24).borderRadius(12)
          .backgroundColor(this.dark ? '#303238' : '#ECEEF1').fontColor(this.textColor())
          .onClick(() => { if (this.agentConnected) { this.onStopAgent(); } else { this.onStartAgent(); } })
        Button('确认')
          .fontSize(10).height(24).borderRadius(12)
          .backgroundColor(this.dark ? '#303238' : '#ECEEF1').fontColor(this.textColor())
          .onClick(() => { this.onConfirmPage(); })
        Button('清数据')
          .fontSize(10).height(24).borderRadius(12)
          .backgroundColor(this.dark ? '#303238' : '#ECEEF1').fontColor(this.textColor())
          .onClick(() => { this.clearSessionData(true); })
      }
      .width('100%').height(30).padding({ left: 12, right: 8 })
      .backgroundColor(this.surfaceColor())

      // 固定高度的状态行：提示不覆盖网页，也不因出现/消失改变下方 ArkWeb 的
      // 视口高度（截图坐标和点击坐标都依赖稳定的网页视口）。
      Row() {
        if (this.agentMessage !== '') {
          Text(this.agentMessage)
            .fontColor(this.agentConnected ? this.mutedColor() : (this.dark ? '#F0B8B3' : '#8A4B45'))
            .fontSize(10).width('100%').maxLines(2)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        } else if (this.error !== '') {
          Text(this.error).fontColor('#D9534F').fontSize(11).width('100%').maxLines(2)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        } else if (this.notice !== '') {
          Text(this.notice).fontColor(this.mutedColor()).fontSize(10).width('100%').maxLines(2)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
      }
      .width('100%').height(30).padding({ left: 12, right: 12 })
      .alignItems(VerticalAlign.Center)
      .backgroundColor(this.surfaceColor())

      Stack({ alignContent: Alignment.TopStart }) {
        Web({ src: 'about:blank', controller: this.controller, incognitoMode: true })
        .id(BROWSER_WEB_COMPONENT_ID)
        .focusable(this.presented)
        .javaScriptAccess(true)
        .domStorageAccess(true)
        .fileAccess(false)
        .databaseAccess(false)
        .darkMode(this.dark ? WebDarkMode.On : WebDarkMode.Off)
        .forceDarkAccess(this.dark)
        .backgroundColor(this.dark ? '#202124' : '#FFFFFF')
        .multiWindowAccess(false)
        // Web 实例就绪后再清一次：即使上次异常退出，incognito 容器也不会把
        // 残留 cookie/storage 带到新会话。
        .onControllerAttached(() => {
          clearAgentBrowserData();
          this.controllerReady = true;
          this.onSurfaceReady(this.webHasArea);
        })
        .onAreaChange((_old: Area, area: Area) => {
          const hasArea = Number(area.width) > 1 && Number(area.height) > 1;
          if (hasArea === this.webHasArea) { return; }
          this.webHasArea = hasArea;
          this.onSurfaceReady(this.controllerReady && hasArea);
        })
        .width('100%')
        .height('100%')
        .onProgressChange((event) => {
          const value = Number(event?.newProgress);
          if (Number.isFinite(value)) {
            this.progress = value;
            this.loading = value < 100;
          }
        })
        .onTitleReceive((event) => { this.title = event?.title || ''; })
        .onPermissionRequest((event) => {
          try {
            event?.request?.deny();
            this.notice = '已自动拒绝网页权限请求以避免阻塞。';
            this.control.recordDiagnostic('permission:denied');
          } catch (_error) {}
        })
        .onAlert((event) => {
          try {
            event?.result?.handleCancel();
            this.notice = '已自动关闭网页弹窗（alert）以避免阻塞。';
            this.control.recordDiagnostic('dialog:alert dismissed');
          } catch (_error) {}
          return true;
        })
        .onConfirm((event) => {
          try {
            event?.result?.handleCancel();
            this.notice = '已自动取消网页确认弹窗（confirm）以避免阻塞。';
            this.control.recordDiagnostic('dialog:confirm dismissed');
          } catch (_error) {}
          return true;
        })
        .onPrompt((event) => {
          try {
            event?.result?.handleCancel();
            this.notice = '已自动取消网页输入弹窗（prompt）以避免阻塞。';
            this.control.recordDiagnostic('dialog:prompt dismissed');
          } catch (_error) {}
          return true;
        })
        .onBeforeUnload((event) => {
          try {
            event?.result?.handleConfirm();
            this.notice = '已自动确认离开页面弹窗（beforeunload）以避免阻塞。';
            this.control.recordDiagnostic('dialog:beforeunload confirmed');
          } catch (_error) {}
          return true;
        })
        .onLoadIntercept((event: OnLoadInterceptEvent) => {
          this.attachDownloadDelegate();
          try {
            const target = event.data.getRequestUrl();
            if (!event.data.isMainFrame()) {
              if (target === 'about:blank') { return false; }
              return !this.allowed(target);
            }
            if (this.allowed(target)) { return false; }
            this.control.consumeRebind();
            this.onNavigationFailure();
            return true;
          } catch (error) {
            this.control.consumeRebind();
            this.onNavigationFailure();
            return true;
          }
        })
        .onErrorReceive((event) => {
          try {
            if (!event || event.request.isMainFrame()) {
              const code = event ? event.error.getErrorCode() : 0;
              this.control.recordDiagnostic('network:error ' + String(code));
              this.control.consumeRebind();
              this.onNavigationFailure();
            }
          } catch (_error) {
            this.control.recordDiagnostic('network:error');
            this.control.consumeRebind();
            this.onNavigationFailure();
          }
        })
        .onHttpErrorReceive((event) => {
          try {
            if (!event || event.request.isMainFrame()) {
              const status = event ? event.response.getResponseCode() : 0;
              this.control.recordDiagnostic('http:' + String(status));
              this.control.consumeRebind();
              this.onNavigationFailure();
            }
          } catch (_error) {
            this.control.recordDiagnostic('http:error');
            this.control.consumeRebind();
            this.onNavigationFailure();
          }
        })
        .onPageBegin((event) => {
          this.loading = true;
          this.progress = Math.max(this.progress, 5);
          let beginUrl = event?.url || '';
          if (beginUrl === '') {
            try { beginUrl = this.controller.getUrl(); } catch (error) {}
          }
          if (beginUrl !== '') { this.currentUrl = beginUrl; }
          this.control.pageBegin(beginUrl);
        })
        .onPageEnd((event) => {
          this.loading = false;
          this.progress = 100;
          let endedUrl = event?.url || '';
          try {
            const current = this.controller.getUrl();
            if (this.allowed(current)) {
              endedUrl = current;
              this.address = current;
              this.currentUrl = current;
              this.error = '';
            }
            const pageTitle = this.controller.getTitle();
            if (pageTitle !== '') { this.title = pageTitle; }
          } catch (error) {}
          // controller.getUrl() 是 ArkWeb 当前主文档的权威地址；重定向/规范化后
          // event.url 可能与它不一致，用前者让自动重绑与实际页面匹配。
          this.control.pageEnd(endedUrl);
        })
        if (!this.hasPage()) { this.emptyState() }
      }
      .width('100%').layoutWeight(1)
    }
    .width(this.stageWidth)
    .height(this.stageHeight)
    .position({ x: this.stageLeft, y: this.stageTop })
    // 层级和定位必须在同一节点上。给自定义组件加 zIndex 会生成居中的
    // __Common__ 包装层，截住 DSH 标签栏点击并使内部绝对坐标再次偏移。
    .zIndex(this.presented ? (this.floating ? 2 : 1) : -1)
    .hitTestBehavior(this.presented ? HitTestMode.Default : HitTestMode.None)
    .focusable(this.presented)
    .accessibilityLevel(this.presented ? 'auto' : 'no-hide-descendants')
    .clip(true)
    .borderRadius(12)
    .border({ width: 1, color: this.lineColor() })
    .backgroundColor(this.pageColor())
  }
}
