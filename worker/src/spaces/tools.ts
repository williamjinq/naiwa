import { tr, userLang, type Lang } from '../i18n';
import { shortId } from '../auth';
import { Computer } from '../computer/mac';
import { computerEnabled } from '../computer/sessions';
import type { ToolExecutionResult, ToolSpec } from '../tools';
import type { SpaceRef, ToolEvent, WorkerEnv } from '../types';
import { imageIdsIn, ownImages } from '../images';
import { isReadyPage, READY_PAGES, readyData, TRIP_PAGE } from './examples';
import { applyOps, parseOps } from './ops';
import { FIND_PHOTOS, findPhotos } from './photos';
import { renderSpacePage } from './runtime';
import { MAX_SPACE_HTML, spaceColor, SpaceStore, type Space } from './store';

/** First line of a task's brief when it builds (or changes) a space, so the app can show the tile being made. */
export const buildMarker = (spaceId?: string) => (spaceId ? `[build_space:${spaceId}]` : '[build_space]');

export const spaceTaskTitle = (lang: Lang, space: { title: string } | null, wish: string) =>
  space ? tr(lang, `改空间：${space.title}`, `Change space: ${space.title}`) : tr(lang, `做空间：${wish.slice(0, 16) || '新空间'}`, `New space: ${wish.slice(0, 40) || 'untitled'}`);

export function buildBrief(request: string, space: { id: string; title: string } | null | undefined, lang: Lang): string {
  if (lang === 'en') {
    return `${buildMarker(space?.id)}
${space ? `Change the user's space "${space.title}" (${space.id}): read_space first, then update_space. Keep the data they have already put in.` : 'Make the user a space (a small app on their phone) with create_space.'}

What they want:
${request}

Write everything in it (title, labels, buttons, data, the tile line) in English, unless the request is in another language. If it needs real information to be useful (places, prices, times, course material), look that up first and put what you find in data. A trip or a wardrobe is a ready page: create_space with page 'trip' or 'wardrobe' and data, no html; write your own only if they asked for something that page can't do. Other places are easier to recognise with photos too (find_photos). When it's done, the final report is one or two sentences: what you made and how to use it.`;
  }
  return `${buildMarker(space?.id)}
${space ? `改一下用户的空间「${space.title}」(${space.id})：先 read_space，再用 update_space 改。用户已经填进去的数据要保留。` : '给用户做一个空间（手机里的小应用），用 create_space。'}

要求：
${request}

需要真实信息（地点、价格、时间、课程内容）才有用的，先查再做，把查到的内容放进 data。行程和衣橱有现成的页面：create_space 传 page 'trip' 或 'wardrobe' 加 data，不写 html；只有用户明确要的东西那一页做不到时才自己写。别的地点类内容也配上照片（find_photos），更好认。做好以后，最终报告只用一两句话说清楚做了什么、怎么用。`;
}

export const spaceRef = (s: Space): SpaceRef => ({ id: s.id, title: s.title, symbol: s.symbol, color: s.color });

const LOOK = {
  title: { type: 'string', description: "Short name in the user's language, 2–10 characters, e.g. 京都行李" },
  symbol: { type: 'string', description: 'SF Symbol that says what it is, e.g. suitcase, fork.knife, dumbbell, yensign.circle. Never sparkles.' },
  color: { type: 'string', enum: ['butter', 'blush', 'mint', 'sky', 'lilac', 'peach'] },
};

const READ: ToolSpec = {
  name: 'read_space',
  description: "Read one of the user's spaces: its current data (and, for changing how it looks or works, its html).",
  parameters: { type: 'object', properties: { id: { type: 'string' }, html: { type: 'boolean', description: 'Include the page source too.' } }, required: ['id'] },
};

const OPS = {
  type: 'array',
  description:
    'Edits to the data. path is slash-separated from the root; inside a list use an item\'s id: {op:"set", path:"items/passport/done", value:true}; {op:"insert", path:"expenses", value:{id:"x1",...}} adds to a list; {op:"remove", path:"items/passport"}. Match the shape read_space shows.',
  items: {
    type: 'object',
    properties: {
      op: { type: 'string', enum: ['set', 'insert', 'remove'] },
      path: { type: 'string' },
      value: { type: 'string', description: 'The value as JSON: true, 12.5, "text", {"id":"x1","title":"…"}' },
      index: { type: 'number' },
    },
    required: ['op', 'path'],
  },
};

const EDIT_DATA: ToolSpec = {
  name: 'edit_space_data',
  description:
    "Change what's in a space: tick something off, add an entry, move or drop a stop, plan outfits, fix a number. Read it first with read_space so ids and field names match. The user's open page updates by itself. A new stop or thing that others have photos for: find_photos first. When a day is too full, drop or move the least important stops and keep the times realistic. An outfit is {id, date, note, items: [three or four ids of clothes in that same space]}; for a trip, one per day of it, each with trip: the trip space's id. Keep the note under 20 words.",
  parameters: { type: 'object', properties: { id: { type: 'string' }, ops: OPS }, required: ['id', 'ops'] },
};

const HTML_GUIDE = `The page: an HTML fragment (markup, one <script>, a <style> only for what is missing here) inside a ready-made shell, in a phone-width web view.
It is an app, not an article: big tap targets, the main thing on top, input at hand. Everything the user can see changing must be stored in data.

No network at all: no fetch, external scripts, fonts or localStorage. Photos are ids (img_…) from find_photos or the user; never write an image URL or make up an id. No emoji as decoration, no sparkle icons.

Global \`naiwa\`:
- naiwa.data: the live state object, starting as the \`data\` you pass. Change it in place, then call naiwa.save(): it is stored, synced, and the page is redrawn.
- naiwa.render(fn): fn draws everything from naiwa.data. It runs at start, after every save(), and when the data changed elsewhere (you edited it from chat). Never keep a copy of the data outside naiwa.data; keep only view state in variables, and call naiwa.render() with nothing to redraw after changing it.
- naiwa.on(name, (el, event) => …): handles elements with data-act="name", including ones drawn later. Fires on click; for input/select/textarea/checkbox on change; for form on submit (default prevented). Put ids in data-id.
- naiwa.esc(text): escape before putting any data in innerHTML. naiwa.id(): a new id. naiwa.img(photo): a photo's src for an <img> of your own.
- naiwa.summary(text): one live line for its tile, ≤ 20 characters, e.g. "3/12 已收好". Call it in render.
- naiwa.haptic('light' | 'success'), naiwa.open(httpsUrl), naiwa.openSpace(id), naiwa.ask(text): puts text in the chat box, for "让奶蛙…" buttons.

Ready parts, naiwa.ui: designed for this app, tested, taps included. Use them whenever one fits, and add your own markup around them only for what they don't cover. Each returns HTML for innerHTML and escapes what you pass:
- cover({photo, title, note}): full-width header with a photo. title({title, note, action}): plain large header; action is HTML such as add(…). At most one of them, first on the page; it replaces the app's title bar. Without either, the bar already shows the title, so don't repeat it.
- days(key, days): day picker; a day is {id, date:'YYYY-MM-DD', …}. naiwa.pick(key, days) is the chosen one (today, or the first, until they choose).
- map(stops, {water}): a drawn map of numbered photo pins and the route between them; a pin opens Apple Maps. stops(stops): cards with photo, note and time; a tap shows details and directions. A stop is {id, time:'9:00', title, note, detail?, address?, photo?, lat?, lng?}: note is one short line, detail anything longer. water: [[[lat,lng],…],…], only for a real river or coast whose course you know. Also good for a walk, a food crawl or viewings.
- chips(key, items, field): filter by a field, with counts; naiwa.only(key, items, field) is what to show. Or chips(key, [{id, label, count?}]) with naiwa.view[key].
- tiles(items, {edit:'items'}): grid of pictures with names ({id, name, photo, note?}); edit names the list in data, so a tap can rename, sort and delete. Or {act:'name'} for your own tap; fit:'contain' for cut-outs, columns:2.
- outfits(outfits, items, {trip}): a row of cards, each up to four pictures; an outfit is {id, date?, title?, note, items:[item ids]}; trip is the id of the trip space it is for.
- add('items'): button that adds clothes to that list from the camera or photos: the app cuts each one out and fills in {id, photo, name, category, color} by itself; {clothes:false, label} adds plain photos.
- ask(label, text): a naiwa.ask button.

Data rules: lists are arrays of objects each with a unique string \`id\` (edits are matched by it), dates 'YYYY-MM-DD', numbers as numbers. Totals and counts are computed in render, not stored. Handle empty lists and missing fields.

Ready styles (light and dark handled): elements h1–h3, button (.primary, .plain, .small for a short label inside a card, .icon for a × or ⋯ with an aria-label), .seg around 2–4 buttons (.on) for switching views, input, select, textarea, input[type=checkbox] (round); classes .card .row .grow .list .grid (2 columns) .chips .chip(.on) .num (big number) .muted .small .done .good .bad .bar><i style="width:40%"> .empty; colours var(--bg|--card|--ink|--soft|--line|--fill|--accent|--on-accent|--good|--bad). Use these instead of fixed colours, so dark mode works.

How parts go together, the ready trip page whole:
${TRIP_PAGE}

Shape of a script without parts:
const d = naiwa.data; let tab = 'all';
naiwa.render(() => { document.getElementById('list').innerHTML = d.items.map(x => \`<div class="row"><input type="checkbox" data-act="toggle" data-id="\${naiwa.esc(x.id)}" \${x.done ? 'checked' : ''}><span class="grow">\${naiwa.esc(x.title)}</span></div>\`).join(''); naiwa.summary(…); });
naiwa.on('toggle', el => { const x = d.items.find(i => i.id === el.dataset.id); x.done = el.checked; naiwa.save(); });`;

const READY_GUIDE = `Ready pages: for a trip and for a wardrobe pass page and data, no html. They are finished screens people like as they are; don't rebuild one, or add progress, tabs, tips or check marks to it, unless the user asked for exactly that.
- page 'trip': cover photo, day picker, route map, stops with photo and time (a tap: details and directions). data: {"note":"Dec 23 to 27","photo":"img_…","water"?:…,"days":[{"id":"d1","date":"2026-12-23","title":"what this day is about, in a few words","stops":[{"id":"kiyomizu","time":"9:00","title":"…","note":"why, or what to know, under 15 words","detail"?:"opening hours, price, how to get there","address"?:"…","photo":"img_…","lat":…,"lng":…}]}]}. Look the places up first, then one find_photos call for every stop and the cover; use the coordinates it returns. Three or four stops a day, near each other, with room to breathe.
- page 'wardrobe': outfits per day, category filter, clothes in a grid, a button to add them by camera. data: {"items":[],"outfits":[]}, or leave it {}. Items stay empty: only the user adds clothes. Outfits come later from chat, by edit_space_data, out of the clothes that are there: insert into "outfits" {"id","date":"YYYY-MM-DD","note":"why: the weather, what they do that day","items":[ids of three or four items]}, one a day. For a trip, use its dates and give each outfit "trip": the trip space's id.`;

const CREATE: ToolSpec = {
  name: 'create_space',
  description: `Make a space: a small app of the user's own in the app's 空间 tab (packing list, expense splitter, habit tracker, trip board, study plan…). It is test-run before it is saved; if it reports problems, fix them and call again.\n\n${READY_GUIDE}\n\nEverything else you write yourself. ${HTML_GUIDE}`,
  parameters: {
    type: 'object',
    properties: {
      ...LOOK,
      data: { type: 'string', description: 'The starting state as a JSON object, already filled with everything known: real items, names, numbers, dates.' },
      page: { type: 'string', enum: ['trip', 'wardrobe'], description: 'A ready page, instead of html.' },
      html: { type: 'string', description: 'The page you wrote, as described above. Not with page.' },
    },
    required: ['title', 'symbol', 'color', 'data'],
  },
};

const UPDATE: ToolSpec = {
  name: 'update_space',
  description:
    'Change an existing space: how it looks or works (html whole, or edits to it), its name, or its data. Read it first with read_space (html: true). Keep what the user already put in: change data with ops, never by starting over. The html rules are the ones in create_space.',
  parameters: {
    type: 'object',
    properties: {
      id: { type: 'string' },
      ...LOOK,
      html: { type: 'string', description: 'The whole new page. For small changes use edits.' },
      edits: {
        type: 'array',
        description: 'Replacements in the current html; each find must match exactly once.',
        items: { type: 'object', properties: { find: { type: 'string' }, replace: { type: 'string' } }, required: ['find', 'replace'] },
      },
      ops: OPS,
    },
    required: ['id'],
  },
};

/** For background tasks. */
export const SPACE_TOOLS: ToolSpec[] = [READ, EDIT_DATA, FIND_PHOTOS, CREATE, UPDATE];

/** For the chat: reading and small edits happen on the spot; building goes to a task. */
export const ROUTER_SPACE_TOOLS: ToolSpec[] = [
  READ,
  EDIT_DATA,
  FIND_PHOTOS,
  {
    name: 'build_space',
    description:
      "Make a space (a small app of the user's own, kept in the 空间 tab) or change how an existing one looks or works. A background task builds it and it comes back to this chat. For something they will come back to and tick, fill in or track: a packing list, a trip board with a map and photos, a wardrobe with outfits, splitting bills, a habit or reading tracker, a study plan.",
    parameters: {
      type: 'object',
      properties: {
        title: { type: 'string', description: 'Short name, 2–10 characters, e.g. 京都行李' },
        request: {
          type: 'string',
          description: "What it is for, what's in it and what they do with it. The builder can't see this chat: include every item, name, number, date and preference you know. Pass on what they asked for, not a design: no features, sections or layout they didn't mention. Trips and wardrobes have a finished page, so there the facts and wishes are enough.",
        },
        spaceId: { type: 'string', description: 'Only when changing an existing space.' },
      },
      required: ['title', 'request'],
    },
  },
];

const NAMES = new Set(SPACE_TOOLS.map((t) => t.name));
export const isSpaceTool = (name: string) => NAMES.has(name);

export async function executeSpaceTool(
  env: WorkerEnv,
  userId: string,
  name: string,
  args: Record<string, unknown>,
  ctx: { taskId?: string; onChange: (space: Space) => void },
): Promise<ToolExecutionResult> {
  const store = new SpaceStore(env.DB);
  const lang = await userLang(env.DB, userId);
  const t = (zh: string, en: string) => tr(lang, zh, en);
  const done = (label: string, space: Space, output: unknown, card = true): ToolExecutionResult => ({
    event: { id: shortId('tool'), name, label, status: 'done', detail: space.title, color: space.color, ...(card ? { space: spaceRef(space) } : {}) },
    output,
  });
  try {
    if (name === 'find_photos') {
      const out = await findPhotos(env, userId, args);
      return { event: { id: shortId('tool'), name, label: t('找了照片', 'Looked for photos'), status: 'done', detail: t(`找到 ${out.found} 张`, `${out.found} found`), color: 'sky' }, output: out };
    }
    if (name === 'create_space') {
      const ready = isReadyPage(args.page) ? args.page : null;
      const data = ready ? readyData(ready, objectArg(args.data || '{}'), String(args.title ?? '').trim(), lang) : objectArg(args.data);
      const html = ready ? READY_PAGES[ready] : cleanHtml(args.html);
      await knownPhotos(env, userId, data, html);
      const title = String(args.title ?? '').trim();
      if (!title) throw new Error('title is required');
      const check = await checkPage(env, userId, ctx.taskId, { title, color: args.color, html, data }, lang);
      if (check.problems.length) return rejected(name, check, lang);
      const space = await store.create(userId, { title, symbol: args.symbol, color: args.color, html, data, summary: check.summary, taskId: ctx.taskId });
      ctx.onChange(space);
      return done(t('做好了一个空间', 'Made a space'), space, { created: space.id, ...check.note, note: `It's in the user's ${t('空间', 'Spaces')} tab now, and attached to your result.` });
    }

    const id = String(args.id ?? '');
    const cur = await store.get(userId, id);
    if (!cur) throw new Error(`No space with id ${id}`);
    if (name === 'read_space') {
      const { html, taskId: _, ...space } = cur;
      return done(t('看了空间', 'Looked at a space'), cur, args.html === true ? { ...space, html } : space, false);
    }

    const ops = args.ops === undefined ? [] : parseOps((Array.isArray(args.ops) ? args.ops : []).map(jsonValue));
    if (name === 'edit_space_data') {
      if (!ops.length) throw new Error('ops is empty');
      await knownPhotos(env, userId, ops);
      const res = (await store.update(userId, id, { ops }))!;
      ctx.onChange(res.space);
      if (res.skipped.length === ops.length) throw new Error(`Nothing matched: ${res.skipped.join('; ')}. Read the space again for its ids and fields.`);
      // A wardrobe planned for this trip has outfits for its days.
      const linked = (await store.list(userId)).filter((s) => s.id !== id && s.data.trip === id).map((s) => `${s.title} (${s.id})`);
      return done(t('改了空间', 'Updated a space'), res.space, {
        ok: true,
        ...(res.skipped.length ? { notFound: res.skipped } : {}),
        ...(linked.length ? { linked, note: "These spaces follow this one's days: if days were added, dropped or changed character, update them too." } : {}),
        data: res.space.data,
      });
    }

    let html = args.html === undefined || args.html === '' ? cur.html : cleanHtml(args.html);
    for (const [i, e] of (Array.isArray(args.edits) ? args.edits : []).entries()) {
      const find = String((e as Record<string, unknown>)?.find ?? '');
      const hits = find ? html.split(find).length - 1 : 0;
      if (hits !== 1) throw new Error(`edits[${i}].find matches ${hits} places; it must match exactly one.`);
      html = html.replace(find, () => String((e as Record<string, unknown>).replace ?? ''));
    }
    html = cleanHtml(html);
    const preview = applyOps(cur.data, ops);
    await knownPhotos(env, userId, ops, html);
    if (preview.skipped.length) throw new Error(`Not found in the data: ${preview.skipped.join('; ')}`);
    const check = await checkPage(env, userId, ctx.taskId, { title: cur.title, color: args.color ?? cur.color, html, data: preview.data }, lang);
    if (check.problems.length) return rejected(name, check, lang);
    const res = (await store.update(userId, id, {
      title: args.title === undefined ? undefined : String(args.title),
      symbol: args.symbol,
      color: args.color,
      html,
      ops,
      taskId: ctx.taskId,
      ...(check.summary ? { summary: check.summary } : {}),
    }))!;
    ctx.onChange(res.space);
    return done(t('改好了空间', 'Changed a space'), res.space, { updated: id, ...check.note });
  } catch (err) {
    const message = err instanceof Error ? err.message : String(err);
    return { event: { id: shortId('tool'), name, label: t('空间没弄成', "The space didn't work out"), status: 'error', detail: message.slice(0, 200), color: 'blush' }, output: { error: message } };
  }
}

/** The user's spaces, for the system prompt. */
export async function spacesPromptBlock(env: WorkerEnv, userId: string): Promise<string> {
  const [spaces, lang] = await Promise.all([new SpaceStore(env.DB).list(userId).catch(() => [] as Space[]), userLang(env.DB, userId)]);
  return `## The user's spaces (${tr(lang, '空间: ', '')}small apps you made for them)
${spaces.length ? spaces.slice(0, 20).map((s) => `- ${s.title} (${s.id})${s.summary ? ` — ${s.summary}` : ''}`).join('\n') : '(none yet)'}`;
}

interface PageCheck {
  problems: string[];
  summary: string;
  note: { warnings?: string[]; shows?: string };
}

function rejected(name: string, check: PageCheck, lang: Lang): ToolExecutionResult {
  return {
    event: { id: shortId('tool'), name, label: tr(lang, '试运行有问题，在改', 'The test run found a problem, fixing it'), status: 'error', detail: check.problems[0].slice(0, 200), color: 'blush' },
    output: { error: 'Not saved: the test run found problems. Fix them and call again.', problems: check.problems, ...check.note },
  };
}

/** An id the model made up would be a blank square for good. */
async function knownPhotos(env: WorkerEnv, userId: string, data: unknown, html = ''): Promise<void> {
  const ids = [...new Set([...[...JSON.stringify(data).matchAll(/"(img_[^"\\]*)"/g)].map((m) => m[1]), ...imageIdsIn(html)])];
  if (!ids.length) return;
  const own = new Set((await ownImages(env, userId, ids)).map((x) => x.id));
  const unknown = ids.filter((x) => !own.has(x));
  if (unknown.length) throw new Error(`No such photo: ${unknown.slice(0, 6).join(', ')}. Use ids from find_photos or already in the space, or leave the photo out.`);
}

/** Runs the page once in a headless Chrome on the Mac: does it start, show something, and survive every button? */
async function checkPage(env: WorkerEnv, userId: string, taskId: string | undefined, page: { title: string; color: unknown; html: string; data: Record<string, unknown> }, lang: Lang): Promise<PageCheck> {
  if (!computerEnabled(env)) return { problems: [], summary: '', note: {} };
  const html = await renderSpacePage({ ...page, color: spaceColor(page.color) }, lang);
  const photos = await ownImages(env, userId, imageIdsIn(JSON.stringify(page.data) + page.html));
  try {
    const r = await new Computer(env, taskId ?? 'space').call<{ problems: string[]; warnings: string[]; summary: string; text: string }>('POST', '/space/check', { html, photos }, 45_000);
    return { problems: r.problems, summary: r.summary, note: { ...(r.warnings.length ? { warnings: r.warnings } : {}), shows: r.text } };
  } catch (err) {
    // No Chrome, or the check itself broke: that says nothing about the page.
    console.warn('space check skipped', err instanceof Error ? err.message : err);
    return { problems: [], summary: '', note: { warnings: ['The test run was not available; double-check the script yourself.'] } };
  }
}

/** Accepts a whole document too: the shell is ours, so its wrapper tags go. */
export function cleanHtml(raw: unknown): string {
  const html = String(raw ?? '')
    .replace(/^\s*\`\`\`(?:html)?\s*|\s*\`\`\`\s*$/g, '')
    .replace(/<!doctype[^>]*>|<\/?(?:html|head|body)(?:\s[^>]*)?>|<title>[\s\S]*?<\/title>|<meta\b[^>]*>/gi, '')
    .trim();
  if (!html) throw new Error('html is empty');
  if (html.length > MAX_SPACE_HTML) throw new Error(`html is over ${MAX_SPACE_HTML / 1000} KB`);
  const banned: Array<[RegExp, string]> = [
    [/<(?:script|img|iframe|link|source|video|audio)\b[^>]*\b(?:src|href)\s*=\s*["']?\s*(?:https?:)?\/\//i, 'loads something from the network; spaces have none. Inline it or draw it.'],
    [/<(?:iframe|object|embed|base)\b/i, 'uses a frame, which spaces cannot show.'],
    [/\b(?:fetch|importScripts)\s*\(|\bXMLHttpRequest\b|\bWebSocket\b|\bEventSource\b/, 'makes a network request; spaces have no network.'],
    [/\b(?:localStorage|sessionStorage|indexedDB)\b/, 'uses browser storage; keep state in naiwa.data and call naiwa.save().'],
  ];
  for (const [re, why] of banned) if (re.test(html)) throw new Error(`The page ${why}`);
  if (!/\bnaiwa\.render\s*\(/.test(html)) throw new Error('The page never calls naiwa.render(fn), so it would not update when its data changes.');
  return html;
}

function objectArg(raw: unknown): Record<string, unknown> {
  let v = raw;
  if (typeof v === 'string') {
    try {
      v = JSON.parse(v);
    } catch (err) {
      throw new Error(`data is not valid JSON: ${err instanceof Error ? err.message : err}`);
    }
  }
  if (!v || typeof v !== 'object' || Array.isArray(v)) throw new Error('data must be a JSON object');
  return v as Record<string, unknown>;
}

/** The model writes values as JSON text (tool schemas can't say "anything"); plain words that aren't JSON stay text. */
function jsonValue(o: unknown): unknown {
  const x = (o ?? {}) as Record<string, unknown>;
  if (typeof x.value !== 'string') return x;
  try {
    return { ...x, value: JSON.parse(x.value) };
  } catch {
    return x;
  }
}

/** Cards for the spaces a finished task made or changed. */
export async function spaceCards(env: WorkerEnv, userId: string, taskIds: string[]): Promise<ToolEvent[]> {
  const [made, lang] = await Promise.all([new SpaceStore(env.DB).forTasks(userId, taskIds), userLang(env.DB, userId)]);
  return made.map((s) => ({
    id: shortId('tool'),
    name: 'space',
    label: tr(lang, '空间', 'Space'),
    status: 'done',
    detail: s.summary || s.title,
    color: s.color,
    space: spaceRef(s),
  }));
}
