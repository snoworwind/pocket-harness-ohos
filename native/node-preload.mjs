// 鸿蒙无 JIT 环境下，Node 内置 fetch 的 llhttp WASM 解析器不可用。
// 使用 node-fetch 的原生 HTTP 实现，并保留标准 Web Request/Response/Stream 边界。
import nodeFetch from 'node-fetch';
import { Readable } from 'node:stream';

const WebRequest = globalThis.Request;
const WebResponse = globalThis.Response;
const WebHeaders = globalThis.Headers;

const MAX_REDIRECTS = 20;
const REDIRECT_STATUSES = new Set([301, 302, 303, 307, 308]);
const NULL_BODY_STATUSES = new Set([204, 205, 304]);
const SENSITIVE_REDIRECT_HEADERS = [
  'authorization',
  'proxy-authorization',
  'cookie',
  'cookie2',
  'x-api-key',
  'host',
];
const BODY_REDIRECT_HEADERS = [
  'content-type',
  'content-length',
  'content-encoding',
  'transfer-encoding',
];

function originOf(parsedUrl) {
  let port = parsedUrl.port;
  if (!port) {
    if (parsedUrl.protocol === 'https:') port = '443';
    else if (parsedUrl.protocol === 'http:') port = '80';
  }
  return `${parsedUrl.protocol}//${parsedUrl.hostname.toLowerCase()}:${port}`;
}

function discardBody(body) {
  if (!body) return;
  if (typeof body.destroy === 'function') {
    body.destroy();
  } else if (typeof body.resume === 'function') {
    body.resume();
  }
}

async function normalizeBody(rawBody, method, headers) {
  if (rawBody === undefined || rawBody === null || method === 'GET' || method === 'HEAD') {
    return { body: undefined, isStream: false };
  }
  if (typeof rawBody === 'string') {
    if (!headers.has('content-type')) {
      headers.set('content-type', 'text/plain;charset=UTF-8');
    }
    return { body: Buffer.from(rawBody, 'utf8'), isStream: false };
  }
  if (Buffer.isBuffer(rawBody)) {
    return { body: rawBody, isStream: false };
  }
  if (rawBody instanceof ArrayBuffer) {
    return { body: Buffer.from(rawBody), isStream: false };
  }
  if (ArrayBuffer.isView(rawBody)) {
    return {
      body: Buffer.from(rawBody.buffer, rawBody.byteOffset, rawBody.byteLength),
      isStream: false,
    };
  }
  if (typeof URLSearchParams !== 'undefined' && rawBody instanceof URLSearchParams) {
    if (!headers.has('content-type')) {
      headers.set('content-type', 'application/x-www-form-urlencoded;charset=UTF-8');
    }
    return { body: Buffer.from(rawBody.toString(), 'utf8'), isStream: false };
  }
  if (typeof Blob !== 'undefined' && rawBody instanceof Blob) {
    if (rawBody.type && !headers.has('content-type')) {
      headers.set('content-type', rawBody.type);
    }
    return { body: Buffer.from(await rawBody.arrayBuffer()), isStream: false };
  }
  if (typeof rawBody.getReader === 'function') {
    return { body: Readable.fromWeb(rawBody), isStream: true };
  }
  if (typeof rawBody.pipe === 'function') {
    return { body: rawBody, isStream: true };
  }
  return { body: rawBody, isStream: false };
}

globalThis.fetch = async function harmonyFetch(input, init = {}) {
  const isReq = typeof WebRequest === 'function' && input instanceof WebRequest;
  let currentUrl = isReq ? input.url : (input instanceof URL ? input.href : String(input));
  let currentMethod = (init.method ?? (isReq ? input.method : 'GET')).toUpperCase();
  const redirectMode = init.redirect ?? (isReq ? input.redirect : 'follow');
  const signal = init.signal ?? (isReq ? input.signal : undefined);
  const reqHeaders = new WebHeaders(init.headers ?? (isReq ? input.headers : undefined));

  const rawBody = init.body !== undefined
    ? init.body
    : (isReq && input.body !== null ? input.body : undefined);
  const normalized = await normalizeBody(rawBody, currentMethod, reqHeaders);
  let currentBody = normalized.body;
  let isStreamBody = normalized.isStream;

  let redirected = false;
  let redirectCount = 0;
  let response;

  while (true) {
    const fetchOpts = {
      method: currentMethod,
      headers: Object.fromEntries(reqHeaders.entries()),
      body: currentBody,
      signal,
      redirect: 'manual',
      // 不设置无限重试；保留上游引擎自己的重试策略。
    };
    if (isStreamBody) {
      fetchOpts.duplex = 'half';
    }
    response = await nodeFetch(currentUrl, fetchOpts);

    const location = response.headers.get('location');
    if (REDIRECT_STATUSES.has(response.status) && location) {
      if (redirectMode === 'manual') {
        break;
      }
      discardBody(response.body);
      if (redirectMode === 'error') {
        throw new TypeError('fetch failed: unexpected redirect');
      }
      redirectCount += 1;
      if (redirectCount > MAX_REDIRECTS) {
        throw new TypeError('fetch failed: too many redirects');
      }
      const fromUrl = new URL(currentUrl);
      const toUrl = new URL(location, fromUrl);
      if (toUrl.protocol !== 'http:' && toUrl.protocol !== 'https:') {
        throw new TypeError(`fetch failed: redirect to unsupported protocol ${toUrl.protocol}`);
      }
      if (fromUrl.protocol === 'https:' && toUrl.protocol === 'http:') {
        throw new TypeError('fetch failed: HTTPS redirect to HTTP is not allowed');
      }
      if (originOf(fromUrl) !== originOf(toUrl)) {
        for (const name of SENSITIVE_REDIRECT_HEADERS) {
          reqHeaders.delete(name);
        }
      }
      const dropsBody =
        response.status === 303 ||
        ((response.status === 301 || response.status === 302) && currentMethod === 'POST');
      if (dropsBody) {
        currentMethod = 'GET';
        currentBody = undefined;
        isStreamBody = false;
        for (const name of BODY_REDIRECT_HEADERS) {
          reqHeaders.delete(name);
        }
      } else if (isStreamBody) {
        throw new TypeError('fetch failed: cannot replay streaming request body on redirect');
      }
      currentUrl = toUrl.href;
      redirected = true;
      continue;
    }
    break;
  }

  if (response.status < 200 || response.status > 599) {
    discardBody(response.body);
    throw new TypeError(`fetch failed: unsupported HTTP response status ${response.status}`);
  }

  const isNullBody = currentMethod === 'HEAD' || NULL_BODY_STATUSES.has(response.status);
  const rawEncoding = (response.headers.get('content-encoding') || '').trim().toLowerCase();
  const wasDecompressed =
    !isNullBody &&
    (rawEncoding === 'gzip' ||
      rawEncoding === 'x-gzip' ||
      rawEncoding === 'deflate' ||
      rawEncoding === 'br');

  const headers = new WebHeaders();
  for (const [name, values] of Object.entries(response.headers.raw())) {
    const lower = name.toLowerCase();
    if (wasDecompressed && (lower === 'content-encoding' || lower === 'content-length')) {
      continue;
    }
    for (const value of values) headers.append(name, value);
  }

  let responseBody = null;
  if (isNullBody) {
    discardBody(response.body);
  } else if (response.body) {
    responseBody = Readable.toWeb(response.body);
  }

  const result = new WebResponse(responseBody, {
    status: response.status,
    statusText: response.statusText,
    headers,
  });
  Object.defineProperties(result, {
    url: { value: response.url || currentUrl },
    redirected: { value: redirected || response.redirected },
    type: { value: 'basic' },
  });
  return result;
};
