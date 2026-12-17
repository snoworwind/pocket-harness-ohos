// Policy layer modelled on OpenAI Codex.
//
// codex-rs/core/src/safety.rs defines a three-state check:
//     enum SafetyCheck { AutoApprove, AskUser, Reject { reason } }
// codex-rs/core/src/exec_policy.rs derives a Decision from a command and the
// active approval policy:
//     enum Decision { Allow, Prompt, Forbidden }
//
// Two invariants are borrowed directly:
//   1. A dangerous operation is never silently allowed. Under the strictest
//      policy it is Forbidden; under looser policies it is still Prompted.
//      "dangerous + AskForApproval::Never => Forbidden" (exec_policy.rs).
//      Hard-forbidden classes (non-http/https schemes, credentialed URLs, and
//      unknown operations) are Forbidden under every preset including
//      danger-full-access.
//   2. A rejection carries a concrete reason, so the caller learns *why*
//      rather than a generic "denied" (e.g. PATCH_REJECTED_READ_ONLY_REASON).
//
// This module is a pure classifier. It never touches the network, the page or
// the native bridge; the caller decides what to do with the decision.

import { readFileSync } from 'node:fs';
import path from 'node:path';

export const BrowserDecision = Object.freeze({
  Allow: 'allow',
  Prompt: 'prompt',
  Forbid: 'forbid',
});

// How much a page operation can affect the outside world. `read` cannot change
// page state; `mutate` changes local form state; `external` can submit a form,
// navigate, or otherwise leave the current page (mirrors Codex's split between
// harmless and dangerous commands).
export const OPERATION_IMPACT = Object.freeze(Object.assign(Object.create(null), {
  observe: 'read',
  text: 'read',
  scroll: 'read',
  scroll_element: 'read',
  wait: 'read',
  screenshot: 'read',
  downloads: 'read',
  fill: 'mutate',
  type: 'mutate',
  select: 'mutate',
  set_value: 'mutate',
  check: 'mutate',
  // Enter on a form control may submit it; treat keys and pointer actions as externally visible.
  press: 'external',
  hover: 'external',
  click: 'external',
  click_at: 'external',
  upload: 'external',
  dblclick: 'external',
  drag: 'external',
  navigate: 'external',
  open: 'external',
}));

const SENSITIVE_UPLOAD_DIRS = new Set([
  '.ssh', '.gnupg', '.aws', 'harness-home', 'browser-managed', 'logs',
]);
const SENSITIVE_UPLOAD_FILES = new Set([
  'state.json', 'harmony-native.json', 'ready.json', '.git-credentials', '.netrc', '.npmrc',
]);

export function isSensitiveUploadPath(p) {
  if (typeof p !== 'string') return true;
  const segs = p.replace(/\/+/g, '/').toLowerCase().split('/').filter(Boolean);
  if (segs.length === 0) return false;
  if (segs[0] === 'proc') return true;
  for (const seg of segs) {
    if (SENSITIVE_UPLOAD_DIRS.has(seg)) return true;
  }
  return SENSITIVE_UPLOAD_FILES.has(segs[segs.length - 1]);
}

export function readBrowserNetworkPolicy() {
  try {
    const home = process.env.DSH_HOME;
    if (!home || !path.isAbsolute(home)) return { allowIntranet: false, allowAllPrivate: false };
    const parsed = JSON.parse(readFileSync(path.join(home, 'harmony-native.json'), 'utf8'));
    if (!parsed || typeof parsed !== 'object' || Array.isArray(parsed)) {
      return { allowIntranet: false, allowAllPrivate: false };
    }
    return {
      allowIntranet: parsed.browserAllowIntranet === true,
      allowAllPrivate: parsed.browserAllowAllPrivate === true,
    };
  } catch {
    return { allowIntranet: false, allowAllPrivate: false };
  }
}

function parseIPv6(host) {
  if (host.includes('%')) return null;
  const halves = host.split('::');
  if (halves.length > 2) return null;
  const parsePart = (part, allowV4) => {
    if (part === '') return [];
    const segs = part.split(':');
    const out = [];
    for (let i = 0; i < segs.length; i++) {
      const seg = segs[i];
      if (allowV4 && i === segs.length - 1 && seg.includes('.')) {
        if (!/^\d{1,3}\.\d{1,3}\.\d{1,3}\.\d{1,3}$/.test(seg)) return null;
        const octs = seg.split('.').map(n => parseInt(n, 10));
        if (octs.some(n => !Number.isFinite(n) || n < 0 || n > 255)) return null;
        out.push((octs[0] << 8) | octs[1], (octs[2] << 8) | octs[3]);
      } else {
        if (!/^[0-9a-f]{1,4}$/i.test(seg)) return null;
        out.push(parseInt(seg, 16));
      }
    }
    return out;
  };
  if (halves.length === 1) {
    const groups = parsePart(halves[0], true);
    return groups && groups.length === 8 ? groups : null;
  }
  const left = parsePart(halves[0], false);
  const right = parsePart(halves[1], true);
  if (!left || !right) return null;
  const missing = 8 - (left.length + right.length);
  if (missing < 1) return null;
  const groups = left.slice();
  for (let i = 0; i < missing; i++) groups.push(0);
  for (let i = 0; i < right.length; i++) groups.push(right[i]);
  return groups;
}

export function classifyHost(hostname) {
  if (typeof hostname !== 'string') return 'invalid';
  let host = hostname.toLowerCase().trim();
  if (host.startsWith('[') && host.endsWith(']')) host = host.slice(1, -1);
  host = host.replace(/\.+$/, '');
  if (!host) return 'invalid';
  if (host === 'localhost' || host.endsWith('.localhost')) return 'loopback';
  if (host.endsWith('.local') || host.endsWith('.internal')) return 'intranet';
  if (host.includes(':')) {
    const g = parseIPv6(host);
    if (!g) return 'invalid';
    const allZero = (from, to) => {
      for (let i = from; i < to; i++) if (g[i] !== 0) return false;
      return true;
    };
    // ::/128 and ::1/128
    if (allZero(0, 7) && (g[7] === 0 || g[7] === 1)) return 'loopback';
    // ::/96 (deprecated IPv4-compatible IPv6, e.g. ::127.0.0.1, ::7f00:1)
    if (allZero(0, 6)) return 'invalid';
    // ::ffff:0:0/96 (IPv4-mapped IPv6)
    if (allZero(0, 5) && g[5] === 0xffff) {
      const hi = g[6], lo = g[7];
      const mapped = classifyHost(`${(hi >> 8) & 0xff}.${hi & 0xff}.${(lo >> 8) & 0xff}.${lo & 0xff}`);
      return mapped === 'public' ? 'invalid' : mapped;
    }
    // ::ffff:0:0:0/96 (IPv4-translated IPv6)
    if ((allZero(0, 4) && g[4] === 0xffff && g[5] === 0) || (allZero(0, 3) && g[3] === 0xffff && g[4] === 0 && g[5] === 0)) return 'invalid';
    // 64:ff9b::/96 (NAT64 well-known prefix)
    if (g[0] === 0x0064 && g[1] === 0xff9b && allZero(2, 6)) return 'invalid';
    // 64:ff9b:1::/48 (RFC 8215 local-use NAT64)
    if (g[0] === 0x0064 && g[1] === 0xff9b && g[2] === 0x0001) return 'invalid';
    // 2001:0::/32 (Teredo)
    if (g[0] === 0x2001 && g[1] === 0x0000) return 'invalid';
    // 2002::/16 (6to4)
    if (g[0] === 0x2002) return 'invalid';
    // 100::/64 (discard-only)
    if (g[0] === 0x0100 && allZero(1, 4)) return 'invalid';
    // fc00::/7 (unique local)
    if ((g[0] & 0xfe00) === 0xfc00) return 'intranet';
    // fe80::/10 (link-local)
    if ((g[0] & 0xffc0) === 0xfe80) return 'loopback';
    // fec0::/10 (deprecated site-local)
    if ((g[0] & 0xffc0) === 0xfec0) return 'invalid';
    // ff00::/8 (multicast)
    if ((g[0] & 0xff00) === 0xff00) return 'invalid';
    return 'public';
  }
  if (/^(?:0x[0-9a-f]+|0[0-7]+|\d+)$/i.test(host)) return 'invalid';
  const parts = host.split('.');
  const isNumericPart = p => /^(?:0x[0-9a-f]+|0[0-7]+|\d+)$/i.test(p);
  if (parts.length >= 2 && parts.length <= 3 && parts.every(isNumericPart)) return 'invalid';
  if (parts.length === 4 && parts.every(isNumericPart)) {
    const o = parts.map(p => /^0x/i.test(p) ? parseInt(p, 16) : (p.length > 1 && p.startsWith('0') ? (/^0[0-7]+$/.test(p) ? parseInt(p, 8) : NaN) : parseInt(p, 10)));
    if (o.some(n => !Number.isFinite(n) || n < 0 || n > 255)) return 'invalid';
    if (o[0] === 0 || o[0] === 127 || (o[0] === 169 && o[1] === 254)) return 'loopback';
    if (o[0] === 10 || (o[0] === 100 && o[1] >= 64 && o[1] <= 127) ||
      (o[0] === 172 && o[1] >= 16 && o[1] <= 31) || (o[0] === 192 && o[1] === 168)) return 'intranet';
    if (o[0] >= 224) return 'invalid';
  }
  return 'public';
}

export function isBlockedHost(hostname, opts = readBrowserNetworkPolicy()) {
  const kind = classifyHost(hostname);
  if (kind === 'public') return false;
  if (kind === 'intranet') return !(opts?.allowIntranet === true || opts?.allowAllPrivate === true);
  if (kind === 'loopback') return opts?.allowAllPrivate !== true;
  return true;
}

function validRefShape(ref) {
  const match = typeof ref === 'string' ? /^e(\d{1,3})$/.exec(ref) : null;
  return !!match && Number(match[1]) < 80;
}

function isHardForbidden(operation, request) {
  if (operation === 'upload' && request && typeof request === 'object') {
    return Array.isArray(request.paths) && request.paths.some(p => isSensitiveUploadPath(p));
  }
  if (operation === 'open' && request && typeof request === 'object') {
    let url;
    try { url = new URL(request.url); } catch { return false; }
    if (!['http:', 'https:'].includes(url.protocol)) return true;
    if (url.username || url.password) return true;
  }
  return false;
}

// Return a human-readable reason when the request is dangerous, else null.
// This is the equivalent of Codex's dangerous_command_match: it runs before the
// approval policy is consulted, so a dangerous request can never be Allow.
export function detectDanger(operation, request) {
  if (!request || typeof request !== 'object') return 'malformed request';
  if (operation === 'open') {
    let url;
    try { url = new URL(request.url); } catch { return 'invalid URL'; }
    if (!['http:', 'https:'].includes(url.protocol)) return `scheme ${url.protocol} is not allowed (only http/https)`;
    if (url.username || url.password) return 'URLs carrying credentials are not allowed';
    if (isBlockedHost(url.hostname)) return 'private or loopback address is not allowed';
    return null;
  }
  if (operation === 'fill') {
    // Text arrives pre-encoded by the caller; empty string is allowed to clear a field.
    if (!validRefShape(request.ref)) return 'invalid element reference';
    if (typeof request.text !== 'string') return 'missing encoded text';
    return null;
  }
  if (operation === 'type' || operation === 'select' || operation === 'set_value') {
    // Text arrives pre-encoded by the caller; a missing blob means the caller
    // skipped validation, which must fail closed.
    if (!validRefShape(request.ref)) return 'invalid element reference';
    if (typeof request.text !== 'string' || !request.text) return 'missing encoded text';
    return null;
  }
  if (operation === 'click_at') {
    if (!Number.isInteger(request.x) || request.x < 0 || request.x > 10000) return 'invalid x coordinate';
    if (!Number.isInteger(request.y) || request.y < 0 || request.y > 10000) return 'invalid y coordinate';
    return null;
  }
  if (operation === 'upload') {
    if (!validRefShape(request.ref)) return 'invalid element reference';
    if (!Array.isArray(request.paths) || request.paths.length < 1 || request.paths.length > 5) return 'invalid upload paths';
    for (const item of request.paths) {
      if (typeof item !== 'string' || !item.startsWith('/') || item.length > 512 || /[\u0000-\u001f\u007f]/.test(item) || item.split('/').includes('..') || isSensitiveUploadPath(item)) {
        return 'invalid upload file path';
      }
    }
    return null;
  }
  if (operation === 'screenshot' || operation === 'downloads') return null;
  if (operation === 'check') {
    if (!validRefShape(request.ref)) return 'invalid element reference';
    if (typeof request.checked !== 'boolean') return 'invalid checked state';
    return null;
  }
  if (operation === 'press') {
    if (typeof request.key !== 'string' || !request.key) return 'missing key';
    return null;
  }
  if (operation === 'click' || operation === 'dblclick' || operation === 'hover') {
    if (!validRefShape(request.ref)) return 'invalid element reference';
    return null;
  }
  if (operation === 'drag') {
    if (!validRefShape(request.fromRef) || !validRefShape(request.toRef)) return 'invalid drag element reference';
    return null;
  }
  if (operation === 'scroll_element') {
    if (!validRefShape(request.ref)) return 'invalid element reference';
    if (!['up', 'down'].includes(request.direction)) return 'invalid scroll direction';
    return null;
  }
  if (operation === 'wait') {
    if (!['dom_idle', 'text', 'url'].includes(request.mode)) return 'invalid wait mode';
    if (!Number.isSafeInteger(request.timeoutMs) || request.timeoutMs < 200 || request.timeoutMs > 15000) return 'invalid wait timeout';
    if (request.mode !== 'dom_idle' && (typeof request.text !== 'string' || !request.text)) return 'missing encoded wait target';
    return null;
  }
  if (operation === 'navigate') {
    if (!['back', 'forward', 'refresh'].includes(request.action)) return 'invalid navigation action';
    return null;
  }
  if (operation === 'scroll') {
    if (!['up', 'down'].includes(request.direction)) return 'invalid scroll direction';
    return null;
  }
  if (operation === 'text') {
    if (!Number.isSafeInteger(request.offset) || request.offset < 0) return 'invalid text offset';
    if (!Number.isSafeInteger(request.limit) || request.limit < 1) return 'invalid text limit';
    return null;
  }
  if (operation === 'observe') {
    if (request.viewportOnly !== undefined && typeof request.viewportOnly !== 'boolean') return 'invalid viewportOnly flag';
    if (request.scopeRef !== undefined && !validRefShape(request.scopeRef)) return 'invalid scopeRef';
    return null;
  }
  return `unsupported operation ${String(operation)}`;
}

/**
 * Classify a validated request into Allow / Prompt / Forbid.
 *
 * @param {string} operation
 * @param {object} request  already-normalised request (URL canonicalised, text
 *                          encoded, refs validated)
 * @param {{ preset?: string }} options  the caller's live permission preset
 * @returns {{ decision: string, reason: string }}
 */
export function classifyOperation(operation, request, { preset = '' } = {}) {
  if (typeof operation !== 'string' || !Object.hasOwn(OPERATION_IMPACT, operation)) {
    return { decision: BrowserDecision.Forbid, reason: `unsupported operation ${String(operation)}` };
  }
  const impact = OPERATION_IMPACT[operation];

  const danger = detectDanger(operation, request);
  if (danger) {
    // Hard-forbidden classes (non-http/https schemes, credentialed URLs) are
    // rejected under every preset, including danger-full-access.
    if (preset === 'danger-full-access' && !isHardForbidden(operation, request)) {
      return { decision: BrowserDecision.Prompt, reason: `dangerous request requires confirmation: ${danger}` };
    }
    return { decision: BrowserDecision.Forbid, reason: `dangerous request rejected: ${danger}` };
  }

  if (impact === 'read') {
    // Reading cannot change page or outside state. In the isolated instance it
    // is safe to allow without a prompt (Codex allows non-dangerous commands
    // inside a restricted sandbox without asking).
    return { decision: BrowserDecision.Allow, reason: 'read-only operation in isolated instance' };
  }

  // mutate/external operations stay Prompt under every preset except full
  // access, where the user has explicitly opted out of confirmations.
  if (preset === 'auto' || preset === 'danger-full-access') {
    return { decision: BrowserDecision.Allow, reason: `${impact} operation allowed by ${preset} preset` };
  }
  return { decision: BrowserDecision.Prompt, reason: `${impact} operation requires confirmation` };
}
