import { BrowserControl, BrowserObservation } from '../pages/Browser';
import { NativeRuntime } from './NativeRuntime';
import { BrowserNetworkPolicy, BrowserRelay, BrowserRelayReady, BrowserRelayRequest } from './BrowserRelay';
import { BROWSER_ACTION_STATUSES, BROWSER_ALLOWED_KEYS, BROWSER_ALLOWED_WAIT_MODES } from '../pages/BrowserObserveScript';

// The host supplies the actual visible session source. This equality check is
// binding to a host assertion, NOT independent authentication of the session.
export interface BrowserBridgeApproval {
  operation: string;
  sessionId: string;
  pageTitle: string;
  pageUrl: string;
  targetUrl: string;
  direction: string;
  ref: string;
  key: string;
  action: string;
  // Only the length is surfaced for text entry: the approval UI must not log or
  // leak field content, which may be a password or other secret.
  textLength: number;
  uploadPaths?: string[];
}

export interface BrowserBridgeHost {
  visibleSessionId: () => string | null;
  authorize: (details: BrowserBridgeApproval) => Promise<boolean>;
  // Optional informational notification when the calling Session's permission
  // preset allowed skipping the dialog. It must never grant anything.
  automaticApproved?: (details: BrowserBridgeApproval) => void;
  // Optional informational notification when an automatic (auto /
  // danger-full-access) navigation was rebound without the native dialog.
  automaticConfirmed?: () => void;
  // Optional informational notification when an automatic navigation could not
  // be rebound (page never finished, blank tab, or too late). Never grants.
  automaticConfirmationFailed?: () => void;
  // Trusted native-only delivery; never put credentials into a page or log.
  deliverReady: (ready: BrowserRelayReady) => Promise<void>;
  networkPolicy?: () => BrowserNetworkPolicy;
  // Close any pending native approval UI; must not expose relay credentials.
  onClosed?: () => void;
}

interface SnapshotItem {
  type: string;
  text?: string;
  tag?: string;
  role?: string;
  inputType?: string;
  label?: string;
  ref?: string;
  caption?: string;
  hint?: string;
  disabled?: boolean;
  checked?: boolean;
  expanded?: boolean;
  selected?: boolean;
  pressed?: boolean;
  current?: string;
  invalid?: boolean;
  required?: boolean;
  readonly?: boolean;
  focused?: boolean;
  scrollable?: boolean;
  draggable?: boolean;
  crossOrigin?: boolean;
  box?: number[];
}

interface ViewportInfo {
  scrollY: number;
  scrollHeight: number;
  viewportHeight: number;
  viewportWidth?: number;
}

interface SnapshotData {
  title: string;
  url: string;
  items: SnapshotItem[];
  viewport?: ViewportInfo;
  // The page program flags item/node/JSON budget exhaustion; keep that signal
  // instead of silently presenting a partial view as complete.
  truncated?: boolean;
  modalOpen?: boolean;
}

interface TextWindow {
  text?: string;
  total?: number;
  offset?: number;
  truncated?: boolean;
}

interface ApprovedRequest {
  generation: number;
  sessionId: string;
  signature: string;
  pageTitle: string;
  pageUrl: string;
}

// No implicit startup. One instance is single-use, including after failure or
// stop: the relay cannot cancel a callback already in progress. Integrators
// must validate SDK behavior on device and supply an accurate session source
// and genuinely private credential injection before enabling this bridge.
export class BrowserBridge {
  private runtime: NativeRuntime;
  private control: BrowserControl;
  private host: BrowserBridgeHost;
  private relay?: BrowserRelay;
  private started: boolean = false;
  private stopped: boolean = false;
  private navigationSubmitted: boolean = false;
  private pendingSession: string = '';
  private approved?: ApprovedRequest;
  // Only auto / danger-full-access may rebind a finished navigation without the
  // native button. Manual presets keep the status-quo one-tap confirmation.
  private approvedAutomatic: boolean = false;
  private pendingAutomatic: boolean = false;
  private denialReason: string = '';
  private autoConfirmTimer: number = -1;
  private autoConfirmDeadline: number = 0;
  private autoConfirmSlowed: boolean = false;
  // How long the automatic retry keeps the fast pace before telling the host
  // that the page still has not finished. The retry itself never stops: a cold
  // or slow page can end after this notice, and giving up here used to leave the
  // bridge fused (every later request refused) until the user opened a new page.
  private static readonly AUTO_CONFIRM_TIMEOUT_MS: number = 20000;
  // After the notice the same check continues at this slower pace.
  private static readonly AUTO_CONFIRM_RETRY_MS: number = 1000;

  constructor(runtime: NativeRuntime, control: BrowserControl, host: BrowserBridgeHost) {
    this.runtime = runtime;
    this.control = control;
    this.host = host;
  }

  start(): void {
    if (this.started || this.stopped) { throw new Error('Browser bridge is single-use'); }
    this.started = true;
    this.relay = new BrowserRelay(
      (output: (text: string) => void, exit: (code: number, error: string) => void) =>
        this.runtime.startBrowserRelay(output, (code: number) => exit(code, '')),
      {
        deliverReady: async (ready: BrowserRelayReady): Promise<void> => {
          if (this.stopped) { throw new Error('Bridge stopped'); }
          await this.host.deliverReady(ready);
          if (this.stopped) { throw new Error('Bridge stopped'); }
        },
        pendingAutoNavigation: (sessionId: string): boolean => this.navigationSubmitted && this.pendingAutomatic &&
          this.pendingSession === sessionId && this.host.visibleSessionId() === sessionId && this.control.rebindPage() === null,
        abandonPendingNavigation: (sessionId: string): void => this.abandonPendingNavigation(sessionId),
        denialReason: (): string => this.denialReason,
        authorize: (request: BrowserRelayRequest, automatic: boolean): Promise<boolean> => this.authorize(request, automatic),
        open: (target: string): Promise<string> => this.open(target),
        observe: (viewportOnly?: boolean, scopeRef?: string): Promise<string> => this.observe(viewportOnly, scopeRef),
        scroll: (direction: string): Promise<string> => this.scroll(direction),
        scrollElement: (ref: string, direction: string): Promise<string> => this.scrollElement(ref, direction),
        click: (ref: string): Promise<string> => this.click(ref),
        clickAt: (x: number, y: number): Promise<string> => this.clickAt(x, y),
        dblclick: (ref: string): Promise<string> => this.dblclick(ref),
        check: (ref: string, checked: boolean): Promise<string> => this.check(ref, checked),
        drag: (fromRef: string, toRef: string): Promise<string> => this.drag(fromRef, toRef),
        input: (ref: string, text: string, mode: string): Promise<string> => this.input(ref, text, mode),
        setValue: (ref: string, text: string): Promise<string> => this.setValue(ref, text),
        upload: (ref: string, paths: string[]): Promise<string> => this.upload(ref, paths),
        press: (key: string): Promise<string> => this.press(key),
        select: (ref: string, text: string): Promise<string> => this.select(ref, text),
        hover: (ref: string): Promise<string> => this.hover(ref),
        text: (offset: number, limit: number): Promise<string> => this.text(offset, limit),
        wait: (mode: string, text: string, timeoutMs: number): Promise<string> => this.waitFor(mode, text, timeoutMs),
        navigate: (action: string): Promise<string> => this.navigate(action),
        screenshot: (): Promise<string> => this.screenshot(),
        downloads: (): Promise<string> => this.downloads(),
        networkPolicy: this.host.networkPolicy,
        onClosed: (): void => this.closed()
      });
    if (this.stopped) { this.relay.close(); }
  }

  stop(): void {
    if (this.stopped) { return; }
    this.closed();
    this.relay?.close();
  }

  // Only the native confirmation button calls this method, never a relay or page.
  // ArkWeb has no navigation ID: a same-URL stale event cannot be ruled out.
  // This binds to the page visible at the click, not to network stability; SPA
  // changes can still occur. Each subsequent operation needs its own approval.
  confirmCurrentPage(): boolean {
    if (this.stopped || !this.started || !this.navigationSubmitted || !this.pendingSession ||
      this.host.visibleSessionId() !== this.pendingSession) { return false; }
    const page = this.control.rebindPage();
    if (page === null || this.host.visibleSessionId() !== this.pendingSession ||
      this.control.currentGeneration() !== page.generation) { return false; }
    this.control.consumeRebind();
    this.pendingSession = '';
    this.approved = undefined;
    this.approvedAutomatic = false;
    this.navigationSubmitted = false;
    this.pendingAutomatic = false;
    this.cancelAutoConfirm();
    return true;
  }

  // Auto / danger-full-access: rebind the finished page without asking the user.
  // Every binding check inside confirmCurrentPage() still applies, so a page that
  // never really loaded stays unconfirmed instead of being accepted blindly.
  private armAutoConfirmIfNeeded(): void {
    if (!this.pendingAutomatic) { return; }
    this.cancelAutoConfirm();
    this.autoConfirmDeadline = Date.now() + BrowserBridge.AUTO_CONFIRM_TIMEOUT_MS;
    this.autoConfirmSlowed = false;
    this.autoConfirmTimer = setInterval(() => { this.autoConfirmTick(); }, 250);
  }

  private autoConfirmTick(): void {
    if (this.stopped || !this.started || !this.navigationSubmitted || !this.pendingAutomatic) {
      this.cancelAutoConfirm();
      return;
    }
    if (this.confirmCurrentPage()) {
      this.cancelAutoConfirm();
      try { this.host.automaticConfirmed?.(); } catch (_error) { /* notification only */ }
      return;
    }
    if (!this.autoConfirmSlowed && Date.now() >= this.autoConfirmDeadline) {
      this.autoConfirmSlowed = true;
      try { this.host.automaticConfirmationFailed?.(); } catch (_error) { /* notification only */ }
      this.cancelAutoConfirm();
      this.autoConfirmTimer = setInterval(() => { this.autoConfirmTick(); }, BrowserBridge.AUTO_CONFIRM_RETRY_MS);
    }
  }

  private confirmPendingAutomatic(): void {
    if (!this.navigationSubmitted || !this.pendingAutomatic) { return; }
    if (this.confirmCurrentPage()) {
      try { this.host.automaticConfirmed?.(); } catch (_error) { /* notification only */ }
    }
  }

  private cancelAutoConfirm(): void {
    if (this.autoConfirmTimer >= 0) {
      clearInterval(this.autoConfirmTimer);
      this.autoConfirmTimer = -1;
    }
  }
  // 只用于自动确认等待超时后的恢复：释放卡住的 pending 状态，但不声称页面已确认。
  // 后续请求仍会逐次重新过会话、页面、授权和代数检查，不会自动重放失败的动作。
  private abandonPendingNavigation(sessionId: string): void {
    if (!this.navigationSubmitted || !this.pendingAutomatic || this.pendingSession !== sessionId ||
      this.host.visibleSessionId() !== sessionId) { return; }
    this.navigationSubmitted = false;
    this.pendingSession = '';
    this.pendingAutomatic = false;
    this.approved = undefined;
    this.approvedAutomatic = false;
    this.cancelAutoConfirm();
    try { this.control.consumeRebind(); } catch (_error) { /* already detached */ }
  }
  // 顶层导航实际变成附件下载时，ArkWeb 往往不会再为那次请求触发 onPageEnd。
  // 这个通知只释放对应的自动确认等待，不会把页面标成已确认，也不绕过后续检查。
  onDownloadStarted(): void {
    if (this.navigationSubmitted && this.pendingAutomatic) {
      this.abandonPendingNavigation(this.pendingSession);
    }
  }

  private beginNavigation(sessionId: string, automatic: boolean): void {
    this.navigationSubmitted = true;
    this.pendingSession = sessionId;
    this.pendingAutomatic = automatic;
  }

  private resetNavigationState(): void {
    this.navigationSubmitted = false;
    this.pendingSession = '';
    this.pendingAutomatic = false;
    this.cancelAutoConfirm();
    try { this.control.consumeRebind(); } catch (_error) { /* already detached */ }
  }

  // This notification never calls relay.close(), avoiding recursive closure.
  private closed(): void {
    if (this.stopped) { return; }
    this.stopped = true;
    this.approved = undefined;
    this.approvedAutomatic = false;
    this.pendingSession = '';
    this.pendingAutomatic = false;
    this.navigationSubmitted = false;
    this.cancelAutoConfirm();
    this.control.consumeRebind();
    try { this.host.onClosed?.(); } catch (_error) { /* closure must continue */ }
  }

  private matches(generation: number, sessionId: string, allowPendingNavigation: boolean = false): boolean {
    return !this.stopped && (allowPendingNavigation || !this.navigationSubmitted) &&
      this.control.currentGeneration() === generation && this.host.visibleSessionId() === sessionId;
  }

  private samePage(generation: number, sessionId: string, title: string, pageUrl: string,
    allowPendingNavigation: boolean = false): boolean {
    if (!this.matches(generation, sessionId, allowPendingNavigation)) { return false; }
    const page = this.control.observe(generation);
    return page !== null && page.title === title && page.url === pageUrl &&
      this.matches(generation, sessionId, allowPendingNavigation);
  }

  private async authorize(request: BrowserRelayRequest, automatic: boolean = false): Promise<boolean> {
    this.approved = undefined;
    this.approvedAutomatic = false;
    this.denialReason = '';
    if (this.stopped || !request.sessionId ||
      this.host.visibleSessionId() !== request.sessionId) { return false; }
    const isOpen = request.operation === 'open';
    if (!isOpen) { this.confirmPendingAutomatic(); }
    if (this.navigationSubmitted && !isOpen) {
      this.denialReason = 'NavigationPending';
      return false;
    }
    const generation = this.control.currentGeneration();
    if (generation === null) { return false; }
    const page: BrowserObservation | null = this.control.observe(generation);
    if (page === null) { this.denialReason = 'PageUnavailable'; return false; }
    if (!this.matches(generation, request.sessionId, isOpen)) { return false; }
    if (page.url === 'about:blank' && request.operation !== 'open' && request.operation !== 'downloads') {
      this.denialReason = 'PageUnavailable';
      return false;
    }
    const target = request.url || '';
    const direction = request.direction || '';
    const ref = request.ref || '';
    const fromRef = request.fromRef || '';
    const toRef = request.toRef || '';
    const checked = request.checked;
    const text = request.text || '';
    const key = request.key || '';
    const action = request.action || '';
    const mode = request.mode || '';
    const timeoutMs = request.timeoutMs ?? 0;
    const x = request.x ?? -1;
    const y = request.y ?? -1;
    const paths = request.paths;
    const viewportOnly = request.viewportOnly === true;
    const scopeRef = request.scopeRef || '';
    if (request.operation === 'observe') {
      if (request.viewportOnly !== undefined && typeof request.viewportOnly !== 'boolean') { return false; }
      if (request.scopeRef !== undefined && !isValidRef(scopeRef)) { return false; }
    }
    if (request.operation === 'scroll' && direction !== 'up' && direction !== 'down') { return false; }
    if (request.operation === 'scroll_element' && (!isValidRef(ref) || (direction !== 'up' && direction !== 'down'))) { return false; }
    if ((request.operation === 'click' || request.operation === 'dblclick' || request.operation === 'hover') && !isValidRef(ref)) { return false; }
    if (request.operation === 'click_at' && (!isValidCoord(x) || !isValidCoord(y))) { return false; }
    if (request.operation === 'check' && (!isValidRef(ref) || typeof checked !== 'boolean')) { return false; }
    if (request.operation === 'drag' && (!isValidRef(fromRef) || !isValidRef(toRef))) { return false; }
    if (request.operation === 'upload' && (!isValidRef(ref) || !isValidUploadPaths(paths))) { return false; }
    const offset = request.offset ?? 0;
    const limit = request.limit ?? 0;
    if (request.operation === 'text' &&
      (!Number.isSafeInteger(offset) || offset < 0 || offset > 200000 ||
        !Number.isSafeInteger(limit) || limit < 1 || limit > 8000)) { return false; }
    if (request.operation === 'wait' &&
      (BROWSER_ALLOWED_WAIT_MODES.indexOf(mode) < 0 ||
        !Number.isSafeInteger(timeoutMs) || timeoutMs < 200 || timeoutMs > 15000 ||
        !isValidEncodedText(text) ||
        (mode === 'dom_idle' && text !== '') ||
        (mode !== 'dom_idle' && text === ''))) { return false; }
    if ((request.operation === 'fill' || request.operation === 'type' || request.operation === 'select' || request.operation === 'set_value') &&
      (!isValidRef(ref) || !isValidEncodedText(text))) { return false; }
    if (request.operation === 'press' && BROWSER_ALLOWED_KEYS.indexOf(key) < 0) { return false; }
    if (request.operation === 'navigate' && action !== 'back' && action !== 'forward' && action !== 'refresh') { return false; }
    const approvalRef = request.operation === 'drag' ? fromRef + '->' + toRef :
      request.operation === 'click_at' ? String(x) + ',' + String(y) :
      request.operation === 'observe' ? scopeRef : ref;
    const details: BrowserBridgeApproval = { operation: request.operation, sessionId: request.sessionId,
      pageTitle: page.title, pageUrl: page.url, targetUrl: target, direction: direction, ref: approvalRef,
      key: key, action: request.operation === 'wait' ? mode : action, textLength: textLengthOf(text),
      uploadPaths: request.operation === 'upload' && Array.isArray(paths) ? paths.slice() : undefined };
    if (automatic) {
      try { this.host.automaticApproved?.(details); } catch (_error) { /* notification only */ }
    } else {
      const accepted = await this.host.authorize(details);
      if (!accepted) { return false; }
    }
    if (!this.samePage(generation, request.sessionId, page.title, page.url, isOpen)) { return false; }
    const sigExtra1 = request.operation === 'text' ? String(offset) :
      request.operation === 'check' ? String(checked) :
      request.operation === 'drag' ? fromRef :
      request.operation === 'wait' ? mode :
      request.operation === 'click_at' ? String(x) :
      request.operation === 'upload' ? (paths ? paths.join('\u0002') : '') :
      request.operation === 'observe' ? (viewportOnly ? '1' : '0') : '';
    const sigExtra2 = request.operation === 'text' ? String(limit) :
      request.operation === 'drag' ? toRef :
      request.operation === 'wait' ? String(timeoutMs) :
      request.operation === 'click_at' ? String(y) :
      request.operation === 'observe' ? scopeRef : '';
    this.approved = { generation: generation, sessionId: request.sessionId,
      signature: signatureOf(request.operation, target, direction, ref, text, key, action, sigExtra1, sigExtra2),
      pageTitle: page.title, pageUrl: page.url };
    this.approvedAutomatic = automatic;
    return true;
  }

  private take(signature: string, allowPendingNavigation: boolean = false): ApprovedRequest {
    const approval = this.approved;
    this.approved = undefined;
    this.approvedAutomatic = false;
    if (!approval || approval.signature !== signature ||
      !this.samePage(approval.generation, approval.sessionId, approval.pageTitle, approval.pageUrl, allowPendingNavigation)) {
      throw new Error('Browser binding changed');
    }
    return approval;
  }

  private async open(target: string): Promise<string> {
    const automatic = this.approvedAutomatic;
    const approval = this.take(signatureOf('open', target), true);
    if (this.navigationSubmitted) {
      this.resetNavigationState();
    }
    this.beginNavigation(approval.sessionId, automatic);
    if (!this.control.armRebind(approval.generation) || !this.control.open(approval.generation, target)) {
      this.resetNavigationState();
      throw new Error('Navigation submission failed');
    }
    this.armAutoConfirmIfNeeded();
    return 'Navigation submitted; final page load is not confirmed.';
  }

  private async scroll(direction: string): Promise<string> {
    const approval = this.take(signatureOf('scroll', '', direction));
    await this.control.scroll(approval.generation, direction);
    return 'Scroll call submitted; actual movement and page stability are not confirmed.';
  }

  private async scrollElement(ref: string, direction: string): Promise<string> {
    const approval = this.take(signatureOf('scroll_element', '', direction, ref));
    if (!this.samePage(approval.generation, approval.sessionId, approval.pageTitle, approval.pageUrl)) {
      throw new Error('Browser binding changed');
    }
    const raw = await this.control.scrollElement(approval.generation, ref, direction);
    const status = decodeActionStatus(raw);
    if (status !== 'scrolled') { return describeFailure('Scroll', status); }
    return 'Container scrolled; take a fresh snapshot to observe newly visible items.';
  }

  private async click(ref: string): Promise<string> {
    const approval = this.take(signatureOf('click', '', '', ref));
    if (!this.samePage(approval.generation, approval.sessionId, approval.pageTitle, approval.pageUrl)) {
      throw new Error('Browser binding changed');
    }
    const raw = await this.control.click(approval.generation, ref);
    const status = decodeActionStatus(raw);
    if (status !== 'clicked') { return describeFailure('Click', status); }
    return 'Click dispatched; page reaction, navigation and stability are not confirmed.';
  }

  private async clickAt(x: number, y: number): Promise<string> {
    const approval = this.take(signatureOf('click_at', '', '', '', '', '', '', String(x), String(y)));
    if (!this.samePage(approval.generation, approval.sessionId, approval.pageTitle, approval.pageUrl)) {
      throw new Error('Browser binding changed');
    }
    const raw = await this.control.clickAt(approval.generation, x, y);
    const status = decodeActionStatus(raw);
    if (status !== 'clicked') { return describeFailure('Click', status); }
    return 'Coordinate click dispatched; page reaction, navigation and stability are not confirmed.';
  }

  private async dblclick(ref: string): Promise<string> {
    const approval = this.take(signatureOf('dblclick', '', '', ref));
    if (!this.samePage(approval.generation, approval.sessionId, approval.pageTitle, approval.pageUrl)) {
      throw new Error('Browser binding changed');
    }
    const raw = await this.control.dblclick(approval.generation, ref);
    const status = decodeActionStatus(raw);
    if (status !== 'dblclicked') { return describeFailure('Double-click', status); }
    return 'Double-click dispatched; page reaction and stability are not confirmed.';
  }

  private async check(ref: string, checked: boolean): Promise<string> {
    const approval = this.take(signatureOf('check', '', '', ref, '', '', '', String(checked), ''));
    if (!this.samePage(approval.generation, approval.sessionId, approval.pageTitle, approval.pageUrl)) {
      throw new Error('Browser binding changed');
    }
    const raw = await this.control.check(approval.generation, ref, checked);
    const status = decodeActionStatus(raw);
    if (status === 'checked') { return 'Control checked; page reaction is not confirmed.'; }
    if (status === 'unchecked') { return 'Control unchecked; page reaction is not confirmed.'; }
    if (status === 'already_checked') { return 'Control was already checked; no change applied.'; }
    if (status === 'already_unchecked') { return 'Control was already unchecked; no change applied.'; }
    if (status === 'rewritten') { return 'The page reverted the control state after toggling.'; }
    return describeFailure('Check', status);
  }

  private async drag(fromRef: string, toRef: string): Promise<string> {
    const approval = this.take(signatureOf('drag', '', '', '', '', '', '', fromRef, toRef));
    if (!this.samePage(approval.generation, approval.sessionId, approval.pageTitle, approval.pageUrl)) {
      throw new Error('Browser binding changed');
    }
    const raw = await this.control.drag(approval.generation, fromRef, toRef);
    const status = decodeActionStatus(raw);
    if (status !== 'dragged') { return describeFailure('Drag', status); }
    return 'Drag sequence dispatched; page reaction and new layout are not confirmed.';
  }

  private async waitFor(mode: string, text: string, timeoutMs: number): Promise<string> {
    const approval = this.take(signatureOf('wait', '', '', '', text, '', '', mode, String(timeoutMs)));
    if (!this.samePage(approval.generation, approval.sessionId, approval.pageTitle, approval.pageUrl)) {
      throw new Error('Browser binding changed');
    }
    const raw = await this.control.waitFor(approval.generation, mode, text, timeoutMs);
    const status = decodeActionStatus(raw);
    if (status === 'ready') { return 'Wait condition met (' + mode + '). Take a fresh snapshot before acting.'; }
    if (status === 'timeout') { return 'Wait timed out before condition (' + mode + ') was met.'; }
    return describeFailure('Wait', status);
  }

  private async hover(ref: string): Promise<string> {
    const approval = this.take(signatureOf('hover', '', '', ref));
    if (!this.samePage(approval.generation, approval.sessionId, approval.pageTitle, approval.pageUrl)) {
      throw new Error('Browser binding changed');
    }
    const raw = await this.control.hover(approval.generation, ref);
    const status = decodeActionStatus(raw);
    if (status !== 'hovered') { return describeFailure('Hover', status); }
    return 'Hover dispatched; menu or popover visibility is not confirmed.';
  }

  private async text(offset: number, limit: number): Promise<string> {
    const approval = this.take(signatureOf('text', '', '', '', '', '', '', String(offset), String(limit)));
    if (!this.samePage(approval.generation, approval.sessionId, approval.pageTitle, approval.pageUrl)) {
      throw new Error('Browser binding changed');
    }
    const raw = await this.control.text(approval.generation, offset, limit);
    if (!this.samePage(approval.generation, approval.sessionId, approval.pageTitle, approval.pageUrl)) {
      throw new Error('Browser binding changed');
    }
    if (typeof raw !== 'string' || raw.length > 200000) { throw new Error('Invalid text response'); }
    let decoded: string = raw;
    if (raw.startsWith('"')) {
      try { decoded = JSON.parse(raw) as string; } catch (_error) { throw new Error('Invalid text response'); }
    }
    if (typeof decoded !== 'string' || decoded.length > 200000) { throw new Error('Invalid text response'); }
    let data: TextWindow = {};
    try { data = JSON.parse(decoded) as TextWindow; } catch (_error) { throw new Error('Invalid text response'); }
    const body = data.text;
    const total = data.total;
    const start = data.offset;
    if (typeof body !== 'string' || body.length > 200000 ||
      typeof total !== 'number' || !Number.isSafeInteger(total) || total < 0 || total > 200000 ||
      typeof start !== 'number' || !Number.isSafeInteger(start) || start < 0 || start > 200000) {
      throw new Error('Invalid text response');
    }
    const envelope: TextWindow = { text: body, total: total, offset: start,
      truncated: data.truncated === true };
    return JSON.stringify(envelope);
  }

  private async input(ref: string, text: string, mode: string): Promise<string> {
    if (mode !== 'fill' && mode !== 'type') { throw new Error('Invalid input mode'); }
    const approval = this.take(signatureOf(mode, '', '', ref, text));
    if (!this.samePage(approval.generation, approval.sessionId, approval.pageTitle, approval.pageUrl)) {
      throw new Error('Browser binding changed');
    }
    const raw = await this.control.input(approval.generation, ref, text, mode);
    const status = decodeActionStatus(raw);
    if (status === 'filled') { return 'Field filled; value matched at read-back. Later page rewrites are not excluded.'; }
    if (status === 'typed') { return 'Text appended; value matched at read-back. Later page rewrites are not excluded.'; }
    if (status === 'truncated') { return 'Text was truncated by the field (for example maxlength); value length is not reported.'; }
    if (status === 'rewritten') { return 'The page rewrote the value after entry; field content is not reported.'; }
    return describeFailure('Input', status);
  }

  private async setValue(ref: string, text: string): Promise<string> {
    const approval = this.take(signatureOf('set_value', '', '', ref, text));
    if (!this.samePage(approval.generation, approval.sessionId, approval.pageTitle, approval.pageUrl)) {
      throw new Error('Browser binding changed');
    }
    const raw = await this.control.setValue(approval.generation, ref, text);
    const status = decodeActionStatus(raw);
    if (status === 'set') { return 'Field value set and change events dispatched; later page rewrites are not excluded.'; }
    if (status === 'rewritten') { return 'The page normalized or rewrote the value after setting it; field content is not reported.'; }
    return describeFailure('Set value', status);
  }

  private async upload(ref: string, paths: string[]): Promise<string> {
    const approval = this.take(signatureOf('upload', '', '', ref, '', '', '', paths.join('\u0002'), ''));
    if (!this.samePage(approval.generation, approval.sessionId, approval.pageTitle, approval.pageUrl)) {
      throw new Error('Browser binding changed');
    }
    const raw = await this.control.upload(approval.generation, ref, paths);
    const status = decodeActionStatus(raw);
    if (status === 'files_assigned') { return 'Assigned ' + String(paths.length) + ' file(s) to the file input; page reaction and network upload are not confirmed.'; }
    return describeFailure('Upload', status);
  }

  private async press(key: string): Promise<string> {
    const approval = this.take(signatureOf('press', '', '', '', '', key));
    if (!this.samePage(approval.generation, approval.sessionId, approval.pageTitle, approval.pageUrl)) {
      throw new Error('Browser binding changed');
    }
    const raw = await this.control.press(approval.generation, key);
    const status = decodeActionStatus(raw);
    if (status === 'pressed') { return 'Key events dispatched; native default actions are not guaranteed.'; }
    if (status === 'submitted') { return 'Key events dispatched and form submission was requested; resulting navigation is not confirmed.'; }
    return describeFailure('Key press', status);
  }

  private async select(ref: string, text: string): Promise<string> {
    const approval = this.take(signatureOf('select', '', '', ref, text));
    if (!this.samePage(approval.generation, approval.sessionId, approval.pageTitle, approval.pageUrl)) {
      throw new Error('Browser binding changed');
    }
    const raw = await this.control.select(approval.generation, ref, text);
    const status = decodeActionStatus(raw);
    if (status === 'selected') { return 'Option selected and change events dispatched; page reaction is not confirmed.'; }
    return describeFailure('Select', status);
  }

  private async screenshot(): Promise<string> {
    const approval = this.take(signatureOf('screenshot'));
    if (!this.samePage(approval.generation, approval.sessionId, approval.pageTitle, approval.pageUrl)) {
      throw new Error('Browser binding changed');
    }
    const raw = await this.control.screenshot(approval.generation);
    if (!this.samePage(approval.generation, approval.sessionId, approval.pageTitle, approval.pageUrl)) {
      throw new Error('Browser binding changed');
    }
    if (typeof raw !== 'string' || raw.length === 0 || raw.length > 4096) {
      throw new Error('Invalid screenshot response');
    }
    return raw;
  }

  private async downloads(): Promise<string> {
    const approval = this.take(signatureOf('downloads'));
    if (!this.samePage(approval.generation, approval.sessionId, approval.pageTitle, approval.pageUrl)) {
      throw new Error('Browser binding changed');
    }
    const raw = await this.control.downloads(approval.generation);
    if (typeof raw !== 'string' || raw.length > 16000) {
      throw new Error('Invalid downloads response');
    }
    return raw;
  }

  private async navigate(action: string): Promise<string> {
    const automatic = this.approvedAutomatic;
    const approval = this.take(signatureOf('navigate', '', '', '', '', '', action));
    if (!this.samePage(approval.generation, approval.sessionId, approval.pageTitle, approval.pageUrl)) {
      throw new Error('Browser binding changed');
    }
    this.beginNavigation(approval.sessionId, automatic);
    let armed = false;
    try { armed = this.control.armRebind(approval.generation); } catch (_error) { armed = false; }
    if (!armed) {
      this.resetNavigationState();
      throw new Error('Navigation submission failed');
    }
    try {
      this.control.navigate(approval.generation, action);
    } catch (error) {
      this.resetNavigationState();
      let reason = 'unknown';
      if (error !== null && typeof error === 'object') {
        const message = (error as Error).message;
        if (typeof message === 'string') { reason = message; }
      }
      if (reason === 'Navigation unavailable') {
        return 'Navigation not submitted: no history entry is available in that direction.';
      }
      throw new Error('Navigation submission failed: ' + reason);
    }
    this.armAutoConfirmIfNeeded();
    return 'Navigation submitted; the new document is not loaded or confirmed. Take a fresh snapshot before acting.';
  }

  private async observe(viewportOnly?: boolean, scopeRef?: string): Promise<string> {
    const vpFlag = viewportOnly === true ? '1' : '0';
    const scope = scopeRef || '';
    const approval = this.take(signatureOf('observe', '', '', '', '', '', '', vpFlag, scope));
    if (!this.samePage(approval.generation, approval.sessionId, approval.pageTitle, approval.pageUrl)) {
      throw new Error('Browser binding changed');
    }
    const raw = await this.control.snapshot(approval.generation, viewportOnly === true, scope !== '' ? scope : undefined);
    if (!this.samePage(approval.generation, approval.sessionId, approval.pageTitle, approval.pageUrl)) {
      throw new Error('Browser binding changed');
    }
    if (typeof raw !== 'string' || raw.length > 150000) { throw new Error('Invalid snapshot'); }
    let decoded: string = raw;
    if (raw.startsWith('"')) {
      decoded = JSON.parse(raw) as string;
    }
    if (typeof decoded !== 'string' || decoded.length > 24000) { throw new Error('Invalid snapshot'); }
    const data: SnapshotData = JSON.parse(decoded) as SnapshotData;
    if (!data || !Array.isArray(data.items) || data.items.length > 80) { throw new Error('Invalid snapshot'); }
    const items: SnapshotItem[] = [];
    for (const item of data.items) {
      if (!item || typeof item.type !== 'string') { throw new Error('Invalid snapshot'); }
      if (item.type === 'text' && typeof item.text === 'string' && item.text.length <= 300) {
        items.push({ type: 'text', text: item.text });
      } else if (item.type === 'element' && typeof item.tag === 'string' &&
        /^[a-z][a-z0-9-]{0,31}$/.test(item.tag) &&
        (item.role === undefined || (typeof item.role === 'string' && /^[a-z-]{1,32}$/.test(item.role))) &&
        (item.inputType === undefined || (typeof item.inputType === 'string' && /^[a-z-]{1,24}$/.test(item.inputType))) &&
        (item.label === undefined || (typeof item.label === 'string' && item.label.length <= 300)) &&
        (item.caption === undefined || (typeof item.caption === 'string' && item.caption.length <= 80)) &&
        (item.hint === undefined || (typeof item.hint === 'string' && item.hint.length <= 80)) &&
        (item.ref === undefined || (typeof item.ref === 'string' && isValidRef(item.ref))) &&
        (item.disabled === undefined || typeof item.disabled === 'boolean') &&
        (item.checked === undefined || typeof item.checked === 'boolean') &&
        (item.expanded === undefined || typeof item.expanded === 'boolean') &&
        (item.selected === undefined || typeof item.selected === 'boolean') &&
        (item.pressed === undefined || typeof item.pressed === 'boolean') &&
        (item.current === undefined || (typeof item.current === 'string' && /^[a-z]{1,16}$/.test(item.current))) &&
        (item.invalid === undefined || typeof item.invalid === 'boolean') &&
        (item.required === undefined || typeof item.required === 'boolean') &&
        (item.readonly === undefined || typeof item.readonly === 'boolean') &&
        (item.focused === undefined || typeof item.focused === 'boolean') &&
        (item.scrollable === undefined || typeof item.scrollable === 'boolean') &&
        (item.draggable === undefined || typeof item.draggable === 'boolean') &&
        (item.crossOrigin === undefined || typeof item.crossOrigin === 'boolean') &&
        (item.box === undefined || (Array.isArray(item.box) && item.box.length === 4 &&
          item.box.every((n: number) => typeof n === 'number' && Number.isFinite(n))))) {
        const safe: SnapshotItem = { type: 'element', tag: item.tag };
        if (item.role !== undefined) { safe.role = item.role; }
        if (item.inputType !== undefined) { safe.inputType = item.inputType; }
        if (item.label !== undefined) { safe.label = item.label; }
        if (item.ref !== undefined) { safe.ref = item.ref; }
        if (item.caption !== undefined) { safe.caption = item.caption; }
        if (item.hint !== undefined) { safe.hint = item.hint; }
        if (item.disabled === true) { safe.disabled = true; }
        if (item.checked !== undefined) { safe.checked = item.checked; }
        if (item.expanded !== undefined) { safe.expanded = item.expanded; }
        if (item.selected !== undefined) { safe.selected = item.selected; }
        if (item.pressed !== undefined) { safe.pressed = item.pressed; }
        if (item.current !== undefined) { safe.current = item.current; }
        if (item.invalid === true) { safe.invalid = true; }
        if (item.required === true) { safe.required = true; }
        if (item.readonly === true) { safe.readonly = true; }
        if (item.focused === true) { safe.focused = true; }
        if (item.scrollable === true) { safe.scrollable = true; }
        if (item.draggable === true) { safe.draggable = true; }
        if (item.crossOrigin === true) { safe.crossOrigin = true; }
        if (item.box !== undefined) {
          safe.box = [Math.round(item.box[0]), Math.round(item.box[1]), Math.round(item.box[2]), Math.round(item.box[3])];
        }
        items.push(safe);
      } else { throw new Error('Invalid snapshot'); }
    }
    let viewport: ViewportInfo | undefined = undefined;
    if (data.viewport && typeof data.viewport === 'object' &&
      typeof data.viewport.scrollY === 'number' && Number.isFinite(data.viewport.scrollY) && data.viewport.scrollY >= 0 &&
      typeof data.viewport.scrollHeight === 'number' && Number.isFinite(data.viewport.scrollHeight) && data.viewport.scrollHeight >= 0 &&
      typeof data.viewport.viewportHeight === 'number' && Number.isFinite(data.viewport.viewportHeight) && data.viewport.viewportHeight > 0) {
      viewport = {
        scrollY: Math.round(data.viewport.scrollY),
        scrollHeight: Math.round(data.viewport.scrollHeight),
        viewportHeight: Math.round(data.viewport.viewportHeight)
      };
      if (typeof data.viewport.viewportWidth === 'number' && Number.isFinite(data.viewport.viewportWidth) && data.viewport.viewportWidth > 0) {
        viewport.viewportWidth = Math.round(data.viewport.viewportWidth);
      }
    }
    const title = approval.pageTitle.slice(0, 300);
    const pageUrl = approval.pageUrl.slice(0, 300);
    const pageTruncated = data.truncated === true;
    const modalOpen = data.modalOpen === true;
    let diagnostics: string[] = [];
    try {
      const rawDiag = this.control.takeDiagnostics();
      if (Array.isArray(rawDiag) && rawDiag.length > 0) {
        diagnostics = rawDiag.slice(-10).map((d: string) => d.slice(0, 120));
      }
    } catch (_error) {}
    const buildEnvelope = (list: SnapshotItem[], isTruncated: boolean): string => {
      const payload: Record<string, Object> = {};
      payload['untrusted'] = true;
      payload['title'] = title;
      payload['url'] = pageUrl;
      payload['items'] = list;
      if (viewport !== undefined) { payload['viewport'] = viewport; }
      if (diagnostics.length > 0) { payload['diagnostics'] = diagnostics; }
      if (modalOpen) { payload['modalOpen'] = true; }
      if (isTruncated) { payload['truncated'] = true; }
      return JSON.stringify(payload);
    };
    let output = buildEnvelope(items, pageTruncated);
    if (output.length > 16000) {
      while (items.length > 0) {
        items.pop();
        output = buildEnvelope(items, true);
        if (output.length <= 16000) { break; }
      }
      if (output.length > 16000) { throw new Error('Snapshot too large'); }
    }
    return output;
  }
}

// Element references are bounded, opaque indices produced by the snapshot.
// They are not authorization: the native approval is still per-request.
export function isValidRef(ref: string): boolean {
  if (typeof ref !== 'string' || !/^e\d{1,3}$/.test(ref)) { return false; }
  const index = Number(ref.slice(1));
  return Number.isSafeInteger(index) && index >= 0 && index < 80;
}

export function isValidCoord(n: number): boolean {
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

export function isValidUploadPaths(paths: string[] | undefined): boolean {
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

// Text never travels as source code: it is base64 and only decoded inside the
// fixed page program. This also bounds the relay frame size.
export function isValidEncodedText(text: string): boolean {
  return typeof text === 'string' && text.length <= 2048 && text.length % 4 === 0 &&
    /^[A-Za-z0-9+/]*={0,2}$/.test(text);
}

export function textLengthOf(text: string): number {
  if (!isValidEncodedText(text)) { return 0; }
  const padding = text.endsWith('==') ? 2 : (text.endsWith('=') ? 1 : 0);
  return Math.max(0, Math.floor(text.length * 3 / 4) - padding);
}

// The approval signature binds the exact arguments the user approved to the
// arguments later executed. Any mismatch invalidates the approval.
export function signatureOf(operation: string, url: string = '', direction: string = '', ref: string = '',
  text: string = '', key: string = '', action: string = '', offset: string = '', limit: string = ''): string {
  return [operation, url, direction, ref, text, key, action, offset, limit].join('\u0001');
}

// Page-level refusals are expected outcomes, not transport failures: return a
// fixed description so the relay stays open.
export function describeFailure(action: string, status: string): string {
  const what = action === 'Input' ? 'Text' : action;
  switch (status) {
    case 'stale': return what + ' not applied: the element reference is stale; take a fresh snapshot.';
    case 'disabled': return what + ' not applied: the element is disabled.';
    case 'hidden': return what + ' not applied: the element is not visible.';
    case 'offscreen': return what + ' not applied: the element is outside the viewport; use browser_scroll or browser_scroll_element and re-observe.';
    case 'covered': return what + ' not applied: another element covers it; dismiss the overlay or scroll before retrying.';
    case 'readonly': return what + ' not applied: the field is read-only.';
    case 'not_editable': return what + ' not applied: the element is not an editable input, textarea, or contenteditable region; use browser_set_value for date/time/range/color inputs or browser_select for <select>.';
    case 'not_settable': return what + ' not applied: the element is not a date, time, range, or color input.';
    case 'not_file_input': return what + ' not applied: the element is not a file input (<input type="file">).';
    case 'upload_unavailable': return what + ' not applied: this page cannot construct File objects for upload.';
    case 'not_checkable': return what + ' not applied: the element is not a checkbox, radio, or ARIA switch.';
    case 'not_scrollable': return what + ' not applied: the element is not a scrollable container.';
    case 'too_long': return what + ' not applied: the text is longer than the field accepts.';
    case 'not_select': return what + ' not applied: the element is not a select.';
    case 'option_not_found': return what + ' not applied: no option matches the requested value or label; re-observe to inspect available options.';
    case 'ambiguous': return what + ' not applied: multiple options match; use the exact value.';
    case 'no_focus': return what + ' not applied: no element has focus; use browser_click or browser_fill on a target first.';
    case 'timeout': return what + ' not applied: the wait condition timed out; re-observe to inspect current page state.';
    case 'error': return what + ' not applied: the page reported an error.';
    default: return what + ' not applied: the page returned an unrecognized status.';
  }
}

// ArkWeb may hand back the script result as a JSON-encoded string. Only the
// fixed set of status words is accepted; anything else fails closed.
export function decodeActionStatus(raw: string): string {
  if (typeof raw !== 'string' || raw.length > 64) { return 'invalid'; }
  let value: string = raw;
  if (raw.startsWith('"')) {
    try { value = JSON.parse(raw) as string; } catch (_error) { return 'invalid'; }
  }
  return BROWSER_ACTION_STATUSES.indexOf(value) >= 0 ? value : 'invalid';
}
