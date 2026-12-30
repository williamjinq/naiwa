/** Scripts run inside the page by the browser bridge. */

export const TEXT_CHARS = 6000;
export const MAX_ELEMENTS = 120;

/** Numbers the interactive elements in view order (data-nb-ref) and describes them, plus the page text. */
export const SNAPSHOT_JS = `(max) => {
  const sel = 'a[href], button, input, textarea, select, summary, [role=button], [role=link], [role=checkbox], [role=tab], [role=menuitem], [role=option], [contenteditable=""], [contenteditable=true], [onclick]';
  document.querySelectorAll('[data-nb-ref]').forEach(e => e.removeAttribute('data-nb-ref'));
  const seen = [];
  for (const el of document.querySelectorAll(sel)) {
    const r = el.getBoundingClientRect();
    const st = getComputedStyle(el);
    if (r.width < 2 || r.height < 2 || st.visibility === 'hidden' || st.display === 'none') continue;
    if (el.disabled) continue;
    seen.push({ el, top: r.top + window.scrollY, inView: r.bottom > 0 && r.top < innerHeight });
  }
  // What's on screen first, then the rest of the page from the top.
  seen.sort((a, b) => (b.inView - a.inView) || (a.top - b.top));
  const out = [];
  for (const [i, { el, inView }] of seen.slice(0, max).entries()) {
    const ref = i + 1;
    el.setAttribute('data-nb-ref', String(ref));
    const tag = el.tagName.toLowerCase();
    const type = el.getAttribute('type');
    const labelled = el.labels && el.labels[0] ? el.labels[0].innerText : '';
    const isField = tag === 'input' || tag === 'textarea' || tag === 'select';
    const label = (el.getAttribute('aria-label') || labelled || (isField ? '' : el.innerText) || el.getAttribute('placeholder') || el.getAttribute('title') || el.getAttribute('alt') || el.getAttribute('name') || (isField ? '' : el.value) || '').replace(/\\s+/g, ' ').trim().slice(0, 80);
    let d = \`[\${ref}] \${tag}\${type ? \`[\${type}]\` : ''}\${el.getAttribute('role') ? \`(\${el.getAttribute('role')})\` : ''} "\${label}"\`;
    if ((tag === 'input' || tag === 'textarea') && type !== 'password' && el.value) d += \` value="\${String(el.value).slice(0, 60)}"\`;
    if (type === 'checkbox' || type === 'radio') d += el.checked ? ' checked' : ' unchecked';
    if (tag === 'select') d += \` options=\${JSON.stringify([...el.options].slice(0, 15).map(o => o.text.trim()))}\`;
    if (tag === 'a') { try { d += \` -> \${new URL(el.href).pathname.slice(0, 60)}\`; } catch (e) {} }
    if (!inView) d += ' (below)';
    out.push(d);
  }
  let ogImage = '';
  try { ogImage = new URL(document.querySelector('meta[property="og:image"], meta[name="twitter:image"]').content, location.href).href; } catch (e) {}
  return {
    url: location.href,
    title: document.title,
    image: ogImage,
    text: (document.body ? document.body.innerText : '').replace(/\\n{3,}/g, '\\n\\n').slice(0, ${TEXT_CHARS}),
    elements: out,
    more: Math.max(0, seen.length - max),
    scroll: { y: Math.round(scrollY), height: document.documentElement.scrollHeight, view: innerHeight },
  };
}`;

/** What has focus in this frame, if it takes typing: the app raises a matching keyboard for it. */
export const FOCUS_JS = `() => {
  const el = document.activeElement;
  if (!el || el === document.body || el === document.documentElement) return null;
  if (el.tagName === 'IFRAME') return { iframe: true };
  const tag = el.tagName.toLowerCase();
  const type = (el.getAttribute('type') || 'text').toLowerCase();
  const fieldTypes = ['text', 'password', 'email', 'tel', 'number', 'search', 'url'];
  const editable = (tag === 'input' && fieldTypes.includes(type)) || tag === 'textarea' || el.isContentEditable;
  if (!editable || el.readOnly || el.disabled) return null;
  const hint = [el.name, el.id, el.placeholder, el.getAttribute('aria-label'), el.getAttribute('autocomplete')].join(' ').toLowerCase();
  let kind = 'text';
  if (type === 'password') kind = 'password';
  else if (el.getAttribute('autocomplete') === 'one-time-code' || /验证码|校验码|动态码|动态密码|otp|sms|verif|code/.test(hint)) kind = 'code';
  else if (type === 'tel' || /手机|电话|phone|mobile|\\btel\\b/.test(hint)) kind = 'tel';
  else if (type === 'email' || /邮箱|email/.test(hint)) kind = 'email';
  else if (type === 'number' || el.inputMode === 'numeric' || el.inputMode === 'decimal') kind = 'number';
  else if (type === 'search' || el.getAttribute('enterkeyhint') === 'search') kind = 'search';
  else if (tag === 'textarea' || el.isContentEditable) kind = 'multiline';
  const r = el.getBoundingClientRect();
  const label = (el.getAttribute('placeholder') || el.getAttribute('aria-label') || (el.labels && el.labels[0] ? el.labels[0].innerText : '') || '').replace(/\\s+/g, ' ').trim().slice(0, 40);
  return { kind, label, rect: [r.left, r.top, r.width, r.height].map(Math.round), filled: !!(el.value || (el.isContentEditable && el.textContent)) };
}`;

/** A <select> under the finger: its popup isn't part of the page's pixels, so the app shows its own picker. */
export const SELECT_AT_JS = `([x, y]) => {
  const el = document.elementFromPoint(x, y);
  const s = el && el.closest('select');
  if (!s || s.disabled) return null;
  return { options: [...s.options].slice(0, 200).map(o => o.text.trim()), selected: s.selectedIndex };
}`;

/** Picks an option of the <select> under the finger. */
export const SELECT_SET_JS = `([x, y, i]) => {
  const el = document.elementFromPoint(x, y);
  const s = el && el.closest('select');
  if (!s) return false;
  s.selectedIndex = i;
  s.dispatchEvent(new Event('input', { bubbles: true }));
  s.dispatchEvent(new Event('change', { bubbles: true }));
  return true;
}`;

