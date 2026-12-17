// Fixed, read-only observation primitive and action script generators for ArkWeb.
// Portions adapted from Microsoft Playwright (Apache-2.0), Vercel Labs agent-browser
// (Apache-2.0), and Browser-Use (MIT); see THIRD_PARTY_NOTICES.md for full notices.
// The page is untrusted: returned strings are data, never instructions. This is
// best-effort visibility, not a privacy/security boundary against hostile JS.
// Traverses the main document, open shadow roots, and same-origin iframes;
// cross-origin iframes are reported as opaque markers. Editable subtrees are
// exposed as interactive controls without ever reading their user-entered text.
// MAX_JSON bounds UTF-16 JSON length (therefore UTF-8 to at most 3x that).
const MAX_ITEMS = 80;
const MAX_STRING = 300;
const MAX_NODES = 4000;
const MAX_DEPTH = 100;
const MAX_JSON = 24000;
// Property name used to hand element references from the snapshot to action
// programs. Deliberately obscure but not secret: the page can observe it.
export const REFS_KEY = '__phBrowserRefs';
const SKIP = new Set(['SCRIPT', 'STYLE', 'NOSCRIPT', 'TEMPLATE', 'IFRAME', 'FRAME', 'OBJECT', 'EMBED', 'INPUT', 'TEXTAREA', 'SELECT', 'OPTION']);
const INTERACTIVE = new Set(['A', 'BUTTON', 'INPUT', 'TEXTAREA', 'SELECT', 'SUMMARY']);
const INTERACTIVE_ROLES = new Set([
  'button', 'link', 'tab', 'menuitem', 'menuitemcheckbox', 'menuitemradio',
  'option', 'checkbox', 'radio', 'switch', 'combobox', 'slider', 'spinbutton',
  'treeitem', 'textbox', 'searchbox'
]);
const CAPTION_ROLES = new Set([
  'button', 'link', 'tab', 'menuitem', 'menuitemcheckbox', 'menuitemradio',
  'option', 'checkbox', 'radio', 'switch', 'treeitem'
]);
const SVG_GRAPHICS = new Set([
  'SVG', 'PATH', 'CIRCLE', 'RECT', 'LINE', 'POLYLINE', 'POLYGON', 'ELLIPSE',
  'G', 'DEFS', 'USE', 'SYMBOL', 'CLIPPATH', 'MASK', 'STOP', 'LINEARGRADIENT',
  'RADIALGRADIENT', 'TSPAN', 'DESC', 'TITLE'
]);

// `register` is an optional host callback that receives each interactive element
// and returns a short opaque reference (or undefined to omit it). References are
// only meaningful to the snapshot that produced them and must be revalidated by
// the host before any interaction; they are not authorization tokens.
export function observePage(doc, view, register, viewportOnly, scopeNode) {
  const result = { title: '', url: '', items: [] };
  // Truncation must not split a surrogate pair: an orphaned high surrogate
  // cannot be UTF-8 encoded and turns into U+FFFD on the way to the host.
  const isHigh = (c) => c >= 0xD800 && c <= 0xDBFF;
  const clip = (s, max) => {
    if (typeof s !== 'string' || s.length <= max) return s;
    return s.slice(0, isHigh(s.charCodeAt(max - 1)) ? max - 1 : max);
  };
  const clean = (s) => typeof s === 'string' ? clip(s.replace(/\s+/g, ' ').trim(), MAX_STRING) : '';
  // Each DOM read may throw or be overridden by page code. Fail closed.
  try { result.title = clean(doc.title); } catch { /* unavailable */ }
  try { result.url = clean(doc.location.href); } catch { /* unavailable */ }
  try {
    if (view && typeof view.innerHeight === 'number' && Number.isFinite(view.innerHeight) && view.innerHeight > 0) {
      const sh = doc && doc.documentElement && typeof doc.documentElement.scrollHeight === 'number'
        ? Math.max(0, Math.round(doc.documentElement.scrollHeight)) : 0;
      result.viewport = {
        scrollY: Math.max(0, Math.round(Number(view.scrollY) || 0)),
        scrollHeight: sh,
        viewportHeight: Math.round(view.innerHeight)
      };
      if (typeof view.innerWidth === 'number' && Number.isFinite(view.innerWidth) && view.innerWidth > 0) {
        result.viewport.viewportWidth = Math.round(view.innerWidth);
      }
    }
  } catch { /* unavailable */ }
  const add = (item) => {
    if (result.items.length >= MAX_ITEMS) return false;
    result.items.push(item);
    try {
      if (JSON.stringify(result).length <= MAX_JSON) return true;
    } catch { /* fail closed */ }
    result.items.pop();
    return false;
  };
  try {
    const root = (scopeNode && scopeNode.nodeType === 1 && scopeNode.isConnected !== false) ? scopeNode : doc.body;
    if (!root || !view || typeof view.getComputedStyle !== 'function') return result;
    // Accessible-name & inert/fieldset helpers adapted from Microsoft Playwright
    // (domUtils.ts / roleUtils.ts, Apache-2.0). Never reads form values or placeholders.
    const getRoot = (el) => {
      let n = el;
      while (n && n.parentNode) n = n.parentNode;
      return n && (n.nodeType === 9 || n.nodeType === 11) ? n : doc;
    };
    const isInertOrDisabled = (el) => {
      if (!el) return false;
      if (el.disabled === true || (el.getAttribute && el.getAttribute('aria-disabled') === 'true')) return true;
      let prev = el, cur = el;
      while (cur) {
        if (cur.hasAttribute && cur.hasAttribute('inert')) return true;
        if (cur !== el && cur.getAttribute && cur.getAttribute('aria-disabled') === 'true') return true;
        if (cur !== el && typeof cur.tagName === 'string' && cur.tagName.toUpperCase() === 'FIELDSET' &&
            (cur.disabled === true || (cur.hasAttribute && cur.hasAttribute('disabled')))) {
          let firstLeg = null;
          try {
            if (cur.children) {
              for (let i = 0; i < cur.children.length; i++) {
                if (typeof cur.children[i].tagName === 'string' && cur.children[i].tagName.toUpperCase() === 'LEGEND') {
                  firstLeg = cur.children[i];
                  break;
                }
              }
            }
          } catch { /* ignore */ }
          if (!firstLeg || !(firstLeg === prev || (firstLeg.contains && firstLeg.contains(el)))) return true;
        }
        prev = cur;
        cur = cur.parentElement || (cur.parentNode && cur.parentNode.nodeType === 11 ? cur.parentNode.host : null);
      }
      return false;
    };
    const safeStaticText = (el, depthLeft) => {
      if (!el || depthLeft <= 0) return '';
      if (el.nodeType === 3) return typeof el.nodeValue === 'string' ? el.nodeValue : '';
      if (el.nodeType !== 1) return '';
      const t = typeof el.tagName === 'string' ? el.tagName.toUpperCase() : '';
      if (!t || el.hidden || (el.getAttribute && el.getAttribute('aria-hidden') === 'true')) return '';
      if (SKIP.has(t)) return '';
      const ce = el.getAttribute ? el.getAttribute('contenteditable') : null;
      if (el.isContentEditable === true || (typeof ce === 'string' && /^(?:|true|plaintext-only)$/i.test(ce.trim()))) return '';
      const parts = [];
      const kids = el.childNodes;
      const len = Math.min(Number(kids && kids.length) || 0, 64);
      if (len === 0 && typeof el.textContent === 'string') return el.textContent;
      for (let i = 0; i < len; i++) {
        const piece = safeStaticText(kids[i], depthLeft - 1);
        if (piece) parts.push(piece);
      }
      return parts.join(' ');
    };
    const resolveLabelledBy = (el) => {
      const attr = el.getAttribute ? el.getAttribute('aria-labelledby') : null;
      if (typeof attr !== 'string' || !attr.trim()) return '';
      const rt = getRoot(el);
      if (!rt) return '';
      const ids = attr.trim().split(/[ \t\n\f\r]+/);
      const out = [];
      const seen = new Set();
      for (let i = 0; i < ids.length && i < 8; i++) {
        const id = ids[i];
        if (!id || seen.has(id)) continue;
        seen.add(id);
        let target = null;
        try {
          if (typeof rt.getElementById === 'function') target = rt.getElementById(id);
          else if (typeof rt.querySelector === 'function') {
            const esc = (typeof CSS !== 'undefined' && typeof CSS.escape === 'function') ? CSS.escape(id) : id.replace(/[^a-zA-Z0-9_-]/g, '\\$&');
            target = rt.querySelector('#' + esc);
          }
        } catch { target = null; }
        if (target && target !== el) {
          const txt = clean(safeStaticText(target, 8));
          if (txt) out.push(txt);
        }
      }
      return clean(out.join(' '));
    };
    const resolveControlLabel = (el, tag) => {
      if (tag !== 'INPUT' && tag !== 'TEXTAREA' && tag !== 'SELECT' && tag !== 'BUTTON') return '';
      const out = [];
      try {
        if (el.labels && el.labels.length) {
          for (let i = 0; i < el.labels.length && i < 4; i++) {
            const txt = clean(safeStaticText(el.labels[i], 8));
            if (txt) out.push(txt);
          }
          if (out.length) return clean(out.join(' '));
        }
      } catch { /* ignore */ }
      try {
        const id = el.getAttribute ? el.getAttribute('id') : '';
        if (id) {
          const rt = getRoot(el);
          if (rt && typeof rt.querySelectorAll === 'function') {
            const lbls = rt.querySelectorAll('label[for]');
            for (let i = 0; i < lbls.length && i < 32; i++) {
              if (lbls[i].getAttribute && lbls[i].getAttribute('for') === id) {
                const txt = clean(safeStaticText(lbls[i], 8));
                if (txt) out.push(txt);
              }
            }
            if (out.length) return clean(out.join(' '));
          }
        }
      } catch { /* ignore */ }
      try {
        let p = el.parentElement;
        while (p) {
          if (typeof p.tagName === 'string' && p.tagName.toUpperCase() === 'LABEL') {
            const txt = clean(safeStaticText(p, 8));
            if (txt) return txt;
            break;
          }
          p = p.parentElement;
        }
      } catch { /* ignore */ }
      return '';
    };
    const vpOnly = viewportOnly === true && typeof view.innerHeight === 'number' && view.innerHeight > 0 && typeof view.innerWidth === 'number' && view.innerWidth > 0;
    const inViewport = (el, offsetX, offsetY) => {
      if (!vpOnly) return true;
      try {
        const r = el.getBoundingClientRect && el.getBoundingClientRect();
        if (!r) return true;
        const left = r.left + offsetX, top = r.top + offsetY;
        const right = typeof r.right === 'number' ? r.right + offsetX : left + r.width;
        const bottom = typeof r.bottom === 'number' ? r.bottom + offsetY : top + r.height;
        return bottom > 0 && top < view.innerHeight && right > 0 && left < view.innerWidth;
      } catch { return true; }
    };
    // Resolve deep focused element across open Shadow DOM (Playwright MCP [active] convention).
    let activeEl = null;
    try {
      let cur = doc.activeElement;
      for (let d = 0; d < 16 && cur; d++) {
        if (cur.shadowRoot && cur.shadowRoot.activeElement && cur.shadowRoot.activeElement !== cur) {
          cur = cur.shadowRoot.activeElement;
        } else {
          break;
        }
      }
      if (cur && cur.nodeType === 1 && cur !== doc.body && cur !== doc.documentElement) activeEl = cur;
    } catch { /* unavailable */ }
    // Prioritize visible active modal dialog before background items (Playwright MCP / AutoCua).
    let activeModal = null;
    if (!scopeNode && typeof doc.querySelectorAll === 'function') {
      try {
        const modals = doc.querySelectorAll('dialog[open], [role="dialog"][aria-modal="true"], [role="alertdialog"]');
        for (let i = modals.length - 1; i >= 0; i--) {
          const m = modals[i];
          if (!m || m.hidden || (m.getAttribute && m.getAttribute('aria-hidden') === 'true')) continue;
          const ms = view.getComputedStyle(m);
          if (!ms || ms.display === 'none' || ms.visibility === 'hidden' || ms.visibility === 'collapse' || Number(ms.opacity) === 0) continue;
          const mr = m.getClientRects && m.getClientRects();
          if (mr && mr.length > 0 && Array.prototype.some.call(mr, r => r.width > 0 && r.height > 0)) {
            activeModal = m;
            break;
          }
        }
      } catch { /* ignore */ }
    }
    const stack = [{ node: root, depth: 0, textVisible: false, win: view, vpIn: true, inClickable: false, inDraggable: false, offsetX: 0, offsetY: 0 }];
    if (activeModal && activeModal !== root) {
      result.modalOpen = true;
      stack.push({ node: activeModal, depth: 0, textVisible: true, win: view, vpIn: true, inClickable: false, inDraggable: false, isModalRoot: true, offsetX: 0, offsetY: 0 });
    }
    let visited = 0;
    while (stack.length && visited++ < MAX_NODES && result.items.length < MAX_ITEMS) {
      const { node, depth, textVisible, win, vpIn, inClickable, inDraggable, isModalRoot, offsetX, offsetY } = stack.pop();
      if (!node || depth > MAX_DEPTH) continue;
      if (activeModal && node === activeModal && !isModalRoot) continue;
      try {
        if (node.nodeType === 3) {
          const text = clean(node.nodeValue);
          if (textVisible && vpIn !== false && text && !add({ type: 'text', text })) break;
          continue;
        }
        if (node.nodeType !== 1) continue;
        const tag = typeof node.tagName === 'string' ? node.tagName.toUpperCase() : '';
        if (!tag || node.hidden || node.getAttribute('aria-hidden') === 'true') continue;
        const style = (win && typeof win.getComputedStyle === 'function' ? win : view).getComputedStyle(node);
        const inputTypeRaw = tag === 'INPUT' ? String(node.getAttribute('type') || (typeof node.type === 'string' ? node.type : '')).trim().toLowerCase() : '';
        const allowZeroOpacity = tag === 'INPUT' && (inputTypeRaw === 'checkbox' || inputTypeRaw === 'radio' || inputTypeRaw === 'file');
        if (!style || style.display === 'none' || style.visibility === 'hidden' || style.visibility === 'collapse' || (!allowZeroOpacity && Number(style.opacity) === 0)) continue;
        // A zero-area box can still contain visible descendants (e.g. display:contents).
        // Require a box for the element itself, but still traverse its children.
        const rects = node.getClientRects();
        const hasBox = !!rects && rects.length > 0 && Array.prototype.some.call(rects, r => r.width > 0 && r.height > 0);
        const rawRole = node.getAttribute('role');
        const normRole = typeof rawRole === 'string' ? rawRole.trim().toLowerCase().split(/\s+/)[0] : '';
        const editableAttr = node.getAttribute('contenteditable');
        const isEditable = node.isContentEditable === true ||
          (typeof editableAttr === 'string' && /^(?:|true|plaintext-only)$/i.test(editableAttr.trim())) ||
          normRole === 'textbox' || normRole === 'searchbox';
        const isScrollable = hasBox && tag !== 'BODY' && tag !== 'HTML' &&
          typeof node.scrollHeight === 'number' && typeof node.clientHeight === 'number' &&
          node.scrollHeight > node.clientHeight + 4 &&
          (style.overflowY === 'auto' || style.overflowY === 'scroll');
        const rawTabIndex = node.getAttribute('tabindex');
        const hasTabIndex = typeof rawTabIndex === 'string' && /^\s*\d+\s*$/.test(rawTabIndex);
        const isGridCell = (tag === 'TD' || normRole === 'gridcell') &&
          typeof rawTabIndex === 'string' && /^\s*-?\d+\s*$/.test(rawTabIndex) &&
          clean(node.textContent) !== '';
        const isPointerLeaf = !inClickable && style.cursor === 'pointer' && tag !== 'BODY' && tag !== 'HTML' &&
          !SVG_GRAPHICS.has(tag) && (!node.children || node.children.length === 0);
        const isDraggable = tag !== 'BODY' && tag !== 'HTML' &&
          (node.getAttribute('draggable') === 'true' ||
            (!inDraggable && (style.cursor === 'grab' || style.cursor === 'grabbing' || style.cursor === 'move')));
        const isDropZone = tag !== 'BODY' && tag !== 'HTML' &&
          (Boolean(node.getAttribute('aria-dropeffect')) ||
            (typeof node.hasAttribute === 'function' && (node.hasAttribute('data-droppable') || node.hasAttribute('ondrop'))));
        const isInteractive = INTERACTIVE.has(tag) || INTERACTIVE_ROLES.has(normRole) ||
          isEditable || isScrollable || hasTabIndex || isGridCell || isPointerLeaf || isDraggable || isDropZone;
        const elInVp = style.display === 'contents' ? vpIn : inViewport(node, offsetX, offsetY);

        // Same-origin iframe traversal; cross-origin iframes with src emit an opaque marker.
        if (tag === 'IFRAME' && hasBox) {
          let frameBody = null;
          let frameWin = win;
          let crossOrigin = false;
          try {
            const fdoc = node.contentDocument;
            if (fdoc && fdoc.body) {
              frameBody = fdoc.body;
              frameWin = node.contentWindow || win;
            } else if (node.getAttribute('src') || node.getAttribute('srcdoc')) {
              crossOrigin = true;
            }
          } catch {
            crossOrigin = true;
          }
          if (frameBody) {
            let frameOffsetX = offsetX, frameOffsetY = offsetY;
            try {
              const frameRect = node.getBoundingClientRect();
              frameOffsetX += frameRect.left;
              frameOffsetY += frameRect.top;
            } catch { /* unable to map frame coordinates */ }
            stack.push({ node: frameBody, depth: depth + 1, textVisible: true, win: frameWin, vpIn: elInVp, inClickable: false, inDraggable: false, offsetX: frameOffsetX, offsetY: frameOffsetY });
          } else if (crossOrigin) {
            const frameItem = { type: 'element', tag: 'iframe', crossOrigin: true };
            const flabel = clean(node.getAttribute('aria-label') || node.getAttribute('title'));
            if (flabel) frameItem.label = flabel;
            if (!add(frameItem)) break;
          }
          continue;
        }

        if (isInteractive && hasBox && elInVp) {
          const item = { type: 'element', tag: tag.toLowerCase() };
          if (normRole && INTERACTIVE_ROLES.has(normRole)) item.role = normRole;
          else if (isEditable && tag !== 'INPUT' && tag !== 'TEXTAREA') item.role = 'textbox';
          if (tag === 'INPUT') {
            const rawType = node.getAttribute('type') || (typeof node.type === 'string' ? node.type : '');
            const normType = typeof rawType === 'string' ? rawType.trim().toLowerCase() : '';
            if (normType && /^[a-z-]{1,24}$/.test(normType)) item.inputType = normType;
          }
          // Accessible name: aria-label -> aria-labelledby -> associated <label>.
          // Never reads value, placeholder, href, or user-entered form state.
          const label = clean(node.getAttribute('aria-label')) || resolveLabelledBy(node) || resolveControlLabel(node, tag);
          if (label) item.label = label;
          // Visible text of non-editable controls (buttons, links, summary, ARIA widgets).
          // Falls back to inner img[alt] or svg>title for icon-only buttons/links.
          // Inputs, selects, textareas, and editable regions are skipped so form values never leak.
          if (!isEditable && (tag === 'A' || tag === 'BUTTON' || tag === 'SUMMARY' || CAPTION_ROLES.has(normRole))) {
            let caption = clip(clean(safeStaticText(node, 6)), 80);
            if (!caption && typeof node.querySelector === 'function') {
              try {
                const img = node.querySelector('img[alt]');
                if (img) caption = clip(clean(img.getAttribute('alt')), 80);
                if (!caption) {
                  const svgTitle = node.querySelector('svg title');
                  if (svgTitle) caption = clip(clean(svgTitle.textContent), 80);
                }
              } catch { /* ignore */ }
            }
            if (caption) item.caption = caption;
          } else if (tag === 'INPUT' && (item.inputType === 'submit' || item.inputType === 'button' || item.inputType === 'reset')) {
            const btnVal = clip(clean(node.getAttribute('value')), 80);
            if (btnVal) item.caption = btnVal;
          } else if (!isEditable && !isScrollable && tag !== 'INPUT' && tag !== 'TEXTAREA' && tag !== 'SELECT' && !item.label) {
            const caption = clip(clean(safeStaticText(node, 6)), 80);
            if (caption) item.caption = caption;
          }
          // Disambiguation hint when neither accessible label nor caption is present (never value).
          if (!item.label && !item.caption) {
            const hint = clip(clean(node.getAttribute('title') || node.getAttribute('data-testid') || node.getAttribute('name')), 80);
            if (hint) item.hint = hint;
          }
          if (isInertOrDisabled(node)) item.disabled = true;
          if (tag === 'INPUT' && (item.inputType === 'checkbox' || item.inputType === 'radio') && typeof node.checked === 'boolean') {
            item.checked = node.checked;
          } else {
            const ariaChecked = node.getAttribute('aria-checked');
            if (ariaChecked === 'true' || ariaChecked === 'false') item.checked = ariaChecked === 'true';
          }
          const ariaExpanded = node.getAttribute('aria-expanded');
          if (ariaExpanded === 'true' || ariaExpanded === 'false') item.expanded = ariaExpanded === 'true';
          const ariaSelected = node.getAttribute('aria-selected');
          if (ariaSelected === 'true' || ariaSelected === 'false') item.selected = ariaSelected === 'true';
          const ariaPressed = node.getAttribute('aria-pressed');
          if (ariaPressed === 'true' || ariaPressed === 'false') item.pressed = ariaPressed === 'true';
          const ariaCurrent = node.getAttribute('aria-current');
          if (typeof ariaCurrent === 'string') {
            const normCur = ariaCurrent.trim().toLowerCase();
            if (normCur && normCur !== 'false' && /^[a-z]{1,16}$/.test(normCur)) item.current = normCur;
          }
          if (node.getAttribute('aria-invalid') === 'true') item.invalid = true;
          if (node.required === true || node.getAttribute('aria-required') === 'true') item.required = true;
          if (node.readOnly === true || node.getAttribute('aria-readonly') === 'true') item.readonly = true;
          if (activeEl && node === activeEl) item.focused = true;
          if (isScrollable) item.scrollable = true;
          if (isDraggable) item.draggable = true;
          if (vpOnly) {
            try {
              const r = node.getBoundingClientRect && node.getBoundingClientRect();
              if (r && r.width > 0 && r.height > 0) {
                item.box = [Math.round(r.left + offsetX), Math.round(r.top + offsetY), Math.round(r.width), Math.round(r.height)];
              }
            } catch { /* ignore */ }
          }
          if (typeof register === 'function') {
            // A page can throw from the callback or return junk; drop the ref instead.
            try {
              const ref = register(node);
              if (typeof ref === 'string' && /^e\d{1,3}$/.test(ref)) item.ref = ref;
            } catch { /* omit ref */ }
          }
          if (!add(item)) break;
        }
        // Editable regions can contain user-entered text: omit their subtrees even after exposing the control.
        if (isEditable || SKIP.has(tag) || (isGridCell && (!node.children || node.children.length === 0))) continue;
        const childTextVisible = hasBox || (style.display === 'contents' && textVisible);
        const childInClickable = inClickable || (isInteractive && !isScrollable && !isDropZone);
        const childInDraggable = inDraggable || isDraggable;
        // Push light DOM children first (LIFO: processed after shadowRoot children).
        const children = node.childNodes;
        // Bounded even if an adversarial collection reports an enormous length.
        const length = Math.min(Number(children && children.length) || 0, MAX_NODES);
        const closedDetails = tag === 'DETAILS' && node.open !== true && !(typeof node.hasAttribute === 'function' && node.hasAttribute('open'));
        if (closedDetails) {
          for (let i = 0; i < length; i++) {
            const ch = children[i];
            if (ch && ch.nodeType === 1 && typeof ch.tagName === 'string' && ch.tagName.toUpperCase() === 'SUMMARY') {
              stack.push({ node: ch, depth: depth + 1, textVisible: childTextVisible, win, vpIn: elInVp, inClickable: childInClickable, inDraggable: childInDraggable, offsetX, offsetY });
              break;
            }
          }
        } else {
          for (let i = length - 1; i >= 0; i--) stack.push({ node: children[i], depth: depth + 1, textVisible: childTextVisible, win, vpIn: elInVp, inClickable: childInClickable, inDraggable: childInDraggable, offsetX, offsetY });
        }
        // Traverse open Shadow DOM if present.
        try {
          const shadow = node.shadowRoot;
          if (shadow && shadow.childNodes) {
            const slen = Math.min(Number(shadow.childNodes.length) || 0, MAX_NODES);
            for (let i = slen - 1; i >= 0; i--) stack.push({ node: shadow.childNodes[i], depth: depth + 1, textVisible: childTextVisible, win, vpIn: elInVp, inClickable: childInClickable, inDraggable: childInDraggable, offsetX, offsetY });
          }
        } catch { /* closed or inaccessible shadow root */ }
      } catch { /* inaccessible or poisoned node: omit its entire subtree */ }
    }
    // Anything left unvisited means the snapshot stopped early (item cap, node
    // cap or JSON budget). Flag it so the caller never mistakes a partial view
    // for the whole page; the flag only appears when truncation actually
    // happened, keeping a complete snapshot byte-for-byte unchanged.
    if (stack.length) result.truncated = true;
  } catch { /* unavailable document */ }
  return result;
}

// Generate only this fixed program; never interpolate webpage or agent input.
// The host must obtain user consent and validate lifecycle before running it.
export function buildObserveScript() {
  const constants = `const MAX_ITEMS=${MAX_ITEMS},MAX_STRING=${MAX_STRING},MAX_NODES=${MAX_NODES},MAX_DEPTH=${MAX_DEPTH},MAX_JSON=${MAX_JSON};`;
  const tags = `const SKIP=new Set(${JSON.stringify([...SKIP])}),INTERACTIVE=new Set(${JSON.stringify([...INTERACTIVE])}),INTERACTIVE_ROLES=new Set(${JSON.stringify([...INTERACTIVE_ROLES])}),CAPTION_ROLES=new Set(${JSON.stringify([...CAPTION_ROLES])}),SVG_GRAPHICS=new Set(${JSON.stringify([...SVG_GRAPHICS])});`;
  // References live only for the lifetime of the latest snapshot. Assigning the
  // array is best-effort: a hostile page may have frozen or replaced it, in which
  // case clicks report 'stale' rather than acting on an unexpected element.
  const refs = `const refs=[];const register=(node)=>{const ref='e'+refs.length;refs.push(node);return ref;};`;
  const source = observePage.toString().replace(/\r\n/g, '\n');
  return `(function(){${constants}${tags}${refs}const observePage=${source};const out=observePage(document,window,register);try{Object.freeze(refs);globalThis.${REFS_KEY}=refs;}catch{}return JSON.stringify(out);})()`;
}

export const OBSERVE_VIEWPORT_ONLY_PLACEHOLDER = '__PH_VP_ONLY__';
export const OBSERVE_SCOPE_INDEX_PLACEHOLDER = '__PH_SCOPE_IDX__';

export function buildObserveScriptTemplate() {
  const constants = `const MAX_ITEMS=${MAX_ITEMS},MAX_STRING=${MAX_STRING},MAX_NODES=${MAX_NODES},MAX_DEPTH=${MAX_DEPTH},MAX_JSON=${MAX_JSON};`;
  const tags = `const SKIP=new Set(${JSON.stringify([...SKIP])}),INTERACTIVE=new Set(${JSON.stringify([...INTERACTIVE])}),INTERACTIVE_ROLES=new Set(${JSON.stringify([...INTERACTIVE_ROLES])}),CAPTION_ROLES=new Set(${JSON.stringify([...CAPTION_ROLES])}),SVG_GRAPHICS=new Set(${JSON.stringify([...SVG_GRAPHICS])});`;
  const scopeSetup = `const prevRefs=globalThis.${REFS_KEY};const scopeIdx=${OBSERVE_SCOPE_INDEX_PLACEHOLDER};const scopeNode=(typeof scopeIdx==="number"&&scopeIdx>=0&&prevRefs&&prevRefs[scopeIdx])?prevRefs[scopeIdx]:null;`;
  const refs = `const refs=[];const register=(node)=>{const ref='e'+refs.length;refs.push(node);return ref;};`;
  const source = observePage.toString().replace(/\r\n/g, '\n');
  return `(function(){${constants}${tags}${scopeSetup}${refs}const observePage=${source};const out=observePage(document,window,register,${OBSERVE_VIEWPORT_ONLY_PLACEHOLDER},scopeNode);try{Object.freeze(refs);globalThis.${REFS_KEY}=refs;}catch{}return JSON.stringify(out);})()`;
}

// The click program is fixed: the only interpolated value is a bounded integer
// index derived from a strictly validated reference. Nothing from the page or
// the agent is concatenated into the script source.
export function buildClickScript(ref) {
  if (typeof ref !== 'string' || !/^e\d{1,3}$/.test(ref)) throw new Error('Invalid element reference');
  const index = Number(ref.slice(1));
  if (!Number.isSafeInteger(index) || index >= MAX_ITEMS) throw new Error('Invalid element reference');
  return clickScriptForIndex(index);
}
// Same fixed program, with the index left as a literal placeholder. Hosts that
// cannot import this module embed the template and substitute a validated
// integer only; never substitute page or agent text.
export const CLICK_INDEX_PLACEHOLDER = '__PH_INDEX__';

export function buildClickScriptTemplate() {
  return clickScriptForIndex(CLICK_INDEX_PLACEHOLDER);
}


// Adapted from Microsoft Playwright (domUtils.ts isElementInert, Apache-2.0) and
// Browser-Use (ax.py :disabled/[inert], MIT): checks element disabled, aria-disabled,
// ancestor inert, and ancestor <fieldset disabled> (outside its first <legend>).
const DISABLED_SNIPPET =
  'const _isDis=function(el){if(!el)return false;' +
  'if(el.disabled===true||(el.getAttribute&&el.getAttribute("aria-disabled")==="true"))return true;' +
  'try{if(typeof el.matches==="function"&&el.matches(":disabled"))return true;}catch(e){}' +
  'let prev=el,cur=el;' +
  'while(cur){' +
  'if(cur.hasAttribute&&cur.hasAttribute("inert"))return true;' +
  'if(cur!==el&&cur.getAttribute&&cur.getAttribute("aria-disabled")==="true")return true;' +
  'if(cur!==el&&typeof cur.tagName==="string"&&cur.tagName.toUpperCase()==="FIELDSET"&&(cur.disabled===true||(cur.hasAttribute&&cur.hasAttribute("disabled")))){' +
  'let leg=null;try{if(cur.children){for(let i=0;i<cur.children.length;i++){if(typeof cur.children[i].tagName==="string"&&cur.children[i].tagName.toUpperCase()==="LEGEND"){leg=cur.children[i];break;}}}}catch(e){}' +
  'if(!leg||!(leg===prev||(leg.contains&&leg.contains(el))))return true;}' +
  'prev=cur;cur=cur.parentElement||(cur.parentNode&&cur.parentNode.nodeType===11?cur.parentNode.host:null);}' +
  'return false;};';

// Adapted from Microsoft Playwright (injectedScript.ts expectHitTarget, Apache-2.0) and
// Vercel Labs agent-browser (click_point.rs ELEMENT_RELATION_BODY_JS, Apache-2.0):
// pierces open Shadow DOM roots for elementFromPoint and accepts associated <label> receivers.
const HIT_TEST_SNIPPET =
  'const _isCov=function(el,x,y){' +
  'const doc=el.ownerDocument||document;const roots=[];let cur=el;' +
  'while(cur){let r=null;if(typeof cur.getRootNode==="function"){try{r=cur.getRootNode();}catch(e){r=null;}}' +
  'if(!r){let p=cur;while(p&&p.parentNode)p=p.parentNode;r=p;}' +
  'if(!r||r===cur){roots.push(doc);break;}roots.push(r);' +
  'if(r.nodeType===9||r===doc)break;cur=r.host||null;}' +
  'if(!roots.length)roots.push(doc);' +
  'let top=null;for(let i=roots.length-1;i>=0;i--){' +
  'const rt=roots[i];if(!rt||typeof rt.elementFromPoint!=="function")continue;' +
  'let hit=null;try{hit=rt.elementFromPoint(x,y);}catch(e){hit=null;}' +
  'if(!hit)break;top=hit;if(i>0&&roots[i-1]&&hit!==roots[i-1].host)break;}' +
  'if(!top||top===el)return false;' +
  'if(el.contains&&el.contains(top))return false;' +
  'if(top.contains&&top.contains(el))return false;' +
  'try{const lbl=top.closest?top.closest("label"):(typeof top.tagName==="string"&&top.tagName.toUpperCase()==="LABEL"?top:null);' +
  'if(lbl&&(lbl.control===el||(lbl.contains&&lbl.contains(el))))return false;}catch(e){}' +
  'return true;};';

function clickScriptForIndex(index) {
  return `(function(){try{const refs=globalThis.${REFS_KEY};const el=refs&&refs[${index}];` +
    'if(!el||el.isConnected!==true)return "stale";' +
    DISABLED_SNIPPET +
    'if(_isDis(el))return "disabled";' +
    'const rects=el.getClientRects();if(!rects||rects.length===0)return "hidden";' +
    'const win=(el.ownerDocument&&el.ownerDocument.defaultView)||globalThis;' +
    'let style=null;try{style=win.getComputedStyle?win.getComputedStyle(el):null;}catch(e){style=null;}' +
    'const _ctag=(el.tagName||"").toUpperCase();const _ctype=_ctag==="INPUT"?(el.type||"").toLowerCase():"";' +
    'const _allowZ=_ctag==="INPUT"&&(_ctype==="checkbox"||_ctype==="radio"||_ctype==="file");' +
    'if(style&&(style.display==="none"||style.visibility==="hidden"||style.visibility==="collapse"||(!_allowZ&&style.opacity!==undefined&&style.opacity!==""&&Number(style.opacity)===0)))return "hidden";' +
    'const measure=()=>{const r=el.getBoundingClientRect();const x=r.left+r.width/2,y=r.top+r.height/2;' +
    'return {x:x,y:y,ok:x>=0&&y>=0&&x<=win.innerWidth&&y<=win.innerHeight};};' +
    'let p=measure();' +
    'if(!p.ok){try{el.scrollIntoView({block:"center",inline:"center"});}catch(e){}p=measure();}' +
    'if(!p.ok)return "offscreen";' +
    HIT_TEST_SNIPPET +
    'if(_isCov(el,p.x,p.y))return "covered";' +
    'try{if(typeof el.focus==="function")el.focus({preventScroll:true});}catch(e){try{el.focus();}catch(e2){}}' +
    'if(typeof el.click==="function")el.click();' +
    'else if(typeof el.dispatchEvent==="function")el.dispatchEvent(new MouseEvent("click",{bubbles:true,cancelable:true,composed:true,clientX:p.x,clientY:p.y}));' +
    'else return "stale";' +
    'return "clicked";}catch(e){return "error";}})()';
}

// Double-click: dispatches full pointer/mouse click sequence twice followed by dblclick.
export function buildDblClickScript(ref) {
  return dblClickScriptForIndex(validateRef(ref));
}

export function buildDblClickScriptTemplate() {
  return dblClickScriptForIndex(INDEX_PLACEHOLDER);
}

function dblClickScriptForIndex(index) {
  return `(function(){try{const refs=globalThis.${REFS_KEY};const el=refs&&refs[${index}];` +
    'if(!el||el.isConnected!==true)return "stale";' +
    DISABLED_SNIPPET +
    'if(_isDis(el))return "disabled";' +
    'const rects=el.getClientRects();if(!rects||rects.length===0)return "hidden";' +
    'const win=(el.ownerDocument&&el.ownerDocument.defaultView)||globalThis;' +
    'let style=null;try{style=win.getComputedStyle?win.getComputedStyle(el):null;}catch(e){style=null;}' +
    'if(style&&(style.display==="none"||style.visibility==="hidden"||style.visibility==="collapse"||(style.opacity!==undefined&&style.opacity!==""&&Number(style.opacity)===0)))return "hidden";' +
    'const measure=()=>{const r=el.getBoundingClientRect();const x=r.left+r.width/2,y=r.top+r.height/2;' +
    'return {x:x,y:y,ok:x>=0&&y>=0&&x<=win.innerWidth&&y<=win.innerHeight};};' +
    'let p=measure();' +
    'if(!p.ok){try{el.scrollIntoView({block:"center",inline:"center"});}catch(e){}p=measure();}' +
    'if(!p.ok)return "offscreen";' +
    HIT_TEST_SNIPPET +
    'if(_isCov(el,p.x,p.y))return "covered";' +
    'const o1={bubbles:true,cancelable:true,composed:true,clientX:p.x,clientY:p.y,detail:1};' +
    'const o2={bubbles:true,cancelable:true,composed:true,clientX:p.x,clientY:p.y,detail:2};' +
    'el.dispatchEvent(new MouseEvent("mousedown",o1));el.dispatchEvent(new MouseEvent("mouseup",o1));el.dispatchEvent(new MouseEvent("click",o1));' +
    'el.dispatchEvent(new MouseEvent("mousedown",o2));el.dispatchEvent(new MouseEvent("mouseup",o2));el.dispatchEvent(new MouseEvent("click",o2));' +
    'el.dispatchEvent(new MouseEvent("dblclick",o2));' +
    'return "dblclicked";}catch(e){return "error";}})()';
}

// ---------------------------------------------------------------------------
// Checkbox / radio / ARIA switch toggling.
// ---------------------------------------------------------------------------

export const CHECKED_PLACEHOLDER = '__PH_CHECKED__';

export function buildCheckScript(ref, checked) {
  const index = validateRef(ref);
  if (typeof checked !== 'boolean') throw new Error('Invalid checked state');
  return checkScriptFor(index, checked ? 'true' : 'false');
}

export function buildCheckScriptTemplate() {
  return checkScriptFor(INDEX_PLACEHOLDER, CHECKED_PLACEHOLDER);
}

function checkScriptFor(index, desired) {
  return `(function(){try{const refs=globalThis.${REFS_KEY};const el=refs&&refs[${index}];` +
    'if(!el||el.isConnected!==true)return "stale";' +
    DISABLED_SNIPPET +
    'if(_isDis(el))return "disabled";' +
    'const rects=el.getClientRects();if(!rects||rects.length===0)return "hidden";' +
    'const win=(el.ownerDocument&&el.ownerDocument.defaultView)||globalThis;' +
    'let style=null;try{style=win.getComputedStyle?win.getComputedStyle(el):null;}catch(e){style=null;}' +
    'const tag=(el.tagName||"").toUpperCase();' +
    'const type=tag==="INPUT"?(el.type||"").toLowerCase():"";' +
    'const _allowZ=tag==="INPUT"&&(type==="checkbox"||type==="radio");' +
    'if(style&&(style.display==="none"||style.visibility==="hidden"||style.visibility==="collapse"||(!_allowZ&&style.opacity!==undefined&&style.opacity!==""&&Number(style.opacity)===0)))return "hidden";' +
    'const role=el.getAttribute?String(el.getAttribute("role")||"").trim().toLowerCase():"";' +
    'const nativeCheck=tag==="INPUT"&&(type==="checkbox"||type==="radio");' +
    'const ariaCheck=role==="checkbox"||role==="switch"||role==="radio";' +
    'if(!nativeCheck&&!ariaCheck)return "not_checkable";' +
    'const want=' + desired + ';' +
    'const cur=nativeCheck?Boolean(el.checked):(el.getAttribute("aria-checked")==="true");' +
    'if(cur===want)return want?"already_checked":"already_unchecked";' +
    'if(nativeCheck&&type==="radio"&&!want)return "not_checkable";' +
    'const measure=()=>{const r=el.getBoundingClientRect();const x=r.left+r.width/2,y=r.top+r.height/2;' +
    'return {x:x,y:y,ok:x>=0&&y>=0&&x<=win.innerWidth&&y<=win.innerHeight};};' +
    'let p=measure();' +
    'if(!p.ok){try{el.scrollIntoView({block:"center",inline:"center"});}catch(e){}p=measure();}' +
    'if(!p.ok)return "offscreen";' +
    HIT_TEST_SNIPPET +
    'if(_isCov(el,p.x,p.y))return "covered";' +
    'el.click();' +
    'const after=nativeCheck?Boolean(el.checked):(el.getAttribute("aria-checked")==="true");' +
    'return after===want?(want?"checked":"unchecked"):"rewritten";' +
    '}catch(e){return "error";}})()';
}

// ---------------------------------------------------------------------------
// Drag-and-drop (HTML5 DnD + Pointer/Mouse interpolated movement).
// ---------------------------------------------------------------------------

export const FROM_INDEX_PLACEHOLDER = '__PH_FROM_INDEX__';
export const TO_INDEX_PLACEHOLDER = '__PH_TO_INDEX__';

export function buildDragScript(fromRef, toRef) {
  return dragScriptFor(validateRef(fromRef), validateRef(toRef));
}

export function buildDragScriptTemplate() {
  return dragScriptFor(FROM_INDEX_PLACEHOLDER, TO_INDEX_PLACEHOLDER);
}

function dragScriptFor(fromIndex, toIndex) {
  return `(function(){try{const refs=globalThis.${REFS_KEY};const src=refs&&refs[${fromIndex}];const dst=refs&&refs[${toIndex}];` +
    'if(!src||src.isConnected!==true||!dst||dst.isConnected!==true)return "stale";' +
    DISABLED_SNIPPET +
    'if(_isDis(src)||_isDis(dst))return "disabled";' +
    'const sr=src.getClientRects(),dr=dst.getClientRects();if(!sr||!sr.length||!dr||!dr.length)return "hidden";' +
    'try{src.scrollIntoView({block:"center",inline:"center"});}catch(e){}' +
    'const a=src.getBoundingClientRect(),b=dst.getBoundingClientRect();' +
    'const sx=a.left+a.width/2,sy=a.top+a.height/2,dx=b.left+b.width/2,dy=b.top+b.height/2;' +
    'let dt=null;try{dt=typeof DataTransfer==="function"?new DataTransfer():null;}catch(e){dt=null;}' +
    'const m=(t,x,y)=>new MouseEvent(t,{bubbles:true,cancelable:true,composed:true,clientX:x,clientY:y,buttons:t==="mouseup"?0:1});' +
    'const p=(t,x,y)=>typeof PointerEvent==="function"?new PointerEvent(t,{bubbles:true,cancelable:true,composed:true,clientX:x,clientY:y,pointerId:1,isPrimary:true,buttons:t==="pointerup"?0:1}):m(t.replace("pointer","mouse"),x,y);' +
    'const d=(t,x,y)=>typeof DragEvent==="function"?new DragEvent(t,{bubbles:true,cancelable:true,composed:true,clientX:x,clientY:y,dataTransfer:dt}):m(t,x,y);' +
    'src.dispatchEvent(p("pointerdown",sx,sy));src.dispatchEvent(m("mousedown",sx,sy));src.dispatchEvent(d("dragstart",sx,sy));' +
    'const steps=4;for(let i=1;i<=steps;i++){const mx=sx+(dx-sx)*i/steps,my=sy+(dy-sy)*i/steps;' +
    'dst.dispatchEvent(p("pointermove",mx,my));dst.dispatchEvent(m("mousemove",mx,my));}' +
    'dst.dispatchEvent(d("dragenter",dx,dy));dst.dispatchEvent(d("dragover",dx,dy));dst.dispatchEvent(d("drop",dx,dy));' +
    'src.dispatchEvent(d("dragend",dx,dy));dst.dispatchEvent(p("pointerup",dx,dy));dst.dispatchEvent(m("mouseup",dx,dy));' +
    'return "dragged";}catch(e){return "error";}})()';
}

// ---------------------------------------------------------------------------
// Scrollable container scrolling (for modals, sidebars, tables).
// ---------------------------------------------------------------------------

export const SCROLL_OFFSET_PLACEHOLDER = '__PH_SCROLL_OFFSET__';

export function buildScrollElementScript(ref, direction) {
  const index = validateRef(ref);
  if (direction !== 'up' && direction !== 'down') throw new Error('Invalid scroll direction');
  return scrollElementScriptFor(index, direction === 'up' ? -400 : 400);
}

export function buildScrollElementScriptTemplate() {
  return scrollElementScriptFor(INDEX_PLACEHOLDER, SCROLL_OFFSET_PLACEHOLDER);
}

function scrollElementScriptFor(index, offset) {
  return `(function(){try{const refs=globalThis.${REFS_KEY};const el=refs&&refs[${index}];` +
    'if(!el||el.isConnected!==true)return "stale";' +
    'const rects=el.getClientRects();if(!rects||rects.length===0)return "hidden";' +
    'if(typeof el.scrollHeight!=="number"||typeof el.clientHeight!=="number"||el.scrollHeight<=el.clientHeight+1)return "not_scrollable";' +
    'const next=Math.max(0,Math.min(el.scrollHeight-el.clientHeight,(el.scrollTop||0)+(' + offset + ')));' +
    'if(typeof el.scrollTo==="function"){try{el.scrollTo({left:0,top:next,behavior:"instant"});}catch(e){el.scrollTo(0,next);}}else el.scrollTop=next;' +
    'return "scrolled";}catch(e){return "error";}})()';
}

// ---------------------------------------------------------------------------
// Synchronous wait-condition probe (polled by host until ready or timeout).
// ---------------------------------------------------------------------------

export const WAIT_MODE_PLACEHOLDER = '__PH_WAIT_MODE__';
export const ALLOWED_WAIT_MODES = Object.freeze(['dom_idle', 'text', 'url']);

export function validateWaitMode(mode) {
  if (typeof mode !== 'string' || !ALLOWED_WAIT_MODES.includes(mode)) throw new Error('Invalid wait mode');
  return mode;
}

export function buildWaitProbeScript(mode, base64 = '') {
  validateWaitMode(mode);
  if (mode === 'dom_idle') {
    if (base64 !== '') throw new Error('dom_idle does not take a value');
  } else {
    if (typeof base64 !== 'string' || !base64 || !/^[A-Za-z0-9+/]*={0,2}$/.test(base64) || base64.length > MAX_TEXT * 4) {
      throw new Error('Invalid wait value');
    }
  }
  return waitProbeScriptFor(mode, base64);
}

export function buildWaitProbeScriptTemplate() {
  return waitProbeScriptFor(WAIT_MODE_PLACEHOLDER, TEXT_PLACEHOLDER);
}

function waitProbeScriptFor(mode, base64) {
  return '(function(){try{' +
    'const mode="' + mode + '";' +
    'if(mode==="dom_idle"){' +
    'if(document.readyState!=="complete")return "pending";' +
    'const now=Date.now();' +
    'if(!globalThis.__phMutObs&&typeof MutationObserver==="function"&&document.documentElement){' +
    'globalThis.__phLastMut=now;' +
    'try{const styled=typeof WeakMap==="function"?new WeakMap():null;' +
    'const o=new MutationObserver(function(records){const t=Date.now();let real=!Array.isArray(records)||records.length===0;' +
    'if(Array.isArray(records)){for(let i=0;i<records.length;i++){const r=records[i];' +
    'if(r&&r.attributeName&&r.target&&typeof r.target.getAttribute==="function"&&r.oldValue===r.target.getAttribute(r.attributeName))continue;' +
    'if(!r||r.attributeName!=="style"){real=true;break;}' +
    'if(!styled||(t-(styled.get(r.target)||-1e9))>200){real=true;}' +
    'if(styled&&r.target)styled.set(r.target,t);}}' +
    'if(real)globalThis.__phLastMut=t;});' +
    'o.observe(document.documentElement,{subtree:true,childList:true,attributes:true,attributeOldValue:true,characterData:true});' +
    'globalThis.__phMutObs=o;}catch(e){}}' +
    'const last=typeof globalThis.__phLastMut==="number"?globalThis.__phLastMut:0;' +
    'if((now-last)>=450){try{if(globalThis.__phMutObs){if(typeof globalThis.__phMutObs.disconnect==="function")globalThis.__phMutObs.disconnect();globalThis.__phMutObs=null;}}catch(e){}return "ready";}' +
    'return "pending";}' +
    decodeSnippet(base64) +
    'if(mode==="url"){return String(location.href||"").indexOf(text)>=0?"ready":"pending";}' +
    'if(mode==="text"){const body=document.body;const raw=body&&typeof body.innerText==="string"?body.innerText:(body&&typeof body.textContent==="string"?body.textContent:"");' +
    'if(raw.indexOf(text)>=0)return "ready";' +
    'if(body){const st=[body];let vis=0;while(st.length&&vis++<2000){const n=st.pop();if(!n)continue;' +
    'try{if(n.shadowRoot){const sraw=typeof n.shadowRoot.textContent==="string"?n.shadowRoot.textContent:"";if(sraw.indexOf(text)>=0)return "ready";' +
    'const sc=n.shadowRoot.children;if(sc){for(let i=Math.min(sc.length,200)-1;i>=0;i--)st.push(sc[i]);}}}catch(e){}' +
    'try{if(typeof n.tagName==="string"&&n.tagName.toUpperCase()==="IFRAME"&&n.contentDocument&&n.contentDocument.body){' +
    'const fb=n.contentDocument.body;const fraw=typeof fb.innerText==="string"?fb.innerText:(typeof fb.textContent==="string"?fb.textContent:"");' +
    'if(fraw.indexOf(text)>=0)return "ready";st.push(fb);}}catch(e){}' +
    'try{const ch=n.children;if(ch){for(let i=Math.min(ch.length,200)-1;i>=0;i--)st.push(ch[i]);}}catch(e){}}}' +
    'return "pending";}' +
    'return "error";}catch(e){return "error";}})()';
}

// ---------------------------------------------------------------------------
// Text entry, key presses and select options.
//
// Semantics follow agent-browser / playwright-mcp: fill clears before entering,
// type appends; both refuse elements that cannot take text instead of reporting
// success. After acting, the value is read back: a page that rewrites or
// truncates it is reported by STATUS ONLY (never by echoing field content).
//
// Text is carried as base64. The program source is fixed apart from a bounded
// integer index, a base64 literal ([A-Za-z0-9+/=]) and an enum word; no page or
// agent text is ever concatenated as code.
// ---------------------------------------------------------------------------

export const MAX_TEXT = 512;
export const INDEX_PLACEHOLDER = '__PH_INDEX__';
export const TEXT_PLACEHOLDER = '__PH_B64__';
export const MODE_PLACEHOLDER = '__PH_MODE__';
export const KEY_PLACEHOLDER = '__PH_KEY__';

// Printable text keys plus the editing/navigation keys and modifier combos an agent needs.
export const ALLOWED_KEYS = Object.freeze([
  'Enter', 'Tab', 'Shift+Tab', 'Escape', 'Backspace', 'Delete', 'Home', 'End',
  'PageUp', 'PageDown', 'ArrowUp', 'ArrowDown', 'ArrowLeft', 'ArrowRight', 'Space',
  'Control+a', 'Control+c', 'Control+v', 'Control+x', 'Control+z', 'Control+k',
  'Meta+a', 'Meta+c', 'Meta+v', 'Meta+k'
]);

// Inputs that can never take free text (mirrors agent-browser's not_editable).
const NON_TEXT_INPUT_TYPES = ['checkbox', 'radio', 'file', 'hidden', 'image', 'button',
  'submit', 'reset', 'range', 'color', 'date', 'time', 'datetime-local', 'month', 'week'];

export function validateRef(ref) {
  if (typeof ref !== 'string' || !/^e\d{1,3}$/.test(ref)) throw new Error('Invalid element reference');
  const index = Number(ref.slice(1));
  if (!Number.isSafeInteger(index) || index >= MAX_ITEMS) throw new Error('Invalid element reference');
  return index;
}

export function validateText(text) {
  if (typeof text !== 'string') throw new Error('Invalid text');
  if (text.length > MAX_TEXT) throw new Error('Text too long');
  // Reject C0/C1 controls; newline and tab stay allowed for multi-line fields.
  if (/[\u0000-\u0008\u000B\u000C\u000E-\u001F\u007F-\u009F]/.test(text)) throw new Error('Text contains control characters');
  return text;
}

export function validateKey(key) {
  if (typeof key !== 'string' || !ALLOWED_KEYS.includes(key)) throw new Error('Unsupported key');
  return key;
}

export function encodeText(text) {
  validateText(text);
  return Buffer.from(text, 'utf8').toString('base64');
}

function decodeSnippet(placeholder) {
  // Self-contained base64 -> UTF-8 decoder: does not call global atob/TextDecoder
  // so hostile page overrides cannot intercept entered text.
  return 'const _abc="ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";' +
    'const _s="' + placeholder + '";const _b=[];' +
    'for(let _i=0;_i<_s.length;_i+=4){' +
    'const _a=_abc.indexOf(_s.charAt(_i)),_c=_abc.indexOf(_s.charAt(_i+1)),' +
    '_d=_abc.indexOf(_s.charAt(_i+2)),_e=_abc.indexOf(_s.charAt(_i+3));' +
    'if(_a<0||_c<0)break;_b.push((_a<<2)|(_c>>4));' +
    'if(_d>=0){_b.push(((_c&15)<<4)|(_d>>2));if(_e>=0)_b.push(((_d&3)<<6)|_e);}}' +
    'let text="";for(let _j=0;_j<_b.length;){' +
    'const _x=_b[_j++];' +
    'if(_x<128){text+=String.fromCharCode(_x);}' +
    'else if((_x&0xE0)===0xC0){text+=String.fromCharCode(((_x&31)<<6)|(_b[_j++]&63));}' +
    'else if((_x&0xF0)===0xE0){text+=String.fromCharCode(((_x&15)<<12)|((_b[_j++]&63)<<6)|(_b[_j++]&63));}' +
    'else{const _cp=(((_x&7)<<18)|((_b[_j++]&63)<<12)|((_b[_j++]&63)<<6)|(_b[_j++]&63))-0x10000;' +
    'text+=String.fromCharCode(0xD800+(_cp>>10),0xDC00+(_cp&0x3FF));}}';
}

export function buildInputScript(ref, base64, mode) {
  const index = validateRef(ref);
  // MAX_TEXT counts UTF-16 units; the worst case is 3 UTF-8 bytes per unit
  // (BMP characters such as Chinese), which base64 expands by 4/3 → 4 chars
  // per unit. A tighter bound silently rejected 385-512 Chinese characters.
  if (typeof base64 !== 'string' || !/^[A-Za-z0-9+/]*={0,2}$/.test(base64) || base64.length > MAX_TEXT * 4) {
    throw new Error('Invalid encoded text');
  }
  if (mode !== 'fill' && mode !== 'type') throw new Error('Invalid input mode');
  return inputScriptFor(index, base64, mode);
}

export function buildInputScriptTemplate() {
  return inputScriptFor(INDEX_PLACEHOLDER, TEXT_PLACEHOLDER, MODE_PLACEHOLDER);
}

function inputScriptFor(index, base64, mode) {
  return '(function(){try{' +
    'const refs=globalThis.' + REFS_KEY + ';const el=refs&&refs[' + index + '];' +
    'if(!el||el.isConnected!==true)return "stale";' +
    'const tag=(el.tagName||"").toUpperCase();' +
    DISABLED_SNIPPET +
    'if(_isDis(el))return "disabled";' +
    'const ceAttr=el.getAttribute?el.getAttribute("contenteditable"):null;' +
    'const isCE=el.isContentEditable===true||(typeof ceAttr==="string"&&/^(?:|true|plaintext-only)$/i.test(ceAttr.trim()));' +
    'let editable=false;' +
    'if(tag==="TEXTAREA")editable=true;' +
    'else if(tag==="INPUT"){const t=(el.type||"text").toLowerCase();' +
    'if(' + JSON.stringify(NON_TEXT_INPUT_TYPES) + '.indexOf(t)>=0)return "not_editable";editable=true;}' +
    'else if(isCE)editable=true;' +
    'if(!editable)return "not_editable";' +
    'if(el.readOnly===true||(el.getAttribute&&el.getAttribute("aria-readonly")==="true"))return "readonly";' +
    decodeSnippet(base64) +
    'el.focus();' +
    'const mode="' + mode + '";' +
    // Rich-text / contenteditable branch (ProseMirror, Slate, Quill, CKEditor, etc.).
    'if(isCE){' +
    'const cur=typeof el.textContent==="string"?el.textContent:"";' +
    'const expected=mode==="fill"?text:cur+text;' +
    'if(expected.length>4096)return "too_long";' +
    'const doc=el.ownerDocument||document;' +
    'let usedExec=false;' +
    'try{if(doc&&typeof doc.createRange==="function"&&typeof globalThis.getSelection==="function"){' +
    'const sel=globalThis.getSelection();const r=doc.createRange();r.selectNodeContents(el);' +
    'if(mode==="type")r.collapse(false);sel.removeAllRanges();sel.addRange(r);' +
    'if(typeof doc.execCommand==="function"){usedExec=doc.execCommand("insertText",false,text)===true;}}}catch(e){usedExec=false;}' +
    'if(!usedExec){' +
    'try{if(typeof InputEvent==="function")el.dispatchEvent(new InputEvent("beforeinput",{bubbles:true,cancelable:true,composed:true,inputType:"insertText",data:text}));}catch(e){}' +
    'el.textContent=expected;' +
    'el.dispatchEvent(new Event("input",{bubbles:true,composed:true}));' +
    'if(mode==="type"&&text.length>0&&typeof KeyboardEvent==="function"){try{for(let _k=0;_k<text.length;_k++){el.dispatchEvent(new KeyboardEvent("keyup",{key:text.charAt(_k),bubbles:true,cancelable:true,composed:true}));}}catch(e){}}' +
    'el.dispatchEvent(new Event("change",{bubbles:true}));}' +
    'const after=typeof el.textContent==="string"?el.textContent:"";' +
    'if(after===expected)return mode==="fill"?"filled":"typed";' +
    'if(expected.indexOf(after)===0&&after.length<expected.length)return "truncated";' +
    'return "rewritten";}' +
    'const current=typeof el.value==="string"?el.value:"";' +
    'const expected=mode==="fill"?text:current+text;' +
    'if(expected.length>4096)return "too_long";' +
    // maxlength applies to user input, but assigning .value bypasses it. An
    // agent tool must not stuff an over-long value into a field the page (and
    // its server) expects to be bounded; truncate here and report it.
    'let value=expected;' +
    'try{const ml=Number(el.maxLength);if((tag==="INPUT"||tag==="TEXTAREA")&&Number.isFinite(ml)&&ml>=0&&value.length>ml){' +
    'value=value.slice(0,ml);if(value.length>0&&/^[\\uD800-\\uDBFF]$/.test(value.charAt(value.length-1)))value=value.slice(0,-1);}}catch(e){}' +
    'const win=(el.ownerDocument&&el.ownerDocument.defaultView)||globalThis;' +
    'const proto=tag==="TEXTAREA"?(win.HTMLTextAreaElement||globalThis.HTMLTextAreaElement).prototype:(win.HTMLInputElement||globalThis.HTMLInputElement).prototype;' +
    'let setter=null;try{const d=Object.getOwnPropertyDescriptor(proto,"value");setter=d&&d.set?d.set:null;}catch(e){setter=null;}' +
    // React/Vue controlled inputs track the native setter, not el.value = x.
    'if(mode==="fill"){if(setter)setter.call(el,"");else el.value="";' +
    'el.dispatchEvent(new Event("input",{bubbles:true,composed:true}));}' +
    'if(setter)setter.call(el,value);else el.value=value;' +
    'el.dispatchEvent(new Event("input",{bubbles:true,composed:true}));' +
    'if(mode==="type"&&text.length>0&&typeof KeyboardEvent==="function"){try{for(let _k=0;_k<text.length;_k++){el.dispatchEvent(new KeyboardEvent("keyup",{key:text.charAt(_k),bubbles:true,cancelable:true,composed:true}));}}catch(e){}}' +
    'el.dispatchEvent(new Event("change",{bubbles:true}));' +
    // Read back without echoing field content: only status, never the value.
    'const after=typeof el.value==="string"?el.value:"";' +
    'if(after===value)return value.length<expected.length?"truncated":(mode==="fill"?"filled":"typed");' +
    'if(value.indexOf(after)===0&&after.length<value.length)return "truncated";' +
    'return "rewritten";' +
    '}catch(e){return "error";}})()';
}

export function buildPressScript(key) {
  validateKey(key);
  return pressScriptFor(key);
}

export function buildPressScriptTemplate() {
  return pressScriptFor(KEY_PLACEHOLDER);
}

function pressScriptFor(key) {
  return '(function(){try{' +
    'const raw="' + key + '";' +
    'let el=document.activeElement;' +
    'for(let d=0;d<16&&el;d++){' +
    'if(el.shadowRoot&&el.shadowRoot.activeElement){el=el.shadowRoot.activeElement;continue;}' +
    'try{if(el.contentDocument&&el.contentDocument.activeElement){el=el.contentDocument.activeElement;continue;}}catch(e){}' +
    'break;}' +
    'if(!el)return "no_focus";' +
    'const parts=raw.split("+");' +
    'const base=parts[parts.length-1];' +
    'const ctrlKey=parts.indexOf("Control")>=0;' +
    'const shiftKey=parts.indexOf("Shift")>=0;' +
    'const metaKey=parts.indexOf("Meta")>=0;' +
    'const altKey=parts.indexOf("Alt")>=0;' +
    'const KM={Enter:["Enter","Enter",13],Tab:["Tab","Tab",9],Escape:["Escape","Escape",27],' +
    'Backspace:["Backspace","Backspace",8],Delete:["Delete","Delete",46],' +
    'Home:["Home","Home",36],End:["End","End",35],PageUp:["PageUp","PageUp",33],PageDown:["PageDown","PageDown",34],' +
    'ArrowUp:["ArrowUp","ArrowUp",38],ArrowDown:["ArrowDown","ArrowDown",40],' +
    'ArrowLeft:["ArrowLeft","ArrowLeft",37],ArrowRight:["ArrowRight","ArrowRight",39],' +
    'Space:[" ","Space",32],' +
    'a:["a","KeyA",65],c:["c","KeyC",67],k:["k","KeyK",75],v:["v","KeyV",86],x:["x","KeyX",88],z:["z","KeyZ",90]};' +
    'const km=KM[base]||[base,base,0];' +
    'const doc=el.ownerDocument||document;const win=(doc&&doc.defaultView)||globalThis;' +
    'const opts={key:km[0],code:km[1],keyCode:km[2],which:km[2],ctrlKey:ctrlKey,shiftKey:shiftKey,metaKey:metaKey,altKey:altKey,bubbles:true,cancelable:true,composed:true};' +
    'const kd=new KeyboardEvent("keydown",opts);el.dispatchEvent(kd);' +
    'el.dispatchEvent(new KeyboardEvent("keypress",opts));' +
    'el.dispatchEvent(new KeyboardEvent("keyup",opts));' +
    // Select-all compensation for Control+a / Meta+a.
    'if((ctrlKey||metaKey)&&base.toLowerCase()==="a"&&!kd.defaultPrevented){try{' +
    'if(typeof el.select==="function")el.select();' +
    'else if(typeof win.getSelection==="function"&&typeof doc.createRange==="function"){' +
    'const r=doc.createRange();r.selectNodeContents(el);const s=win.getSelection();s.removeAllRanges();s.addRange(r);}' +
    '}catch(e){}}' +
    // Backspace / Delete compensation on editable controls when keydown was not cancelled.
    'if((base==="Backspace"||base==="Delete")&&!ctrlKey&&!metaKey&&!altKey&&!kd.defaultPrevented){try{' +
    'const tag=typeof el.tagName==="string"?el.tagName.toUpperCase():"";' +
    'if((tag==="INPUT"||tag==="TEXTAREA")&&!el.readOnly&&!el.disabled){' +
    'const v=String(el.value||"");' +
    'const s=typeof el.selectionStart==="number"?el.selectionStart:v.length;' +
    'const e=typeof el.selectionEnd==="number"?el.selectionEnd:v.length;' +
    'let nv=v,pos=s;' +
    'if(s!==e){nv=v.slice(0,s)+v.slice(e);pos=s;}' +
    'else if(base==="Backspace"&&s>0){nv=v.slice(0,s-1)+v.slice(s);pos=s-1;}' +
    'else if(base==="Delete"&&s<v.length){nv=v.slice(0,s)+v.slice(s+1);pos=s;}' +
    'if(nv!==v){const proto=tag==="TEXTAREA"?(win.HTMLTextAreaElement||globalThis.HTMLTextAreaElement).prototype:(win.HTMLInputElement||globalThis.HTMLInputElement).prototype;' +
    'const setter=Object.getOwnPropertyDescriptor(proto,"value")?.set;' +
    'if(setter)setter.call(el,nv);else el.value=nv;' +
    'try{if(typeof el.setSelectionRange==="function")el.setSelectionRange(pos,pos);}catch(e2){}' +
    'el.dispatchEvent(new Event("input",{bubbles:true,composed:true}));}}' +
    'else if(el.isContentEditable&&typeof doc.execCommand==="function"){doc.execCommand(base==="Delete"?"forwardDelete":"delete");}' +
    '}catch(e){}}' +
    // Synthetic KeyEvents cannot trigger native default actions. For Tab/Shift+Tab
    // advance or reverse focus through the document-order focusable list explicitly.
    'if(base==="Tab"&&!kd.defaultPrevented){try{' +
    'const sel=\'a[href],button,input,textarea,select,[contenteditable="true"],[tabindex]\';' +
    'const list=Array.prototype.slice.call(doc.querySelectorAll(sel));' +
    'const focusable=list.filter(function(n){try{if(n.disabled||n.hidden||n.tabIndex<0)return false;' +
    'const r=n.getBoundingClientRect();return r.width>0&&r.height>0;}catch(e){return false;}});' +
    'if(focusable.length>0){const at=focusable.indexOf(doc.activeElement);' +
    'const step=shiftKey?-1:1;' +
    'focusable[(at+step+focusable.length)%focusable.length].focus();}' +
    '}catch(e){}}' +
    // Space default activation on focused checkboxes, radios, switches, and buttons.
    'if(base==="Space"&&!ctrlKey&&!metaKey&&!altKey&&!kd.defaultPrevented){try{' +
    'const tag=typeof el.tagName==="string"?el.tagName.toUpperCase():"";' +
    'const tp=tag==="INPUT"?String(el.type||"").toLowerCase():"";' +
    'const rl=el.getAttribute?String(el.getAttribute("role")||"").trim().toLowerCase():"";' +
    'if((tag==="BUTTON"||(tag==="INPUT"&&(tp==="checkbox"||tp==="radio"||tp==="button"||tp==="submit"))||' +
    'rl==="checkbox"||rl==="switch"||rl==="radio"||rl==="button")&&typeof el.click==="function")el.click();' +
    '}catch(e){}}' +
    'if(base==="Enter"&&!ctrlKey&&!metaKey&&!altKey&&!kd.defaultPrevented){let form=null;try{form=el.form||(el.closest?el.closest("form"):null);}catch(e){form=null;}' +
    'if(form&&typeof form.requestSubmit==="function"){form.requestSubmit();return "submitted";}' +
    'try{const tag=typeof el.tagName==="string"?el.tagName.toUpperCase():"";' +
    'const rl=el.getAttribute?String(el.getAttribute("role")||"").trim().toLowerCase():"";' +
    'if((tag==="A"||tag==="BUTTON"||tag==="SUMMARY"||rl==="button"||rl==="link"||rl==="menuitem")&&typeof el.click==="function")el.click();}catch(e){}}' +
    'return "pressed";' +
    '}catch(e){return "error";}})()';
}

export function buildSelectScript(ref, base64) {
  const index = validateRef(ref);
  if (typeof base64 !== 'string' || !/^[A-Za-z0-9+/]*={0,2}$/.test(base64) || base64.length > MAX_TEXT * 4) {
    throw new Error('Invalid encoded value');
  }
  return selectScriptFor(index, base64);
}

export function buildSelectScriptTemplate() {
  return selectScriptFor(INDEX_PLACEHOLDER, TEXT_PLACEHOLDER);
}

// Hover: dispatch pointer-hover events at the element centre so menus and
// preview popovers that open on mouseenter become visible to a follow-up
// observe. Synthetic hover does not move the real cursor, so pages that rely on
// mousemove coordinates are only partially served; the fixed status word makes
// that explicit rather than claiming success.
export function buildHoverScript(ref) {
  return hoverScriptFor(validateRef(ref));
}

export function buildHoverScriptTemplate() {
  return hoverScriptFor(INDEX_PLACEHOLDER);
}

function hoverScriptFor(index) {
  return '(function(){try{' +
    'const refs=globalThis.' + REFS_KEY + ';const el=refs&&refs[' + index + '];' +
    'if(!el||el.isConnected!==true)return "stale";' +
    'const rects=el.getClientRects();if(!rects||rects.length===0)return "hidden";' +
    'const win=(el.ownerDocument&&el.ownerDocument.defaultView)||globalThis;' +
    'let style=null;try{style=win.getComputedStyle?win.getComputedStyle(el):null;}catch(e){style=null;}' +
    'if(style&&(style.display==="none"||style.visibility==="hidden"||style.visibility==="collapse"||(style.opacity!==undefined&&style.opacity!==""&&Number(style.opacity)===0)))return "hidden";' +
    'const rect=el.getBoundingClientRect();const x=rect.left+rect.width/2,y=rect.top+rect.height/2;' +
    'if(x<0||y<0||x>win.innerWidth||y>win.innerHeight)return "offscreen";' +
    HIT_TEST_SNIPPET +
    'if(_isCov(el,x,y))return "covered";' +
    'const opts={bubbles:true,cancelable:true,composed:true,clientX:x,clientY:y};' +
    'el.dispatchEvent(new MouseEvent("mouseover",opts));' +
    'el.dispatchEvent(new MouseEvent("mouseenter",{bubbles:false,cancelable:false,composed:true,clientX:x,clientY:y}));' +
    'el.dispatchEvent(new MouseEvent("mousemove",opts));' +
    'return "hovered";}catch(e){return "error";}})()';
}

function selectScriptFor(index, base64) {
  return '(function(){try{' +
    'const refs=globalThis.' + REFS_KEY + ';const el=refs&&refs[' + index + '];' +
    'if(!el||el.isConnected!==true)return "stale";' +
    'if((el.tagName||"").toUpperCase()!=="SELECT")return "not_select";' +
    DISABLED_SNIPPET +
    'if(_isDis(el))return "disabled";' +
    decodeSnippet(base64) +
    'const options=el.options;if(!options)return "error";' +
    'let byValue=-1,byLabel=-1,valueMatches=0,labelMatches=0;' +
    'for(let i=0;i<options.length;i++){' +
    'if(options[i].value===text){if(byValue<0)byValue=i;valueMatches++;}' +
    'if(options[i].label===text||options[i].text===text){if(byLabel<0)byLabel=i;labelMatches++;}}' +
    'if(byValue>=0&&byLabel>=0&&byValue!==byLabel)return "ambiguous";' +
    'if(byValue<0&&labelMatches>1)return "ambiguous";' +
    'const idx=byValue>=0?byValue:byLabel;' +
    'if(idx<0)return "option_not_found";' +
    'if(options[idx].disabled===true)return "disabled";' +
    'el.focus();el.selectedIndex=idx;' +
    'el.dispatchEvent(new Event("input",{bubbles:true,composed:true}));' +
    'el.dispatchEvent(new Event("change",{bubbles:true}));' +
    'return el.selectedIndex===idx?"selected":"rewritten";' +
    '}catch(e){return "error";}})()';
}

// ---------------------------------------------------------------------------
// Readable text extraction.
//
// Same visibility walk as the snapshot, but keeps prose only and drops every
// interactive/editable subtree so form values never appear. Bounded by the same
// node/depth caps plus a total-length budget; the caller asks for a window with
// offset/limit so long articles can be read in pieces.
// ---------------------------------------------------------------------------

export const MAX_TEXT_WINDOW = 8000;
export const MAX_TEXT_TOTAL = 200000;
export const TEXT_OFFSET_PLACEHOLDER = '__PH_OFFSET__';
export const TEXT_LIMIT_PLACEHOLDER = '__PH_LIMIT__';

export function validateTextWindow(offset, limit) {
  if (!Number.isSafeInteger(offset) || offset < 0 || offset > MAX_TEXT_TOTAL) throw new Error('Invalid text offset');
  if (!Number.isSafeInteger(limit) || limit < 1 || limit > MAX_TEXT_WINDOW) throw new Error('Invalid text limit');
  return { offset, limit };
}

export function textPage(doc, view, offset, limit) {
  const result = { text: '', total: 0, offset: offset, truncated: false };
  if (!Number.isSafeInteger(offset) || offset < 0 || offset > MAX_TEXT_TOTAL) return result;
  if (!Number.isSafeInteger(limit) || limit < 1 || limit > MAX_TEXT_WINDOW) return result;
  let acc = 0, out = '';
  // A window boundary must never land inside a surrogate pair; doing so emits
  // an unencodable lone surrogate to the host.
  const isHigh = (c) => c >= 0xD800 && c <= 0xDBFF;
  const isLow = (c) => c >= 0xDC00 && c <= 0xDFFF;
  const safeEnd = (s, end) => (end > 0 && end < s.length && isHigh(s.charCodeAt(end - 1))) ? end - 1 : end;
  const safeStart = (s, start) => (start > 0 && start < s.length && isLow(s.charCodeAt(start))) ? start + 1 : start;
  const push = (raw) => {
    const t = typeof raw === 'string' ? raw.replace(/\s+/g, ' ').trim() : '';
    if (!t) return;
    // The page-text budget is a hard bound: once it is reached, offsets at or
    // beyond it must return an empty window instead of leaking extra text.
    if (acc >= MAX_TEXT_TOTAL) return;
    const line = t + '\n';
    // A single long text node can span the budget; clamp the line to the
    // remaining budget so offsets at the cap cannot read past it.
    const lineLength = Math.min(line.length, MAX_TEXT_TOTAL - acc);
    if (out.length < limit && acc + lineLength > offset) {
      const start = Math.max(0, offset - acc);
      const end = safeEnd(line, Math.min(lineLength, start + (limit - out.length)));
      const from = safeStart(line, start);
      if (from < end) out += line.slice(from, end);
    }
    acc += lineLength;
  };
  try {
    const root = doc.body;
    if (!root || !view || typeof view.getComputedStyle !== 'function') return result;
    const stack = [{ node: root, depth: 0, textVisible: false, win: view }];
    let visited = 0;
    while (stack.length && visited++ < MAX_NODES && acc < MAX_TEXT_TOTAL) {
      const entry = stack.pop();
      const node = entry.node, depth = entry.depth, textVisible = entry.textVisible, win = entry.win || view;
      if (!node || depth > MAX_DEPTH) continue;
      try {
        if (node.nodeType === 3) {
          if (textVisible) push(node.nodeValue);
          continue;
        }
        if (node.nodeType !== 1) continue;
        const tag = typeof node.tagName === 'string' ? node.tagName.toUpperCase() : '';
        if (!tag || node.hidden || node.getAttribute('aria-hidden') === 'true') continue;
        const editable = node.getAttribute('contenteditable');
        const role = node.getAttribute('role');
        if (node.isContentEditable || (typeof editable === 'string' &&
            /^(?:|true|plaintext-only)$/i.test(editable.trim())) ||
            (typeof role === 'string' && /(?:^|\s)(?:textbox|searchbox)(?:\s|$)/i.test(role))) continue;
        const style = (win && typeof win.getComputedStyle === 'function' ? win : view).getComputedStyle(node);
        if (!style || style.display === 'none' || style.visibility === 'hidden' || style.visibility === 'collapse' || Number(style.opacity) === 0) continue;
        const rects = node.getClientRects();
        const hasBox = !!rects && rects.length > 0 && Array.prototype.some.call(rects, r => r.width > 0 && r.height > 0);
        if (tag === 'IFRAME' && hasBox) {
          try {
            const fdoc = node.contentDocument;
            if (fdoc && fdoc.body) {
              stack.push({ node: fdoc.body, depth: depth + 1, textVisible: true, win: node.contentWindow || win });
            }
          } catch { /* cross-origin iframe */ }
          continue;
        }
        if (SKIP.has(tag)) continue;
        const children = node.childNodes;
        const length = Math.min(Number(children.length) || 0, MAX_NODES);
        const childTextVisible = hasBox || (style.display === 'contents' && textVisible);
        const closedDetails = tag === 'DETAILS' && node.open !== true && !(typeof node.hasAttribute === 'function' && node.hasAttribute('open'));
        if (closedDetails) {
          for (let i = 0; i < length; i++) {
            const ch = children[i];
            if (ch && ch.nodeType === 1 && typeof ch.tagName === 'string' && ch.tagName.toUpperCase() === 'SUMMARY') {
              stack.push({ node: ch, depth: depth + 1, textVisible: childTextVisible, win });
              break;
            }
          }
        } else {
          for (let i = length - 1; i >= 0; i--) stack.push({ node: children[i], depth: depth + 1, textVisible: childTextVisible, win });
        }
        try {
          const shadow = node.shadowRoot;
          if (shadow && shadow.childNodes) {
            const slen = Math.min(Number(shadow.childNodes.length) || 0, MAX_NODES);
            for (let i = slen - 1; i >= 0; i--) stack.push({ node: shadow.childNodes[i], depth: depth + 1, textVisible: childTextVisible, win });
          }
        } catch { /* closed or inaccessible shadow root */ }
      } catch { /* inaccessible or poisoned node */ }
    }
  } catch { /* unavailable document */ }
  result.text = out;
  result.total = acc;
  result.truncated = offset + out.length < acc;
  return result;
}

export function buildTextScript(offset, limit) {
  const window = validateTextWindow(offset, limit);
  return textScriptFor(window.offset, window.limit);
}

export function buildTextScriptTemplate() {
  return textScriptFor(TEXT_OFFSET_PLACEHOLDER, TEXT_LIMIT_PLACEHOLDER);
}

function textScriptFor(offset, limit) {
  // Every free identifier textPage() uses must be defined here: the page script
  // is built from textPage.toString(), so a missing constant becomes a
  // ReferenceError at runtime, not at build time.
  const constants = `const MAX_STRING=${MAX_STRING},MAX_NODES=${MAX_NODES},MAX_DEPTH=${MAX_DEPTH},MAX_TEXT_TOTAL=${MAX_TEXT_TOTAL},MAX_TEXT_WINDOW=${MAX_TEXT_WINDOW};`;
  const tags = `const SKIP=new Set(${JSON.stringify([...SKIP])});`;
  const source = textPage.toString().replace(/\r\n/g, '\n');
  return `(function(){${constants}${tags}const textPage=${source};return JSON.stringify(textPage(document,window,${offset},${limit}));})()`;
}

// ---------------------------------------------------------------------------
// Coordinate click (visual fallback for Canvas/SVG/non-semantic targets),
// native special-input value setter (date/time/range/color), and file input trigger.
// ---------------------------------------------------------------------------

export const X_PLACEHOLDER = '__PH_X__';
export const Y_PLACEHOLDER = '__PH_Y__';
export const MAX_COORD = 10000;

export function validateCoord(value) {
  if (typeof value !== 'number' || !Number.isInteger(value) || value < 0 || value > MAX_COORD) {
    throw new Error('Invalid coordinate');
  }
  return value;
}

export function buildClickAtScript(x, y) {
  return clickAtScriptFor(validateCoord(x), validateCoord(y));
}

export function buildClickAtScriptTemplate() {
  return clickAtScriptFor(X_PLACEHOLDER, Y_PLACEHOLDER);
}

function clickAtScriptFor(x, y) {
  return '(function(){try{' +
    'let cx=' + x + ',cy=' + y + ';' +
    'if(cx<0||cy<0||cx>globalThis.innerWidth||cy>globalThis.innerHeight)return "offscreen";' +
    'let el=document.elementFromPoint?document.elementFromPoint(cx,cy):null;' +
    'for(let d=0;d<16&&el;d++){' +
    'if(el.shadowRoot&&typeof el.shadowRoot.elementFromPoint==="function"){' +
    'const inner=el.shadowRoot.elementFromPoint(cx,cy);if(inner&&inner!==el){el=inner;continue;}}' +
    'let descended=false;' +
    'try{if(typeof el.tagName==="string"&&el.tagName.toUpperCase()==="IFRAME"&&el.contentDocument&&typeof el.contentDocument.elementFromPoint==="function"){' +
    'const r=el.getBoundingClientRect();const nx=cx-r.left,ny=cy-r.top;' +
    'const inner=el.contentDocument.elementFromPoint(nx,ny);' +
    'if(inner&&inner!==el){cx=nx;cy=ny;el=inner;descended=true;}}}catch(e){}' +
    'if(!descended)break;}' +
    'if(!el)return "offscreen";' +
    'const win=(el.ownerDocument&&el.ownerDocument.defaultView)||globalThis;' +
    'const PE=win.PointerEvent||globalThis.PointerEvent;const ME=win.MouseEvent||globalThis.MouseEvent;' +
    'const pDown={bubbles:true,cancelable:true,composed:true,clientX:cx,clientY:cy,button:0,buttons:1,pointerId:1,isPrimary:true,pointerType:"mouse"};' +
    'const pUp={bubbles:true,cancelable:true,composed:true,clientX:cx,clientY:cy,button:0,buttons:0,pointerId:1,isPrimary:true,pointerType:"mouse"};' +
    'const mDown={bubbles:true,cancelable:true,composed:true,clientX:cx,clientY:cy,button:0,buttons:1,detail:1};' +
    'const mUp={bubbles:true,cancelable:true,composed:true,clientX:cx,clientY:cy,button:0,buttons:0,detail:1};' +
    'try{if(typeof PE==="function")el.dispatchEvent(new PE("pointerdown",pDown));}catch(e){}' +
    'try{el.dispatchEvent(new ME("mousedown",mDown));}catch(e){}' +
    'try{const ft=(typeof el.focus==="function"&&typeof el.tabIndex==="number"&&el.tabIndex>=0)?el:(el.closest?el.closest("a[href],button,input,textarea,select,[tabindex],[contenteditable]"):null);' +
    'if(ft&&typeof ft.focus==="function")ft.focus({preventScroll:true});' +
    'else if(document.activeElement&&document.activeElement!==document.body&&typeof document.activeElement.blur==="function")document.activeElement.blur();}catch(e){}' +
    'try{if(typeof PE==="function")el.dispatchEvent(new PE("pointerup",pUp));}catch(e){}' +
    'try{el.dispatchEvent(new ME("mouseup",mUp));}catch(e){}' +
    'try{el.dispatchEvent(new ME("click",mUp));}catch(e){if(typeof el.click==="function")el.click();}' +
    'return "clicked";}catch(e){return "error";}})()';
}

const SETTABLE_INPUT_TYPES = ['date', 'time', 'datetime-local', 'month', 'week', 'range', 'color'];

export function buildSetValueScript(ref, base64) {
  const index = validateRef(ref);
  if (typeof base64 !== 'string' || !/^[A-Za-z0-9+/]*={0,2}$/.test(base64) || base64.length > 2048) throw new Error('Invalid encoded text');
  return setValueScriptFor(index, base64);
}

export function buildSetValueScriptTemplate() {
  return setValueScriptFor(INDEX_PLACEHOLDER, TEXT_PLACEHOLDER);
}

function setValueScriptFor(index, base64) {
  return `(function(){try{const refs=globalThis.${REFS_KEY};const el=refs&&refs[${index}];` +
    'if(!el||el.isConnected!==true)return "stale";' +
    DISABLED_SNIPPET +
    'if(_isDis(el))return "disabled";' +
    'if(el.readOnly===true||el.getAttribute&&el.getAttribute("aria-readonly")==="true")return "readonly";' +
    'const tag=typeof el.tagName==="string"?el.tagName.toUpperCase():"";' +
    'const t=typeof el.type==="string"?el.type.toLowerCase():"";' +
    `const allowed=${JSON.stringify(SETTABLE_INPUT_TYPES)};` +
    'if(tag!=="INPUT"||allowed.indexOf(t)<0)return "not_settable";' +
    decodeSnippet(base64) +
    'try{el.focus();}catch(e){}' +
    'const win=(el.ownerDocument&&el.ownerDocument.defaultView)||globalThis;' +
    'const proto=(win.HTMLInputElement&&win.HTMLInputElement.prototype)||(globalThis.HTMLInputElement&&globalThis.HTMLInputElement.prototype);' +
    'const desc=proto&&Object.getOwnPropertyDescriptor(proto,"value");' +
    'if(desc&&typeof desc.set==="function")desc.set.call(el,text);else el.value=text;' +
    'try{el.dispatchEvent(new Event("input",{bubbles:true,composed:true}));}catch(e){}' +
    'try{el.dispatchEvent(new Event("change",{bubbles:true}));}catch(e){}' +
    'const actual=String(el.value||"");' +
    'return actual===text?"set":"rewritten";}catch(e){return "error";}})()';
}

export const FILES_PLACEHOLDER = '__PH_FILES_JSON__';

export function buildUploadFilesScript(ref, files) {
  const index = validateRef(ref);
  if (!Array.isArray(files) || files.length < 1 || files.length > 5) throw new Error('Invalid upload files');
  for (const file of files) {
    if (!file || typeof file.name !== 'string' || file.name.length < 1 || file.name.length > 255 ||
      typeof file.type !== 'string' || file.type.length > 100 ||
      typeof file.base64 !== 'string' || !/^[A-Za-z0-9+/]*={0,2}$/.test(file.base64)) {
      throw new Error('Invalid upload file');
    }
  }
  return uploadFilesScriptFor(index, JSON.stringify(files));
}

export function buildUploadFilesScriptTemplate() {
  return uploadFilesScriptFor(INDEX_PLACEHOLDER, FILES_PLACEHOLDER);
}

// 程序化 input.click() 在 ArkWeb 上不保证触发 onShowFileSelector（没有真实手势时
// 选择器会被抑制）。这里直接把文件内容构造成 File，经 DataTransfer 赋给 input.files
// 并派发 input/change；表单提交和页面 onchange 都能拿到真实文件。
function uploadFilesScriptFor(index, filesJson) {
  return `(function(){try{const refs=globalThis.${REFS_KEY};const el=refs&&refs[${index}];` +
    'if(!el||el.isConnected!==true)return "stale";' +
    DISABLED_SNIPPET +
    'if(_isDis(el))return "disabled";' +
    'const tag=typeof el.tagName==="string"?el.tagName.toUpperCase():"";' +
    'const t=typeof el.type==="string"?el.type.toLowerCase():"";' +
    'if(tag!=="INPUT"||t!=="file")return "not_file_input";' +
    'if(typeof DataTransfer!=="function"||typeof File!=="function"||typeof atob!=="function")return "upload_unavailable";' +
    `const files=${filesJson};` +
    'const dt=new DataTransfer();' +
    'for(const f of files){const bin=atob(f.base64);const bytes=new Uint8Array(bin.length);for(let i=0;i<bin.length;i++)bytes[i]=bin.charCodeAt(i);dt.items.add(new File([bytes],f.name,{type:f.type}));}' +
    'el.files=dt.files;' +
    'try{el.dispatchEvent(new Event("input",{bubbles:true,composed:true}));}catch(e){}' +
    'try{el.dispatchEvent(new Event("change",{bubbles:true}));}catch(e){}' +
    'return el.files&&el.files.length===files.length?"files_assigned":"error";' +
    '}catch(e){return "error";}})()';
}

export const ACTION_STATUSES = Object.freeze([
  'clicked', 'dblclicked', 'dragged', 'scrolled', 'not_scrollable',
  'checked', 'unchecked', 'already_checked', 'already_unchecked', 'not_checkable',
  'ready', 'pending', 'timeout', 'stale', 'disabled', 'hidden', 'offscreen', 'covered', 'error',
  'filled', 'typed', 'readonly', 'not_editable', 'truncated', 'rewritten', 'too_long',
  'pressed', 'submitted', 'no_focus', 'selected', 'not_select', 'option_not_found', 'ambiguous',
  'hovered', 'set', 'not_settable', 'files_assigned', 'upload_unavailable', 'not_file_input'
]);
