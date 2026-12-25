import { createHash } from 'node:crypto';
import { existsSync, readFileSync } from 'node:fs';
import { chromium, type BrowserContext, type CDPSession, type Frame, type Page } from 'playwright-core';
import { writePrivate } from './config.ts';
import { FOCUS_JS, MAX_ELEMENTS, SELECT_AT_JS, SELECT_SET_JS, SNAPSHOT_JS } from './pageScripts.ts';

/**
 * Naiwa's browser on this Mac: the Google Chrome that's installed, with a profile of its own (~/.naiwa/chrome),
 * so it never touches your everyday Chrome and stays signed in to whatever you log into for it. Each task works
 * in its own window. Pages run in phone mode (iPhone viewport, touch, mobile UA): the live view in the app shows
 * them 1:1, and your taps and typing during a takeover go back as touch and key events.
 */

const UA = 'Mozilla/5.0 (iPhone; CPU iPhone OS 18_5 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.5 Mobile/15E148 Safari/604.1';
const SCALE = 3; // iPhone pixel density, so pages pick their sharpest images
const FRAME_SCALE = 2; // live-view pixels per CSS pixel
const CHROME = '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome';

export const chromeInstalled = () => existsSync(CHROME);

type Args = Record<string, unknown>;
type Json = Record<string, unknown>;

const sleep = (ms: number) => new Promise((r) => setTimeout(r, ms));
const num = (v: unknown, fallback = 0) => (Number.isFinite(Number(v)) ? Number(v) : fallback);

function within<T>(p: Promise<T>, ms: number): Promise<T> {
  let timer: NodeJS.Timeout;
  return Promise.race([p, new Promise<never>((_, no) => (timer = setTimeout(() => no(new Error('timed out')), ms)))]).finally(() => clearTimeout(timer));
}

function siteOf(host: string): string {
  const parts = host.replace(/^\./, '').split('.');
  const deep = parts.length > 2 && parts.at(-1)!.length === 2 && parts.at(-2)!.length <= 3;
  return parts.slice(deep ? -3 : -2).join('.');
}

/** Pages on this Mac or the home network (Naiwa's own ports, the router's admin page) aren't for the agent. */
export function privateHost(host: string): boolean {
  const h = host.toLowerCase().replace(/^\[|\]$/g, '').replace(/\.$/, '');
  if (h === 'localhost' || h.endsWith('.localhost') || h.endsWith('.local') || !/[.:]/.test(h)) return true;
  if (h.includes(':')) return h === '::' || h === '::1' || /^(f[cd]|fe[89ab])/.test(h) || h.startsWith('::ffff:');
  const m = h.match(/^(\d+)\.(\d+)\.\d+\.\d+$/);
  if (!m) return false;
  const [a, b] = [Number(m[1]), Number(m[2])];
  return a === 0 || a === 10 || a === 127 || (a === 100 && b >= 64 && b < 128) || (a === 169 && b === 254) || (a === 172 && b >= 16 && b < 32) || (a === 192 && b === 168);
}

/** One task's window(s). */
interface Desk {
  page: Page | null;
  pages: Set<Page>;
  viewport: { width: number; height: number };
}

export class Browser {
  private context: BrowserContext | null = null;
  private launching: Promise<BrowserContext> | null = null;
  private desks = new Map<string, Desk>();
  /** Held open for the page's whole life: Chrome drops a session's emulation when it detaches. */
  private sessions = new Map<Page, CDPSession>();

  private profile: string;
  private loginsFile: string;
  private headless: boolean;

  constructor(opts: { profile: string; loginsFile: string; headless: boolean }) {
    this.profile = opts.profile;
    this.loginsFile = opts.loginsFile;
    this.headless = opts.headless;
  }

  get ready() {
    return this.context !== null;
  }

  private async open(): Promise<BrowserContext> {
    if (this.context) return this.context;
    this.launching ??= (async () => {
      if (!chromeInstalled()) throw new Error('Google Chrome is not installed on this Mac. Install it from google.com/chrome.');
      const context = await chromium.launchPersistentContext(this.profile, {
        channel: 'chrome',
        headless: this.headless,
        viewport: null,
        ignoreDefaultArgs: ['--enable-automation'],
        args: [
          '--window-size=430,960',
          '--no-first-run',
          '--no-default-browser-check',
          '--hide-crash-restore-bubble',
          // Covered or minimized windows keep rendering, or the live view would freeze.
          '--disable-backgrounding-occluded-windows',
          '--disable-renderer-backgrounding',
          '--disable-background-timer-throttling',
        ],
      });
      context.on('page', (p) => void this.popup(p));
      context.on('close', () => {
        this.context = null;
        this.desks.clear();
        this.sessions.clear();
      });
      this.context = context;
      return context;
    })().finally(() => {
      this.launching = null;
    });
    return this.launching;
  }

  async close(): Promise<void> {
    await this.context?.close().catch(() => {});
  }

  private desk(task: string): Desk {
    let d = this.desks.get(task);
    if (!d) this.desks.set(task, (d = { page: null, pages: new Set(), viewport: { width: 390, height: 844 } }));
    return d;
  }

  /** A link opened a new tab: it belongs to the task whose page opened it, and that's where things continue. */
  private async popup(page: Page): Promise<void> {
    const opener = await page.opener().catch(() => null);
    if (!opener) return;
    for (const desk of this.desks.values()) {
      if (desk.pages.has(opener)) await this.adopt(desk, page).catch(() => {});
    }
  }

  private async adopt(desk: Desk, page: Page): Promise<void> {
    if (!this.sessions.has(page)) {
      this.sessions.set(page, await page.context().newCDPSession(page));
      page.on('close', () => {
        this.sessions.delete(page);
        desk.pages.delete(page);
        if (desk.page === page) desk.page = [...desk.pages].at(-1) ?? null;
      });
      // Alerts and confirms would block the page: say yes, like a tap on OK.
      page.on('dialog', (d) => void d.accept().catch(() => {}));
      // Wherever a link or redirect leads, not to this Mac's own services.
      page.on('framenavigated', (f) => {
        if (f === page.mainFrame() && !allowedUrl(f.url())) void page.goto('about:blank').catch(() => {});
      });
      await this.emulate(desk, page);
    }
    desk.pages.add(page);
    desk.page = page;
  }

  private async emulate(desk: Desk, page: Page): Promise<void> {
    const s = this.sessions.get(page)!;
    const { width, height } = desk.viewport;
    await s.send('Emulation.setDeviceMetricsOverride', {
      width, height, deviceScaleFactor: SCALE, mobile: true, screenWidth: width, screenHeight: height,
      screenOrientation: { type: 'portraitPrimary', angle: 0 },
    });
    await s.send('Emulation.setTouchEmulationEnabled', { enabled: true, maxTouchPoints: 5 });
    await s.send('Emulation.setFocusEmulationEnabled', { enabled: true });
    // No userAgentMetadata: Chrome then sends no client hints, like Safari.
    await s.send('Emulation.setUserAgentOverride', { userAgent: UA, acceptLanguage: 'zh-CN,zh;q=0.9,en;q=0.8', platform: 'iPhone' });
  }

  private async newPage(desk: Desk): Promise<Page> {
    const page = await (await this.open()).newPage();
    await this.adopt(desk, page); // phone mode before the first request
    return page;
  }

  private async current(task: string): Promise<{ desk: Desk; page: Page; cdp: CDPSession }> {
    const desk = this.desk(task);
    const page = desk.page && !desk.page.isClosed() ? desk.page : await this.newPage(desk);
    return { desk, page, cdp: this.sessions.get(page)! };
  }

  /** The task ended: its windows go, the logins stay in the profile. */
  async release(task: string): Promise<void> {
    const desk = this.desks.get(task);
    this.desks.delete(task);
    await Promise.all([...(desk?.pages ?? [])].map((p) => p.close().catch(() => {})));
  }

  // The agent's commands ------------------------------------------------------------------------------------

  async command(task: string, cmd: string, a: Args): Promise<Json> {
    if (cmd === 'open') {
      let url = String(a.url ?? '').trim();
      if (!/^[a-z][a-z0-9+.-]*:/i.test(url)) url = `https://${url}`;
      if (!allowedUrl(url)) throw new Error('Only public http(s) pages can be opened.');
      const desk = this.desk(task);
      const old = desk.page;
      const page = await this.newPage(desk);
      if (old && old.url() === 'about:blank') await old.close().catch(() => {});
      await page.goto(url, { timeout: 45_000, waitUntil: 'domcontentloaded' });
      return this.snapshot(desk, page);
    }
    const { desk, page } = await this.current(task);
    if (cmd === 'snapshot') return this.snapshot(desk, page);
    if (cmd === 'act') {
      await this.act(page, desk, a);
      return this.snapshot(desk, desk.page ?? page);
    }
    throw new Error(`unknown command ${cmd}`);
  }

  private async snapshot(desk: Desk, page: Page): Promise<Json> {
    await page.waitForLoadState('domcontentloaded', { timeout: 15_000 }).catch(() => {});
    await page.waitForLoadState('networkidle', { timeout: 4000 }).catch(() => {});
    const snap = (await page.evaluate(`(${SNAPSHOT_JS.trim()})(${MAX_ELEMENTS})`)) as Json;
    return { ok: true, ...snap, tabs: desk.pages.size };
  }

  private async act(page: Page, desk: Desk, a: Args): Promise<void> {
    const action = String(a.action ?? '');
    const target = a.ref == null ? null : page.locator(`[data-nb-ref="${num(a.ref)}"]`).first();
    const need = () => {
      if (!target) throw new Error(`${action} needs ref (a number from the last snapshot)`);
      return target;
    };
    const timeout = 10_000;
    switch (action) {
      case 'click': await need().click({ timeout }); break;
      case 'type':
        await need().fill(String(a.text ?? ''), { timeout });
        if (a.submit) await need().press('Enter');
        break;
      case 'select': await need().selectOption({ label: String(a.text ?? '') }, { timeout }); break;
      case 'check': await need().setChecked(a.checked !== false, { timeout }); break;
      case 'press': await page.keyboard.press(String(a.key ?? 'Enter')); break;
      case 'scroll':
        await page.mouse.move(desk.viewport.width / 2, desk.viewport.height / 2);
        await page.mouse.wheel(0, num(a.dy, 700));
        break;
      case 'back': await page.goBack({ timeout: 15_000 }); break;
      case 'wait': await sleep(Math.min(10, num(a.seconds, 2)) * 1000); break;
      default: throw new Error(`unknown action ${action}`);
    }
    await sleep(800);
  }

  // The live view and the user's hands ------------------------------------------------------------------------

  async frame(task: string): Promise<{ image: Buffer; meta: Json; etag: string }> {
    const { desk, page, cdp } = await this.current(task);
    const { cssVisualViewport: v } = await within(cdp.send('Page.getLayoutMetrics'), 3000);
    const shot = await within(
      cdp.send('Page.captureScreenshot', {
        format: 'jpeg', quality: 62, optimizeForSpeed: true,
        clip: { x: v.pageX, y: v.pageY, width: v.clientWidth, height: v.clientHeight, scale: FRAME_SCALE / SCALE },
      }),
      6000,
    );
    const quick = <T>(p: Promise<T>, fallback: T) => within(p, 1500).catch(() => fallback);
    const [title, focus, history, state] = await Promise.all([
      quick(page.title(), ''),
      quick(this.focus(page), null),
      quick(cdp.send('Page.getNavigationHistory').then((h) => h.currentIndex > 0), false),
      quick(page.evaluate('document.readyState') as Promise<unknown>, 'loading'),
    ]);
    const image = Buffer.from(shot.data, 'base64');
    return {
      image,
      etag: `"${createHash('md5').update(image).digest('hex').slice(0, 16)}"`,
      meta: { url: page.url(), title, focus, viewport: [desk.viewport.width, desk.viewport.height], tabs: desk.pages.size, canGoBack: history, loading: state !== 'complete' },
    };
  }

  private async focus(page: Page): Promise<Json | null> {
    const ask = (f: Frame) => f.evaluate(`(${FOCUS_JS.trim()})()`) as Promise<Json | null>;
    const top = await ask(page.mainFrame());
    if (!top?.iframe) return top;
    // Focus is inside a frame (login boxes often are): find it, and place its rect on the page.
    for (const frame of page.frames().slice(1)) {
      try {
        const inner = await ask(frame);
        if (!inner || inner.iframe) continue;
        const box = await (await frame.frameElement()).boundingBox();
        if (box) {
          const [x, y, w, h] = inner.rect as number[];
          inner.rect = [Math.round(box.x + x), Math.round(box.y + y), w, h];
        }
        return inner;
      } catch {
        continue;
      }
    }
    return null;
  }

  async input(task: string, b: Args): Promise<Json> {
    const { desk, page, cdp } = await this.current(task);
    const x = num(b.x);
    const y = num(b.y);
    const touch = (type: 'touchStart' | 'touchMove' | 'touchEnd', px = 0, py = 0) =>
      cdp.send('Input.dispatchTouchEvent', { type, touchPoints: type === 'touchEnd' ? [] : [{ x: px, y: py, radiusX: 4, radiusY: 4, force: 1 }] });
    switch (b.type) {
      case 'tap': {
        const select = await page.evaluate(`(${SELECT_AT_JS.trim()})([${x}, ${y}])`).catch(() => null);
        if (select) return { ok: true, select };
        await touch('touchStart', x, y);
        await sleep(50);
        await touch('touchEnd');
        break;
      }
      case 'choose': await page.evaluate(`(${SELECT_SET_JS.trim()})([${x}, ${y}, ${num(b.index)}])`); break;
      case 'swipe': await this.swipe(desk, touch, x, y, num(b.dx), num(b.dy), num(b.velocity)); break;
      case 'scroll':
        await page.mouse.move(desk.viewport.width / 2, desk.viewport.height / 2);
        await page.mouse.wheel(0, num(b.dy));
        break;
      case 'text': await page.keyboard.insertText(String(b.text ?? '').slice(0, 2000)); break;
      case 'key': {
        const names: Record<string, string> = { backspace: 'Backspace', enter: 'Enter', tab: 'Tab', escape: 'Escape' };
        const key = names[String(b.key ?? '').toLowerCase()] ?? String(b.key || 'Enter');
        for (let i = Math.max(1, Math.min(200, num(b.count, 1))); i > 0; i--) await page.keyboard.press(key);
        break;
      }
      case 'back': await page.goBack({ timeout: 10_000 }); break;
      case 'forward': await page.goForward({ timeout: 10_000 }); break;
      case 'reload': await page.reload({ timeout: 15_000, waitUntil: 'commit' }); break;
      case 'viewport': {
        const width = Math.max(320, Math.min(500, Math.round(num(b.width, 390))));
        const height = Math.max(400, Math.min(1100, Math.round(num(b.height, 844))));
        if (width !== desk.viewport.width || height !== desk.viewport.height) {
          desk.viewport = { width, height };
          for (const p of desk.pages) await this.emulate(desk, p).catch(() => {});
        }
        break;
      }
      default: throw new Error(`unknown input ${String(b.type)}`);
    }
    return { ok: true };
  }

  /** Replays the finger's drag as touch events at the speed it let go with: a flick keeps gliding, a drag that
   *  stopped stays put. Touch rather than a wheel, so pages with their own touch scrolling move too. */
  private async swipe(
    desk: Desk,
    touch: (type: 'touchStart' | 'touchMove' | 'touchEnd', x?: number, y?: number) => Promise<unknown>,
    x: number, y: number, dx: number, dy: number, velocity: number,
  ): Promise<void> {
    const dist = Math.hypot(dx, dy);
    if (dist < 1) return;
    const { width: w, height: h } = desk.viewport;
    // Keep the whole drag on the screen.
    if (Math.abs(dx) < w - 2) x = Math.min(Math.max(x, 1 - Math.min(dx, 0)), w - 1 - Math.max(dx, 0));
    if (Math.abs(dy) < h - 2) y = Math.min(Math.max(y, 1 - Math.min(dy, 0)), h - 1 - Math.max(dy, 0));
    const ms = Math.min(450, Math.max(80, (dist / Math.max(velocity, 1)) * 1000));
    const steps = Math.max(5, Math.floor(ms / 16));
    await touch('touchStart', x, y);
    for (let i = 1; i <= steps; i++) {
      await touch('touchMove', x + (dx * i) / steps, y + (dy * i) / steps);
      await sleep(ms / steps);
    }
    if (velocity < 300) {
      await sleep(120);
      await touch('touchMove', x + dx, y + dy);
    }
    await touch('touchEnd');
  }

  // Sites the user signed into during a takeover (names only; the cookies live in the Chrome profile) ----------

  logins(): Array<{ site: string; updatedAt: string }> {
    try {
      return JSON.parse(readFileSync(this.loginsFile, 'utf8')) as Array<{ site: string; updatedAt: string }>;
    } catch {
      return [];
    }
  }

  rememberLogin(task: string): number {
    const url = this.desks.get(task)?.page?.url() ?? '';
    if (!/^https?:/.test(url)) return 0;
    const site = siteOf(new URL(url).hostname);
    writePrivate(this.loginsFile, JSON.stringify([{ site, updatedAt: new Date().toISOString() }, ...this.logins().filter((l) => l.site !== site)], null, 2));
    return 1;
  }

  async forgetLogin(site: string): Promise<void> {
    const context = await this.open();
    await context.clearCookies({ domain: new RegExp(`(^|\\.)${site.replace(/[.*+?^${}()|[\]\\]/g, '\\$&')}$`) });
    writePrivate(this.loginsFile, JSON.stringify(this.logins().filter((l) => l.site !== site), null, 2));
  }
}

function allowedUrl(raw: string): boolean {
  if (raw === 'about:blank' || raw === '' || raw.startsWith('chrome-error:')) return true;
  try {
    const u = new URL(raw);
    return /^https?:$/.test(u.protocol) && !privateHost(u.hostname);
  } catch {
    return false;
  }
}
