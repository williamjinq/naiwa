import { spawn } from 'node:child_process';
import { copyFileSync, mkdirSync, mkdtempSync, readdirSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { createServer } from 'node:http';
import { homedir } from 'node:os';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { chromium, type Page } from 'playwright-core';

/**
 * Spaces with the real model, end to end: a throwaway Naiwa on this Mac is asked for spaces in chat and from the
 * app's composer, then each one is opened in Chrome and used like a person would. Costs model calls.
 *
 *   pnpm eval:spaces [name…]     model settings come from EVAL_ENV (default ~/.naiwa/.env); pages land in EVAL_OUT
 */
type Space = { id: string; title: string; symbol: string; summary: string; data: Record<string, unknown>; rev: number; taskId: string | null };
type Task = { id: string; title: string; status: string; error?: string; brief: string };
type Reply = { text: string; tools: string[]; labels: string };
type Message = { role: string; content: string; toolEvents: Array<{ name: string; label: string; detail: string; taskId?: string }> };
interface Ctx {
  say(text: string): Promise<Reply>;
  build(prompt: string, spaceId?: string): Promise<Task>;
  /** Waits for the task and returns the space it made or changed. */
  finish(task: Task): Promise<Space>;
  newest(seenBefore: Set<string>): Promise<Task>;
  spaces(): Promise<Space[]>;
  tasks(): Promise<Task[]>;
  steps(task: Task): Promise<Array<{ label: string; detail: string }>>;
  /** The chat message that brought the task's result back. */
  relayed(task: Task): Promise<{ content: string; toolEvents: Array<{ label: string; detail: string }> }>;
  open(space: Space, name: string): Promise<Page>;
  get(id: string): Promise<Space>;
  edit(id: string, ops: object[]): Promise<void>;
  /** Keeps a picture, as the app does with one the user picked. */
  keep(bytes: Buffer, type: string): Promise<string>;
  describe(photo: string, categories: string[]): Promise<{ name: string; category: string; color: string }>;
}

const ok = (cond: unknown, why: string) => {
  if (!cond) throw new Error(why);
};
const has = (space: Space, ...words: string[]) => {
  const all = JSON.stringify(space.data);
  for (const w of words) ok(all.includes(w), `data is missing ${w}: ${all.slice(0, 400)}`);
};
const CHINESE = /[\u3000-\u303f\u3400-\u9fff\uff00-\uffef]/;
/** The Mac owner's own name may be Chinese, and may be used. */
let owner = '';
const english = (what: string, said: string) => {
  // Also as the initial on an avatar.
  const text = [owner, ...owner].filter(Boolean).reduce((t, name) => t.replaceAll(name, ''), said);
  const at = text.search(CHINESE);
  ok(at < 0, `${what} has Chinese in it: …${text.slice(Math.max(0, at - 60), at + 60)}…`);
};
/** The app's language, sent with every request. */
let language = 'zh-Hans';
const settle = (page: Page) => page.waitForTimeout(700);

/** What a page shows across its tabs, if it has any; ends on the first one. */
async function everyTab(page: Page): Promise<string> {
  const tabs = page.locator('.seg').first().locator('[data-act]:visible');
  let all = await page.locator('body').innerText();
  for (let i = (await tabs.count()) - 1; i >= 0; i--) {
    await tabs.nth(i).click();
    await settle(page);
    all += `\n${await page.locator('body').innerText()}`;
  }
  return all;
}

/** 480, 200 and 60 split four ways; then one more bill of 40. */
async function bills(page: Page, add: RegExp, what: string): Promise<void> {
  const text = await everyTab(page);
  ok(/740/.test(text), `total 740 is not shown: ${text.slice(0, 300)}`);
  // As balances (295, −125, −185) or as transfers (185 + 110 to me, 15 to 小林).
  ok(/185/.test(text) && ((/295/.test(text) && /125/.test(text)) || (/110/.test(text) && /15\b/.test(text))), `the settlement is wrong: ${text.slice(0, 300)}`);
  // Add a bill of 40: the total follows, and it is stored.
  const adds = page.locator('[data-act]:visible').filter({ hasText: add });
  if (!(await page.locator('form:visible').count())) {
    // Adding may live on the tab with the bills.
    if (!(await adds.count())) await page.locator('.seg [data-act]:visible').filter({ hasText: /bill|expense|账|明细/i }).first().click();
    await settle(page);
    if (!(await page.locator('form:visible').count())) await adds.first().click();
  }
  await settle(page);
  const form = page.locator('form:visible').first();
  for (const input of await form.locator('input:visible').all()) {
    const type = (await input.getAttribute('type')) ?? 'text';
    const numeric = type === 'number' || /numeric|decimal/.test((await input.getAttribute('inputmode')) ?? '');
    if (numeric) await input.fill('40');
    else if (type === 'text') await input.fill(what);
  }
  await form.locator('button:not([type=button]):visible').last().click();
  await settle(page);
  ok(/780/.test(await everyTab(page)), 'after adding 40 the total is not 780');
}

const CASES: Record<string, (c: Ctx) => Promise<void>> = {
  // One story: made in chat, ticked on the phone, ticked from chat, then changed without losing anything.
  async packing(c) {
    const before = new Set((await c.tasks()).map((t) => t.id));
    const r = await c.say('下周五去京都四天，两大一小（孩子 3 岁）。帮我做个行李清单，我要边收拾边打勾。一定要有：护照、日元现金、儿童推车、退烧药、充电器');
    ok(r.tools.includes('build_space'), `expected build_space, got ${r.tools.join(', ') || 'no tools'}`);
    const made = await c.finish(await c.newest(before));
    has(made, '护照', '推车', '退烧药', '充电器');
    const page = await c.open(made, 'packing');
    ok((await page.locator('body').innerText()).includes('护照'), 'the page does not show 护照');
    await page.locator('[data-act]:visible').filter({ hasNot: page.locator('[data-act]') }).and(page.locator('input[type=checkbox]')).first().click();
    await settle(page);
    const ticked = await c.get(made.id);
    ok(JSON.stringify(ticked.data) !== JSON.stringify(made.data), 'ticking a box did not change the stored data');

    const chat = await c.say('儿童推车和退烧药我都收好了');
    ok(chat.tools.includes('edit_space_data'), `expected edit_space_data, got ${chat.tools.join(', ') || 'no tools'}`);
    const edited = await c.get(made.id);
    const item = (s: Space, w: string) => find(s.data, (o) => Object.values(o).some((v) => typeof v === 'string' && v.includes(w)));
    for (const w of ['推车', '退烧药']) ok(Object.values(item(edited, w) ?? {}).includes(true), `${w} is not ticked after telling it in chat: ${JSON.stringify(item(edited, w))}`);

    const seen = new Set((await c.tasks()).map((t) => t.id));
    const change = await c.say('行李清单每样东西标上谁负责收：证件和钱归爸爸，孩子的东西归妈妈，其他你来分。再加个按人筛选');
    ok(change.tools.includes('build_space'), `expected build_space for the change, got ${change.tools.join(', ')}`);
    const changed = await c.finish(await c.newest(seen));
    ok(changed.id === made.id, 'the change made a second space');
    for (const w of ['推车', '退烧药']) ok(Object.values(item(changed, w) ?? {}).includes(true), `${w} lost its tick in the change`);
    const after = await c.open(changed, 'packing-filter');
    // Every row may carry a 妈妈 tag that reassigns it; the filter is the one there are few of.
    const moms = after.locator('[data-act]:visible').filter({ hasText: /^\s*妈妈/ });
    const acts = await moms.evaluateAll((els) => els.map((e) => (e as unknown as { dataset: { act: string } }).dataset.act));
    ok(acts.length, 'no filter for 妈妈');
    const times = (a: string) => acts.filter((x) => x === a).length;
    await moms.nth(acts.indexOf([...acts].sort((a, b) => times(a) - times(b))[0])).click();
    await settle(after);
    const shown = await after.locator('body').innerText();
    // By full names: a summary of the must-haves on top may well keep saying 护照.
    const dads = objects(changed.data).filter((o) => Object.values(o).includes('爸爸')).map((o) => String(o.title ?? o.name ?? o.text ?? '')).filter(Boolean);
    const left = dads.length ? dads.filter((n) => shown.includes(n)) : ['护照'].filter((n) => shown.includes(n));
    ok(shown.includes('推车') && left.length <= dads.length / 4, `filtering by 妈妈 should show 推车 and hide what 爸爸 packs, still there: ${left.join('、')}`);
  },

  async split(c) {
    const s = await c.finish(await c.build('聚餐 AA：我、小林、阿May、老陈四个人。火锅 480 我付的，KTV 200 小林付的，打车 60 阿May付的，都是四个人平摊。要能继续加账，自动算谁该给谁多少。'));
    const page = await c.open(s, 'split');
    await bills(page, /加|记/, '奶茶');
    has(await c.get(s.id), '奶茶');
  },

  async workout(c) {
    const s = await c.finish(await c.build('健身打卡：每周目标练 4 次，记每次练了什么和多久，看这周还差几次、连续几周达标'));
    const page = await c.open(s, 'workout');
    ok(/4/.test(await page.locator('body').innerText()), 'the goal of 4 is not shown');
    const button = page.locator('form:visible button:not([type=button]), button[data-act]:visible').filter({ hasText: /打卡|记|加|完成/ }).first();
    for (const input of await page.locator('form:visible input:visible').all()) {
      const t = (await input.getAttribute('type')) ?? 'text';
      if (t === 'number') await input.fill('45');
      else if (t === 'text') await input.fill('深蹲');
    }
    await button.click();
    await settle(page);
    const form = page.locator('form:visible').first();
    if (JSON.stringify((await c.get(s.id)).data) === JSON.stringify(s.data) && (await form.count())) {
      for (const input of await form.locator('input:visible').all()) if (((await input.getAttribute('type')) ?? 'text') !== 'date') await input.fill('45').catch(() => {});
      await form.locator('button:not([type=button]):visible').last().click();
      await settle(page);
    }
    ok(JSON.stringify((await c.get(s.id)).data) !== JSON.stringify(s.data), 'logging a workout did not change the stored data');
  },

  async research(c) {
    const s = await c.finish(await c.build('旧金山周末带 3 岁孩子去哪玩，挑 5 个地方，每个写清楚地址、大概要多久、下雨能不能去，去过的能打勾'));
    const page = await c.open(s, 'research');
    const text = await page.locator('body').innerText();
    ok(/\d+[^\n]{0,30}(St|Ave|Dr|Blvd|Pier|Street|Avenue|Way|Rd|Plaza|Embarcadero|街|路)/i.test(text), `no real address: ${text.slice(0, 400)}`);
  },

  // The approved trip and wardrobe screens, from a sentence: parts, real photos, real places, then changes from chat.
  async trip(c) {
    const before = new Set((await c.tasks()).map((t) => t.id));
    const r = await c.say('1 月 15 日到 17 日去京都三天，第一次去，喜欢安静的寺院和老街，不要太赶。帮我排一个能随时翻的行程，要有地图和照片');
    ok(r.tools.includes('build_space'), `expected build_space, got ${r.tools.join(', ') || 'no tools'}`);
    const made = await c.finish(await c.newest(before));
    type Stop = { id: string; title: string; time?: string; photo?: string; lat?: number; lng?: number };
    console.log(`    asked: ${(await c.tasks()).find((t) => !before.has(t.id))?.brief.split('\n').slice(3, -2).join(' ').slice(0, 900)}`);
    const days = (s: Space) => (s.data.days ?? []) as Array<{ id: string; date: string; title?: string; stops: Stop[] }>;
    ok(days(made).length === 3, `expected 3 days: ${JSON.stringify(made.data).slice(0, 300)}`);
    const stops = days(made).flatMap((d) => d.stops);
    console.log(`    ${stops.length} stops, ${stops.filter((x) => x.photo).length} with photos, cover ${Boolean(made.data.photo)}: ${stops.map((x) => x.title).join('、')}`);
    ok(stops.length >= 6 && stops.filter((x) => x.photo).length >= stops.length * 0.6, 'too few stops have photos');
    ok(stops.every((x) => Math.abs(Number(x.lat) - 35) < 0.4 && Math.abs(Number(x.lng) - 135.75) < 0.4), 'a stop is not in Kyoto');
    const page = await c.open(made, 'trip');
    for (const part of ['.nw-cover', '.nw-days', '.nw-map', '.nw-stop']) ok(await page.locator(part).count(), `no ${part}`);
    await page.locator('.nw-days button').nth(2).click();
    ok((await page.locator('body').innerText()).includes(days(made)[2].stops[0].title), 'the third day does not show its stops');

    const chat = await c.say('第三天太满了，松一点');
    ok(chat.tools.includes('edit_space_data'), `expected edit_space_data, got ${chat.tools.join(', ') || 'no tools'}`);
    const lighter = await c.get(made.id);
    ok(days(lighter)[2].stops.length < days(made)[2].stops.length, 'the third day has as many stops as before');
    ok(JSON.stringify(days(lighter).slice(0, 2)) === JSON.stringify(days(made).slice(0, 2)), 'another day changed');
    await c.open(lighter, 'trip-lighter');

    // A wardrobe for it: the clothes come from the user, the outfits from the agent.
    const seen = new Set((await c.tasks()).map((t) => t.id));
    const w = await c.say('再给我做一个衣橱，我自己拍照把衣服放进去，按类别看，以后你帮我搭每天穿什么');
    ok(w.tools.includes('build_space'), `expected build_space, got ${w.tools.join(', ') || 'no tools'}`);
    const closet = await c.finish(await c.newest(seen));
    ok(Array.isArray(closet.data.items) && !closet.data.items.length, `the wardrobe should start empty: ${JSON.stringify(closet.data).slice(0, 200)}`);
    const empty = await c.open(closet, 'wardrobe-empty');
    ok(await empty.locator('[data-act="nw-add"]').count(), 'no button to add clothes');
    const art = fileURLToPath(new URL('../../ios/Naiwa/Resources/SpaceDemo/', import.meta.url));
    const cats = ['外套', '上衣', '下装', '裙子', '鞋', '包', '配饰'];
    const items = [];
    for (const f of readdirSync(art).filter((n) => /\.webp$/.test(n)).slice(0, 12)) {
      const photo = await c.keep(readFileSync(join(art, f)), 'image/webp');
      items.push({ id: f.slice(8, 14), photo, ...(await c.describe(photo, cats)) });
    }
    console.log(`    named: ${items.map((i) => `${i.name}/${i.category}/${i.color}`).join('、')}`);
    ok(items.filter((i) => i.name && cats.includes(i.category)).length >= 10, 'most clothes should get a name and a category');
    await c.edit(closet.id, items.map((value) => ({ op: 'insert', path: ['items'], value })));
    const plan = await c.say('从我的衣橱里，给京都这三天每天搭一套');
    ok(plan.tools.includes('edit_space_data'), `expected edit_space_data, got ${plan.tools.join(', ') || 'no tools'}`);
    const dressed = await c.get(closet.id);
    const outfits = (dressed.data.outfits ?? []) as Array<{ date?: string; items: string[] }>;
    const known = new Set(items.map((i) => i.id));
    ok(outfits.length === 3 && outfits.every((o) => o.items.length >= 3 && o.items.every((x) => known.has(x))), `outfits: ${JSON.stringify(outfits)}`);
    ok(outfits.map((o) => o.date).join() === days(made).map((d) => d.date).join(), 'the outfits are not on the days of the trip');
    const full = await c.open(dressed, 'wardrobe');
    ok(Number((await full.locator('.nw-outfits button').first().boundingBox())?.width) < 210, 'an outfit card is stretched');
    ok((await full.locator(`.nw-outfits [data-trip="${made.id}"]`).count()) === 3, 'the outfits are not linked to the trip');
    ok((await full.locator('.nw-outfits button').count()) === 3, 'the outfits do not show');
  },

  // Someone whose app is in English: not a word of Chinese anywhere, and the sums still work.
  async english(c) {
    const before = new Set((await c.tasks()).map((t) => t.id));
    const r = await c.say('Dinner with Sam, Priya and Leo, so four of us. I paid 480 for the food, Sam paid 200 for karaoke, Priya paid 60 for the cab, all split evenly four ways. Can you make me something to split this? I want to keep adding bills and see who owes whom.');
    ok(r.tools.includes('build_space'), `expected build_space, got ${r.tools.join(', ') || 'no tools'}`);
    english('the reply', r.text + r.labels);
    const task = await c.newest(before);
    english('the task title', task.title);
    const s = await c.finish(task);
    english('the title', s.title);
    english('the tile line', s.summary);
    english('the data', JSON.stringify(s.data));
    english('the steps', JSON.stringify(await c.steps(task)));
    const page = await c.open(s, 'english');
    english('the page', await everyTab(page));
    english('the page source', await page.content());
    await bills(page, /add|new|\+/i, 'Bubble tea');
    has(await c.get(s.id), 'Bubble tea');
    english('the page after adding a bill', await everyTab(page));
    const back = await c.relayed(task);
    english('the relayed message', back.content + JSON.stringify(back.toolEvents));
    console.log(`    relayed: ${back.content.replace(/\s+/g, ' ').slice(0, 200)}`);
  },

  // Things that are not a space.
  async restraint(c) {
    const before = (await c.spaces()).length;
    const tasks = (await c.tasks()).filter((t) => t.brief.startsWith('[build_space')).length;
    for (const q of ['Costco 加油要会员卡吗', '给我一句话总结一下番茄工作法', '好的，收到']) {
      const r = await c.say(q);
      ok(!r.tools.includes('build_space'), `made a space for: ${q}`);
    }
    ok((await c.spaces()).length === before || (await c.tasks()).filter((t) => t.brief.startsWith('[build_space')).length >= tasks, 'made a space nobody asked for');
  },
};

function objects(v: unknown): Array<Record<string, unknown>> {
  if (!v || typeof v !== 'object') return [];
  return [...(Array.isArray(v) ? [] : [v as Record<string, unknown>]), ...Object.values(v).flatMap(objects)];
}

function find(v: unknown, test: (o: Record<string, unknown>) => boolean): Record<string, unknown> | null {
  if (!v || typeof v !== 'object') return null;
  const kids = Object.values(v);
  if (!Array.isArray(v) && test(v as Record<string, unknown>)) return v as Record<string, unknown>;
  for (const k of kids) {
    const hit = find(k, test);
    if (hit) return hit;
  }
  return null;
}

// The throwaway host ------------------------------------------------------------------------------------------

const root = mkdtempSync(join(homedir(), '.naiwa-eval-'));
const home = join(root, 'home');
process.env.NAIWA_HOME = home;
const port = await freePort();
const base = `http://127.0.0.1:${port}`;
const out = process.env.EVAL_OUT;
if (out) mkdirSync(out, { recursive: true });
mkdirSync(home, { recursive: true });
writeFileSync(join(home, 'config.json'), JSON.stringify({ port, workspace: join(root, 'work'), headless: true }));
copyFileSync(process.env.EVAL_ENV ?? join(homedir(), '.naiwa/.env'), join(home, '.env'));

let log = '';
const host = spawn(process.execPath, [fileURLToPath(new URL('../src/cli.ts', import.meta.url)), 'start'], { env: { ...process.env, NAIWA_HOME: home } });
for (const s of [host.stdout!, host.stderr!]) s.on('data', (b) => (log += b));
const browser = await chromium.launch({ channel: 'chrome', headless: true });
let failed = 0;
try {
  await until('the host', 40_000, async () => (await fetch(`http://127.0.0.1:${port + 1}/health`)).ok);
  const want = process.argv.slice(2);
  const { createCode } = await import('../src/pairing.ts');
  const { token, user } = (await (await fetch(`${base}/api/pair`, { method: 'POST', body: JSON.stringify({ code: createCode(), device: 'eval' }), headers: { 'X-Naiwa-Language': want.includes('english') && want.length === 1 ? 'en' : 'zh-Hans' } })).json()) as { token: string; user: { displayName: string } };
  owner = user.displayName;
  const api = async <T>(path: string, method = 'GET', body?: unknown): Promise<T> => {
    const r = await fetch(base + path, { method, headers: { Authorization: `Bearer ${token}`, 'Content-Type': 'application/json', 'X-Naiwa-Language': language }, ...(body ? { body: JSON.stringify(body) } : {}), signal: AbortSignal.timeout(90_000) });
    if (!r.ok) throw new Error(`${method} ${path}: ${r.status} ${(await r.text()).slice(0, 300)}`);
    return (await r.json()) as T;
  };
  const c: Ctx = {
    async say(text) {
      const { assistant } = await chat(api, text);
      return assistant;
    },
    async build(prompt, spaceId) {
      return (await api<{ task: Task }>('/api/spaces/build', 'POST', { prompt, spaceId })).task;
    },
    async finish(task) {
      const began = Date.now();
      const done = await until(`「${task.title}」`, 420_000, async () => (await api<{ tasks: Task[] }>('/api/tasks')).tasks.find((t) => t.id === task.id && /done|failed|cancelled/.test(t.status)));
      ok(done.status === 'done', `the task ended ${done.status}: ${done.error}`);
      const steps = (await api<{ steps: Array<{ name: string; status: string; detail: string }> }>(`/api/tasks/${task.id}`)).steps;
      const tries = steps.filter((s) => s.name === 'create_space' || s.name === 'update_space');
      console.log(`    ${done.title}: ${Math.round((Date.now() - began) / 1000)}s, ${tries.length} tries${tries.filter((s) => s.status === 'error').map((s) => `\n      fixed: ${s.detail.slice(0, 160)}`).join('')}`);
      const space = (await c.spaces()).find((s) => s.taskId === task.id);
      if (!space) throw new Error(`the task made no space; steps: ${steps.map((s) => `${s.name}:${s.status}`).join(' ')}`);
      return space;
    },
    newest: (seen) => until('the task to start', 10_000, async () => (await c.tasks()).find((t) => !seen.has(t.id) && t.brief.startsWith('[build_space'))),
    spaces: async () => (await api<{ spaces: Space[] }>('/api/spaces')).spaces,
    tasks: async () => (await api<{ tasks: Task[] }>('/api/tasks')).tasks,
    steps: async (task) => (await api<{ steps: Array<{ label: string; detail: string }> }>(`/api/tasks/${task.id}`)).steps,
    relayed: (task) => until('the relayed message', 60_000, async () => (await api<{ messages: Message[] }>('/api/bootstrap')).messages.find((m) => m.toolEvents.some((e) => e.name === 'task_result' && e.taskId === task.id))),
    get: async (id) => (await api<{ space: Space }>(`/api/spaces/${id}`)).space,
    edit: async (id, ops) => void (await api(`/api/spaces/${id}`, 'PATCH', { ops })),
    async keep(bytes, type) {
      const r = await fetch(`${base}/api/images?scope=space`, { method: 'POST', headers: { Authorization: `Bearer ${token}`, 'Content-Type': type }, body: new Uint8Array(bytes) });
      if (!r.ok) throw new Error(`keeping a picture: ${r.status} ${await r.text()}`);
      return ((await r.json()) as { image: { id: string } }).image.id;
    },
    describe: (photo, categories) => api(`/api/images/${photo}/describe`, 'POST', { categories }),
    async open(space, name) {
      const { page: html } = await api<{ page: string }>(`/api/spaces/${space.id}`);
      const page = await browser.newPage({ viewport: { width: 390, height: 760 }, deviceScaleFactor: 2 });
      // Stands in for the app: edits go to the server.
      let chain: Promise<unknown> = Promise.resolve();
      await page.exposeFunction('__post', (m: { type: string; ops?: unknown[]; text?: string }) => {
        if (m.type === 'ops') chain = chain.then(() => api(`/api/spaces/${space.id}`, 'PATCH', { ops: m.ops })).catch((e) => console.log(`    edit refused: ${e}`));
      });
      await page.addInitScript('window.webkit = { messageHandlers: { naiwa: { postMessage: (m) => window.__post(JSON.parse(JSON.stringify(m))) } } }');
      // The app hands over the photos the space names.
      const photos: Record<string, string> = {};
      for (const id of new Set((JSON.stringify(space.data) + html).match(/\bimg_[a-z0-9]{10}\b/g) ?? [])) {
        const r = await fetch(`${base}/api/images/${id}`, { headers: { Authorization: `Bearer ${token}` } });
        if (r.ok) photos[id] = `data:${r.headers.get('content-type')};base64,${Buffer.from(await r.arrayBuffer()).toString('base64')}`;
      }
      await page.addInitScript((all) => { (globalThis as Record<string, unknown>).__naiwaPhotos = all; }, photos);
      await page.route('**/*', (r) => (r.request().url() === 'http://space.invalid/' ? r.fulfill({ contentType: 'text/html; charset=utf-8', body: html }) : r.abort()));
      await page.goto('http://space.invalid/');
      page.setDefaultTimeout(4000);
      if (out) {
        await page.screenshot({ path: join(out, `${name}.png`) });
        await page.emulateMedia({ colorScheme: 'dark' });
        await page.screenshot({ path: join(out, `${name}-dark.png`) });
        await page.emulateMedia({ colorScheme: 'light' });
        writeFileSync(join(out, `${name}.html`), html);
      }
      return page;
    },
  };

  const run = async (name: string) => {
    const began = Date.now();
    try {
      await CASES[name](c);
      console.log(`PASS ${name} (${Math.round((Date.now() - began) / 1000)}s)`);
    } catch (err) {
      failed++;
      console.log(`FAIL ${name} (${Math.round((Date.now() - began) / 1000)}s): ${err instanceof Error ? err.message.slice(0, 700) : err}`);
    }
  };
  const names = Object.keys(CASES).filter((n) => !want.length || want.includes(n));
  // Composer builds run side by side; the ones that chat take turns, since a new message interrupts the last.
  const chats = names.filter((n) => ['packing', 'restraint', 'trip'].includes(n));
  await Promise.all([...names.filter((n) => !chats.includes(n) && n !== 'english').map(run), (async () => { for (const n of chats) await run(n); })()]);
  // On its own: the language belongs to the account, not to one request.
  if (names.includes('english')) {
    language = 'en';
    await run('english');
  }
  if (failed) console.log(log.split('\n').filter((l) => /error|failed/i.test(l)).slice(-12).join('\n'));
} finally {
  await browser.close();
  const gone = new Promise((r) => host.on('exit', r));
  host.kill('SIGTERM');
  await Promise.race([gone, new Promise((r) => setTimeout(r, 8000))]);
  rmSync(root, { recursive: true, force: true, maxRetries: 5, retryDelay: 300 });
}
process.exit(failed ? 1 : 0);

async function chat(api: <T>(path: string, method?: string, body?: unknown) => Promise<T>, message: string): Promise<{ assistant: Reply }> {
  type Msg = Omit<Message, 'role'>;
  const r = await api<{ message?: Msg; assistantMessage?: Msg; reply?: Msg }>('/api/chat', 'POST', { message });
  const m = r.message ?? r.assistantMessage ?? r.reply;
  console.log(`    「${message.slice(0, 24)}」→ ${(m?.content ?? '(no words)').replace(/\s+/g, ' ').slice(0, 120)} [${(m?.toolEvents ?? []).map((e) => e.name).join(', ')}]`);
  return { assistant: { text: m?.content ?? '', tools: (m?.toolEvents ?? []).map((e) => e.name), labels: (m?.toolEvents ?? []).map((e) => ` ${e.label} ${e.detail}`).join('') } };
}

async function until<T>(what: string, ms: number, probe: () => Promise<T | null | undefined | false>): Promise<T> {
  const end = Date.now() + ms;
  while (Date.now() < end) {
    if (host.exitCode !== null) throw new Error(`the host quit\n${log.slice(-2000)}`);
    const v = await probe().catch(() => null);
    if (v) return v;
    await new Promise((r) => setTimeout(r, 700));
  }
  throw new Error(`timed out waiting for ${what}`);
}

async function freePort(): Promise<number> {
  for (;;) {
    const first = 41_000 + Math.floor(Math.random() * 8000);
    const free = await Promise.all([0, 1, 2].map((i) => new Promise<boolean>((r) => {
      const s = createServer().once('error', () => r(false)).listen(first + i, '0.0.0.0', () => s.close(() => r(true)));
    })));
    if (free.every(Boolean)) return first;
  }
}
