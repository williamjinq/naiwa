import { chromium, type Browser, type Page } from 'playwright-core';

/**
 * A test run of a space (a page the agent wrote) before it is saved: in a throwaway headless Chrome with no network,
 * open it, press every button, fill in every form, and see whether it still works. Nothing it does here is kept.
 */
export interface SpaceCheck {
  /** Reasons not to save it. */
  problems: string[];
  /** Worth fixing, but it works. */
  warnings: string[];
  /** The tile line it set, before anything was pressed. */
  summary: string;
  /** What it shows at the start, for the agent to compare with what it meant. */
  text: string;
}

/** The photos the page may show. A drawing of the same shape stands in for each. */
export interface SpacePhoto {
  id: string;
  width: number;
  height: number;
}

type Post = { type: string; text?: string; message?: string; ops?: unknown[]; token?: string };
/** What the page gets when it asks for a photo. */
const PICKED = 'img_testphoto0';

const ORIGIN = 'http://space.invalid/';
const MAX_PRESSES = 24;
const BUDGET_MS = 20_000;

export async function checkSpace(html: string, photos: SpacePhoto[] = []): Promise<SpaceCheck> {
  const { browser, page } = await open(html).catch(() => open(html));
  try {
    return await inspect(page, photos);
  } catch (err) {
    if (err === FROZE) return { problems: ['The page froze (an endless loop or a very slow draw).'], warnings: [], summary: '', text: '' };
    throw err;
  } finally {
    await browser.close().catch(() => {});
  }
}

const OPEN_MS = 12_000;

/** Chrome now and then hangs while starting on a busy Mac: give up in time to try once more. */
async function open(html: string): Promise<{ browser: Browser; page: Page }> {
  const browser = await chromium.launch({ channel: 'chrome', headless: true, timeout: OPEN_MS, args: ['--no-first-run', '--no-default-browser-check'] });
  let timer: NodeJS.Timeout | undefined;
  const ready = async () => {
    const context = await browser.newContext({ viewport: { width: 390, height: 760 }, isMobile: true, hasTouch: true, locale: /<html lang="en">/.test(html) ? 'en-US' : 'zh-CN', serviceWorkers: 'block' });
    // The page itself comes from here; everything else it asks for goes nowhere.
    await context.route('**/*', (r) => (r.request().url() === ORIGIN ? r.fulfill({ contentType: 'text/html; charset=utf-8', body: html }) : r.abort()));
    return { browser, page: await context.newPage() };
  };
  try {
    return await Promise.race([ready(), new Promise<never>((_, no) => (timer = setTimeout(() => no(new Error('Chrome did not open a page.')), OPEN_MS)))]);
  } catch (err) {
    void browser.close().catch(() => {});
    throw err;
  } finally {
    clearTimeout(timer);
  }
}

const FROZE = new Error('froze');
const rethrowFroze = (err: unknown) => {
  if (err === FROZE) throw err;
};

/** A page stuck in a loop never answers. */
function ask<T>(page: Page, script: string): Promise<T> {
  let timer: NodeJS.Timeout;
  return Promise.race([page.evaluate(script) as Promise<T>, new Promise<never>((_, no) => (timer = setTimeout(() => no(FROZE), 4000)))]).finally(() => clearTimeout(timer));
}

async function inspect(page: Page, photos: SpacePhoto[]): Promise<SpaceCheck> {
  const posts: Post[] = [];
  const problems: string[] = [];
  const warnings: string[] = [];
  let doing = 'opening the page';
  await page.exposeFunction('__post', (m: Post) => {
    posts.push(m);
    // As the app does it: the photo first, its name a moment later.
    if (m.type === 'photos') setTimeout(() => void page.evaluate(PICK, [m.token, PICKED] as const).catch(() => {}), 0);
    if (m.type === 'error') problems.push(`While ${doing}: ${String(m.message).split('\n').slice(0, 2).join(' ').trim()}`);
  });
  await page.addInitScript('window.webkit = { messageHandlers: { naiwa: { postMessage: (m) => window.__post(JSON.parse(JSON.stringify(m))) } } }');
  // Ids it asks for that don't exist are noted: the page itself just shows a letter in their place.
  await page.addInitScript((all: Record<string, string>) => {
    const missing = new Set<string>();
    Object.assign(globalThis, { __missingPhotos: missing, __naiwaPhotos: new Proxy(all, { get: (o, id) => o[String(id)] ?? void missing.add(String(id)) }) });
  }, Object.fromEntries([...photos, { id: PICKED, width: 600, height: 600 }].map((p) => [p.id, standIn(p)])));
  page.on('dialog', (d) => void (d.type() === 'prompt' ? d.accept('Test') : d.accept()).catch(() => {}));
  page.on('pageerror', (e) => problems.push(`While ${doing}: ${e.message}`));

  await page.goto(ORIGIN, { waitUntil: 'load', timeout: 6000 }).catch(() => {
    throw FROZE;
  });
  await page.waitForTimeout(150);
  const text = await visible(page);
  const summary = posts.filter((p) => p.type === 'summary').at(-1)?.text ?? '';
  if (text.length < 2) problems.push('The page is blank at the start.');
  const junk = text.match(/undefined|NaN|\[object Object\]|Invalid Date/);
  if (junk) problems.push(`The page shows "${junk[0]}" at the start: …${text.slice(Math.max(0, text.indexOf(junk[0]) - 40), text.indexOf(junk[0]) + 40)}…`);
  const wide = await ask<number>(page, 'document.documentElement.scrollWidth - innerWidth');
  if (wide > 2) warnings.push(`Content is ${wide}px wider than the phone screen, so it scrolls sideways.`);
  const headers = await ask<number>(page, 'document.querySelectorAll(".nw-cover,.nw-title").length');
  if (headers > 1) warnings.push('It has more than one cover or title header; use one, at the top.');
  const missing = photos.length ? await ask<number>(page, 'document.images.length') : 1;
  if (!missing) warnings.push('Its data has photos but none is shown at the start; pass them to the parts as photo.');
  const wrong = await ask<string[]>(page, `[...window.__missingPhotos, ...[...document.images].filter((i) => !/^(data|blob):/.test(i.src)).map((i) => i.getAttribute('src') || '(empty)')]`);
  if (wrong.length) problems.push(`Photos that don't exist: ${wrong.slice(0, 4).join(', ')}. Use naiwa.img(photo) as src, with ids from find_photos or the user.`);
  if (!summary) warnings.push('It never called naiwa.summary(text), so its tile has no live line.');

  if (!problems.length) {
    const end = Date.now() + BUDGET_MS;
    // Forms first (while there is data to work on), then everything that can be pressed. Deleting comes last.
    const forms = await page.locator('form[data-act]').count();
    for (let i = 0; i < forms && !problems.length; i++) {
      const form = page.locator('form[data-act]').nth(i);
      if (!(await form.isVisible().catch(() => false))) continue;
      doing = `submitting the form data-act="${await form.getAttribute('data-act')}"`;
      await ask(page, `((form) => { if (!form) return; (${FILL})(form); form.requestSubmit(); })([...document.querySelectorAll('form[data-act]')][${i}])`).catch(rethrowFroze);
      await page.waitForTimeout(180);
      await junkCheck(page, doing, problems);
    }
    const seen = new Set<string>();
    for (let n = 0; n < MAX_PRESSES && Date.now() < end && !problems.length; n++) {
      const next = await ask<{ key: string; label: string } | null>(page, `(${NEXT})(${JSON.stringify([...seen])})`);
      if (!next) break;
      seen.add(next.key);
      doing = `pressing "${next.label}"`;
      await ask(page, `(${PRESS})()`).catch(rethrowFroze);
      await page.waitForTimeout(160);
      await junkCheck(page, doing, problems);
    }
    // The agent edits the data from chat: the page has to redraw from what it is handed.
    doing = 'redrawing with the data it started with (naiwa.render must draw everything from naiwa.data)';
    await ask(page, 'document.activeElement && document.activeElement.blur(); window.__naiwa.receive(JSON.parse(document.getElementById("naiwa-data").textContent), 0)').catch((e: Error) => {
      rethrowFroze(e);
      problems.push(`While ${doing}: ${e.message}`);
    });
    await page.waitForTimeout(120);
    // Picking a day or opening a map (the ready parts) is only looking.
    if ([...seen].filter((key) => !/^\w+\|nw-/.test(key)).length + forms > 0 && !posts.some((p) => p.type === 'ops')) {
      warnings.push('Pressing every control never saved anything. If it is meant to remember what the user does, change naiwa.data and call naiwa.save().');
    }
  }
  return { problems: [...new Set(problems)].slice(0, 5), warnings, summary, text: text.slice(0, 700) };
}

const standIn = ({ width, height }: SpacePhoto) => `data:image/svg+xml,${encodeURIComponent(`<svg xmlns="http://www.w3.org/2000/svg" width="${Number(width) || 600}" height="${Number(height) || 600}"><rect width="100%" height="100%" fill="#8a8"/></svg>`)}`;

const PICK = ([token, photo]: readonly [string | undefined, string]) => {
  const page = (globalThis as unknown as { __naiwa: { photo(token: string | undefined, got: object): void } }).__naiwa;
  page.photo(token, { key: 'testpick1', photo });
  page.photo(token, { key: 'testpick1', name: 'Test', category: 'Test', color: 'Test' });
};

const visible = async (page: Page) => (await ask<string>(page, 'document.body.innerText')).replace(/\s+/g, ' ').trim();

async function junkCheck(page: Page, doing: string, problems: string[]): Promise<void> {
  const text = await visible(page);
  const junk = text.match(/undefined|NaN|\[object Object\]|Invalid Date/);
  if (junk) problems.push(`After ${doing} the page shows "${junk[0]}": …${text.slice(Math.max(0, text.indexOf(junk[0]) - 40), text.indexOf(junk[0]) + 40)}…`);
}

const FILL = `(form) => {
  for (const el of form.querySelectorAll('input,select,textarea')) {
    if (el.disabled || el.readOnly) continue;
    if (el.tagName === 'SELECT') { if (!el.value && el.options.length) el.selectedIndex = el.options.length - 1; }
    else if (el.type === 'checkbox' || el.type === 'radio') el.checked = true;
    else if (el.type === 'date') el.value = el.value || '2027-01-02';
    else if (el.type === 'time') el.value = el.value || '09:30';
    else if (el.type === 'number' || el.type === 'range' || /numeric|decimal/.test(el.inputMode)) el.value = el.value || '12';
    else if (!/^(button|submit|hidden|color|month|week|datetime-local)$/.test(el.type)) el.value = el.value || (document.documentElement.lang === 'en' ? 'Just a test' : '测试一下');
  }
}`;

/** The next control not pressed yet: one per action and label, so a long list isn't pressed row by row. */
const NEXT = `(seen) => {
  const all = [...document.querySelectorAll('[data-act],button')].filter((el) => el.tagName !== 'FORM' && !el.disabled && el.getClientRects().length && !(el.tagName === 'BUTTON' && !el.dataset.act && el.closest('form[data-act]')));
  const items = all.map((el) => { const label = (el.getAttribute('aria-label') || el.innerText || el.placeholder || el.type || el.tagName).trim().slice(0, 30); const act = el.dataset.act || ''; return { el, key: el.tagName + '|' + act + '|' + (act ? JSON.stringify({ ...el.dataset, id: undefined, nbNext: undefined }) : label), label: label || act, last: /del|remove|clear|reset|删|清/i.test(act + label) }; });
  const next = items.filter((x) => !seen.includes(x.key)).sort((a, b) => a.last - b.last)[0];
  for (const el of document.querySelectorAll('[data-nb-next]')) el.removeAttribute('data-nb-next');
  if (!next) return null;
  next.el.setAttribute('data-nb-next', next.key);
  return { key: next.key, label: next.label };
}`;

const PRESS = `() => {
  const el = document.querySelector('[data-nb-next]');
  if (!el) return;
  if (el.type === 'checkbox' || el.type === 'radio' || !/^(INPUT|SELECT|TEXTAREA)$/.test(el.tagName)) return el.click();
  if (el.tagName === 'SELECT') el.selectedIndex = el.options.length - 1;
  else if (el.type === 'number' || el.type === 'range' || /numeric|decimal/.test(el.inputMode)) el.value = '12';
  else if (el.type === 'date') el.value = '2027-01-02';
  else if (el.type === 'time') el.value = '09:30';
  else el.value = document.documentElement.lang === 'en' ? 'Just a test' : '测试一下';
  el.dispatchEvent(new Event('change', { bubbles: true }));
}`;
