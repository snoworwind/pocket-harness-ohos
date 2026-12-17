import { NativeProcess } from './NativeRuntime';
import { url } from '@kit.ArkTS';
import { BROWSER_ALLOWED_KEYS, BROWSER_ALLOWED_WAIT_MODES } from '../pages/BrowserObserveScript';

/*
 * Private relay adapter only: it neither starts a browser nor enables tools.
 * The caller constructs NativeProcess using the existing IEC node launcher,
 * intended cwd and unmodified runtime environment (envReplace is true). Pass
 * stdout and exit directly to this factory; do not log stdout or stderr.
 * Deliver ready information through an authenticated private channel, never a
 * URL, argv, environment, page or log. Same-UID code is not isolated.
 * The caller must obtain informed user approval for EACH request and bind the
 * callbacks to the approved browser instance and document; sessionId is an
 * untrusted claim, not authentication. Recheck that binding
 * before side effects. Callback completion means all side effects are finished.
 * Closing/timeout cannot cancel an already-running callback: its outcome is
 * UNKNOWN. Do not retry or start a replacement until the caller has independently
 * ensured all prior work has stopped. This object is permanently fused on close.
 */
export interface BrowserRelayReady {
  host: string;
  port: number;
  credential: string;
}

export interface BrowserRelayRequest {
  id: string;
  sessionId: string;
  operation: string;
  url?: string;
  direction?: string;
  ref?: string;
  fromRef?: string;
  toRef?: string;
  checked?: boolean;
  text?: string;
  key?: string;
  action?: string;
  mode?: string;
  timeoutMs?: number;
  offset?: number;
  limit?: number;
  x?: number;
  y?: number;
  paths?: string[];
  viewportOnly?: boolean;
  scopeRef?: string;
}

export interface BrowserNetworkPolicy {
  allowIntranet: boolean;
  allowAllPrivate: boolean;
  blockedLocalPort?: number;
}

export interface BrowserRelayCallbacks {
  deliverReady: (ready: BrowserRelayReady) => Promise<void>;
  pendingAutoNavigation?: (sessionId: string) => boolean;
  // 自动确认等待已耗尽：释放卡住的 pending 绑定，但不把页面当作已确认。
  // 下一次操作仍必须重新通过正常的页面、会话和策略检查。
  abandonPendingNavigation?: (sessionId: string) => void;
  // Called for every request. `automatic` is true only when the calling
  // Session's live permission preset allowed skipping the native dialog; the
  // implementation must still perform its page/session binding checks.
  authorize: (request: BrowserRelayRequest, automatic: boolean) => Promise<boolean>;
  // Optional reason for the just-failed authorize() call. Only the known
  // constants are forwarded; anything else is the fixed generic refusal.
  denialReason?: () => string;
  open: (url: string) => Promise<string>;
  observe: (viewportOnly?: boolean, scopeRef?: string) => Promise<string>;
  scroll: (direction: string) => Promise<string>;
  scrollElement?: (ref: string, direction: string) => Promise<string>;
  click: (ref: string) => Promise<string>;
  clickAt?: (x: number, y: number) => Promise<string>;
  dblclick?: (ref: string) => Promise<string>;
  check?: (ref: string, checked: boolean) => Promise<string>;
  drag?: (fromRef: string, toRef: string) => Promise<string>;
  input: (ref: string, text: string, mode: string) => Promise<string>;
  setValue?: (ref: string, text: string) => Promise<string>;
  upload?: (ref: string, paths: string[]) => Promise<string>;
  press: (key: string) => Promise<string>;
  select: (ref: string, text: string) => Promise<string>;
  hover: (ref: string) => Promise<string>;
  text: (offset: number, limit: number) => Promise<string>;
  navigate: (action: string) => Promise<string>;
  wait?: (mode: string, text: string, timeoutMs: number) => Promise<string>;
  screenshot?: () => Promise<string>;
  downloads?: () => Promise<string>;
  networkPolicy?: () => BrowserNetworkPolicy;
  onClosed?: () => void;
}

export type BrowserRelayFactory = (output: (text: string) => void,
  exit: (code: number, error: string) => void) => NativeProcess;

interface RelayFrame {
  type: string;
  version?: number;
  host?: string;
  port?: number;
  credential?: string;
  id?: string;
  sessionId?: string;
  operation?: string;
  url?: string;
  direction?: string;
  ref?: string;
  fromRef?: string;
  toRef?: string;
  checked?: boolean;
  text?: string;
  key?: string;
  action?: string;
  mode?: string;
  timeoutMs?: number;
  offset?: number;
  limit?: number;
  x?: number;
  y?: number;
  paths?: string[];
  viewportOnly?: boolean;
  scopeRef?: string;
  // Present on the relay's reply to a policy-check frame.
  automatic?: boolean;
}

interface ResultFrame {
  type: string;
  id: string;
  ok: boolean;
  value?: string;
  error?: string;
}

// JSON.parse accepts duplicate names; reject them before interpreting a frame.
function uniqueTopLevelKeys(line: string): boolean {
  const keys: Set<string> = new Set<string>();
  let depth = 0;
  for (let i = 0; i < line.length; i++) {
    const ch = line.charAt(i);
    if (ch === '"') {
      const start = i;
      i++;
      while (i < line.length) {
        if (line.charAt(i) === '\\') { i += 2; continue; }
        if (line.charAt(i) === '"') { break; }
        i++;
      }
      if (i >= line.length) { return false; }
      let next = i + 1;
      while (next < line.length && /\s/.test(line.charAt(next))) { next++; }
      if (depth === 1 && line.charAt(next) === ':') {
        let key: string;
        try { key = JSON.parse(line.slice(start, i + 1)) as string; } catch (_error) { return false; }
        if (keys.has(key)) { return false; }
        keys.add(key);
      }
    } else if (ch === '{' || ch === '[') { depth++; }
    else if (ch === '}' || ch === ']') { depth--; }
  }
  return true;
}

function exactKeys(frame: RelayFrame, expected: string[]): boolean {
  const keys = Object.keys(frame);
  return keys.length === expected.length && expected.every((key: string) => keys.indexOf(key) >= 0);
}

function validRelayRef(ref: string | undefined): boolean {
  return typeof ref === 'string' && /^e\d{1,3}$/.test(ref) && Number(ref.slice(1)) < 80;
}

function validRelayBase64(text: string | undefined): boolean {
  return typeof text === 'string' && text.length <= 2048 && text.length % 4 === 0 &&
    /^[A-Za-z0-9+/]*={0,2}$/.test(text);
}

function validRelayCoord(n: number | undefined): boolean {
  return typeof n === 'number' && Number.isInteger(n) && n >= 0 && n <= 10000;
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

function validRelayPaths(paths: string[] | undefined): boolean {
  if (!Array.isArray(paths) || paths.length < 1 || paths.length > 5) { return false; }
  for (let i = 0; i < paths.length; i++) {
    const p = paths[i];
    if (typeof p !== 'string' || !p.startsWith('/') || p.length > 512 ||
      /[\u0000-\u001f\u007f]/.test(p) || p.split('/').indexOf('..') >= 0 ||
      isSensitiveUploadPath(p)) {
      return false;
    }
  }
  return true;
}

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

// Count UTF-8 bytes, rejecting unpaired surrogate code units.
function utf8Size(text: string): number {
  let count = 0;
  for (let i = 0; i < text.length; i++) {
    const c = text.charCodeAt(i);
    if (c < 0x80) { count++; }
    else if (c < 0x800) { count += 2; }
    else if (c >= 0xd800 && c <= 0xdbff) {
      if (++i >= text.length) { return -1; }
      const low = text.charCodeAt(i);
      if (low < 0xdc00 || low > 0xdfff) { return -1; }
      count += 4;
    } else if (c >= 0xdc00 && c <= 0xdfff) { return -1; }
    else { count += 3; }
  }
  return count;
}

function asciiJson(value: ResultFrame): string {
  return JSON.stringify(value).replace(/[\u007f-\uffff]/g, (ch: string): string => {
    return '\\u' + ch.charCodeAt(0).toString(16).padStart(4, '0');
  }) + '\n';
}

export class BrowserRelay {
  private process?: NativeProcess;
  private callbacks: BrowserRelayCallbacks;
  private pending: string = '';
  private ready: boolean = false;
  private delivered: boolean = false;
  private busy: boolean = false;
  private stopped: boolean = false;
  private timer: number = -1;
  private ids: Set<string> = new Set<string>();
  // Pending approval-policy question. There is at most one per request because
  // the protocol forbids overlapping checks.
  private policyId: string = '';
  private policySettle?: (automatic: boolean) => void;
  private policyTimer: number = -1;

  constructor(factory: BrowserRelayFactory, callbacks: BrowserRelayCallbacks) {
    this.callbacks = callbacks;
    this.arm(5000);
    try {
      const process = factory((text: string) => this.onOutput(text),
        (_code: number, _error: string) => this.close());
      this.process = process;
      if (this.stopped) { process.close(); }
    } catch (_error) { this.close(); }
  }

  private arm(ms: number): void {
    clearTimeout(this.timer);
    this.timer = setTimeout(() => this.close(), ms);
  }

  close(): void {
    if (this.stopped) { return; }
    this.stopped = true;
    clearTimeout(this.timer);
    this.pending = '';
    // A pending policy question must settle: fail closed to manual approval.
    if (this.policyTimer !== -1) { clearTimeout(this.policyTimer); this.policyTimer = -1; }
    const settle = this.policySettle;
    this.policySettle = undefined;
    this.policyId = '';
    if (settle) { settle(false); }
    try { this.callbacks.onClosed?.(); } catch (_error) { /* notification must not prevent closure */ }
    this.process?.close();
  }

  // Ask the DSH client whether the calling Session's live permission allows
  // skipping the native confirmation. Timeouts and closure settle to false so
  // the request falls back to a human decision instead of being approved.
  private requestPolicy(id: string): Promise<boolean> {
    if (this.stopped || !this.process || this.policySettle !== undefined) {
      return Promise.reject(new Error('Approval check unavailable'));
    }
    return new Promise<boolean>((resolve: (automatic: boolean) => void, reject: (error: Error) => void) => {
      const process = this.process;
      if (!process) { reject(new Error('Approval check unavailable')); return; }
      this.policyId = id;
      this.policySettle = resolve;
      if (this.policyTimer !== -1) { clearTimeout(this.policyTimer); }
      this.policyTimer = setTimeout(() => {
        if (this.policySettle === resolve) {
          this.policyTimer = -1;
          this.policySettle = undefined;
          this.policyId = '';
          this.close();
          reject(new Error('Approval check timed out'));
        }
      }, 3000);
      try {
        process.write('{"type":"policy-check","id":"' + id + '"}\n').catch(() => {
          if (this.policySettle === resolve) {
            if (this.policyTimer !== -1) { clearTimeout(this.policyTimer); this.policyTimer = -1; }
            this.policySettle = undefined;
            this.policyId = '';
            this.close();
          }
          reject(new Error('Approval check failed'));
        });
      } catch (_error) {
        if (this.policyTimer !== -1) { clearTimeout(this.policyTimer); this.policyTimer = -1; }
        this.policySettle = undefined;
        this.policyId = '';
        reject(new Error('Approval check failed'));
      }
    });
  }

  private onOutput(text: string): void {
    if (this.stopped) { return; }
    this.pending += text;
    while (!this.stopped) {
      const end = this.pending.indexOf('\n');
      if (end < 0) {
        if (utf8Size(this.pending) < 0 || utf8Size(this.pending) > 8192) { this.close(); }
        return;
      }
      const line = this.pending.slice(0, end);
      this.pending = this.pending.slice(end + 1);
      const size = utf8Size(line);
      if (size <= 0 || size > 8192 || line.indexOf('\r') >= 0 || !uniqueTopLevelKeys(line)) { this.close(); return; }
      let frame: RelayFrame;
      try { frame = JSON.parse(line) as RelayFrame; } catch (_error) { this.close(); return; }
      if (!frame || typeof frame !== 'object' || Array.isArray(frame)) { this.close(); return; }
      this.onFrame(frame);
    }
  }

  private onFrame(frame: RelayFrame): void {
    if (!this.ready) {
      if (!exactKeys(frame, ['type', 'version', 'host', 'port', 'credential']) ||
        frame.type !== 'ready' || frame.version !== 1 || frame.host !== '127.0.0.1' ||
        typeof frame.port !== 'number' || !Number.isInteger(frame.port) || frame.port < 1 || frame.port > 65535 ||
        typeof frame.credential !== 'string' || !/^[a-f0-9]{64}$/.test(frame.credential)) { this.close(); return; }
      this.ready = true;
      const info: BrowserRelayReady = { host: frame.host, port: frame.port, credential: frame.credential };
      this.arm(5000);
      this.callbacks.deliverReady(info).then(() => {
        if (!this.stopped) { this.delivered = true; clearTimeout(this.timer); }
      }).catch(() => this.close());
      return;
    }
    // Reply to a pending approval-policy question for the active request.
    if (frame.type === 'policy') {
      if (!exactKeys(frame, ['type', 'id', 'automatic']) || typeof frame.id !== 'string' ||
        typeof frame.automatic !== 'boolean' || this.policySettle === undefined || frame.id !== this.policyId) {
        this.close(); return;
      }
      if (this.policyTimer !== -1) { clearTimeout(this.policyTimer); this.policyTimer = -1; }
      const settle = this.policySettle;
      this.policySettle = undefined;
      this.policyId = '';
      settle(frame.automatic);
      return;
    }
    if (!this.delivered || this.busy || frame.type !== 'request' || typeof frame.id !== 'string' ||
      !/^[A-Za-z0-9_-]{1,64}$/.test(frame.id) || typeof frame.sessionId !== 'string' ||
      !/^[A-Za-z0-9_-]{1,128}$/.test(frame.sessionId) || this.ids.has(frame.id) || this.ids.size >= 10000) {
      this.close(); return;
    }
    if (frame.operation === 'observe') {
      const allowedObserveKeys = ['type', 'id', 'sessionId', 'operation', 'viewportOnly', 'scopeRef'];
      const keys = Object.keys(frame);
      const keysOk = keys.every((k: string) => allowedObserveKeys.indexOf(k) >= 0);
      if (!keysOk ||
        (frame.viewportOnly !== undefined && typeof frame.viewportOnly !== 'boolean') ||
        (frame.scopeRef !== undefined && !validRelayRef(frame.scopeRef))) {
        this.close(); return;
      }
    } else if (frame.operation === 'screenshot' || frame.operation === 'downloads') {
      if (!exactKeys(frame, ['type', 'id', 'sessionId', 'operation'])) { this.close(); return; }
    } else if (frame.operation === 'click_at') {
      if (!exactKeys(frame, ['type', 'id', 'sessionId', 'operation', 'x', 'y']) ||
        !validRelayCoord(frame.x) || !validRelayCoord(frame.y)) { this.close(); return; }
    } else if (frame.operation === 'upload') {
      if (!exactKeys(frame, ['type', 'id', 'sessionId', 'operation', 'ref', 'paths']) ||
        !validRelayRef(frame.ref) || !validRelayPaths(frame.paths)) { this.close(); return; }
    } else if (frame.operation === 'scroll') {
      if (!exactKeys(frame, ['type', 'id', 'sessionId', 'operation', 'direction']) ||
        (frame.direction !== 'up' && frame.direction !== 'down')) { this.close(); return; }
    } else if (frame.operation === 'scroll_element') {
      if (!exactKeys(frame, ['type', 'id', 'sessionId', 'operation', 'ref', 'direction']) ||
        !validRelayRef(frame.ref) || (frame.direction !== 'up' && frame.direction !== 'down')) { this.close(); return; }
    } else if (frame.operation === 'click' || frame.operation === 'dblclick' || frame.operation === 'hover') {
      if (!exactKeys(frame, ['type', 'id', 'sessionId', 'operation', 'ref']) || !validRelayRef(frame.ref)) { this.close(); return; }
    } else if (frame.operation === 'check') {
      if (!exactKeys(frame, ['type', 'id', 'sessionId', 'operation', 'ref', 'checked']) ||
        !validRelayRef(frame.ref) || typeof frame.checked !== 'boolean') { this.close(); return; }
    } else if (frame.operation === 'drag') {
      if (!exactKeys(frame, ['type', 'id', 'sessionId', 'operation', 'fromRef', 'toRef']) ||
        !validRelayRef(frame.fromRef) || !validRelayRef(frame.toRef)) { this.close(); return; }
    } else if (frame.operation === 'fill' || frame.operation === 'type' || frame.operation === 'select' || frame.operation === 'set_value') {
      if (!exactKeys(frame, ['type', 'id', 'sessionId', 'operation', 'ref', 'text']) ||
        !validRelayRef(frame.ref) || !validRelayBase64(frame.text)) { this.close(); return; }
    } else if (frame.operation === 'press') {
      if (!exactKeys(frame, ['type', 'id', 'sessionId', 'operation', 'key']) ||
        typeof frame.key !== 'string' || BROWSER_ALLOWED_KEYS.indexOf(frame.key) < 0) { this.close(); return; }
    } else if (frame.operation === 'text') {
      if (!exactKeys(frame, ['type', 'id', 'sessionId', 'operation', 'offset', 'limit']) ||
        typeof frame.offset !== 'number' || !Number.isSafeInteger(frame.offset) ||
        frame.offset < 0 || frame.offset > 200000 ||
        typeof frame.limit !== 'number' || !Number.isSafeInteger(frame.limit) ||
        frame.limit < 1 || frame.limit > 8000) { this.close(); return; }
    } else if (frame.operation === 'wait') {
      if (!exactKeys(frame, ['type', 'id', 'sessionId', 'operation', 'mode', 'text', 'timeoutMs']) ||
        typeof frame.mode !== 'string' || BROWSER_ALLOWED_WAIT_MODES.indexOf(frame.mode) < 0 ||
        typeof frame.timeoutMs !== 'number' || !Number.isSafeInteger(frame.timeoutMs) ||
        frame.timeoutMs < 200 || frame.timeoutMs > 15000 || !validRelayBase64(frame.text) ||
        (frame.mode === 'dom_idle' && frame.text !== '') ||
        (frame.mode !== 'dom_idle' && frame.text === '')) { this.close(); return; }
    } else if (frame.operation === 'navigate') {
      if (!exactKeys(frame, ['type', 'id', 'sessionId', 'operation', 'action']) ||
        (frame.action !== 'back' && frame.action !== 'forward' && frame.action !== 'refresh')) { this.close(); return; }
    } else if (frame.operation === 'open') {
      if (!exactKeys(frame, ['type', 'id', 'sessionId', 'operation', 'url']) || typeof frame.url !== 'string' ||
        utf8Size(frame.url) < 0 || utf8Size(frame.url) > 4096 || /[\u0000-\u0020\u007f]/.test(frame.url) ||
        !/^https?:\/\//i.test(frame.url)) { this.close(); return; }
      try {
        const parsed = new url.URL(frame.url);
        const protocol = parsed.protocol.toLowerCase().replace(/:$/, '');
        const kind = this.classifyHost(parsed.hostname);
        const policy: BrowserNetworkPolicy = this.callbacks.networkPolicy
          ? this.callbacks.networkPolicy()
          : { allowIntranet: false, allowAllPrivate: false, blockedLocalPort: 0 };
        let blocked = kind === 'invalid';
        let blockedByLocalPort = false;
        if (kind === 'intranet') {
          blocked = !(policy.allowIntranet || policy.allowAllPrivate);
        } else if (kind === 'loopback') {
          if (!policy.allowAllPrivate) {
            blocked = true;
          } else {
            const reqPort = parsed.port !== '' ? Number(parsed.port) : (protocol === 'https' ? 443 : 80);
            if (policy.blockedLocalPort && policy.blockedLocalPort > 0 && reqPort === policy.blockedLocalPort) {
              blockedByLocalPort = true;
            }
          }
        }
        if ((protocol !== 'http' && protocol !== 'https') || blocked || parsed.username || parsed.password) {
          this.close(); return;
        }
        if (blockedByLocalPort) {
          this.ids.add(frame.id);
          this.busy = true;
          this.arm(29000);
          this.replyDenied(frame.id, 'Denied').catch(() => this.close());
          return;
        }
      } catch (_error) { this.close(); return; }
    } else { this.close(); return; }
    this.ids.add(frame.id);
    this.busy = true;
    this.arm(29000);
    const request: BrowserRelayRequest = { id: frame.id, sessionId: frame.sessionId,
      operation: frame.operation, url: frame.url, direction: frame.direction, ref: frame.ref,
      fromRef: frame.fromRef, toRef: frame.toRef, checked: frame.checked,
      text: frame.text, key: frame.key, action: frame.action, mode: frame.mode,
      timeoutMs: frame.timeoutMs, offset: frame.offset, limit: frame.limit,
      x: frame.x, y: frame.y, paths: frame.paths,
      viewportOnly: frame.viewportOnly, scopeRef: frame.scopeRef };
    this.execute(request).catch(() => this.close());
  }

  private async replyDenied(id: string, error: string): Promise<void> {
    if (this.stopped || !this.process) { return; }
    const result: ResultFrame = { type: 'result', id: id, ok: false, error: error };
    const encoded = asciiJson(result);
    if (encoded.length - 1 > 131072) { this.close(); return; }
    try { await this.process.write(encoded); } catch (_error) { this.close(); return; }
    if (!this.stopped) { this.busy = false; clearTimeout(this.timer); }
  }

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
    const isNum = (p: string): boolean => /^(?:0x[0-9a-f]+|0[0-7]+|\d+)$/i.test(p);
    if (parts.length >= 2 && parts.length <= 3 && parts.every(isNum)) { return 'invalid'; }
    if (parts.length === 4 && parts.every(isNum)) {
      const o = parts.map((p: string) => /^0x/i.test(p) ? parseInt(p, 16) : (p.length > 1 && p.startsWith('0') ? (/^0[0-7]+$/.test(p) ? parseInt(p, 8) : NaN) : parseInt(p, 10)));
      if (o.some((n: number) => !Number.isFinite(n) || n < 0 || n > 255)) { return 'invalid'; }
      if (o[0] === 0 || o[0] === 127 || (o[0] === 169 && o[1] === 254)) { return 'loopback'; }
      if (o[0] === 10 || (o[0] === 100 && o[1] >= 64 && o[1] <= 127) ||
        (o[0] === 172 && o[1] >= 16 && o[1] <= 31) || (o[0] === 192 && o[1] === 168)) { return 'intranet'; }
      if (o[0] >= 224) { return 'invalid'; }
    }
    return 'public';
  }

  private async execute(request: BrowserRelayRequest): Promise<void> {
    let value: string = '';
    let ok: boolean = false;
    try {
      // A false answer, an error or a timeout all fall back to the native
      // dialog. When the first answer allows automatic mode, ask again right
      // before binding: a preset switched mid-flight must not inherit it.
      let automatic = await this.requestPolicy(request.id);
      if (this.stopped) { return; }
      let waitExpired: boolean = false;
      if (automatic) {
        // Wait for the approved navigation before the final live policy check.
        // Reserve the minimum probe budget and sign only the remaining timeout.
        const pending = this.callbacks.pendingAutoNavigation;
        if (request.operation === 'wait' && pending && pending(request.sessionId)) {
          const deadline = Date.now() + (request.timeoutMs as number);
          while (!this.stopped && pending(request.sessionId)) {
            const delay = Math.min(100, deadline - Date.now() - 200);
            if (delay <= 0) { break; }
            await new Promise<void>((resolve: () => void) => { setTimeout(resolve, delay); });
          }
          if (this.stopped) { return; }
          if (pending(request.sessionId)) {
            // 这不是授权或可见性被拒绝。等待时限已到，页面仍在自动确认中；
            // 返回可识别的 wait 超时并释放 pending，避免后续操作永久被拒绝。
            waitExpired = true;
          } else {
            request.timeoutMs = Math.max(200, deadline - Date.now());
          }
        }
        if (!waitExpired) {
          automatic = await this.requestPolicy(request.id);
          if (this.stopped) { return; }
        }
      }
      if (waitExpired) {
        value = 'Wait timed out before condition (' + (request.mode as string) + ') was met; page navigation is still unconfirmed. Retry browser_wait, or call browser_open again to reload the page.';
        ok = true;
        try { this.callbacks.abandonPendingNavigation?.(request.sessionId); } catch (_error) { /* cleanup must not hide the timeout */ }
      } else if (!(await this.callbacks.authorize(request, automatic))) {
        if (this.stopped) { return; }
        const reason = this.callbacks.denialReason?.() || '';
        value = reason === 'NavigationPending' || reason === 'PageUnavailable' ? reason : 'Denied';
      } else {
        if (this.stopped) { return; }
        value = request.operation === 'open' ? await this.callbacks.open(request.url as string) :
          request.operation === 'scroll' ? await this.callbacks.scroll(request.direction as string) :
          request.operation === 'scroll_element' ? await (this.callbacks.scrollElement ? this.callbacks.scrollElement(request.ref as string, request.direction as string) : Promise.reject(new Error('Unsupported'))) :
          request.operation === 'click' ? await this.callbacks.click(request.ref as string) :
          request.operation === 'click_at' ? await (this.callbacks.clickAt ? this.callbacks.clickAt(request.x as number, request.y as number) : Promise.reject(new Error('Unsupported'))) :
          request.operation === 'dblclick' ? await (this.callbacks.dblclick ? this.callbacks.dblclick(request.ref as string) : Promise.reject(new Error('Unsupported'))) :
          request.operation === 'check' ? await (this.callbacks.check ? this.callbacks.check(request.ref as string, request.checked as boolean) : Promise.reject(new Error('Unsupported'))) :
          request.operation === 'drag' ? await (this.callbacks.drag ? this.callbacks.drag(request.fromRef as string, request.toRef as string) : Promise.reject(new Error('Unsupported'))) :
          (request.operation === 'fill' || request.operation === 'type') ?
            await this.callbacks.input(request.ref as string, request.text as string, request.operation) :
          request.operation === 'set_value' ? await (this.callbacks.setValue ? this.callbacks.setValue(request.ref as string, request.text as string) : Promise.reject(new Error('Unsupported'))) :
          request.operation === 'upload' ? await (this.callbacks.upload ? this.callbacks.upload(request.ref as string, request.paths as string[]) : Promise.reject(new Error('Unsupported'))) :
          request.operation === 'press' ? await this.callbacks.press(request.key as string) :
          request.operation === 'select' ? await this.callbacks.select(request.ref as string, request.text as string) :
          request.operation === 'hover' ? await this.callbacks.hover(request.ref as string) :
          request.operation === 'text' ? await this.callbacks.text(request.offset as number, request.limit as number) :
          request.operation === 'wait' ? await (this.callbacks.wait ? this.callbacks.wait(request.mode as string, request.text as string, request.timeoutMs as number) : Promise.reject(new Error('Unsupported'))) :
          request.operation === 'navigate' ? await this.callbacks.navigate(request.action as string) :
          request.operation === 'screenshot' ? await (this.callbacks.screenshot ? this.callbacks.screenshot() : Promise.reject(new Error('Unsupported'))) :
          request.operation === 'downloads' ? await (this.callbacks.downloads ? this.callbacks.downloads() : Promise.reject(new Error('Unsupported'))) :
          await this.callbacks.observe(request.viewportOnly, request.scopeRef);
        ok = true;
      }
    } catch (_error) {
      // Callback failures may have partial side effects; never claim a definitive result.
      this.close(); return;
    }
    if (this.stopped) { return; }
    if (typeof value !== 'string' || utf8Size(value) < 0 || utf8Size(value) > 65536) { this.close(); return; }
    const result: ResultFrame = ok ? { type: 'result', id: request.id, ok: true, value: value } :
      { type: 'result', id: request.id, ok: false, error: value };
    const encoded = asciiJson(result);
    if (encoded.length - 1 > 131072 || !this.process) { this.close(); return; }
    try { await this.process.write(encoded); } catch (_error) { this.close(); return; }
    if (!this.stopped) { this.busy = false; clearTimeout(this.timer); }
  }
}
