import { BrowserControl, BrowserObservation } from '../pages/Browser';
import { NativeRuntime } from './NativeRuntime';
import { BrowserNetworkPolicy, BrowserRelay, BrowserRelayReady, BrowserRelayRequest } from './BrowserRelay';
import { BROWSER_ACTION_STATUSES, BROWSER_ALLOWED_KEYS } from '../pages/BrowserObserveScript';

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
  label?: string;
  ref?: string;
  caption?: string;
}

interface SnapshotData {
  title: string;
  url: string;
  items: SnapshotItem[];
  // The page program flags item/node/JSON budget exhaustion; keep that signal
  // instead of silently presenting a partial view as complete.
  truncated?: boolean;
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
        authorize: (request: BrowserRelayRequest, automatic: boolean): Promise<boolean> => this.authorize(request, automatic),
        open: (target: string): Promise<string> => this.open(target),
        observe: (): Promise<string> => this.observe(),
        scroll: (direction: string): Promise<string> => this.scroll(direction),
        click: (ref: string): Promise<string> => this.click(ref),
        input: (ref: string, text: string, mode: string): Promise<string> => this.input(ref, text, mode),
        press: (key: string): Promise<string> => this.press(key),
        select: (ref: string, text: string): Promise<string> => this.select(ref, text),
        hover: (ref: string): Promise<string> => this.hover(ref),
        text: (offset: number, limit: number): Promise<string> => this.text(offset, limit),
        navigate: (action: string): Promise<string> => this.navigate(action),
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
      // The page is still not usable, so tell the host once and keep checking at
      // a slower pace. A cold or slow first load can end well after this point;
      // stopping here left navigationSubmitted set and refused every later
      // request until a new open, which surfaced as a generic relay failure.
      this.autoConfirmSlowed = true;
      try { this.host.automaticConfirmationFailed?.(); } catch (_error) { /* notification only */ }
      this.cancelAutoConfirm();
      this.autoConfirmTimer = setInterval(() => { this.autoConfirmTick(); }, BrowserBridge.AUTO_CONFIRM_RETRY_MS);
    }
  }

  // A request that arrives while an automatic navigation is pending is a good
  // moment to check once: the retry may be waiting for its next slow tick, and a
  // page that already finished must not be reported as a denial. All binding
  // checks inside confirmCurrentPage() still apply.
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

  private matches(generation: number, sessionId: string): boolean {
    return !this.stopped && !this.navigationSubmitted &&
      this.control.currentGeneration() === generation && this.host.visibleSessionId() === sessionId;
  }

  private samePage(generation: number, sessionId: string, title: string, pageUrl: string): boolean {
    if (!this.matches(generation, sessionId)) { return false; }
    const page = this.control.observe(generation);
    return page !== null && page.title === title && page.url === pageUrl && this.matches(generation, sessionId);
  }

  private async authorize(request: BrowserRelayRequest, automatic: boolean = false): Promise<boolean> {
    this.approved = undefined;
    this.approvedAutomatic = false;
    if (this.stopped || !request.sessionId ||
      this.host.visibleSessionId() !== request.sessionId) { return false; }
    // A pending navigation normally fuses every action until it is confirmed.
    // A fresh open supersedes it instead: the previous page can end up as a
    // blank tab, and without this the bridge would stay unusable until the
    // browser is closed, even though a new open could load a real page.
    // Automatic presets also get one check per request, so a page that finished
    // between the slow retry ticks is confirmed instead of being denied.
    if (request.operation !== 'open') { this.confirmPendingAutomatic(); }
    if (this.navigationSubmitted) {
      if (request.operation !== 'open') { return false; }
      this.resetNavigationState();
    }
    const generation = this.control.currentGeneration();
    if (generation === null) { return false; }
    const page: BrowserObservation | null = this.control.observe(generation);
    if (page === null || !this.matches(generation, request.sessionId) ||
      (page.url === 'about:blank' && request.operation !== 'open')) { return false; }
    const target = request.url || '';
    const direction = request.direction || '';
    const ref = request.ref || '';
    const text = request.text || '';
    const key = request.key || '';
    const action = request.action || '';
    if (request.operation === 'scroll' && direction !== 'up' && direction !== 'down') { return false; }
    if (request.operation === 'click' && !isValidRef(ref)) { return false; }
    if (request.operation === 'hover' && !isValidRef(ref)) { return false; }
    const offset = request.offset ?? 0;
    const limit = request.limit ?? 0;
    if (request.operation === 'text' &&
      (!Number.isSafeInteger(offset) || offset < 0 || offset > 200000 ||
        !Number.isSafeInteger(limit) || limit < 1 || limit > 8000)) { return false; }
    if ((request.operation === 'fill' || request.operation === 'type' || request.operation === 'select') &&
      (!isValidRef(ref) || !isValidEncodedText(text))) { return false; }
    if (request.operation === 'press' && BROWSER_ALLOWED_KEYS.indexOf(key) < 0) { return false; }
    if (request.operation === 'navigate' && action !== 'back' && action !== 'forward' && action !== 'refresh') { return false; }
    const details: BrowserBridgeApproval = { operation: request.operation, sessionId: request.sessionId,
      pageTitle: page.title, pageUrl: page.url, targetUrl: target, direction: direction, ref: ref,
      key: key, action: action, textLength: textLengthOf(text) };
    if (automatic) {
      // The calling Session's live preset already covers this call; skip only
      // the human dialog. Every page/session binding check below still applies.
      try { this.host.automaticApproved?.(details); } catch (_error) { /* notification only */ }
    } else {
      const accepted = await this.host.authorize(details);
      if (!accepted) { return false; }
    }
    if (!this.samePage(generation, request.sessionId, page.title, page.url)) { return false; }
    this.approved = { generation: generation, sessionId: request.sessionId,
      // Only text carries offset/limit; every other operation must sign the same
      // empty placeholders its take() call uses, or the signature never matches.
      signature: signatureOf(request.operation, target, direction, ref, text, key, action,
        request.operation === 'text' ? String(offset) : '',
        request.operation === 'text' ? String(limit) : ''),
      pageTitle: page.title, pageUrl: page.url };
    this.approvedAutomatic = automatic;
    return true;
  }

  private take(signature: string): ApprovedRequest {
    const approval = this.approved;
    this.approved = undefined;
    this.approvedAutomatic = false;
    if (!approval || approval.signature !== signature ||
      !this.samePage(approval.generation, approval.sessionId, approval.pageTitle, approval.pageUrl)) {
      throw new Error('Browser binding changed');
    }
    return approval;
  }

  private async open(target: string): Promise<string> {
    const automatic = this.approvedAutomatic;
    const approval = this.take(signatureOf('open', target));
    // A page-end event is only a prerequisite for native confirmation, not a
    // completion or stability guarantee. Arm before loadUrl to catch sync events.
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
    this.control.scroll(approval.generation, direction);
    return 'Scroll call submitted; actual movement and page stability are not confirmed.';
  }

  private async click(ref: string): Promise<string> {
    const approval = this.take(signatureOf('click', '', '', ref));
    // Checks bracket the asynchronous ArkWeb execution. A click may navigate or
    // mutate the page; the returned status only attests that it was dispatched.
    if (!this.samePage(approval.generation, approval.sessionId, approval.pageTitle, approval.pageUrl)) {
      throw new Error('Browser binding changed');
    }
    const raw = await this.control.click(approval.generation, ref);
    const status = decodeActionStatus(raw);
    if (status !== 'clicked') { return describeFailure('Click', status); }
    return 'Click dispatched; page reaction, navigation and stability are not confirmed.';
  }

  private async hover(ref: string): Promise<string> {
    const approval = this.take(signatureOf('hover', '', '', ref));
    if (!this.samePage(approval.generation, approval.sessionId, approval.pageTitle, approval.pageUrl)) {
      throw new Error('Browser binding changed');
    }
    const raw = await this.control.hover(approval.generation, ref);
    const status = decodeActionStatus(raw);
    if (status !== 'hovered') { return describeFailure('Hover', status); }
    // Hover only dispatches synthetic pointer events; it does not move the real
    // cursor, so no menu or popover is guaranteed to have opened.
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
    // ArkWeb may hand back the script's JSON string as a JSON-encoded string
    // (leading quote + escapes). observe() already normalizes this; text must
    // too, otherwise it reaches the tool double-encoded and the truncation flag
    // check in the plugin can never match.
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
    // A filled/typed result only means the field held the requested value at
    // read-back; the page may still rewrite it later or navigate away.
    if (status === 'filled') { return 'Field filled; value matched at read-back. Later page rewrites are not excluded.'; }
    if (status === 'typed') { return 'Text appended; value matched at read-back. Later page rewrites are not excluded.'; }
    if (status === 'truncated') { return 'Text was truncated by the field (for example maxlength); value length is not reported.'; }
    if (status === 'rewritten') { return 'The page rewrote the value after entry; field content is not reported.'; }
    return describeFailure('Input', status);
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

  private async navigate(action: string): Promise<string> {
    const automatic = this.approvedAutomatic;
    const approval = this.take(signatureOf('navigate', '', '', '', '', '', action));
    if (!this.samePage(approval.generation, approval.sessionId, approval.pageTitle, approval.pageUrl)) {
      throw new Error('Browser binding changed');
    }
    // History navigation replaces the document just like an open, so it needs
    // the same rebind arming. Without it the bridge could never be rebound again
    // and the native confirmation button had nothing to confirm.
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
      // 跨 realm 时 instanceof Error 可能为 false，按 message 取原因更稳。
      let reason = 'unknown';
      if (error !== null && typeof error === 'object') {
        const message = (error as Error).message;
        if (typeof message === 'string') { reason = message; }
      }
      // 没有可后退/前进的历史是正常页面状态，不应被当成传输失败而拆掉中继。
      if (reason === 'Navigation unavailable') {
        return 'Navigation not submitted: no history entry is available in that direction.';
      }
      // ArkTS 只允许抛 Error（arkts-limited-throw），保留原始消息便于定位。
      throw new Error('Navigation submission failed: ' + reason);
    }
    this.armAutoConfirmIfNeeded();
    return 'Navigation submitted; the new document is not loaded or confirmed. Take a fresh snapshot before acting.';
  }

  private async observe(): Promise<string> {
    const approval = this.take(signatureOf('observe'));
    // Checks bracket the asynchronous ArkWeb execution. URL/title checks cannot
    // detect all SPA changes, including changes that revert before completion.
    if (!this.samePage(approval.generation, approval.sessionId, approval.pageTitle, approval.pageUrl)) {
      throw new Error('Browser binding changed');
    }
    const raw = await this.control.snapshot(approval.generation);
    if (!this.samePage(approval.generation, approval.sessionId, approval.pageTitle, approval.pageUrl)) {
      throw new Error('Browser binding changed');
    }
    // ArkWeb may return the script's JSON string as a JSON-encoded string.
    // Treat all page results as hostile: limit before parsing and reconstruct a
    // narrowly typed response rather than forwarding arbitrary page properties.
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
        ['a', 'button', 'input', 'textarea', 'select'].includes(item.tag) &&
        (item.label === undefined || (typeof item.label === 'string' && item.label.length <= 300)) &&
        (item.caption === undefined || (typeof item.caption === 'string' && item.caption.length <= 80)) &&
        (item.ref === undefined || (typeof item.ref === 'string' && isValidRef(item.ref)))) {
        const safe: SnapshotItem = { type: 'element', tag: item.tag };
        if (item.label !== undefined) { safe.label = item.label; }
        if (item.ref !== undefined) { safe.ref = item.ref; }
        if (item.caption !== undefined) { safe.caption = item.caption; }
        items.push(safe);
      } else { throw new Error('Invalid snapshot'); }
    }
    const title = approval.pageTitle.slice(0, 300);
    const pageUrl = approval.pageUrl.slice(0, 300);
    const pageTruncated = data.truncated === true;
    let output = JSON.stringify(pageTruncated
      ? { untrusted: true, title: title, url: pageUrl, items: items, truncated: true }
      : { untrusted: true, title: title, url: pageUrl, items: items });
    // Bound output without failing an otherwise valid, text-heavy page. Remove
    // complete items only; never emit malformed JSON or conceal truncation.
    if (output.length > 16000) {
      while (items.length > 0) {
        items.pop();
        output = JSON.stringify({ untrusted: true, title: title, url: pageUrl, items: items, truncated: true });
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

// Text never travels as source code: it is base64 and only decoded inside the
// fixed page program. This also bounds the relay frame size.
export function isValidEncodedText(text: string): boolean {
  return typeof text === 'string' && /^[A-Za-z0-9+/]*={0,2}$/.test(text) && text.length <= 2048;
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
// fixed description so the relay stays open. Throwing here made the relay treat
// the callback as failed, close itself, and surface UNKNOWN to the agent.
export function describeFailure(action: string, status: string): string {
  const what = action === 'Input' ? 'Text' : action;
  switch (status) {
    case 'stale': return what + ' not applied: the element reference is stale; take a fresh snapshot.';
    case 'disabled': return what + ' not applied: the element is disabled.';
    case 'hidden': return what + ' not applied: the element is not visible.';
    case 'offscreen': return what + ' not applied: the element is outside the viewport.';
    case 'covered': return what + ' not applied: another element covers it.';
    case 'readonly': return what + ' not applied: the field is read-only.';
    case 'not_editable': return what + ' not applied: the element is not a text input or textarea.';
    case 'too_long': return what + ' not applied: the text is longer than the field accepts.';
    case 'not_select': return what + ' not applied: the element is not a select.';
    case 'option_not_found': return what + ' not applied: no option matches the requested value or label.';
    case 'ambiguous': return what + ' not applied: multiple options match; use the exact value.';
    case 'no_focus': return what + ' not applied: no element has focus.';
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
