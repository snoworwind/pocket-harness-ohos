'use strict';
/**
 * fetch 补丁：鸿蒙上 Node 以 --jitless 运行，V8 不暴露 WebAssembly，
 * 而 Node 内置的 undici（fetch）用 WASM 解析 HTTP，直接调用会报
 * "WebAssembly is not defined"。
 *
 * 这里用 http/https + Web Streams 实现一份纯 JS 的 fetch，尽量对齐 WHATWG
 * fetch 在 DSH 里用到的语义：
 *   - 请求体：string / Buffer / Uint8Array / ArrayBuffer / URLSearchParams /
 *     Blob / FormData（multipart）/ ReadableStream / Node Readable
 *   - 响应：流式 body（SSE 不被整块缓冲）、gzip/br/deflate 解压
 *   - 重定向：follow / error / manual，方法改写符合规范
 *   - AbortSignal：中止时以 AbortError 拒绝
 *   - HEAD/204/205/304 的 body 为 null（205 在部分运行时的 Response 构造器里
 *     仍被当成有 body，必须与 204 一样先摘掉流，否则会抛 TypeError）
 *   - 响应对象带 url / type / redirected
 *
 * 只在 WebAssembly 不可用时安装；DSH_FORCE_FETCH_POLYFILL=1 可强制安装用于测试。
 */
// --require 可能早于测试设置强制安装变量；允许命中 CJS 缓存后再次显式初始化。
module.exports = install;
install();

function install() {
  const force = process.env.DSH_FORCE_FETCH_POLYFILL === '1';
  if (!force && typeof globalThis.WebAssembly !== 'undefined') return;
  if (typeof globalThis.Response !== 'function' || typeof globalThis.ReadableStream !== 'function') {
    console.error('[fetch-polyfill] Response/ReadableStream 不可用，跳过');
    return;
  }

  const http = require('node:http');
  const https = require('node:https');
  const zlib = require('node:zlib');
  const { Readable } = require('node:stream');

  const MAX_REDIRECTS = 20;
  // 跨源重定向时必须剥离的请求头（大小写不敏感）。host 也在内：否则会把
  // 原站点主机名带给新源。浏览器同样不会跨源转发这些凭据头。
  const SENSITIVE_REDIRECT_HEADERS = [
    'authorization',
    'proxy-authorization',
    'cookie',
    'cookie2',
    'host',
  ];
  // 重定向后方法被改写为 GET（请求体被丢弃）时，不能残留请求体相关头。
  const BODY_REDIRECT_HEADERS = [
    'content-type',
    'content-length',
    'content-encoding',
    'transfer-encoding',
  ];
  const agents = {
    'http:': new http.Agent({ keepAlive: true }),
    'https:': new https.Agent({ keepAlive: true }),
  };

  function abortError(signal) {
    const reason = signal && signal.reason;
    if (reason instanceof Error) return reason;
    if (typeof DOMException === 'function') {
      return new DOMException('This operation was aborted', 'AbortError');
    }
    const error = new Error('This operation was aborted');
    error.name = 'AbortError';
    return error;
  }

  function headerObject(input) {
    const out = {};
    if (!input) return out;
    if (typeof input.forEach === 'function' && typeof input.get === 'function') {
      input.forEach((value, key) => { out[key] = value; });
      return out;
    }
    if (Array.isArray(input)) {
      for (const pair of input) {
        if (pair && pair.length >= 2) out[String(pair[0])] = String(pair[1]);
      }
      return out;
    }
    for (const key of Object.keys(input)) {
      const value = input[key];
      if (value === undefined || value === null) continue;
      out[key] = Array.isArray(value) ? value.join(', ') : String(value);
    }
    return out;
  }

  function hasHeader(headers, name) {
    const lower = name.toLowerCase();
    return Object.keys(headers).some((key) => key.toLowerCase() === lower);
  }

  function setHeader(headers, name, value) {
    if (!hasHeader(headers, name)) headers[name] = value;
  }

  function deleteHeader(headers, name) {
    const lower = name.toLowerCase();
    for (const key of Object.keys(headers)) {
      if (key.toLowerCase() === lower) delete headers[key];
    }
  }

  function originOf(url) {
    const parsed = url instanceof URL ? url : new URL(url);
    let port = parsed.port;
    if (!port) {
      if (parsed.protocol === 'https:') port = '443';
      else if (parsed.protocol === 'http:') port = '80';
    }
    return parsed.protocol + '//' + parsed.hostname.toLowerCase() + ':' + port;
  }

  function isSameOrigin(a, b) {
    return originOf(a) === originOf(b);
  }

  // 纯函数：判定一次重定向是否允许、是否跨源、需要剥离哪些请求头。
  // 非 http(s) 目标与 https→http 降级都以 TypeError 拒绝，不静默跟随。
  // bodyDropped 表示本次重定向按规范丢弃了请求体（303，或 301/302 的 POST）。
  function redirectPlan(fromUrl, toUrl, method, nextMethod, bodyDropped) {
    const from = fromUrl instanceof URL ? fromUrl : new URL(fromUrl);
    const to = toUrl instanceof URL ? toUrl : new URL(toUrl);
    if (to.protocol !== 'http:' && to.protocol !== 'https:') {
      throw new TypeError('fetch failed: redirect to unsupported protocol ' + to.protocol);
    }
    if (from.protocol === 'https:' && to.protocol === 'http:') {
      throw new TypeError('fetch failed: HTTPS redirect to HTTP is not allowed');
    }
    const sameOrigin = isSameOrigin(from, to);
    const dropsBody = bodyDropped === undefined ? nextMethod !== method : bodyDropped;
    const names = new Set();
    if (!sameOrigin) {
      for (const name of SENSITIVE_REDIRECT_HEADERS) names.add(name);
    }
    if (dropsBody) {
      for (const name of BODY_REDIRECT_HEADERS) names.add(name);
    }
    return { sameOrigin, stripHeaders: Array.from(names) };
  }

  function isNodeReadable(value) {
    return value && typeof value.pipe === 'function' && typeof value.on === 'function';
  }

  function isWebReadable(value) {
    return value && typeof value.getReader === 'function';
  }

  function escapeName(value) {
    return String(value).replace(/["\r\n]/g, '_');
  }

  async function encodeFormDataAsync(formData) {
    const boundary = '----DSHFormBoundary' + Math.random().toString(16).slice(2) + Date.now().toString(16);
    const chunks = [];
    for (const entry of formData.entries()) {
      const name = escapeName(entry[0]);
      const value = entry[1];
      chunks.push(Buffer.from('--' + boundary + '\r\n'));
      if (typeof value === 'string') {
        chunks.push(Buffer.from('Content-Disposition: form-data; name="' + name + '"\r\n\r\n' + value + '\r\n', 'utf8'));
      } else {
        const filename = escapeName(value.name || 'blob');
        const type = value.type || 'application/octet-stream';
        chunks.push(Buffer.from(
          'Content-Disposition: form-data; name="' + name + '"; filename="' + filename + '"\r\n' +
          'Content-Type: ' + type + '\r\n\r\n', 'utf8'));
        if (typeof value.arrayBuffer === 'function') {
          chunks.push(Buffer.from(await value.arrayBuffer()));
        } else if (typeof value.text === 'function') {
          chunks.push(Buffer.from(await value.text(), 'utf8'));
        }
        chunks.push(Buffer.from('\r\n'));
      }
    }
    chunks.push(Buffer.from('--' + boundary + '--\r\n'));
    return { buffer: Buffer.concat(chunks), boundary };
  }

  // 返回 { buffer } 或 { stream }；同时按规范补默认 content-type。
  async function prepareBody(body, headers, method) {
    if (body === undefined || body === null) return { buffer: null };
    if (method === 'GET' || method === 'HEAD') return { buffer: null };

    if (typeof body === 'string') {
      setHeader(headers, 'content-type', 'text/plain;charset=UTF-8');
      return { buffer: Buffer.from(body, 'utf8') };
    }
    if (Buffer.isBuffer(body)) return { buffer: body };
    if (body instanceof Uint8Array) return { buffer: Buffer.from(body.buffer, body.byteOffset, body.byteLength) };
    if (body instanceof ArrayBuffer) return { buffer: Buffer.from(body) };
    if (ArrayBuffer.isView(body)) return { buffer: Buffer.from(body.buffer, body.byteOffset, body.byteLength) };

    if (typeof URLSearchParams !== 'undefined' && body instanceof URLSearchParams) {
      setHeader(headers, 'content-type', 'application/x-www-form-urlencoded;charset=UTF-8');
      return { buffer: Buffer.from(body.toString(), 'utf8') };
    }
    if (typeof FormData !== 'undefined' && body instanceof FormData) {
      const encoded = await encodeFormDataAsync(body);
      headers['content-type'] = 'multipart/form-data; boundary=' + encoded.boundary;
      return { buffer: encoded.buffer };
    }
    if (typeof Blob !== 'undefined' && body instanceof Blob) {
      if (body.type) setHeader(headers, 'content-type', body.type);
      return { buffer: Buffer.from(await body.arrayBuffer()) };
    }
    if (isWebReadable(body)) {
      return { stream: Readable.fromWeb(body) };
    }
    if (isNodeReadable(body)) {
      return { stream: body };
    }
    if (typeof body === 'object' && typeof body.toString === 'function') {
      return { buffer: Buffer.from(String(body), 'utf8') };
    }
    return { buffer: null };
  }

  function decode(stream, headers) {
    const value = String(headers['content-encoding'] || '').toLowerCase();
    let decoder = null;
    if (value === 'gzip' || value === 'x-gzip') decoder = zlib.createGunzip();
    else if (value === 'br') decoder = zlib.createBrotliDecompress();
    else if (value === 'deflate' || value === 'deflate-raw') decoder = zlib.createInflate();
    if (!decoder) return stream;
    delete headers['content-encoding'];
    delete headers['content-length'];
    return stream.pipe(decoder);
  }

  // 无 body 的状态：HEAD 与 204/205/304。205 Reset Content 也要求 body 为空，
  // 但并不是所有 Response 实现都把它当无 body 状态，传流进去会抛 TypeError。
  function isNullBodyStatus(method, status) {
    return method === 'HEAD' || status === 204 || status === 205 || status === 304;
  }

  // 把 Node 的 IncomingMessage 转成 Response。状态不可表示时 Response 构造器会
  // 抛错；这个函数只在 requestOnce 的 HTTP 回调里被调用，调用点必须捕获并
  // reject，否则异常会穿透事件回调、直接终止进程。
  function makeResponse(response, method, url, redirected) {
    const headers = headerObject(response.headers);
    const status = response.statusCode || 502;
    const nullBody = isNullBodyStatus(method, status);
    if (nullBody) {
      // 无 body 的响应也要把底层连接读空，否则 keep-alive 连接会一直占着。
      response.resume();
    }
    const stream = nullBody ? null : decode(response, headers);
    const body = stream ? Readable.toWeb(stream) : null;
    const result = new Response(body, {
      status,
      statusText: response.statusMessage || '',
      headers,
    });
    Object.defineProperty(result, 'url', { value: url, enumerable: true });
    Object.defineProperty(result, 'redirected', { value: redirected, enumerable: true });
    Object.defineProperty(result, 'type', { value: 'basic', enumerable: true });
    return result;
  }

  // 统一在 Promise 里收口：构造 Response 的异常（状态码/头非法等）必须变成
  // 拒绝，不能让异步 HTTP 回调里的 throw 逃出去。
  function settleWithResponse(resolve, reject, response, method, url, redirected) {
    try {
      resolve(makeResponse(response, method, url, redirected));
    } catch (error) {
      response.resume();
      reject(error instanceof TypeError
        ? error
        : new TypeError('fetch failed: ' + error.message, { cause: error }));
    }
  }

  function requestOnce(url, init, redirects, redirected) {
    return new Promise((resolve, reject) => {
      const parsed = new URL(url);
      const transport = parsed.protocol === 'http:' ? http : https;
      const method = String(init.method || 'GET').toUpperCase();
      const headers = headerObject(init.headers);
      const signal = init.signal;

      if (signal && signal.aborted) {
        reject(abortError(signal));
        return;
      }

      prepareBody(init.body, headers, method).then((prepared) => {
        if (signal && signal.aborted) {
          reject(abortError(signal));
          return;
        }
        const options = {
          method,
          headers,
          agent: agents[parsed.protocol],
        };
        if (prepared.buffer) {
          headers['content-length'] = String(prepared.buffer.length);
        }
        if (!hasHeader(headers, 'accept-encoding')) {
          headers['accept-encoding'] = 'gzip, deflate, br';
        }

        const req = transport.request(parsed, options, (response) => {
          const status = response.statusCode || 0;
          const location = response.headers.location;
          const mode = init.redirect || 'follow';

          if (location && [301, 302, 303, 307, 308].indexOf(status) >= 0) {
            if (mode === 'error') {
              response.resume();
              reject(new TypeError('fetch failed: redirect mode is error'));
              return;
            }
            if (mode === 'follow' && redirects > 0) {
              response.resume();
              let nextMethod = method;
              let nextBody = init.body;
              const dropsBody = status === 303 ||
                ((status === 301 || status === 302) && method === 'POST');
              if (dropsBody) {
                nextMethod = 'GET';
                nextBody = undefined;
              }
              let nextURL;
              let plan;
              try {
                nextURL = new URL(location, parsed);
                plan = redirectPlan(parsed, nextURL, method, nextMethod, dropsBody);
              } catch (error) {
                reject(error instanceof TypeError
                  ? error
                  : new TypeError('fetch failed: ' + error.message, { cause: error }));
                return;
              }
              const nextInit = Object.assign({}, init, {
                method: nextMethod,
                body: nextBody,
              });
              if (plan.stripHeaders.length > 0) {
                const nextHeaders = headerObject(init.headers);
                for (const name of plan.stripHeaders) deleteHeader(nextHeaders, name);
                nextInit.headers = nextHeaders;
              }
              requestOnce(nextURL.toString(), nextInit, redirects - 1, true).then(resolve, reject);
              return;
            }
            // manual：返回 3xx 本身，不自动跟随。
            settleWithResponse(resolve, reject, response, method, url, redirected);
            return;
          }
          settleWithResponse(resolve, reject, response, method, url, redirected);
        });

        req.on('error', (error) => {
          if (signal && signal.aborted) {
            reject(abortError(signal));
            return;
          }
          console.error('[fetch-polyfill] failed', parsed.host, parsed.pathname, error.code || '', error.message);
          reject(new TypeError('fetch failed: ' + error.message, { cause: error }));
        });

        if (signal) {
          const onAbort = () => {
            req.destroy();
            reject(abortError(signal));
          };
          signal.addEventListener('abort', onAbort, { once: true });
          req.on('close', () => signal.removeEventListener('abort', onAbort));
        }

        if (prepared.buffer) {
          req.end(prepared.buffer);
        } else if (prepared.stream) {
          prepared.stream.on('error', (error) => {
            req.destroy();
            reject(new TypeError('fetch failed: ' + error.message, { cause: error }));
          });
          prepared.stream.pipe(req);
        } else {
          req.end();
        }
      }, (error) => reject(new TypeError('fetch failed: ' + error.message, { cause: error })));
    });
  }

  function normalizeInput(input, init) {
    if (input && typeof input === 'object' && typeof input.url === 'string') {
      const merged = Object.assign({}, init);
      if (merged.method === undefined) merged.method = input.method;
      if (merged.headers === undefined) merged.headers = input.headers;
      if (merged.body === undefined && input.body !== undefined) merged.body = input.body;
      if (merged.signal === undefined) merged.signal = input.signal;
      if (merged.redirect === undefined) merged.redirect = input.redirect;
      return { url: input.url, init: merged };
    }
    return { url: String(input), init: init || {} };
  }

  function fetch(input, init) {
    try {
      const normalized = normalizeInput(input, init);
      return requestOnce(normalized.url, normalized.init, MAX_REDIRECTS, false);
    } catch (error) {
      return Promise.reject(error);
    }
  }
  // 设备预加载的副本可能来自另一条路径。undici 钩子和已导入的模块都
  // 持有首次安装的函数引用，重复加载只补充测试接口，不更换该引用。
  if (!globalThis.fetch?.__harmonyPolyfill) {
    fetch.__harmonyPolyfill = true;
    globalThis.fetch = fetch;
  }
  // 纯函数实现仅供主机侧单测（尤其是无法启动自签 HTTPS 服务时验证降级规则），
  // 不参与生产请求路径，也不改变 fetch 语义；只有强制安装时才会暴露。
  if (force) {
    globalThis.__dshFetchPolyfillInternals = {
      originOf,
      isSameOrigin,
      redirectPlan,
      isNullBodyStatus,
      makeResponse,
      SENSITIVE_REDIRECT_HEADERS,
      BODY_REDIRECT_HEADERS,
      MAX_REDIRECTS,
    };
  }
  installUndiciFetchOverride(globalThis.fetch);

  // dsh-web-fetch-http 的 provider 不走 globalThis.fetch，而是
  // `const { fetch } = await import("undici")`。undici 解析响应时依赖 WASM
  // （llhttp），而本应用的 Node 跑在 --jitless 下，WebAssembly 是 undefined，
  // 于是 web_fetch 稳定报 TypeError: fetch failed（cause: WebAssembly is not defined）。
  //
  // 这里在 CJS 加载器返回 module.exports 之前把 undici.fetch 换成上面的补丁实现。
  // 必须在这个时机改：Node 为 CJS 包构建 ESM 命名空间时是快照，先 import 再改
  // exports 不会生效。只改 fetch，Agent/Pool/ProxyAgent 等保持原样，避免破坏
  // dsh-http-proxy 的代理安装逻辑。
  function installUndiciFetchOverride(polyfillFetch) {
    try {
      const Module = require('node:module');
      if (Module.__dshFetchPolyfillHooked) return;
      Module.__dshFetchPolyfillHooked = true;
      const originalLoad = Module._load;
      Module._load = function patchedLoad(request) {
        const exported = originalLoad.apply(this, arguments);
        const name = String(request);
        const isUndici = name === 'undici' || /[\\/]undici[\\/](index\.js|index\.mjs)$/.test(name);
        if (isUndici && exported && typeof exported.fetch === 'function' && exported.fetch !== polyfillFetch) {
          try {
            exported.fetch = polyfillFetch;
          } catch (error) {
            console.error('[fetch-polyfill] 改写 undici.fetch 失败', error && error.message);
          }
        }
        return exported;
      };
    } catch (error) {
      console.error('[fetch-polyfill] 无法挂上 undici 覆盖钩子', error && error.message);
    }
  }
}
