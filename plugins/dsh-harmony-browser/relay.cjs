'use strict';
/*
Private process bridge, protocol v1 (JSON objects, UTF-8, one LF-terminated
frame; no CR). Run `node --jitless relay.cjs` under ArkTS NativeProcess.
No integration or authorization policy is supplied here.

ArkTS reads stdout: first {type:"ready",version:1,host:"127.0.0.1",port,
credential} (credential is 32 random bytes encoded as 64 lowercase hex).
Deliver that credential and port privately to the trusted Node client, never
in a URL, command line, logs, or a web page. Subsequent stdout frames are
{type:"request",id,sessionId,operation:"open",url} or {type:"request",id,
sessionId,operation:"observe"} or {type:"request",id,sessionId,operation:"scroll",direction:"up"|"down"}. ArkTS must authorize each request before executing it,
and reply on stdin with exactly one {type:"result",id,ok:true,value:string}
or {type:"result",id,ok:false,error:string}. A result is an ACK that the
native command submission has finished. For scroll this does not attest actual
scrolling or network quiet. Do not acknowledge merely scheduling work. stdin EOF, malformed/unexpected/late results or stdout
failure terminate the relay. ArkTS must stop work and reap the process on exit.

Node client connects TCP to the given loopback port and immediately sends
{type:"hello",version:1,credential}; receives {type:"ready",version:1}.
Then sends {type:"request",id,sessionId,operation:"open",url} or {type:"request",id,
sessionId,operation:"observe"} or {type:"request",id,sessionId,operation:"scroll",direction:"up"|"down"}; receives the same result frame as ArkTS sent. IDs are
1-64 ASCII letters/digits/underscore/hyphen, unique for the process lifetime.
No pipelining: a request while one is outstanding gets {type:"error",code:
"busy",id}; it is not dispatched, but its ID is consumed. To cancel an active
request send {type:"cancel",id}; relay exits and closes every connection.
Disconnect or timeout while work is outstanding also permanently closes the
relay: execution is UNKNOWN, not cancelled or failed. An EOF without a result
likewise means UNKNOWN; never automatically retry. An error result is definitive
only because ArkTS promises completion before replying. A successful TCP write
is not proof the peer received the result. After receiving and parsing the actual
result, the client must send {type:"receipt",id}; until then the request stays
active. Once accepted, the relay sends {type:"received",id} and releases it.
Invalid receipt, disconnect, or the 30s deadline closes the relay.
A receipt confirms only client protocol processing, not delivery to a human.
sessionId is 1-128 ASCII letters/digits/underscore/hyphen, an unauthenticated
display label, never an authorization identity. stdout backpressure is fatal.
Process restart alone does not prove
native work stopped: the host must ensure that before starting a replacement.

Limits: request/hello frames 8192 bytes, stdin result frames 131072 bytes,
result value/error UTF-8 <=65536 bytes, URL UTF-8 <=4096 bytes. 10000 unique
IDs per process. Authentication deadline 3s, operation deadline 30s, max 16
connections. Unknown properties/types, malformed JSON/UTF-8, oversized frames,
HTTP and WebSocket handshakes are rejected by closing the socket. The credential
prevents blind local connections, NOT isolation from code running under the same
UID, debuggers, compromised host/client, or a process able to read the secret.
*/
const net = require('node:net');
const crypto = require('node:crypto');
const { TextDecoder } = require('node:util');
const fs = require('node:fs');
const path = require('node:path');

// Publication is deliberately opt-in. Same-UID processes are the trust boundary.
const publishReady = process.argv.slice(2).includes('--publish-ready');
let publication = null, expiryTimer = null, publicationTimer = null;
function sameFile(a, b) { return a.dev === b.dev && a.ino === b.ino; }
function removeOwned(file, stat) {
  try {
    const current = fs.lstatSync(file);
    if (!sameFile(current, stat)) throw Error('publication conflict');
    fs.unlinkSync(file);
  } catch (e) { if (e.code !== 'ENOENT') throw e; }
}
function cleanupPublication() {
  if (!publication) return;
  const p = publication; publication = null;
  let failed = false;
  for (const entry of [p.temp, p.target]) {
    if (entry) try { removeOwned(entry.file, entry.stat); } catch { failed = true; }
  }
  if (failed) throw Error('publication cleanup failed');
}
function publish(port) {
  const home = process.env.DSH_HOME;
  const c = fs.constants;
  if (!home || !path.isAbsolute(home) || path.resolve(home) === '/' ||
      typeof process.getuid !== 'function' || !c.O_NOFOLLOW || !c.O_EXCL || !c.O_NONBLOCK) throw Error('publication unavailable');
  const uid = process.getuid();
  const dir = path.join(path.dirname(path.resolve(home)), 'browser-managed');
  try { fs.mkdirSync(dir, {mode: 0o700}); } catch (e) { if (e.code !== 'EEXIST') throw e; }
  const ds = fs.lstatSync(dir);
  if (!ds.isDirectory() || ds.uid !== uid || (ds.mode & 0o077)) throw Error('unsafe publication directory');
  const target = path.join(dir, 'ready.json');
  const temp = path.join(dir, '.ready-' + crypto.randomBytes(16).toString('hex'));
  const flags = c.O_WRONLY | c.O_CREAT | c.O_EXCL | c.O_NOFOLLOW;
  publication = {};
  let fd;
  try {
    // Reserve the destination exclusively; even a stale empty reservation blocks restart.
    fd = fs.openSync(target, flags, 0o600);
    const reserved = fs.fstatSync(fd);
    publication.target = {file: target, stat: reserved};
    if (!reserved.isFile() || reserved.uid !== uid || (reserved.mode & 0o177) || reserved.nlink !== 1) throw Error('unsafe reservation');
    fs.closeSync(fd); fd = undefined;
    fd = fs.openSync(temp, flags, 0o600);
    const created = fs.fstatSync(fd);
    publication.temp = {file: temp, stat: created};
    if (!created.isFile() || created.uid !== uid || (created.mode & 0o177) || created.nlink !== 1) throw Error('unsafe temporary file');
    const expiresAt = Date.now() + 300000;
    const data = Buffer.from(JSON.stringify({version:1,host:'127.0.0.1',port,credential:token,expiresAt}));
    let offset = 0;
    while (offset < data.length) { const n = fs.writeSync(fd, data, offset, data.length - offset); if (!n) throw Error('short write'); offset += n; }
    fs.fsyncSync(fd);
    const finished = fs.fstatSync(fd);
    if (!finished.isFile() || finished.uid !== uid || (finished.mode & 0o177) || finished.nlink !== 1 || finished.size !== data.length) throw Error('unsafe temporary file');
    fs.closeSync(fd); fd = undefined;
    if (!sameFile(fs.lstatSync(target), reserved) || !sameFile(fs.lstatSync(temp), created) || !sameFile(fs.lstatSync(dir), ds)) throw Error('publication conflict');
    fs.renameSync(temp, target);
    publication.temp = null;
    publication.target = {file: target, stat: created};
    const published = fs.lstatSync(target);
    if (!sameFile(published, created)) throw Error('publication conflict');
    expiryTimer = setTimeout(() => stop('credentials expired'), Math.max(0, expiresAt - Date.now()));
    publicationTimer = setInterval(() => {
      try {
        // The provider checks wall time; a suspended device can resume before the duration timer fires.
        const remaining = expiresAt - Date.now();
        if (remaining <= 0 || remaining > 300000) return stop('credentials expired');
        const d = fs.lstatSync(dir), f = fs.lstatSync(target);
        if (!sameFile(d, ds) || !d.isDirectory() || d.uid !== uid || (d.mode & 0o077) ||
            !sameFile(f, created) || !f.isFile() || f.uid !== uid || (f.mode & 0o177) || f.nlink !== 1 ||
            f.size !== published.size || f.mtimeMs !== published.mtimeMs || f.ctimeMs !== published.ctimeMs) throw Error();
      } catch { stop('credential publication conflict'); }
    }, 1000);
  } finally { if (fd !== undefined) fs.closeSync(fd); }
}
process.on('exit', () => { try { cleanupPublication(); } catch { process.exitCode = 1; } });
for (const signal of ['SIGINT', 'SIGTERM']) process.on(signal, () => stop('terminated'));

const token = crypto.randomBytes(32).toString('hex');
const sockets = new Set();
const unauthenticatedSockets = new Set();
const ids = new Set();
let active = null, stopped = false;
const exact = (o, keys) => o && typeof o === 'object' && !Array.isArray(o) && Object.keys(o).length === keys.length && keys.every(k => Object.prototype.hasOwnProperty.call(o, k));
const validId = id => typeof id === 'string' && /^[A-Za-z0-9_-]{1,64}$/.test(id);
const size = s => Buffer.byteLength(s, 'utf8');
function readBrowserNetworkPolicy() {
  try {
    const home = process.env.DSH_HOME;
    if (!home || !path.isAbsolute(home)) return { allowIntranet: false, allowAllPrivate: false };
    const parsed = JSON.parse(fs.readFileSync(path.join(home, 'harmony-native.json'), 'utf8'));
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
const SENSITIVE_UPLOAD_DIRS = new Set([
  '.ssh', '.gnupg', '.aws', 'harness-home', 'browser-managed', 'logs',
]);
const SENSITIVE_UPLOAD_FILES = new Set([
  'state.json', 'harmony-native.json', 'ready.json', '.git-credentials', '.netrc', '.npmrc',
]);
function isSensitiveUploadPath(p) {
  if (typeof p !== 'string') return true;
  const segs = p.replace(/\/+/g, '/').toLowerCase().split('/').filter(Boolean);
  if (segs.length === 0) return false;
  if (segs[0] === 'proc') return true;
  for (const seg of segs) {
    if (SENSITIVE_UPLOAD_DIRS.has(seg)) return true;
  }
  return SENSITIVE_UPLOAD_FILES.has(segs[segs.length - 1]);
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
function classifyHost(hostname) {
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
    if (allZero(0, 7) && (g[7] === 0 || g[7] === 1)) return 'loopback';
    if (allZero(0, 6)) return 'invalid';
    if (allZero(0, 5) && g[5] === 0xffff) {
      const hi = g[6], lo = g[7];
      const mapped = classifyHost(`${(hi >> 8) & 0xff}.${hi & 0xff}.${(lo >> 8) & 0xff}.${lo & 0xff}`);
      return mapped === 'public' ? 'invalid' : mapped;
    }
    if ((allZero(0, 4) && g[4] === 0xffff && g[5] === 0) || (allZero(0, 3) && g[3] === 0xffff && g[4] === 0 && g[5] === 0)) return 'invalid';
    if (g[0] === 0x0064 && g[1] === 0xff9b && allZero(2, 6)) return 'invalid';
    if (g[0] === 0x0064 && g[1] === 0xff9b && g[2] === 0x0001) return 'invalid';
    if (g[0] === 0x2001 && g[1] === 0x0000) return 'invalid';
    if (g[0] === 0x2002) return 'invalid';
    if (g[0] === 0x0100 && allZero(1, 4)) return 'invalid';
    if ((g[0] & 0xfe00) === 0xfc00) return 'intranet';
    if ((g[0] & 0xffc0) === 0xfe80) return 'loopback';
    if ((g[0] & 0xffc0) === 0xfec0) return 'invalid';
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
function isBlockedUrl(u) {
  const kind = classifyHost(u.hostname);
  if (kind === 'public') return false;
  if (kind === 'invalid') return true;
  const policy = readBrowserNetworkPolicy();
  if (kind === 'intranet') return !(policy.allowIntranet || policy.allowAllPrivate);
  if (kind === 'loopback') {
    if (!policy.allowAllPrivate) return true;
    // Never allow reaching the relay's own loopback port even when all-private is enabled.
    const ownPort = server?.address?.()?.port;
    const reqPort = u.port ? Number(u.port) : (u.protocol === 'https:' ? 443 : 80);
    if (ownPort && reqPort === ownPort) return true;
    return false;
  }
  return true;
}
function stop(reason) {
  if (stopped) return;
  stopped = true;
  if (active) clearTimeout(active.timer);
  if (expiryTimer) clearTimeout(expiryTimer);
  if (publicationTimer) clearInterval(publicationTimer);
  try { cleanupPublication(); } catch { try { process.stderr.write('relay: publication cleanup failed\n'); } catch {} }
  if (reason) { try { process.stderr.write('relay: ' + reason + '\n'); } catch {} }
  for (const s of sockets) s.destroy();
  server.close();
  process.stdin.pause();
  // Do not wait for blocked stdout or a hostile peer.
  process.exitCode = 1;
  setTimeout(() => process.exit(1), 25).unref();
}
function output(obj) {
  if (stopped || !process.stdout.writable) { stop('stdout unavailable; execution unknown'); return false; }
  try { if (!process.stdout.write(JSON.stringify(obj) + '\n')) { stop('stdout backpressure; execution unknown'); return false; } return true; }
  catch { stop('stdout failure; execution unknown'); return false; }
}
process.stdout.on('error', () => stop('stdout failure; execution unknown'));
process.stdin.on('error', () => stop('stdin failure; execution unknown'));
process.stdin.on('end', () => stop('stdin closed; execution unknown'));
function frames(stream, limit, onFrame, bad) {
  let pending = Buffer.alloc(0), failed = false;
  stream.on('data', chunk => {
    if (failed || stopped) return;
    pending = Buffer.concat([pending, chunk]);
    while (true) {
      const i = pending.indexOf(10);
      if (i < 0) { if (pending.length > limit) { failed = true; bad(); } return; }
      if (i === 0 || i > limit) { failed = true; bad(); return; }
      const bytes = pending.subarray(0, i); pending = pending.subarray(i + 1);
      let obj;
      try {
        if (bytes.includes(13)) throw Error();
        obj = JSON.parse(new TextDecoder('utf-8', { fatal: true }).decode(bytes));
      } catch { failed = true; bad(); return; }
      if (!onFrame(obj)) { failed = true; return; }
    }
  });
}
frames(process.stdin, 131072, obj => {
  // The native host may ask up to twice whether this call can skip its own
  // confirmation. It never decides that itself: the answer comes from the
  // authenticated client, which reads the calling Session's live permission.
  if (obj?.type === 'policy-check') {
    if (!exact(obj, ['type','id']) || !validId(obj.id) || !active || active.result ||
        active.awaitingPolicy || active.checks >= 2 || active.id !== obj.id) {
      stop('invalid approval check; execution unknown'); return false;
    }
    active.checks += 1;
    active.awaitingPolicy = true;
    const target = active.socket;
    if (target.destroyed || !target.writable) { stop('client disconnected before approval check'); return false; }
    try { target.write(JSON.stringify({ type: 'policy-check', id: obj.id }) + '\n'); }
    catch { stop('approval check delivery failed'); return false; }
    return true;
  }
  if (!active || active.result || active.awaitingPolicy || !validId(obj?.id) || obj.id !== active.id || typeof obj.ok !== 'boolean' ||
      (obj.ok ? !exact(obj, ['type','id','ok','value']) || typeof obj.value !== 'string' || size(obj.value) > 65536 :
        !exact(obj, ['type','id','ok','error']) || typeof obj.error !== 'string' || size(obj.error) > 65536) || obj.type !== 'result') {
    stop('invalid native result; execution unknown'); return false;
  }
  active.result = true;
  const rawReceiptMs = Number(process.env.DSH_RELAY_RECEIPT_TIMEOUT_MS);
  if (Number.isSafeInteger(rawReceiptMs) && rawReceiptMs >= 50 && rawReceiptMs <= 30000) {
    clearTimeout(active.timer);
    active.timer = setTimeout(() => stop('receipt timed out; execution unknown'), rawReceiptMs);
  }
  if (active.socket.destroyed || !active.socket.writable) { stop('client disconnected after result'); return false; }
  try { active.socket.write(JSON.stringify(obj) + '\n'); }
  catch { stop('client result delivery failed'); return false; }
  return true;
}, () => stop('invalid stdin frame; execution unknown'));
const server = net.createServer(socket => {
  if (stopped) { socket.destroy(); return; }
  if (sockets.size >= 16) {
    // Evict oldest unauthenticated socket if slots are full so idle unauthenticated peers cannot DoS.
    const oldest = unauthenticatedSockets.values().next().value;
    if (oldest) { unauthenticatedSockets.delete(oldest); oldest.destroy(); }
    else { socket.destroy(); return; }
  }
  if (unauthenticatedSockets.size >= 4) {
    const oldest = unauthenticatedSockets.values().next().value;
    if (oldest) { unauthenticatedSockets.delete(oldest); oldest.destroy(); }
  }
  sockets.add(socket);
  unauthenticatedSockets.add(socket);
  socket.setNoDelay(true);
  let authenticated = false;
  const helloTimer = setTimeout(() => socket.destroy(), 3000);
  socket.on('error', () => {});
  socket.on('close', () => {
    clearTimeout(helloTimer); sockets.delete(socket); unauthenticatedSockets.delete(socket);
    if (active?.socket === socket) stop('client disconnected; execution unknown');
  });
  const send = obj => {
    if (socket.destroyed) return;
    if (socket.writableLength > 131072) { socket.destroy(); return; }
    socket.write(JSON.stringify(obj) + '\n');
  };
  frames(socket, 8192, obj => {
    if (!authenticated) {
      if (!exact(obj, ['type','version','credential']) || obj.type !== 'hello' || obj.version !== 1 ||
          typeof obj.credential !== 'string' || !/^[a-f0-9]{64}$/.test(obj.credential) ||
          !crypto.timingSafeEqual(Buffer.from(obj.credential, 'hex'), Buffer.from(token, 'hex'))) { socket.destroy(); return false; }
      authenticated = true; unauthenticatedSockets.delete(socket); clearTimeout(helloTimer); send({type:'ready',version:1}); return true;
    }
    if (obj?.type === 'receipt') {
      if (active && active.socket !== socket) { stop('invalid receipt'); return false; }
      if (!active) { socket.destroy(); return false; }
      if (!exact(obj, ['type','id']) || !validId(obj.id) || !active.result || active.id !== obj.id) {
        stop('invalid receipt'); return false;
      }
      try { socket.write(JSON.stringify({type:'received',id:obj.id}) + '\n'); }
      catch { stop('receipt acknowledgement failed; execution unknown'); return false; }
      clearTimeout(active.timer); active = null; return true;
    }
    if (obj?.type === 'policy') {
      if (active && active.socket !== socket) { stop('invalid approval reply'); return false; }
      if (!active) { socket.destroy(); return false; }
      if (!exact(obj, ['type','id','automatic']) || typeof obj.automatic !== 'boolean' || !validId(obj.id) || !active.awaitingPolicy || active.id !== obj.id) {
        stop('invalid approval reply'); return false;
      }
      active.awaitingPolicy = false;
      if (!output({ type: 'policy', id: obj.id, automatic: obj.automatic })) return false;
      return true;
    }
    if (exact(obj, ['type','id']) && obj.type === 'cancel' && validId(obj.id) && active?.socket === socket && active.id === obj.id) {
      stop('client cancelled; execution unknown'); return false;
    }
    let valid = validId(obj?.id) && obj.type === 'request' && typeof obj.sessionId === 'string' && /^[A-Za-z0-9_-]{1,128}$/.test(obj.sessionId);
    const validRef = r => typeof r === 'string' && /^e\d{1,3}$/.test(r) && Number(r.slice(1)) < 80;
    const validB64 = t => typeof t === 'string' && t.length <= 2048 && t.length % 4 === 0 && /^[A-Za-z0-9+/]*={0,2}$/.test(t);
    const validCoord = n => typeof n === 'number' && Number.isInteger(n) && n >= 0 && n <= 10000;
    const validPaths = a => Array.isArray(a) && a.length >= 1 && a.length <= 5 && a.every(p => typeof p === 'string' && p.startsWith('/') && p.length <= 512 && !/[\u0000-\u001f\u007f]/.test(p) && !p.split('/').includes('..') && !isSensitiveUploadPath(p));
    if (valid && obj.operation === 'observe') {
      const okKeys = Object.keys(obj).every(k => ['type','id','sessionId','operation','viewportOnly','scopeRef'].includes(k));
      valid = okKeys &&
        (obj.viewportOnly === undefined || typeof obj.viewportOnly === 'boolean') &&
        (obj.scopeRef === undefined || validRef(obj.scopeRef));
    }
    else if (valid && (obj.operation === 'screenshot' || obj.operation === 'downloads')) valid = exact(obj, ['type','id','sessionId','operation']);
    else if (valid && obj.operation === 'click_at') valid = exact(obj, ['type','id','sessionId','operation','x','y']) && validCoord(obj.x) && validCoord(obj.y);
    else if (valid && obj.operation === 'upload') valid = exact(obj, ['type','id','sessionId','operation','ref','paths']) && validRef(obj.ref) && validPaths(obj.paths);
    else if (valid && obj.operation === 'scroll') valid = exact(obj, ['type','id','sessionId','operation','direction']) && (obj.direction === 'up' || obj.direction === 'down');
    else if (valid && obj.operation === 'scroll_element') valid = exact(obj, ['type','id','sessionId','operation','ref','direction']) && validRef(obj.ref) && (obj.direction === 'up' || obj.direction === 'down');
    else if (valid && (obj.operation === 'click' || obj.operation === 'dblclick' || obj.operation === 'hover')) valid = exact(obj, ['type','id','sessionId','operation','ref']) && validRef(obj.ref);
    else if (valid && obj.operation === 'check') valid = exact(obj, ['type','id','sessionId','operation','ref','checked']) && validRef(obj.ref) && typeof obj.checked === 'boolean';
    else if (valid && obj.operation === 'drag') valid = exact(obj, ['type','id','sessionId','operation','fromRef','toRef']) && validRef(obj.fromRef) && validRef(obj.toRef);
    else if (valid && (obj.operation === 'fill' || obj.operation === 'type' || obj.operation === 'select' || obj.operation === 'set_value')) {
      valid = exact(obj, ['type','id','sessionId','operation','ref','text']) && validRef(obj.ref) && validB64(obj.text);
    } else if (valid && obj.operation === 'press') {
      valid = exact(obj, ['type','id','sessionId','operation','key']) && typeof obj.key === 'string' &&
        ['Enter','Tab','Shift+Tab','Escape','Backspace','Delete','Home','End','PageUp','PageDown','ArrowUp','ArrowDown','ArrowLeft','ArrowRight','Space','Control+a','Control+c','Control+v','Control+x','Control+z','Control+k','Meta+a','Meta+c','Meta+v','Meta+k'].includes(obj.key);
    } else if (valid && obj.operation === 'text') {
      valid = exact(obj, ['type','id','sessionId','operation','offset','limit']) &&
        typeof obj.offset === 'number' && Number.isSafeInteger(obj.offset) && obj.offset >= 0 && obj.offset <= 200000 &&
        typeof obj.limit === 'number' && Number.isSafeInteger(obj.limit) && obj.limit >= 1 && obj.limit <= 8000;
    } else if (valid && obj.operation === 'wait') {
      valid = exact(obj, ['type','id','sessionId','operation','mode','text','timeoutMs']) &&
        ['dom_idle','text','url'].includes(obj.mode) &&
        typeof obj.timeoutMs === 'number' && Number.isSafeInteger(obj.timeoutMs) && obj.timeoutMs >= 200 && obj.timeoutMs <= 15000 &&
        validB64(obj.text) && ((obj.mode === 'dom_idle' && obj.text === '') || (obj.mode !== 'dom_idle' && obj.text !== ''));
    } else if (valid && obj.operation === 'navigate') {
      valid = exact(obj, ['type','id','sessionId','operation','action']) && ['back','forward','refresh'].includes(obj.action);
    }
    else if (valid && obj.operation === 'open') {
      valid = exact(obj, ['type','id','sessionId','operation','url']) && typeof obj.url === 'string' && size(obj.url) <= 4096 && !/[\u0000-\u0020\u007f]/.test(obj.url);
      if (valid) { try { const u = new URL(obj.url); valid = ['http:','https:'].includes(u.protocol) && !u.username && !u.password && !isBlockedUrl(u); } catch { valid = false; } }
    } else valid = false;
    if (!valid || ids.has(obj.id) || ids.size >= 10000) { socket.destroy(); return false; }
    ids.add(obj.id);
    if (active) { send({type:'error',code:'busy',id:obj.id}); return true; }
    active = {id:obj.id,socket,checks:0,awaitingPolicy:false,timer:setTimeout(() => stop('request timed out; execution unknown'), 30000)};
    return output(obj);
  }, () => socket.destroy());
});
server.on('error', () => stop('listener failure'));
server.listen({host:'127.0.0.1',port:0,exclusive:true}, () => {
  const port = server.address().port;
  if (publishReady) {
    try { publish(port); } catch { stop('credential publication failed'); return; }
  }
  output({type:'ready',version:1,host:'127.0.0.1',port,credential:token});
});
// Keep stdin flowing even while no native request is outstanding, so EOF is observed.
process.stdin.resume();
