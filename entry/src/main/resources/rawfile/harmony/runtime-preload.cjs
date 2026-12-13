'use strict';
/**
 * HarmonyOS runtime preload.
 *
 * node-addon-native-custom-loader tries `libcFromExecutable()` and
 * `libcFromProcMaps()` first. On HarmonyOS both probes miss (the loader is
 * statically linked / the sandbox maps don't carry a recognizable musl name),
 * so it falls back to `process.report.getReport()` just to distinguish musl
 * from glibc. Building that report enumerates every CPU's sysfs cpufreq entry
 * and blocks the Node event loop for roughly 30 seconds on this device.
 *
 * HarmonyOS uses musl, and the loader's own fallback would also choose musl.
 * Answer the no-argument probe with a minimal report so the expensive CPU /
 * network collection never runs. Calls that pass options still use Node's
 * original implementation.
 *
 * Guarded by IEC_SYSROOT so a developer running the engine on a desktop host
 * keeps the stock behavior.
 */
(function install() {
  // 已知问题（仅当前 x86_64 预编译 libnode）：进程内第一次浮点取模会返回 NaN，
  // 之后同一条表达式都正常。@js-temporal/polyfill 在模块初始化时第一行就是
  // `Date.now() % 1e6` 计算纪元纳秒，撞上这次冷启动会让 11 个核心服务插件
  // import 失败，Web UI 停在「Failed to load plugins」。这里先做一次无害的
  // 浮点取模，把这次冷启动消耗掉；arm64 上同样执行但无副作用。
  if (process.arch === 'x64') {
    // 必须用变量而不是字面量：纯字面量的表达式会被 V8 在解析期折叠掉，
    // 不会真正执行那一次浮点取模，也就消耗不掉这个冷启动问题。
    let warmDividend = 1.5;
    let warmDivisor = 1.1;
    void (warmDividend % warmDivisor);
  }
  if (process.platform !== 'linux') return;
  if (!process.env.IEC_SYSROOT) return;
  const report = process.report;
  if (report !== undefined && typeof report.getReport === 'function' && process.env.DSH_LITE_REPORT !== '0') {
    const original = report.getReport.bind(report);
    report.getReport = function getReport(options) {
      if (options === undefined) return { header: {} };
      return original(options);
    };
  }
})();

/**
 * Pure-JS fallback for `Module.stripTypeScriptTypes` under `--jitless` (no WebAssembly).
 *
 * Node 26 implements `stripTypeScriptTypes` via WASM (amaro), which throws
 * `ERR_WEBASSEMBLY_NOT_SUPPORTED` when WebAssembly is unavailable. DSH's
 * `workflow` / PTC runtime (`dsh-ptc-runtime-node`) calls `stripTypeScriptTypes`
 * on every program body and slices the result by character offset, so this
 * fallback preserves exact string length and newlines by replacing erased
 * TypeScript syntax with spaces.
 */
(function installStripTypeScriptPolyfill() {
  const force = process.env.DSH_FORCE_STRIP_TS_POLYFILL === '1';
  if (!force && typeof globalThis.WebAssembly !== 'undefined') return;
  const Module = require('node:module');
  if (typeof Module.stripTypeScriptTypes !== 'function') return;
  const vm = require('node:vm');

  function blankRange(chars, start, end) {
    for (let i = start; i < end; i++) {
      if (chars[i] !== '\n' && chars[i] !== '\r') chars[i] = ' ';
    }
  }

  function isIdentStart(ch) {
    return (ch >= 'a' && ch <= 'z') || (ch >= 'A' && ch <= 'Z') || ch === '_' || ch === '$';
  }
  function isIdentPart(ch) {
    return isIdentStart(ch) || (ch >= '0' && ch <= '9');
  }

  // Tokenize JS/TS into coarse tokens so comments, strings, templates, and regexes
  // are never touched when erasing TypeScript type syntax.
  function tokenize(src) {
    const tokens = [];
    const n = src.length;
    const templateBraceStack = [];
    let i = 0;

    function prevSig() {
      for (let k = tokens.length - 1; k >= 0; k--) {
        const t = tokens[k];
        if (t.type !== 'ws' && t.type !== 'comment') return t;
      }
      return null;
    }

    function canStartRegex() {
      const p = prevSig();
      if (!p) return true;
      if (p.type === 'ident') {
        return /^(return|case|throw|in|of|typeof|void|delete|new|else|do|yield|await|instanceof)$/.test(p.value);
      }
      if (p.type === 'punct') {
        return !/^(\)|\]|\+\+|--)$/.test(p.value);
      }
      return false;
    }

    while (i < n) {
      const ch = src[i];
      if (ch === ' ' || ch === '\t' || ch === '\r' || ch === '\n' || ch === '\f' || ch === '\v') {
        const start = i;
        while (i < n && /\s/.test(src[i])) i++;
        tokens.push({ type: 'ws', start, end: i, value: src.slice(start, i) });
        continue;
      }
      if (ch === '/' && src[i + 1] === '/') {
        const start = i;
        i += 2;
        while (i < n && src[i] !== '\n') i++;
        tokens.push({ type: 'comment', start, end: i, value: src.slice(start, i) });
        continue;
      }
      if (ch === '/' && src[i + 1] === '*') {
        const start = i;
        i += 2;
        while (i < n && !(src[i] === '*' && src[i + 1] === '/')) i++;
        if (i < n) i += 2;
        tokens.push({ type: 'comment', start, end: i, value: src.slice(start, i) });
        continue;
      }
      if (ch === '\'' || ch === '"') {
        const quote = ch;
        const start = i++;
        while (i < n && src[i] !== quote) {
          if (src[i] === '\\') i += 2;
          else i++;
        }
        if (i < n) i++;
        tokens.push({ type: 'string', start, end: i, value: src.slice(start, i) });
        continue;
      }
      if (ch === '`') {
        const start = i++;
        while (i < n) {
          if (src[i] === '\\') { i += 2; continue; }
          if (src[i] === '$' && src[i + 1] === '{') {
            i += 2;
            templateBraceStack.push(0);
            break;
          }
          if (src[i] === '`') { i++; break; }
          i++;
        }
        tokens.push({ type: 'template', start, end: i, value: src.slice(start, i) });
        continue;
      }
      if (ch === '}' && templateBraceStack.length > 0 && templateBraceStack[templateBraceStack.length - 1] === 0) {
        templateBraceStack.pop();
        const start = i++;
        while (i < n) {
          if (src[i] === '\\') { i += 2; continue; }
          if (src[i] === '$' && src[i + 1] === '{') {
            i += 2;
            templateBraceStack.push(0);
            break;
          }
          if (src[i] === '`') { i++; break; }
          i++;
        }
        tokens.push({ type: 'template', start, end: i, value: src.slice(start, i) });
        continue;
      }
      if (ch === '/' && canStartRegex()) {
        const start = i++;
        let inClass = false;
        while (i < n && src[i] !== '\n') {
          if (src[i] === '\\') { i += 2; continue; }
          if (src[i] === '[') inClass = true;
          else if (src[i] === ']') inClass = false;
          else if (src[i] === '/' && !inClass) { i++; break; }
          i++;
        }
        while (i < n && isIdentStart(src[i])) i++;
        tokens.push({ type: 'regex', start, end: i, value: src.slice(start, i) });
        continue;
      }
      if (isIdentStart(ch)) {
        const start = i++;
        while (i < n && isIdentPart(src[i])) i++;
        tokens.push({ type: 'ident', start, end: i, value: src.slice(start, i) });
        continue;
      }
      if (ch >= '0' && ch <= '9') {
        const start = i++;
        while (i < n && /[0-9a-zA-Z_.]/.test(src[i])) i++;
        tokens.push({ type: 'number', start, end: i, value: src.slice(start, i) });
        continue;
      }
      if (ch === '{' && templateBraceStack.length > 0) {
        templateBraceStack[templateBraceStack.length - 1]++;
      } else if (ch === '}' && templateBraceStack.length > 0) {
        templateBraceStack[templateBraceStack.length - 1]--;
      }
      const two = src.slice(i, i + 2);
      const three = src.slice(i, i + 3);
      if (three === '===' || three === '!==' || three === '...') {
        tokens.push({ type: 'punct', start: i, end: i + 3, value: three });
        i += 3;
      } else if (two === '=>' || two === '==' || two === '!=' || two === '<=' || two === '>=' ||
                 two === '&&' || two === '||' || two === '??' || two === '?.' || two === '++' || two === '--') {
        tokens.push({ type: 'punct', start: i, end: i + 2, value: two });
        i += 2;
      } else {
        tokens.push({ type: 'punct', start: i, end: i + 1, value: ch });
        i++;
      }
    }
    return tokens;
  }

  function stripErasableTS(src) {
    const tokens = tokenize(src);
    const sig = [];
    for (let i = 0; i < tokens.length; i++) {
      if (tokens[i].type !== 'ws' && tokens[i].type !== 'comment') sig.push(tokens[i]);
    }
    const chars = Array.from(src);

    function hasNewlineBetween(a, b) {
      return src.slice(a.end, b.start).includes('\n');
    }

    // Consume a balanced group starting at sig[idx] (open -> close)
    function skipBalanced(idx, open, close) {
      let depth = 0;
      let j = idx;
      while (j < sig.length) {
        if (sig[j].type === 'punct' && sig[j].value === open) depth++;
        else if (sig[j].type === 'punct' && sig[j].value === close) {
          depth--;
          if (depth === 0) return j + 1;
        }
        j++;
      }
      return j;
    }

    // Consume a TypeScript type expression starting at sig[idx], stopping before
    // any delimiter in stopSet at nesting depth 0.
    function skipType(idx, stopSet) {
      let j = idx;
      let paren = 0, bracket = 0, brace = 0, angle = 0;
      while (j < sig.length) {
        const t = sig[j];
        if (paren === 0 && bracket === 0 && brace === 0 && angle === 0) {
          if (t.type === 'punct' && stopSet.has(t.value)) break;
          // Handle arrow return type `(x: T) => U` vs function body `{`
          if (t.type === 'punct' && t.value === '=>' && stopSet.has('=>')) {
            // If we already saw a leading `(` inside this type, `=>` is part of a function type;
            // otherwise it is the arrow of the enclosing arrow function.
            break;
          }
          if (j > idx && hasNewlineBetween(sig[j - 1], t)) {
            const prev = sig[j - 1];
            const contPrev = prev.type === 'punct' && /^(\||&|,|\(|\[|\{|<|=>|:|\?)$/.test(prev.value);
            const contCurr = t.type === 'punct' && /^(\||&|\[|\.|<)$/.test(t.value);
            if (!contPrev && !contCurr) break;
          }
        }
        if (t.type === 'punct') {
          if (t.value === '(') paren++;
          else if (t.value === ')') { if (paren === 0) break; paren--; }
          else if (t.value === '[') bracket++;
          else if (t.value === ']') { if (bracket === 0) break; bracket--; }
          else if (t.value === '{') {
            if (paren === 0 && bracket === 0 && brace === 0 && angle === 0 && stopSet.has('{')) {
              // `{` starts a type literal only when at the start of the type or after `|`, `&`, `=>`, `<`, `(`, `[`
              if (j > idx) {
                const prev = sig[j - 1];
                if (!(prev.type === 'punct' && /^(\||&|=>|<|\(|\[)$/.test(prev.value))) break;
              }
            }
            brace++;
          } else if (t.value === '}') { if (brace === 0) break; brace--; }
          else if (t.value === '<') angle++;
          else if (t.value === '>') { if (angle > 0) angle--; else break; }
        }
        j++;
      }
      return j;
    }

    const DECL_STOP = new Set(['=', ';', ',', ')', '}', ']']);
    const RET_STOP = new Set(['{', '=>', ';', ',', ')']);
    const AS_STOP = new Set([';', ',', ')', ']', '}', ':', '?', '&&', '||', '??', '===', '!==', '==', '!=', '<=', '>=', '+', '-', '*', '/', '%', '=']);

    const braceKindStack = []; // 'block' | 'obj' | 'class'

    for (let i = 0; i < sig.length; i++) {
      const t = sig[i];
      const prev = i > 0 ? sig[i - 1] : null;
      const next = i + 1 < sig.length ? sig[i + 1] : null;

      // Track block vs object-literal braces so object `{ key: val }` is never mistaken for a type annotation.
      if (t.type === 'punct' && t.value === '{') {
        const isImportExport = prev && (
          (prev.type === 'ident' && (prev.value === 'import' || prev.value === 'export')) ||
          (prev.type === 'punct' && prev.value === ',' && i >= 3 && sig[i - 3].value === 'import')
        );
        const isObj = !isImportExport && prev && (
          (prev.type === 'punct' && /^(=|\(|\[|,|:|\?|=>|&&|\|\||\?\?)$/.test(prev.value)) ||
          (prev.type === 'ident' && /^(return|yield|await|throw|case|in|of)$/.test(prev.value))
        );
        const isClass = prev && prev.type === 'ident' && i >= 2 && (
          sig[i - 2].value === 'class' || sig[i - 2].value === 'extends' || sig[i - 2].value === 'implements'
        );
        braceKindStack.push(isImportExport ? 'import' : isClass ? 'class' : isObj ? 'obj' : 'block');
        continue;
      }
      if (t.type === 'punct' && t.value === '}') {
        braceKindStack.pop();
        continue;
      }

      // 1. `import type ...` / `export type ...`
      if (t.type === 'ident' && (t.value === 'import' || t.value === 'export') && next && next.type === 'ident' && next.value === 'type') {
        const afterType = sig[i + 2];
        if (afterType && !(afterType.type === 'punct' && afterType.value === '=')) {
          let j = i + 2;
          while (j < sig.length && !(sig[j].type === 'punct' && sig[j].value === ';')) {
            if (j > i + 2 && hasNewlineBetween(sig[j - 1], sig[j]) && sig[j - 1].type === 'string') break;
            j++;
          }
          if (j < sig.length && sig[j].value === ';') j++;
          blankRange(chars, t.start, sig[j - 1].end);
          i = j - 1;
          continue;
        }
      }

      // 2. `interface Foo ... { ... }`
      if (t.type === 'ident' && t.value === 'interface' && next && next.type === 'ident' &&
          (!prev || prev.type === 'punct' && (prev.value === ';' || prev.value === '{' || prev.value === '}') || prev.value === 'export' || hasNewlineBetween(prev, t))) {
        let j = i + 2;
        while (j < sig.length && !(sig[j].type === 'punct' && sig[j].value === '{')) j++;
        if (j < sig.length) {
          j = skipBalanced(j, '{', '}');
          const start = prev && prev.value === 'export' ? prev.start : t.start;
          blankRange(chars, start, sig[j - 1].end);
          i = j - 1;
          continue;
        }
      }

      // 3. `type Foo<...> = ...;`
      if (t.type === 'ident' && t.value === 'type' && next && next.type === 'ident' &&
          (!prev || (prev.type === 'punct' && (prev.value === ';' || prev.value === '{' || prev.value === '}')) || prev.value === 'export' || hasNewlineBetween(prev, t))) {
        let j = i + 2;
        if (j < sig.length && sig[j].type === 'punct' && sig[j].value === '<') {
          j = skipBalanced(j, '<', '>');
        }
        if (j < sig.length && sig[j].type === 'punct' && sig[j].value === '=') {
          j = skipType(j + 1, new Set([';']));
          if (j < sig.length && sig[j].value === ';') j++;
          const start = prev && prev.value === 'export' ? prev.start : t.start;
          blankRange(chars, start, sig[j - 1].end);
          i = j - 1;
          continue;
        }
      }

      // 4. `as Type` / `satisfies Type`
      if (t.type === 'ident' && (t.value === 'as' || t.value === 'satisfies') && prev &&
          (prev.type === 'ident' || prev.type === 'number' || prev.type === 'string' || prev.type === 'template' ||
           (prev.type === 'punct' && (prev.value === ')' || prev.value === ']' || prev.value === '}')))) {
        // Do not strip `import { a as b }` or `export { a as b }`
        if (braceKindStack[braceKindStack.length - 1] !== 'import') {
          const j = skipType(i + 1, AS_STOP);
          if (j > i + 1) {
            blankRange(chars, t.start, sig[j - 1].end);
            i = j - 1;
            continue;
          }
        }
      }

      // 5. Return type annotation: `): Type {` or `): Type =>`
      if (t.type === 'punct' && t.value === ':' && prev && prev.type === 'punct' && prev.value === ')') {
        const j = skipType(i + 1, RET_STOP);
        if (j > i + 1 && j < sig.length && sig[j].type === 'punct' && (sig[j].value === '{' || sig[j].value === '=>')) {
          blankRange(chars, t.start, sig[j - 1].end);
          i = j - 1;
          continue;
        }
      }

      // 6. Variable / parameter type annotation: `const x: Type = ...` or `(a: Type, b?: Type)`
      if (t.type === 'punct' && t.value === ':' && prev &&
          (prev.type === 'ident' || (prev.type === 'punct' && (prev.value === '?' || prev.value === ']' || prev.value === '}')))) {
        const inObj = braceKindStack[braceKindStack.length - 1] === 'obj';
        // Check if this is a ternary `cond ? a : b` or `case x:` or `default:` or object property
        const isCaseOrDefault = prev.value === 'default' || (i >= 2 && sig[i - 2].value === 'case');
        if (!inObj && !isCaseOrDefault) {
          // Determine whether we're inside a declaration (`const/let/var x: T`), parameter list, or class field
          const p2 = i >= 2 ? sig[i - 2] : null;
          const p3 = i >= 3 ? sig[i - 3] : null;
          const isVarDecl = p2 && p2.type === 'ident' && /^(const|let|var)$/.test(p2.value);
          const isOptParam = prev.type === 'punct' && prev.value === '?' && p2 && p2.type === 'ident';
          const isParam = p2 && p2.type === 'punct' && (p2.value === '(' || p2.value === ',' || p2.value === '...');
          const isDestructuredVar = (prev.value === '}' || prev.value === ']') && p2;
          if (isVarDecl || isOptParam || isParam || isDestructuredVar) {
            const j = skipType(i + 1, DECL_STOP);
            if (j > i + 1) {
              const eraseStart = isOptParam ? prev.start : t.start;
              blankRange(chars, eraseStart, sig[j - 1].end);
              i = j - 1;
              continue;
            }
          }
        }
      }

      // 7. Generic type params on function declarations: `function foo<T>(...)`
      if (t.type === 'punct' && t.value === '<' && prev && prev.type === 'ident' &&
          i >= 2 && sig[i - 2].type === 'ident' && sig[i - 2].value === 'function') {
        const j = skipBalanced(i, '<', '>');
        if (j > i && j < sig.length && sig[j].type === 'punct' && sig[j].value === '(') {
          blankRange(chars, t.start, sig[j - 1].end);
          i = j - 1;
          continue;
        }
      }

      // 8. Generic type arguments on `new Foo<T>(...)`
      if (t.type === 'punct' && t.value === '<' && prev && prev.type === 'ident' &&
          i >= 2 && sig[i - 2].type === 'ident' && sig[i - 2].value === 'new') {
        const j = skipBalanced(i, '<', '>');
        if (j > i && j < sig.length && sig[j].type === 'punct' && sig[j].value === '(') {
          blankRange(chars, t.start, sig[j - 1].end);
          i = j - 1;
          continue;
        }
      }
    }

    return chars.join('');
  }

  function polyfillStripTypeScriptTypes(code, options) {
    if (typeof code !== 'string') throw new TypeError('The "code" argument must be of type string');
    const mode = (options && options.mode) || 'strip';
    if (mode !== 'strip') {
      throw new Error(`stripTypeScriptTypes polyfill only supports mode "strip" (got "${mode}")`);
    }
    // Fast-path: if the input is already valid JavaScript, return it untouched.
    try {
      new vm.Script(code);
      return code;
    } catch {
      /* Contains TypeScript syntax or ESM syntax; run pure-JS erasable TS stripper. */
    }
    return stripErasableTS(code);
  }

  polyfillStripTypeScriptTypes.__harmonyPolyfill = true;
  Module.stripTypeScriptTypes = polyfillStripTypeScriptTypes;
  if (typeof Module.syncBuiltinESMExports === 'function') {
    Module.syncBuiltinESMExports();
  }
})();
