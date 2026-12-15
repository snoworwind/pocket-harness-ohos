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
export const OPERATION_IMPACT = Object.freeze({
  observe: 'read',
  text: 'read',
  scroll: 'read',
  fill: 'mutate',
  type: 'mutate',
  select: 'mutate',
  // Enter on a form control may submit it; treat keys as externally visible.
  press: 'external',
  hover: 'external',
  click: 'external',
  navigate: 'external',
  open: 'external',
});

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

export function classifyHost(hostname) {
  if (typeof hostname !== 'string') return 'invalid';
  let host = hostname.toLowerCase().trim();
  if (host.startsWith('[') && host.endsWith(']')) host = host.slice(1, -1);
  host = host.replace(/\.+$/, '');
  if (!host) return 'invalid';
  if (host === 'localhost' || host.endsWith('.localhost')) return 'loopback';
  if (host.endsWith('.local') || host.endsWith('.internal')) return 'intranet';
  if (host.includes(':')) {
    if (host === '::1' || host === '::' || /^0*:0*:0*:0*:0*:0*:0*:[01]$/.test(host)) return 'loopback';
    if (/^fe[89ab]/i.test(host)) return 'loopback';
    if (/^f[cd]/i.test(host)) return 'intranet';
    if (/^ff/i.test(host)) return 'invalid';
    const v4m = /^::ffff:(\d{1,3}\.\d{1,3}\.\d{1,3}\.\d{1,3})$/i.exec(host);
    if (v4m) return classifyHost(v4m[1]);
    const v4h = /^::ffff:([0-9a-f]{1,4}):([0-9a-f]{1,4})$/i.exec(host);
    if (v4h) {
      const hi = parseInt(v4h[1], 16), lo = parseInt(v4h[2], 16);
      return classifyHost(`${(hi >> 8) & 0xff}.${hi & 0xff}.${(lo >> 8) & 0xff}.${lo & 0xff}`);
    }
    return 'public';
  }
  if (/^(?:0x[0-9a-f]+|0[0-7]+|\d+)$/i.test(host)) return 'invalid';
  const parts = host.split('.');
  if (parts.length === 4 && parts.every(p => /^(?:0x[0-9a-f]+|0[0-7]+|\d+)$/i.test(p))) {
    const o = parts.map(p => /^0x/i.test(p) ? parseInt(p, 16) : (p.length > 1 && p.startsWith('0') ? parseInt(p, 8) : parseInt(p, 10)));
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
  if (operation === 'fill' || operation === 'type' || operation === 'select') {
    // Text arrives pre-encoded by the caller; a missing blob means the caller
    // skipped validation, which must fail closed.
    if (typeof request.text !== 'string' || !request.text) return 'missing encoded text';
    return null;
  }
  if (operation === 'press') {
    if (typeof request.key !== 'string' || !request.key) return 'missing key';
    return null;
  }
  if (operation === 'click' || operation === 'hover') {
    // The bound must match observe.js (MAX_ITEMS = 80). Checking only the shape
    // would let e80..e999 through whenever a caller skips index.js validation.
    const match = typeof request.ref === 'string' ? /^e(\d{1,3})$/.exec(request.ref) : null;
    if (!match || Number(match[1]) >= 80) return 'invalid element reference';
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
  if (operation === 'observe') return null;
  return `unsupported operation ${operation}`;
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
  const impact = OPERATION_IMPACT[operation];
  if (!impact) return { decision: BrowserDecision.Forbid, reason: `unsupported operation ${operation}` };

  const danger = detectDanger(operation, request);
  if (danger) {
    // Invariant 1: danger is never silently allowed. Only a preset that the
    // user explicitly marked as full access may even ask; everything else is
    // rejected outright with a concrete reason.
    if (preset === 'danger-full-access') {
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
