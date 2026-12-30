import type { Lang } from '../i18n';
import { sha256Base64Url } from '../oauth';
import type { StickerColor } from '../types';
import { PARTS_CSS, PARTS_JS, partStrings } from './parts';

/**
 * What every space page runs in: the look (matching the app, light and dark), and `naiwa`, the page's only door out.
 * A page has no network: the app blocks loads too, so nothing in a space can leave the phone on its own. Photos are
 * named by id (naiwa-image://i/<id>) and handed over by the app.
 */

export const TINT: Record<StickerColor, [string, string]> = {
  butter: ['#f5b700', '#ffd65a'],
  blush: ['#e0567a', '#ff9db3'],
  mint: ['#1f9d68', '#7fd9b0'],
  sky: ['#2f74d0', '#9cc8ff'],
  lilac: ['#7a5cd6', '#c9b6ff'],
  peach: ['#c97d00', '#ffd48a'],
};

const CSP = "default-src 'none'; script-src 'unsafe-inline'; style-src 'unsafe-inline'; img-src data: blob: naiwa-image:; font-src data:; media-src data: blob:; form-action 'none'; base-uri 'none'";

export async function renderSpacePage(space: { title: string; color: StickerColor; html: string; data: unknown }, lang: Lang = 'zh'): Promise<string> {
  const [light, dark] = TINT[space.color] ?? TINT.mint;
  const body = space.html;
  const hash = (await sha256Base64Url(`${RUNTIME_VERSION}|${space.color}|${body}`)).slice(0, 16);
  return `<!--ui:${hash}-->
<!doctype html>
<html lang="${lang === 'en' ? 'en' : 'zh-CN'}"><head><meta charset="utf-8">
<meta http-equiv="Content-Security-Policy" content="${CSP}">
<meta name="viewport" content="width=device-width,initial-scale=1,maximum-scale=1,viewport-fit=cover">
<meta name="color-scheme" content="light dark">
<title>${escapeHtml(space.title)}</title>
<style>:root{--accent:${light}}@media(prefers-color-scheme:dark){:root{--accent:${dark}}}${CSS}${PARTS_CSS}</style>
<script type="application/json" id="naiwa-data">${JSON.stringify(space.data).replace(/</g, '\\u003c')}</script>
<script>${RUNTIME.replace('__STRINGS__', () => JSON.stringify(partStrings(lang)))}</script></head><body>
${body}
</body></html>`;
}

const escapeHtml = (s: string) => s.replace(/[&<>"]/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;' })[c]!);

/** Bump when CSS or RUNTIME change, so open pages reload. */
const RUNTIME_VERSION = 3;

const CSS = `
:root{--bg:#f6f6f7;--card:#fff;--ink:#1c1b1f;--soft:#716b7a;--line:rgba(0,0,0,.08);--fill:rgba(0,0,0,.05);--on-accent:#fff;--good:#1f9d68;--bad:#d6453d}
@media(prefers-color-scheme:dark){:root{--bg:#000;--card:#1b1b1e;--ink:#f4f4f6;--soft:#98989f;--line:rgba(255,255,255,.1);--fill:rgba(255,255,255,.09);--on-accent:#1c1b1f;--good:#5fd39c;--bad:#ff7b72}}
*{box-sizing:border-box;-webkit-tap-highlight-color:transparent}
html{-webkit-text-size-adjust:100%}
body{margin:0;padding:12px 16px calc(32px + env(safe-area-inset-bottom));background:var(--bg);color:var(--ink);font:16px/1.45 -apple-system,system-ui,"PingFang SC",sans-serif;overflow-wrap:anywhere;-webkit-user-select:none;user-select:none}
h1,h2,h3,p,ul,ol{margin:0}ul,ol{padding:0;list-style:none}
h1{font-size:28px;line-height:1.2;font-weight:700}h2{font-size:20px;font-weight:700;margin:20px 0 8px}h3{font-size:16px;font-weight:600}
a{color:var(--accent)}
button,input,select,textarea{font:inherit;color:inherit;margin:0}
button{min-height:44px;padding:10px 16px;border:0;border-radius:14px;background:var(--fill);font-weight:600;touch-action:manipulation}
button:active{opacity:.6}button:disabled{opacity:.35}
button.primary{background:var(--accent);color:var(--on-accent)}
button.plain{background:none;color:var(--soft);padding:10px 8px}
button.small{min-height:36px;padding:6px 14px;border-radius:18px;font-size:14px}
button.icon{flex:none;width:44px;padding:0;background:none;color:var(--soft);font-size:18px}
.seg{display:flex;gap:2px;padding:2px;border-radius:12px;background:var(--fill)}.seg>button{flex:1;min-height:36px;padding:6px 12px;border-radius:10px;background:none;font-size:14px}.seg>button.on{background:var(--card);box-shadow:0 1px 3px rgba(0,0,0,.12)}
input,select,textarea{width:100%;min-height:44px;padding:10px 12px;border:1px solid var(--line);border-radius:12px;background:var(--card);-webkit-user-select:text;user-select:text;outline:none;-webkit-appearance:none;appearance:none}
input:focus,select:focus,textarea:focus{border-color:var(--accent)}
input[type=checkbox]{flex:none;width:26px;height:26px;min-height:0;padding:0;border:2px solid var(--soft);border-radius:50%;background:none}
input[type=checkbox]:checked{border-color:var(--accent);background:var(--accent) url("data:image/svg+xml,%3Csvg xmlns='http://www.w3.org/2000/svg' viewBox='0 0 24 24' fill='none' stroke='white' stroke-width='3.5' stroke-linecap='round' stroke-linejoin='round'%3E%3Cpath d='M6 12.5l4 4 8-9'/%3E%3C/svg%3E") center/80% no-repeat}
input[type=range]{padding:0;border:0;background:none;-webkit-appearance:auto;appearance:auto;accent-color:var(--accent)}
.card{background:var(--card);border-radius:20px;padding:16px;margin:0 0 12px}
.row{display:flex;align-items:center;gap:12px;min-height:48px;padding:6px 0}
.card>.row+.row,.list>*+*{border-top:1px solid var(--line)}
.row>.grow,.grow{flex:1;min-width:0}
.row>button{flex:none;white-space:nowrap}
.grid{display:grid;grid-template-columns:repeat(2,minmax(0,1fr));gap:12px}
.chips{display:flex;flex-wrap:wrap;gap:8px}
.chip{display:inline-flex;align-items:center;min-height:36px;padding:6px 14px;border-radius:18px;background:var(--fill);font-size:15px;font-weight:500}
.chip.on{background:var(--accent);color:var(--on-accent)}
.muted{color:var(--soft)}.small{font-size:13px}.num{font-size:34px;line-height:1.15;font-weight:700;font-variant-numeric:tabular-nums}
.done{color:var(--soft);text-decoration:line-through}.good{color:var(--good)}.bad{color:var(--bad)}
.bar{height:8px;border-radius:4px;background:var(--fill);overflow:hidden}.bar>i{display:block;height:100%;border-radius:4px;background:var(--accent);transition:width .25s}
.empty{padding:40px 16px;text-align:center;color:var(--soft)}
[hidden]{display:none!important}
`;

/** Plain ES2020; must not contain a closing script tag. */
const RUNTIME = String.raw`(() => {
  const T = __STRINGS__;
  const clone = (v) => JSON.parse(JSON.stringify(v));
  const isObj = (v) => v !== null && typeof v === 'object' && !Array.isArray(v);
  const post = (m) => { const h = window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.naiwa; if (h) h.postMessage(m); };
  const data = JSON.parse(document.getElementById('naiwa-data').textContent);
  let synced = clone(data), draws = [], timer = 0, waiting = null, said = '', drawing = false, failed = 0;
  const acts = {};
  const keyed = (a) => a.every((x) => isObj(x) && x.id !== undefined) && new Set(a.map((x) => String(x.id))).size === a.length;

  function diff(a, b, path, out) {
    if (JSON.stringify(a) === JSON.stringify(b)) return;
    if (isObj(a) && isObj(b)) {
      for (const k of Object.keys(a)) if (!(k in b)) out.push({ op: 'remove', path: [...path, k] });
      for (const k of Object.keys(b)) k in a ? diff(a[k], b[k], [...path, k], out) : out.push({ op: 'set', path: [...path, k], value: b[k] });
      return;
    }
    if (path.length && Array.isArray(a) && Array.isArray(b) && keyed(a) && keyed(b)) {
      const now = new Map(b.map((x) => [String(x.id), x])), was = new Map(a.map((x) => [String(x.id), x]));
      const kept = a.map((x) => String(x.id)).filter((id) => now.has(id));
      // Same relative order: item by item. Reordered: the whole list.
      if (kept.join('\n') === b.map((x) => String(x.id)).filter((id) => was.has(id)).join('\n')) {
        for (const id of was.keys()) if (!now.has(id)) out.push({ op: 'remove', path: [...path, { id }] });
        b.forEach((x, index) => { const id = String(x.id); was.has(id) ? diff(was.get(id), x, [...path, { id }], out) : out.push({ op: 'insert', path, value: x, index }); });
        return;
      }
    }
    if (path.length) out.push({ op: 'set', path, value: b });
  }

  // Our own ops, onto data that arrived while the user was typing.
  function apply(root, ops) {
    const step = (at, k) => at == null ? undefined : isObj(k) ? (Array.isArray(at) ? at.find((x) => x && String(x.id) === k.id) : undefined) : at[k];
    for (const { op, path, value, index } of ops) {
      const last = path[path.length - 1], at = path.slice(0, -1).reduce(step, root);
      if (at === null || typeof at !== 'object') continue;
      if (op === 'insert') { const list = step(at, last); if (Array.isArray(list)) list.splice(index, 0, value); continue; }
      const key = isObj(last) ? (Array.isArray(at) ? at.findIndex((x) => x && String(x.id) === last.id) : -1) : last;
      if (key === -1) continue;
      if (op === 'set') at[key] = value; else if (Array.isArray(at)) at.splice(key, 1); else delete at[key];
    }
  }
  function flush() {
    clearTimeout(timer); timer = 0;
    const next = clone(data), ops = [];
    diff(synced, next, [], ops);
    synced = next;
    if (!ops.length) return;
    if (waiting) apply(waiting, clone(ops));
    post({ type: 'ops', ops });
  }
  // Tapping a button right after typing fires the field's change first. A redraw then would replace the button under
  // the finger and the tap would be lost, so it waits until the tap has landed.
  let pressing = 0, owed = false;
  const landed = () => { clearTimeout(pressing); pressing = 0; if (owed) setTimeout(() => { if (owed) draw(); }, 0); };
  document.addEventListener('pointerdown', () => { clearTimeout(pressing); pressing = setTimeout(landed, 1500); }, true);
  document.addEventListener('pointerup', () => { clearTimeout(pressing); pressing = setTimeout(landed, 300); }, true);
  document.addEventListener('pointercancel', landed, true);
  document.addEventListener('click', landed, true);

  function draw() {
    if (drawing) return;
    owed = !!pressing;
    if (owed) return;
    drawing = true;
    const el = document.activeElement, id = el && el.id, sel = el && 'selectionStart' in el ? [el.selectionStart, el.selectionEnd] : null, value = el && el.value, y = scrollY, back = keepParts();
    try { for (const fn of draws) fn(data); } catch (e) { report(e); } finally { drawing = false; }
    settle(); back();
    // A redraw replaces elements: put the cursor back where it was.
    const again = id && document.getElementById(id);
    if (again && again !== document.activeElement) {
      again.focus({ preventScroll: true });
      if (value !== undefined && again.type !== 'checkbox' && again.type !== 'radio') again.value = value;
      try { if (sel) again.setSelectionRange(sel[0], sel[1]); } catch (e) {}
    }
    if (scrollY !== y) scrollTo(0, y);
  }
  function report(e) { if (failed++ < 3) post({ type: 'error', message: String((e && (e.stack || e.message)) || e).slice(0, 600) }); }
  function take(fresh) {
    for (const k of Object.keys(data)) delete data[k];
    Object.assign(data, clone(fresh));
    synced = clone(fresh);
    draw();
  }
  const typing = () => { const el = document.activeElement; return el && /^(INPUT|TEXTAREA)$/.test(el.tagName) && !/^(checkbox|radio|range|button)$/.test(el.type); };

  window.naiwa = {
    data,
    render(fn) { if (typeof fn === 'function') draws.push(fn); if (document.readyState === 'loading') document.addEventListener('DOMContentLoaded', draw, { once: true }); else draw(); },
    on(name, fn) { acts[name] = fn; },
    save() { clearTimeout(timer); timer = setTimeout(flush, 120); draw(); },
    summary(text) { text = String(text).slice(0, 40); if (text !== said) post({ type: 'summary', text: (said = text) }); },
    ask(text) { post({ type: 'ask', text: String(text).slice(0, 2000) }); },
    open(url) { post({ type: 'open', url: String(url) }); },
    haptic(style) { post({ type: 'haptic', style: style === 'success' ? 'success' : 'light' }); },
    id() { return Math.random().toString(36).slice(2, 10); },
    esc(s) { return String(s == null ? '' : s).replace(/[&<>"']/g, (c) => '&#' + c.charCodeAt(0) + ';'); },
  };
${PARTS_JS}
  window.__naiwa = {
    credits,
    /** From the app: { key, photo } once a picked photo is kept, then { key, name, category, color } once it's named. */
    photo(token, got) { if (jobs[token] && got && got.key) try { jobs[token](got); } catch (e) { report(e); } },
    receive(fresh) { flush(); if (typing()) waiting = clone(fresh); else take(fresh); },
    flush,
  };

  const run = (el, e) => { const fn = acts[el.dataset.act]; if (fn) try { const r = fn(el, e); if (r && r.catch) r.catch(report); } catch (err) { report(err); } };
  const field = (el) => /^(INPUT|SELECT|TEXTAREA|FORM)$/.test(el.tagName) && !/^(button|submit)$/.test(el.type);
  document.addEventListener('click', (e) => {
    const link = e.target.closest('a[href]');
    if (link) { e.preventDefault(); if (/^https?:/i.test(link.getAttribute('href'))) naiwa.open(link.href); }
    const el = e.target.closest('[data-act]');
    if (el && !field(el)) run(el, e);
  });
  document.addEventListener('change', (e) => { const el = e.target.closest('[data-act]'); if (el && field(el) && el.tagName !== 'FORM') run(el, e); });
  document.addEventListener('submit', (e) => { e.preventDefault(); if (e.target.dataset.act) run(e.target, e); });
  document.addEventListener('focusout', () => setTimeout(() => { if (waiting && !typing()) { flush(); const w = waiting; waiting = null; take(w); } }, 50));
  document.addEventListener('visibilitychange', () => { if (document.hidden) flush(); });
  window.addEventListener('pagehide', flush);
  window.addEventListener('error', (e) => report(e.error || e.message));
  window.addEventListener('unhandledrejection', (e) => report(e.reason));
})();`;
