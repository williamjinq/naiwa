import assert from 'node:assert/strict';
import { spawn } from 'node:child_process';
import { existsSync, mkdirSync, mkdtempSync, readdirSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { createServer } from 'node:http';
import { homedir } from 'node:os';
import { join } from 'node:path';
import { DatabaseSync } from 'node:sqlite';
import { after, before, test } from 'node:test';
import { fileURLToPath } from 'node:url';
import { chromium } from 'playwright-core';

/**
 * The whole host, with a scripted model in place of a real one: pair a phone, chat, hand a task to the
 * background, let it use the sandboxed shell and Chrome, approve a full-access command, get the report.
 */
/** Five free ports in a row, away from a Naiwa that's really running. */
async function freePorts(): Promise<number> {
  for (;;) {
    const first = 20_000 + Math.floor(Math.random() * 20_000);
    const free = await Promise.all([0, 1, 2, 5].map((i) => new Promise<boolean>((r) => {
      const s = createServer().once('error', () => r(false)).listen(first + i, '0.0.0.0', () => s.close(() => r(true)));
    })));
    if (free.every(Boolean)) return first;
  }
}
const PORT = await freePorts();
const base = `http://127.0.0.1:${PORT}`;
const root = mkdtempSync(join(homedir(), '.naiwa-e2e-'));
const home = join(root, 'home');
process.env.NAIWA_HOME = home;

type Msg = { role: string; content?: unknown };
const seen: string[] = [];
/** The app's language, as it says on every request. */
let language = 'zh-Hans';
const CHINESE = /[\u3000-\u303f\u3400-\u9fff\uff00-\uffef]/;
/** Everything the model was sent while the app was in English. */
const englishRequests: string[] = [];

/** What search_saved gave the model, one entry per call. */
const savedSeen: Array<{ total: number; untrusted_content: { items: Array<{ id: string; title: string; note?: string; url?: string }> } }> = [];
/** A link the web search in the suggestion turn really returned, when the network let it. */
let webLink: string | undefined;

/** A free day: look at what's saved, search once, then show a card with good links and bad ones. */
function suggest(messages: Msg[]): { text?: string; tool?: [string, object] } {
  const results = messages.filter((m) => m.role === 'tool').map((m) => JSON.parse(String(m.content)));
  if (!results.length) return { tool: ['search_saved', {}] };
  if (results.length === 1) savedSeen.push(results[0]);
  const { total, untrusted_content: { items } } = savedSeen.at(-1)!;
  if (!total) return { text: 'Nothing saved.' };
  // What the web says can be in any language, so the English run goes without.
  if (results.length === 1 && language !== 'en') return { tool: ['web_search', { query: 'cyanotype' }] };
  if (results.at(-1).shown) return { text: 'Go print something.' };
  webLink = (results[1]?.results as Array<{ url: string }> | undefined)?.find((r) => r.url.startsWith('https://'))?.url;
  const pick = { when: 'Morning', line: 'Go.', why: 'You saved it.' };
  return {
    tool: ['recommend', {
      picks: [
        { ...pick, title: 'Main', savedIds: [items[0].id, 'made-up'], url: webLink ?? 'https://nobody-returned.example/' },
        { ...pick, title: 'Bad link', savedIds: [items.at(-1)!.id], url: 'https://made-up.example/deal', offbeat: true },
        { ...pick, title: 'From nowhere', savedIds: ['made-up'] },
      ],
    }],
  };
}

/** The same model for a user whose app is in English; every word it writes is English, so any Chinese is Naiwa's own. */
function englishScript(messages: Msg[], tools: string[]): { text?: string; tool?: [string, object] } {
  const results = messages.filter((m) => m.role === 'tool').length;
  const last = messages.at(-1)!;
  const asked = last.role === 'user' ? JSON.stringify(last.content) : '';
  if (tools.includes('add_notice') && !tools.includes('computer_run') && !tools.includes('delegate_task')) return { text: 'Done looking.' };
  if (tools.includes('report_check')) {
    if (!results) return { tool: ['report_check', { outcome: 'found', result: 'Very dry' }] };
    if (results === 1) return { tool: ['add_notice', { title: 'The plants need water', body: 'The soil is dry.', weight: 'fyi', topic: 'Plants', risk: 'none', source: 'Routine' }] };
    return { text: 'They need water.' };
  }
  if (tools.includes('computer_run')) {
    const steps: Array<[string, object]> = [
      ['computer_run', { command: 'echo hello > note.txt && cat note.txt' }],
      ['workspace_save', { from: 'note.txt', name: 'note.txt' }],
      ['read_chat', {}],
      ['get_personal_info', { type: 'passport', purpose: 'a form' }],
      ['get_current_time', {}],
      ['browser_act', { action: 'nope' }],
      ['add_notice', { key: 'k', title: 'Rent is due tomorrow', body: 'Not paid yet.', weight: 'fyi', topic: 'Rent', source: 'Notes' }],
      ['mac_run', { command: 'echo hi', reason: 'Say hi' }],
    ];
    return results < steps.length ? { tool: steps[results] } : { text: 'The note is written.' };
  }
  if (JSON.stringify(messages.findLast((m) => m.role === 'user')?.content).includes('FREE DAY')) return suggest(messages);
  if (asked.includes('MAKE')) return { tool: ['delegate_task', { title: 'Test task', brief: 'Do the steps.' }] };
  if (asked.includes('EVERY DAY')) return { tool: ['create_routine', { name: 'Water the plants', prompt: 'Remind me to water the plants', watch: 'the plants are dry' }] };
  return { text: 'All right.' };
}

/** What the next run of a routine that waits for something does, one step per round; its last text is repeated. */
let watchSteps: Array<[string, object] | string> = [];
/** The same, with every call to the model failing. */
let modelDown = false;

/** What the next patrol tries to raise, in place of the usual rent card. */
let patrolCards: object[] = [];

/** Plays both roles: the chat router delegates; the task worker walks through its tools, one per round. */
function script(messages: Msg[], tools: string[]): { text?: string; tool?: [string, object] } {
  const results = messages.filter((m) => m.role === 'tool').map((m) => String(m.content));
  // The patrol: read-only tools plus its card.
  if (tools.includes('add_notice') && !tools.includes('computer_run') && !tools.includes('delegate_task')) {
    assert.ok(!tools.some((t) => /create|update_space|edit_space|web_search|mac_run/.test(t)), `the patrol got ${tools.join()}`);
    if (patrolCards.length) return results.length < patrolCards.length ? { tool: ['add_notice', { body: '。', source: '邮件', ...patrolCards[results.length] }] } : { text: '看完了。' };
    return results.length ? { text: '看完了。' } : { tool: ['add_notice', { key: 'rent', title: '房租明天到期', body: '还没交。', weight: 'urgent', topic: '房租', source: '清单' }] };
  }
  if (tools.includes('report_check') && watchSteps.length) {
    const said = messages.filter((m) => m.role === 'assistant').length;
    const next = watchSteps[Math.min(said, watchSteps.length - 1)];
    return typeof next === 'string' ? { text: next } : { tool: next };
  }
  if (!tools.includes('computer_run')) {
    const last = JSON.stringify(messages.at(-1)?.content ?? '');
    if (JSON.stringify(messages.findLast((m) => m.role === 'user')?.content).includes('FREE DAY')) return suggest(messages);
    if (messages.at(-1)?.role === 'user' && last.includes('WATCH')) return { tool: ['create_routine', { name: '看余票', prompt: '看看有没有余票', intervalMinutes: 1440, scheduleLabel: '每天 10:00', watch: '博物馆有余票' }] };
    if (messages.at(-1)?.role === 'user' && last.includes('MAKE')) return { tool: ['delegate_task', { title: '测试任务', brief: 'Do the steps.' }] };
    return { text: '好的。' };
  }
  seen.push(...results.slice(seen.length));
  const steps: Array<[string, object]> = [
    ['computer_run', { command: 'mkdir -p job && echo made-here > job/out.txt && cat job/out.txt' }],
    ['computer_run', { command: `cat ${root}/secret` }],
    ['browser_open', { url: 'https://example.com' }],
    ['browser_open', { url: `http://127.0.0.1:${PORT + 1}/` }],
    ['workspace_save', { from: 'job/out.txt', name: 'out.txt' }],
    ['mac_run', { command: `cat ${root}/secret`, reason: '读一个文件' }],
  ];
  return results.length < steps.length ? { tool: steps[results.length] } : { text: '任务做完了。' };
}

const model = createServer(async (req, res) => {
  let raw = '';
  for await (const c of req) raw += c;
  const body = JSON.parse(raw) as { messages: Msg[]; stream?: boolean; tools?: Array<{ function: { name: string } }> };
  const names = (body.tools ?? []).map((t) => t.function.name);
  if (language === 'en') englishRequests.push(raw);
  if (modelDown) return void res.writeHead(500).end('down');
  const { text, tool } = (language === 'en' ? englishScript : script)(body.messages, names);
  const message = tool
    ? { role: 'assistant', content: null, tool_calls: [{ index: 0, id: `c${Date.now()}`, type: 'function', function: { name: tool[0], arguments: JSON.stringify(tool[1]) } }] }
    : { role: 'assistant', content: text };
  const finish_reason = tool ? 'tool_calls' : 'stop';
  if (!body.stream) return void res.writeHead(200, { 'Content-Type': 'application/json' }).end(JSON.stringify({ choices: [{ index: 0, message, finish_reason }] }));
  res.writeHead(200, { 'Content-Type': 'text/event-stream' });
  res.write(`data: ${JSON.stringify({ choices: [{ index: 0, delta: message }] })}\n\n`);
  res.end(`data: ${JSON.stringify({ choices: [{ index: 0, delta: {}, finish_reason }] })}\n\ndata: [DONE]\n\n`);
});

let host: ReturnType<typeof spawn>;
let log = '';
let token = '';
/** The Mac owner's name may be in any language. */
let owner = '';
const api = (path: string, init: RequestInit = {}) =>
  fetch(base + path, { ...init, headers: { Authorization: `Bearer ${token}`, 'Content-Type': 'application/json', 'X-Naiwa-Language': language }, signal: AbortSignal.timeout(30_000) });

async function until<T>(what: string, ms: number, probe: () => Promise<T | null | undefined | false>): Promise<T> {
  const end = Date.now() + ms;
  while (Date.now() < end) {
    if (host.exitCode !== null) throw new Error(`the host quit\n${log.slice(-3000)}`);
    // Not there yet is fine; a failed check inside the probe isn't.
    const v = await probe().catch((err) => {
      if (err instanceof assert.AssertionError) throw err;
      return null;
    });
    if (v) return v;
    await new Promise((r) => setTimeout(r, 400));
  }
  throw new Error(`timed out waiting for ${what}\n${log.slice(-3000)}`);
}

async function startHost(): Promise<void> {
  host = spawn(process.execPath, [fileURLToPath(new URL('../src/cli.ts', import.meta.url)), 'start'], { env: { ...process.env, NAIWA_HOME: home, NAIWA_TICK_MS: '1000' } });
  host.stdout!.on('data', (b) => (log += b));
  host.stderr!.on('data', (b) => (log += b));
  await until('the host', 40_000, async () => (await fetch(`http://127.0.0.1:${PORT + 1}/health`)).ok);
}

async function stopHost(): Promise<void> {
  const gone = new Promise((r) => host.on('exit', r));
  host.kill('SIGTERM');
  await Promise.race([gone, new Promise((r) => setTimeout(r, 8000))]);
}

before(async () => {
  await new Promise<void>((r) => model.listen(PORT + 5, '127.0.0.1', r));
  mkdirSync(home, { recursive: true });
  writeFileSync(join(root, 'secret'), 'top-secret');
  writeFileSync(join(home, 'config.json'), JSON.stringify({ port: PORT, workspace: join(root, 'work'), headless: process.env.HEADED !== '1' }));
  writeFileSync(join(home, '.env'), `LLM_PROVIDER=openai\nLLM_BASE_URL=http://127.0.0.1:${PORT + 5}/v1\nLLM_MODEL=scripted\nLLM_API_KEY=test\n`);
  await startHost();
});

after(async () => {
  await stopHost();
  model.close();
  rmSync(root, { recursive: true, force: true, maxRetries: 5, retryDelay: 300 });
});

test('the door is closed without a pairing code', async () => {
  const post = (path: string, body: object, headers = {}) => fetch(base + path, { method: 'POST', body: JSON.stringify(body), headers });
  assert.equal((await post('/api/auth/register', { email: 'a@b.co', password: 'secret1' })).status, 403);
  assert.equal((await post('/api//auth/register', { email: 'a@b.co', password: 'secret1' })).status, 400);
  assert.equal((await post('/api/%61uth/register', { email: 'a@b.co', password: 'secret1' })).status, 403);
  assert.equal((await post('/internal/session', {}, { 'X-Naiwa-Key': JSON.parse(readFileSync(join(home, 'config.json'), 'utf8')).hostKey })).status, 404);
  assert.equal((await fetch(`${base}/cdn-cgi/handler/scheduled`)).status, 404);
  assert.equal((await fetch(`${base}/api/host`)).status, 401);
  assert.equal((await fetch(`${base}/api/bootstrap`)).status, 401);
  for (const [headers, chinese] of [[{ 'X-Naiwa-Language': 'zh-Hans' }, true], [{ 'Accept-Language': 'zh-CN,zh;q=0.9' }, true], [{ 'X-Naiwa-Language': 'en', 'Accept-Language': 'zh-CN' }, false]] as const) {
    const refused = await post('/api/pair', { code: 'ABCDEFGH' }, headers);
    assert.equal(refused.status, 410);
    assert.equal(CHINESE.test(await refused.text()), chinese);
  }
});

test('pair, and read the host page', async () => {
  const { createCode } = await import('../src/pairing.ts');
  const res = await fetch(`${base}/api/pair`, { method: 'POST', body: JSON.stringify({ code: createCode(), device: 'test phone' }), headers: { 'X-Naiwa-Language': 'en' } });
  assert.equal(res.status, 201);
  const paired = (await res.json()) as { token: string; user: { displayName: string }; host: { kind: string } };
  assert.equal(paired.host.kind, 'mac');
  token = paired.token;
  owner = paired.user.displayName;
  const info = (await (await api('/api/host')).json()) as { llm: { model: string }; host: { freeDiskGB: number } };
  assert.equal(info.llm.model, 'scripted');
  assert.ok(info.host.freeDiskGB > 0);
  assert.equal((await api('/api/bootstrap')).status, 200);
});

test('with the app in English, nothing Naiwa says or tells the model is in Chinese', { timeout: 120_000 }, async (t) => {
  language = 'en';
  t.after(() => (language = 'zh-Hans'));
  const read = async (what: string, res: Response, status = 200) => {
    const text = await res.text();
    assert.equal(res.status, status, `${what}: ${text.slice(0, 300)}`);
    const at = text.replaceAll(owner, '').search(CHINESE);
    assert.equal(at, -1, `${what}: …${text.slice(Math.max(0, at - 80), at + 80)}…`);
    return text;
  };
  const post = (path: string, body: object, method = 'POST') => api(path, { method, body: JSON.stringify(body) });
  const day = (n: number) => new Date(Date.now() + n * 86_400_000).toISOString();

  const boot = JSON.parse(await read('the welcome', await api('/api/bootstrap'))) as { settings: { language: string }; messages: Array<{ id: string }> };
  assert.equal(boot.settings.language, 'en');
  await read('the connector list', await api('/api/connectors'));
  await read('a space with no name', await post('/api/spaces', {}), 400);
  await read('a space that is gone', await api('/api/spaces/none'), 404);
  await read('a bad server address', await post('/api/settings', { provider: 'openai', baseUrl: 'nope' }, 'PUT'), 400);
  const checklist = JSON.parse(await read('the checklist', await post('/api/spaces', { title: 'Packing', data: { items: [{ id: 'a', title: 'Passport' }] } }), 201)) as { space: { summary: string }; page: string };
  assert.equal(checklist.space.summary, '0/1 done');
  assert.match(checklist.page, /<html lang="en">/);

  await read('a document', await post('/api/personal-info', { type: 'passport', fields: { nationality: 'US', number: 'X1234567', expiryDate: day(40).slice(0, 10) } }), 201);
  await read('the phone data', await post('/api/device/snapshot', { capturedAt: day(0), reminders: [{ title: 'Pay rent', due: day(-1), list: 'Home' }] }, 'PUT'));
  await read('starting a patrol', await api('/api/notices/scan', { method: 'POST' }), 202);
  const board = await until('the patrol', 40_000, async () => {
    const text = await read('the cards', await api('/api/notices'));
    return !(JSON.parse(text) as { scan: { running: boolean } }).scan.running && text;
  });
  assert.match(board, /Passport · US expires in (39|40) days/);
  assert.match(board, /Overdue: Pay rent/);

  await read('the saved items', await post('/api/saved', { items: [{ id: 'a', title: 'Cyanotype class', savedAt: day(-3) }, { id: 'b', title: 'Old book fair', savedAt: day(-90) }] }, 'PUT'));
  await read('a bad set of saved items', await post('/api/saved', { items: 'x' }, 'PUT'), 400);
  assert.match(await read('a suggestion', await post('/api/chat/stream', { message: 'FREE DAY' })), /"suggestion"/);
  await read('saved items gone', await post('/api/saved', { items: [] }, 'PUT'));
  await read('a routine', await post('/api/chat/stream', { message: 'EVERY DAY, water the plants' }));
  await read('a tapped reaction', await post('/api/chat/stream', { reaction: { messageId: boot.messages[0].id, reactions: ['👍'], added: ['👍'] } }));
  await read('starting a task', await post('/api/chat/stream', { message: 'MAKE it' }));
  type Task = { id: string; status: string };
  const tasks = async () => (JSON.parse(await read('the tasks', await api('/api/tasks'))) as { tasks: Task[] }).tasks;
  const waiting = await until('the approval', 40_000, async () => (await tasks()).find((t) => t.status === 'waiting_approval'));
  const { actions } = JSON.parse(await read('the approval', await api('/api/actions'))) as { actions: Array<{ id: string; status: string }> };
  await read('the decision', await post(`/api/actions/${actions.find((a) => a.status === 'pending')!.id}`, { decision: 'approve' }));
  await until('the report', 30_000, async () => (await tasks()).find((t) => t.id === waiting.id && t.status === 'done'));
  const { steps } = JSON.parse(await read('the steps', await api(`/api/tasks/${waiting.id}`))) as { steps: Array<{ label: string }> };
  for (const label of ['Ran on the Mac', 'Saved a file', 'Read back in the chat', 'Checked your documents', 'Unknown action', 'Added to Heads-up', 'You approved: Run a command on your Mac']) {
    assert.ok(steps.some((s) => s.label === label), `no step "${label}" in ${steps.map((s) => s.label).join(' | ')}`);
  }
  await until('the relayed report', 15_000, async () => (await read('the chat', await api('/api/bootstrap'))).includes('"task_result"'));
  const { routines } = JSON.parse(await read('the routines', await api('/api/routines'))) as { routines: Array<{ id: string; name: string }> };
  await read('a run', await api(`/api/routines/${routines.find((r) => r.name === 'Water the plants')!.id}/run`, { method: 'POST' }));
  await until('its card', 40_000, async () => (await read('the cards', await api('/api/notices'))).includes('The plants need water'));

  assert.ok(englishRequests.length > 8, `${englishRequests.length} requests`);
  for (const r of englishRequests) {
    const at = r.replaceAll(owner, '').search(CHINESE);
    assert.equal(at, -1, `the model was sent: …${r.slice(Math.max(0, at - 120), at + 60)}…`);
  }
});

test('live events pass through the gateway', async () => {
  const ws = new WebSocket(`${base.replace('http', 'ws')}/api/events?token=${token}`);
  const opened = await new Promise<boolean>((r) => {
    ws.onopen = () => r(true);
    ws.onerror = () => r(false);
  });
  ws.close();
  assert.equal(opened, true);
});

test('a background task works on the Mac, and asks before leaving the sandbox', { timeout: 120_000 }, async () => {
  const chat = await api('/api/chat/stream', { method: 'POST', body: JSON.stringify({ message: 'MAKE it' }) });
  assert.equal(chat.status, 200);
  await chat.text();
  type Task = { id: string; status: string; result?: string };
  const list = async () => ((await (await api('/api/tasks')).json()) as { tasks: Task[] }).tasks;
  const waiting = await until('the approval', 40_000, async () => (await list()).find((t) => t.status === 'waiting_approval'));

  const frame = await api(`/api/tasks/${waiting.id}/computer/screen`);
  assert.equal(frame.status, 200);
  assert.equal(frame.headers.get('content-type'), 'image/jpeg');
  assert.match(Buffer.from(frame.headers.get('x-naiwa-frame')!, 'base64').toString(), /example\.com/);
  assert.equal((await api(`/api/tasks/${waiting.id}/computer/input`, { method: 'POST', body: '{"type":"tap","x":5,"y":5}' })).status, 409);

  const { actions } = (await (await api('/api/actions')).json()) as { actions: Array<{ id: string; status: string; summary: string }> };
  const action = actions.find((a) => a.status === 'pending')!;
  assert.ok(action.summary.startsWith(`cat ${root}/secret`));
  assert.equal((await api(`/api/actions/${action.id}`, { method: 'POST', body: '{"decision":"approve"}' })).status, 200);
  await until('the report', 20_000, async () => (await list()).find((t) => t.id === waiting.id && t.status === 'done')).catch(async (err) => {
    throw new Error(`${await (await api(`/api/tasks/${waiting.id}`)).text()}\n${err}`);
  });

  assert.match(seen[0], /made-here/);
  assert.doesNotMatch(seen[1], /top-secret/);
  assert.match(seen[1], /not permitted/);
  assert.match(seen[2], /Example Domain/);
  assert.match(seen[3], /public/);
  assert.equal(readFileSync(join(root, 'work/job/out.txt'), 'utf8').trim(), 'made-here');
  const file = await api('/api/workspace/file?path=out.txt');
  assert.equal((await file.text()).trim(), 'made-here');
  assert.equal(existsSync(join(root, 'work/shot.png')), false);
});

test('a task waiting for approval survives a restart, and denying keeps the command from running', { timeout: 60_000 }, async () => {
  seen.length = 0;
  await (await api('/api/chat/stream', { method: 'POST', body: JSON.stringify({ message: 'MAKE it again' }) })).text();
  type Task = { id: string; status: string };
  const list = async () => ((await (await api('/api/tasks')).json()) as { tasks: Task[] }).tasks;
  const waiting = await until('the approval', 25_000, async () => (await list()).find((t) => t.status === 'waiting_approval'));
  await stopHost();
  await startHost();
  const { actions } = (await (await api('/api/actions')).json()) as { actions: Array<{ id: string; status: string }> };
  const action = actions.find((a) => a.status === 'pending')!;
  assert.equal((await api(`/api/actions/${action.id}`, { method: 'POST', body: '{"decision":"deny"}' })).status, 200);
  await until('the report', 25_000, async () => (await list()).find((t) => t.id === waiting.id && t.status === 'done')).catch(async (err) => {
    throw new Error(`${await (await api(`/api/tasks/${waiting.id}`)).text()}\n${err}`);
  });
  assert.doesNotMatch(seen.join('\n'), /top-secret/);
});

test('a routine runs once its time comes', { timeout: 40_000 }, async () => {
  assert.doesNotMatch(log, /every-minute job failed: HTTP/);
  const { id } = (await (await api('/api/routines', { method: 'POST', body: JSON.stringify({ name: 'r', prompt: 'say hi', intervalMinutes: 60 }) })).json()) as { id: string };
  // Its time is an hour away: move it to a minute ago in the database.
  const dir = join(home, 'data/v3/d1/miniflare-D1DatabaseObject');
  for (const f of readdirSync(dir).filter((n) => n.endsWith('.sqlite') && n !== 'metadata.sqlite')) {
    const db = new DatabaseSync(join(dir, f), { timeout: 5000 });
    db.prepare('UPDATE routines SET next_run_at = ? WHERE id = ?').run(new Date(Date.now() - 60_000).toISOString(), id);
    db.close();
  }
  await until('the routine', 12_000, async () => {
    const { tasks } = (await (await api('/api/tasks')).json()) as { tasks: Array<{ routineId?: string }> };
    return tasks.some((t) => t.routineId === id);
  });
});

test('a space: made once per request, edited by ops, checked before it is saved', { timeout: 90_000 }, async () => {
  type Space = { id: string; rev: number; summary: string; data: { items: Array<{ id: string; title: string; done: boolean }> } };
  const make = () => api('/api/spaces', { method: 'POST', body: JSON.stringify({ title: '行李', clientId: 'room-1', data: { items: [{ id: 'a', title: '护照' }, { id: 'b', title: '</script>牙刷' }] } }) });
  const [first, again] = [(await (await make()).json()) as { space: Space; page: string }, (await (await make()).json()) as { space: Space }];
  assert.equal(first.space.id, again.space.id);
  assert.match(first.page, /^<!--ui:[\w-]+-->/);
  assert.doesNotMatch(first.page, /<\/script>牙刷/);
  const edit = (ops: object[]) => api(`/api/spaces/${first.space.id}`, { method: 'PATCH', body: JSON.stringify({ ops }) });
  // Two phones at once: both edits stay.
  const both = await Promise.all([edit([{ op: 'set', path: ['items', { id: 'a' }, 'done'], value: true }]), edit([{ op: 'insert', path: ['items'], value: { id: 'c', title: '伞', done: false } }])]);
  assert.deepEqual(both.map((r) => r.status), [200, 200]);
  assert.equal((await edit([{ op: 'set', path: ['__proto__', 'x'], value: 1 }])).status, 400);
  const { space } = (await (await api(`/api/spaces/${first.space.id}`)).json()) as { space: Space };
  assert.deepEqual(space.data.items.map((i) => [i.id, i.done]), [['a', true], ['b', false], ['c', false]]);

  const { hostKey } = JSON.parse(readFileSync(join(home, 'config.json'), 'utf8')) as { hostKey: string };
  const check = async (html: string) => (await (await fetch(`http://127.0.0.1:${PORT + 2}/space/check`, { method: 'POST', headers: { 'X-Naiwa-Key': hostKey }, body: JSON.stringify({ html }) })).json()) as { problems: string[]; summary: string };
  const [good, bad] = await Promise.all([check(first.page), check(first.page.replace('d.items = d.items.filter((i) => String(i.id)', 'nope(); d.items = d.items.filter((i) => String(i.id)'))]);
  assert.deepEqual(good.problems, []);
  assert.equal(good.summary, '0/2 已完成');
  assert.match(bad.problems.join(), /nope/);

  // Typing, then tapping a button that the field's own change redraws: one tap is enough.
  const shell = first.page.slice(0, first.page.indexOf('<body>') + 6);
  const launch = () => chromium.launch({ channel: 'chrome', headless: true, timeout: 15_000 });
  const browser = await launch().catch(launch);
  try {
    const page = await browser.newPage();
    await page.setContent(`${shell}<div id="x"></div><script>
      let typed = '', added = 0;
      naiwa.render(() => { document.getElementById('x').innerHTML = '<p>added ' + added + '</p><form data-act="add"><input data-act="typed" value="' + typed + '"><button>Add</button></form>'; });
      naiwa.on('typed', (el) => { typed = el.value; naiwa.render(); });
      naiwa.on('add', () => { added++; naiwa.render(); });
    </script></body></html>`);
    await page.locator('input').fill('tea');
    await page.locator('button').click();
    await page.waitForTimeout(100);
    assert.match(await page.locator('body').innerText(), /added 1/);
  } finally {
    await browser.close();
  }

  assert.equal((await api(`/api/spaces/${space.id}`, { method: 'DELETE' })).status, 200);
  assert.equal((await api(`/api/spaces/${space.id}`)).status, 404);
});

test('pictures: kept per user, raster only', { timeout: 60_000 }, async () => {
  const dot = Buffer.from('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==', 'base64');
  const send = (bytes: BodyInit, as = token, type = 'image/png') => fetch(`${base}/api/images?scope=space`, { method: 'POST', headers: { Authorization: `Bearer ${as}`, 'Content-Type': type }, body: bytes });
  const see = (id: string, as = token) => fetch(`${base}/api/images/${id}`, { headers: { Authorization: `Bearer ${as}` } });
  const made = await send(dot);
  assert.equal(made.status, 201);
  const { image } = (await made.json()) as { image: { id: string; width: number; mime: string } };
  assert.match(image.id, /^img_[a-z0-9]{10}$/);
  const mine = await see(image.id);
  assert.deepEqual([mine.status, mine.headers.get('content-type'), mine.headers.get('x-content-type-options')], [200, 'image/png', 'nosniff']);

  assert.equal((await send(dot, 'nobody')).status, 401);
  assert.equal((await see(image.id, 'nobody')).status, 401);
  const other = (await (await fetch(`http://127.0.0.1:${PORT + 1}/api/auth/register`, { method: 'POST', headers: { 'X-Naiwa-Language': language }, body: JSON.stringify({ email: 'pics@b.co', password: 'secret1' }) })).json()) as { token: string };
  assert.equal((await see(image.id, other.token)).status, 404);
  assert.equal((await see('img_0000000000')).status, 404);
  for (const [bytes, type] of [['<svg xmlns="http://www.w3.org/2000/svg"><script>1</script></svg>', 'image/svg+xml'], ['<svg/>', 'image/png'], ['', 'image/png']]) assert.equal((await send(bytes, token, type)).status, 400);
});

test('a space made of parts: photos by id, days, stops and clothes work, and nothing gets out', { timeout: 180_000 }, async (t) => {
  const { demoData } = await import('../../worker/scripts/space-demo/data.mts');
  const demo = JSON.parse(readFileSync(fileURLToPath(new URL('../../ios/Naiwa/Resources/SpaceDemo/SpaceDemo.json', import.meta.url)), 'utf8')) as { page: { zh: string }; bodies: Record<'trip' | 'wardrobe', string> };
  const render = (body: string, data: unknown) => demo.page.zh.replaceAll('@@LIGHT@@', '#000').replaceAll('@@DARK@@', '#fff').replace('@@DATA@@', () => JSON.stringify(data)).replace('@@BODY@@', () => body);
  const { trip, wardrobe } = demoData(0);
  const photos = [...new Set(JSON.stringify([trip, wardrobe]).match(/img_[a-z0-9]{10}/g))].map((id) => ({ id, width: 600, height: 400 }));

  const { hostKey } = JSON.parse(readFileSync(join(home, 'config.json'), 'utf8')) as { hostKey: string };
  type Check = { problems?: string[]; warnings: string[]; summary: string; text: string };
  const once = async (html: string, known: typeof photos) => (await (await fetch(`http://127.0.0.1:${PORT + 2}/space/check`, { method: 'POST', headers: { 'X-Naiwa-Key': hostKey }, body: JSON.stringify({ html, photos: known }) })).json()) as Check;
  // Chrome can take too long to start on a busy Mac.
  const check = async (html: string, known = photos) => {
    for (let i = 0; ; i++) {
      const r = await once(html, known);
      if (r.problems || i === 3) return { ...r, problems: r.problems! };
    }
  };
  const tripCheck = await check(render(demo.bodies.trip, trip));
  assert.deepEqual([tripCheck.problems, tripCheck.warnings], [[], []]);
  const clothesCheck = await check(render(demo.bodies.wardrobe, wardrobe));
  assert.deepEqual([clothesCheck.problems, clothesCheck.warnings], [[], []]);
  assert.deepEqual((await check(render(demo.bodies.wardrobe, { ...wardrobe, items: [], outfits: [] }))).problems, [], 'an empty wardrobe');
  assert.match((await check(render(demo.bodies.trip, trip), [])).problems.join(), /Photos that don't exist: img_demo/);

  // A page that tries every way out, next to a server that would see it.
  const hits: string[] = [];
  const outside = createServer((req, res) => { hits.push(req.url!); res.end(); });
  await new Promise<void>((r) => outside.listen(0, '127.0.0.1', r));
  const to = `http://127.0.0.1:${(outside.address() as { port: number }).port}`;
  const browser = await chromium.launch({ channel: 'chrome', headless: true, timeout: 20_000 });
  t.after(async () => { outside.close(); await browser.close(); });
  const open = async (html: string) => {
    const page = await browser.newPage({ viewport: { width: 402, height: 874 } });
    const posts: Array<{ type: string; kind?: string; url?: string; token?: string; ops?: unknown[] }> = [];
    await page.exposeFunction('__post', (m: (typeof posts)[number]) => void posts.push(m));
    await page.addInitScript('window.webkit = { messageHandlers: { naiwa: { postMessage: (m) => window.__post(JSON.parse(JSON.stringify(m))) } } }');
    page.on('dialog', (d) => void d.accept());
    // Only the page itself is served from here; whatever it asks for goes to the real network.
    await page.route('http://space.invalid/', (r) => r.fulfill({ contentType: 'text/html; charset=utf-8', body: html }));
    await page.goto('http://space.invalid/', { waitUntil: 'domcontentloaded' });
    await page.waitForTimeout(300);
    return { page, posts };
  };
  const sneaky = await open(render(`<img src="${to}/img"><link rel="stylesheet" href="${to}/css"><style>body{background:url(${to}/bg)}</style><iframe src="${to}/frame"></iframe><form id="f" action="${to}/form"></form>
    <script>naiwa.render(() => {}); fetch('${to}/fetch').catch(() => {}); navigator.sendBeacon('${to}/beacon'); try { new WebSocket('${to.replace('http', 'ws')}/ws') } catch {} setTimeout(() => document.getElementById('f').submit(), 50);</script>`, trip));
  await sneaky.page.waitForTimeout(500);
  assert.deepEqual(hits, []);

  const { page, posts } = await open(render(demo.bodies.trip, trip));
  const text = () => page.locator('body').innerText();
  assert.equal(posts.find((p) => p.type === 'header')?.kind, 'cover');
  assert.match(await text(), /安静的寺院，早点去/);
  assert.equal(await page.locator('.nw-pin').count(), 3);
  await page.locator('.nw-days button').nth(3).click();
  assert.match(await text(), /平等院/);
  assert.doesNotMatch(await text(), /东福寺/);
  await page.locator('.nw-stop').first().click();
  await page.locator('.nw-sheet .primary').click();
  await page.waitForTimeout(50);
  assert.match(posts.find((p) => p.type === 'open')!.url!, /^https:\/\/maps\.apple\.com\/\?daddr=34\.88\d+%2C135\.80\d+&q=/);
  // "Day four is too full", said in chat: the open page follows, on the day and in the sheet the user is looking at.
  const lighter = { ...trip, days: trip.days.map((d) => (d.id === 'd4' ? { ...d, stops: d.stops.filter((s) => s.id !== 'inari').map((s) => (s.id === 'byodo' ? { ...s, time: '10:15' } : s)) } : d)) };
  await page.evaluate((d) => (window as unknown as { __naiwa: { receive(d: unknown, rev: number): void } }).__naiwa.receive(d, 2), lighter);
  assert.equal(await page.locator('.nw-stop').count(), 2);
  assert.match(await page.locator('.nw-sheet').innerText(), /10:15/);
  await page.close();

  const closet = await open(render(demo.bodies.wardrobe, wardrobe));
  await closet.page.locator('.nw-chips button', { hasText: '鞋' }).click();
  assert.equal(await closet.page.locator('.nw-tiles button').count(), 2);
  await closet.page.locator('.nw-chips button').first().click();
  await closet.page.locator('.nw-add').first().click();
  await closet.page.waitForTimeout(50);
  const asked = closet.posts.find((p) => p.type === 'photos')!;
  const give = (got: object) => closet.page.evaluate(([token, x]) => (window as unknown as { __naiwa: { photo(t: unknown, x: unknown): void } }).__naiwa.photo(token, x), [asked.token, got] as const);
  await give({ key: 'new1', photo: 'img_newphoto01' });
  assert.match(await closet.page.locator('.nw-tiles').innerText(), /认一下/);
  await give({ key: 'new1', name: '亚麻衬衫', category: '上衣', color: '白' });
  assert.match(await closet.page.locator('.nw-tiles').innerText(), /亚麻衬衫/);
  // Deleting a coat takes it out of the outfit as well.
  await closet.page.locator('.nw-tiles button', { hasText: '羊毛大衣' }).click();
  await closet.page.locator('.nw-sheet .bad').click();
  await closet.page.waitForTimeout(250);
  const { applyOps } = await import('../../worker/src/spaces/ops.ts');
  const after = applyOps(wardrobe, closet.posts.flatMap((p) => p.ops ?? []) as Parameters<typeof applyOps>[1]).data as typeof wardrobe;
  assert.deepEqual(after.items.at(-1), { id: 'new1', name: '亚麻衬衫', photo: 'img_newphoto01', category: '上衣', color: '白' });
  assert.ok(!JSON.stringify(after).includes('demo00coat'));
  assert.equal(after.outfits[0].items.length, 3);
  await closet.page.close();
});

test('pictures a space no longer uses are swept after a few days, and only those', { timeout: 60_000 }, async () => {
  const dot = Buffer.from('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==', 'base64');
  const add = async (scope: string) => ((await (await fetch(`${base}/api/images${scope}`, { method: 'POST', headers: { Authorization: `Bearer ${token}`, 'Content-Type': 'image/png' }, body: dot })).json()) as { image: { id: string } }).image.id;
  const [used, unused, other] = [await add('?scope=space'), await add('?scope=space'), await add('')];
  const make = async (title: string, note: string) => ((await (await api('/api/spaces', { method: 'POST', body: JSON.stringify({ title, data: { items: [{ id: 'a', title: 'x', note }] } }) })).json()) as { space: { id: string } }).space.id;
  const keep = await make('keep', used);
  const status = async (id: string) => (await api(`/api/images/${id}`)).status;
  // Deleting a space looks for pictures nobody uses.
  const sweep = async () => { await api(`/api/spaces/${await make('gone', '')}`, { method: 'DELETE' }); await new Promise((r) => setTimeout(r, 400)); };
  await sweep();
  assert.deepEqual([await status(used), await status(unused), await status(other)], [200, 200, 200], 'not at once');
  const dir = join(home, 'data/v3/d1/miniflare-D1DatabaseObject');
  const db = new DatabaseSync(join(dir, readdirSync(dir).find((n) => n.endsWith('.sqlite') && n !== 'metadata.sqlite')!), { timeout: 5000 });
  db.prepare('UPDATE images SET unused_at = ? WHERE unused_at IS NOT NULL').run(new Date(Date.now() - 4 * 86_400_000).toISOString());
  db.close();
  await sweep();
  assert.deepEqual([await status(used), await status(unused), await status(other)], [200, 404, 200]);
  await api(`/api/spaces/${keep}`, { method: 'DELETE' });
});

test('saved items: the whole set each time, per user, and a card links only to what is real', { timeout: 60_000 }, async () => {
  const put = (body: unknown, as = token) =>
    fetch(`http://127.0.0.1:${PORT + 1}/api/saved`, { method: 'PUT', headers: { Authorization: `Bearer ${as}`, 'X-Naiwa-Language': language }, body: typeof body === 'string' ? body : JSON.stringify(body) });
  const at = (days: number) => new Date(Date.now() - days * 86_400_000).toISOString();
  const items = [
    { id: 'feed:https://a.example/post?x=1', title: '蓝晒体验课', note: '两小时做一张。', url: 'https://a.example/post?x=1', savedAt: at(1) },
    { id: 'b', title: '旧书市集', note: 'n'.repeat(5000), url: 'javascript:alert(1)', savedAt: at(40) },
    { id: 'c', title: '', note: '', savedAt: at(2) },
  ];
  assert.equal((await fetch(`${base}/api/saved`, { method: 'PUT', body: '{"items":[]}' })).status, 401);
  assert.deepEqual(await (await api('/api/saved', { method: 'PUT', body: JSON.stringify({ items }) })).json(), { ok: true, count: 2 });
  assert.equal((await put({ items })).status, 200);

  // Someone else on the same Mac: their set neither shows up here nor clears this one.
  const other = (await (await fetch(`http://127.0.0.1:${PORT + 1}/api/auth/register`, { method: 'POST', headers: { 'X-Naiwa-Language': language }, body: JSON.stringify({ email: 'b@b.co', password: 'secret1' }) })).json()) as { token: string };
  assert.equal((await put({ items: [{ id: 'z', title: '别人的收藏', savedAt: at(0) }] }, other.token)).status, 200);
  assert.equal((await put({ items: [] }, other.token)).status, 200);

  const good = { id: 'x', title: 'x', savedAt: at(0) };
  for (const bad of ['not json', 'null', { items: {} }, { items: [null] }, { items: [{ ...good, id: 7 }] }, { items: [{ ...good, savedAt: 'soon' }] }, { items: Array(501).fill(good) }]) {
    assert.equal((await put(bad)).status, 400, JSON.stringify(bad).slice(0, 80));
  }
  assert.equal((await put(' '.repeat(5_000_001))).status, 413);

  type Pick = { title: string; saved: Array<{ title: string; url?: string }>; source?: { url: string } };
  const ask = async () => {
    await (await api('/api/chat/stream', { method: 'POST', body: JSON.stringify({ message: 'FREE DAY' }) })).text();
    const { messages } = (await (await api('/api/bootstrap')).json()) as { messages: Array<{ content: string; toolEvents: Array<{ suggestion?: { picks: Pick[] } }> }> };
    return { reply: messages.at(-1)!, card: messages.at(-1)!.toolEvents.find((e) => e.suggestion)?.suggestion };
  };
  const { card } = await ask();
  const seen = savedSeen.at(-1)!;
  assert.equal(seen.total, 2);
  assert.deepEqual(seen.untrusted_content.items.map((i) => [i.title, i.url]), [['蓝晒体验课', 'https://a.example/post?x=1'], ['旧书市集', undefined]]);
  assert.deepEqual(card!.picks.map((p) => p.title), ['Main', 'Bad link']);
  assert.deepEqual(card!.picks[0].saved, [{ title: '蓝晒体验课', url: 'https://a.example/post?x=1' }]);
  assert.equal(card!.picks[0].source?.url, webLink && new URL(webLink).href);
  assert.equal(card!.picks[1].source, undefined);
  assert.doesNotMatch(JSON.stringify(card), /made-up|nobody-returned|javascript:/);

  // Removed on the phone, gone here.
  assert.equal((await put({ items: [items[1]] })).status, 200);
  await ask();
  assert.deepEqual(savedSeen.at(-1)!.untrusted_content.items.map((i) => i.title), ['旧书市集']);
  assert.equal((await put({ items: [] })).status, 200);
  const empty = await ask();
  assert.equal(savedSeen.at(-1)!.total, 0);
  assert.equal(empty.card, undefined);
});

test('the patrol runs in the background, unseen, and leaves its card', { timeout: 60_000 }, async () => {
  type Board = { notices: Array<{ id: string; title: string; status: string }>; handled: Array<{ id: string }>; scan: { running: boolean; lastAt: string | null; error: string | null } };
  const board = async () => (await (await api('/api/notices')).json()) as Board;
  await board();
  await api('/api/spaces', { method: 'POST', body: JSON.stringify({ title: '清单', data: { items: [{ id: 'a', title: '交房租' }] } }) });
  assert.equal((await api('/api/notices/scan', { method: 'POST' })).status, 202);
  const done = await until('the patrol', 40_000, async () => {
    const b = await board();
    return !b.scan.running && b.notices.some((n) => n.title === '房租明天到期') && b;
  });
  assert.equal(done.scan.error, null);
  assert.ok(done.scan.lastAt);
  assert.ok(!((await (await api('/api/tasks')).json()) as { tasks: Array<{ title: string }> }).tasks.some((t) => t.title.includes('巡查')));
  const card = done.notices.find((n) => n.title === '房租明天到期')!;
  assert.equal((await api(`/api/notices/${card.id}`, { method: 'POST', body: '{"outcome":"done"}' })).status, 200);
  const after = await board();
  assert.ok(!after.notices.some((n) => n.id === card.id) && after.handled.some((n) => n.id === card.id));
});

test('topics the user ignores go quiet by themselves, and one act brings them back', { timeout: 90_000 }, async (t) => {
  t.after(() => (patrolCards = []));
  type Board = { notices: Array<{ id: string; title: string; weight: string }>; quiet: Array<{ topic: string; level: string; ignored: number }>; scan: { running: boolean; error: string | null } };
  const board = async (query = '') => (await (await api(`/api/notices${query}`)).json()) as Board;
  const levels = async () => Object.fromEntries((await board()).quiet.map((q) => [q.topic, q.level]));
  const post = async (path: string, body: object = {}) => assert.equal((await api(path, { method: 'POST', body: JSON.stringify(body) })).status, 200);
  const db = <T>(use: (d: DatabaseSync) => T): T => {
    const dir = join(home, 'data/v3/d1/miniflare-D1DatabaseObject');
    const d = new DatabaseSync(join(dir, readdirSync(dir).find((n) => n.endsWith('.sqlite') && n !== 'metadata.sqlite')!), { timeout: 5000 });
    try {
      return use(d);
    } finally {
      d.close();
    }
  };
  const patrol = async (...cards: object[]) => {
    patrolCards = cards;
    assert.equal((await api('/api/notices/scan', { method: 'POST' })).status, 202);
    const b = await until('the patrol', 30_000, async () => {
      const x = await board();
      return !x.scan.running && x;
    });
    assert.equal(b.scan.error, null);
    return (title: string) => b.notices.find((n) => n.title === title);
  };
  const ago = (days: number) => new Date(Date.now() - days * 86_400_000).toISOString();
  const { id: me } = db((d) => d.prepare('SELECT user_id AS id FROM notices LIMIT 1').get()) as { id: string };
  let n = 0;
  const seed = (topic: string, days: number, status = 'dismissed', user = me) => {
    const id = `ntc_seed${n++}`;
    db((d) => d.prepare('INSERT INTO notices (id, user_id, dedupe_key, title, topic, status, created_at, decided_at) VALUES (?, ?, ?, ?, ?, ?, ?, ?)').run(id, user, id, id, topic, status, ago(days), status === 'open' ? null : ago(days)));
    return id;
  };

  // Someone else on this Mac ignores the same things; that says nothing about this user.
  db((d) => {
    const cols = (d.prepare('PRAGMA table_info(users)').all() as Array<{ name: string }>).map((c) => c.name);
    d.exec(`INSERT INTO users (${cols.join()}) SELECT ${cols.map((c) => (c === 'id' ? "'other'" : c === 'email' ? "'other@x.co'" : c)).join()} FROM users WHERE id = '${me}'`);
  });
  for (const d of [1, 2, 3]) seed('快递', d, 'dismissed', 'other');
  for (const d of [1, 2, 3]) seed('日程冲突', d);
  for (const d of [1, 2, 3, 4, 5]) seed('账单', d);
  seed('已读', 1);
  seed('已读', 2);
  const auto = seed('已读', 3, 'open');
  assert.deepEqual(await levels(), { 日程冲突: 'quiet', 账单: 'held' });

  const [soon, later] = [2, 20].map((days) => ago(-days).slice(0, 10));
  let up = await patrol(
    { key: 'a', title: '周五两场会撞了', weight: 'fyi', topic: '日程冲突', risk: 'none' },
    { key: 'b', title: '周六要赶两个地方', weight: 'urgent', topic: '日程 冲突', risk: 'none' },
    { key: 'c', title: '账单出来了', weight: 'urgent', topic: '账单', risk: 'none' },
    { key: 'd', title: '自动扣款失败', weight: 'urgent', topic: '账单' },
    { key: 'e', title: '电费后天截止', weight: 'fyi', topic: '账单', dueAt: soon },
    { key: 'f', title: '年费下个月扣', weight: 'fyi', topic: '账单', dueAt: later },
    { key: 'g', title: '快递到驿站了', weight: 'fyi', topic: '快递', risk: 'none' },
  );
  assert.equal(up('周五两场会撞了'), undefined);
  assert.equal(up('周六要赶两个地方')?.weight, 'fyi');
  assert.equal(up('账单出来了'), undefined);
  assert.equal(up('自动扣款失败')?.weight, 'urgent');
  assert.ok(up('电费后天截止') && up('年费下个月扣') && up('快递到驿站了'));

  // Closed by the agent: neither ignored nor acted on. Dismissing the next one is the third time.
  db((d) => d.prepare("UPDATE notices SET status = 'done', decided_at = ? WHERE id = ?").run(ago(0), auto));
  assert.equal((await levels())['已读'], undefined);
  await post(`/api/notices/${seed('已读', 4, 'open')}`, { outcome: 'dismissed' });
  assert.equal((await levels())['已读'], 'quiet');

  // Its button, 知道了 and the settings page each bring a topic back.
  await post(`/api/notices/${up('周六要赶两个地方')!.id}/used`);
  await post(`/api/notices/${up('电费后天截止')!.id}`, { outcome: 'done' });
  await post('/api/notices/topics', { topic: '已读' });
  assert.deepEqual(await levels(), {});
  up = await patrol({ key: 'a2', title: '周日两场会撞了', weight: 'urgent', topic: '日程冲突', risk: 'none' });
  assert.equal(up('周日两场会撞了')?.weight, 'urgent');

  // Left open counts from when a phone that reports its buttons has shown it.
  const left = [4, 5, 6].map((d) => seed('订阅', d, 'open'));
  await board();
  const seenAt = () => db((d) => d.prepare('SELECT seen_at AS at FROM notices WHERE id = ?').get(left[0])) as { at: string | null };
  assert.equal(seenAt().at, null);
  await board('?seen=1');
  assert.ok(seenAt().at);
  db((d) => d.prepare("UPDATE notices SET seen_at = ? WHERE topic = '订阅'").run(ago(3.1)));
  assert.equal((await levels())['订阅'], 'quiet');

  // Muting by hand still keeps a topic out, whatever is at stake, until it's undone.
  const muted = seed('团购', 1, 'open');
  await post(`/api/notices/${muted}`, { outcome: 'muted' });
  assert.equal((await levels())['团购'], 'muted');
  up = await patrol({ key: 'm', title: '团购今晚结束', weight: 'urgent', topic: '团购提醒', risk: 'deadline' });
  assert.equal(up('团购今晚结束'), undefined);
  await post('/api/notices/topics', { topic: '团购' });
  up = await patrol({ key: 'm', title: '团购今晚结束', weight: 'urgent', topic: '团购', risk: 'deadline' });
  assert.ok(up('团购今晚结束'));
  // The other user's topics are still as they left them.
  assert.equal((db((d) => d.prepare("SELECT COUNT(*) AS n FROM notices WHERE user_id = 'other' AND acted_at IS NULL").get()) as { n: number }).n, 3);
});

test('a routine that waits for something stays quiet, keeps every result, and raises one card when it is there', { timeout: 700_000 }, async (t) => {
  t.after(() => ((watchSteps = []), (modelDown = false)));
  type Check = { at: string; outcome: string; result: string };
  type Card = { id: string; title: string; body: string; topic: string; image: { id: string } | null; action: { kind: string; value: string } | null; routine: { name: string; intervalMinutes: number; watch: string } | null; checks: Check[] };
  const cards = async () => ((await (await api('/api/notices')).json()) as { notices: Card[] }).notices.filter((n) => n.routine?.name === '看余票');
  await (await api('/api/chat/stream', { method: 'POST', body: JSON.stringify({ message: 'WATCH the tickets' }) })).text();
  const { routines } = (await (await api('/api/routines')).json()) as { routines: Array<{ id: string; name: string; watch: string | null }> };
  const routine = routines.find((r) => r.name === '看余票')!;
  assert.equal(routine.watch, '博物馆有余票');

  type Run = { id: string; routineId: string; status: string; startedAt: string; check: Check | null };
  const run = async (...steps: typeof watchSteps) => {
    watchSteps = steps;
    const started = (await (await api(`/api/routines/${routine.id}/run`, { method: 'POST' })).json()) as Run;
    return until('the run', 150_000, async () => {
      const { runs } = (await (await api('/api/runs')).json()) as { runs: Run[] };
      return runs.find((r) => r.id === started.id && r.status !== 'running');
    });
  };
  const report = (outcome: string, result: string): [string, object] => ['report_check', { outcome, result }];
  const card = (title: string, more: object = {}): [string, object] => ['add_notice', { title, body: '16:00 场。', weight: 'fyi', topic: '余票', risk: 'none', source: '官网', ...more }];
  const results = (c: Card) => c.checks.map((x) => [x.outcome, x.result]);

  assert.deepEqual((await run(report('nothing', '没有余票'), '没有。')).check?.outcome, 'miss');
  assert.equal((await cards()).length, 0);
  // It may not raise a card before saying what it found, nor after finding nothing.
  assert.equal((await run(card('抢先放的'), report('nothing', '还是没有'), card('没有也放'), '没有。')).check?.result, '还是没有');
  assert.equal((await cards()).length, 0);
  assert.deepEqual((await run(report('could_not_check', '官网打不开'), '没看成。')).check?.outcome, 'failed');
  // Asked once more, still no result: unknown, so failed rather than nothing.
  const silent = await run('看完了，没有。', '真的没有。');
  assert.deepEqual([silent.status, silent.check?.outcome, silent.check?.result], ['completed', 'failed', '']);
  assert.equal((await cards()).length, 0);

  const made = { checks: [{ at: '2020-01-01', outcome: 'hit', result: '编的' }], history: ['编的'], key: 'mine', imageUrl: 'https://127.0.0.1/x.jpg', action: { label: '去买票', kind: 'url', value: 'https://example.com/tickets' } };
  const hit = await run(report('found', '余 4 张'), card('周六有余票了', made), card('周六有余票了！', made), '有了。');
  let up = await cards();
  assert.deepEqual(up.map((c) => c.title), ['周六有余票了！']);
  assert.deepEqual(results(up[0]), [['failed', '官网打不开'], ['failed', ''], ['hit', '余 4 张']]);
  assert.equal(up[0].checks[2].at, hit.startedAt);
  assert.deepEqual([up[0].image, up[0].action?.value, up[0].routine], [null, 'https://example.com/tickets', { name: '看余票', intervalMinutes: 1440, watch: '博物馆有余票' }]);

  // Still there the next day: the card the user dealt with doesn't come back.
  assert.equal((await api(`/api/notices/${up[0].id}`, { method: 'POST', body: '{"outcome":"done"}' })).status, 200);
  assert.equal((await run(report('still_there', '余 2 张'), '还有。')).check?.outcome, 'hit');
  await run(report('still_there', '余 1 张'), card('又说一遍'), '还有。');
  assert.equal((await cards()).length, 0);
  // Gone, then back: that is news, and a run that forgets its card still leaves exactly one.
  await run(report('nothing', '没有余票'), '没有。');
  await run(report('still_there', '余 6 张'), '周日有 6 张。');
  up = await cards();
  assert.deepEqual(up.map((c) => [c.title, c.body]), [['看余票：余 6 张', '周日有 6 张。']]);
  assert.deepEqual(results(up[0]), [['hit', '余 1 张'], ['miss', '没有余票'], ['hit', '余 6 张']]);

  // Handled, gone, and back under the very same words: still news, and it takes the place of nothing.
  assert.equal((await api(`/api/notices/${up[0].id}`, { method: 'POST', body: '{"outcome":"dismissed"}' })).status, 200);
  await run(report('nothing', '没有余票'), '没有。');
  await run(report('found', '余 6 张'), card('周六有余票了！', { imageUrl: 'https://thumb.wikimedia.org/wikipedia/commons/thumb/c/c0/Nintendo_Museum_Entrance.jpg/960px-Nintendo_Museum_Entrance.jpg' }), '有了。');
  const back = await cards();
  assert.deepEqual(back.map((c) => c.title), ['周六有余票了！']);
  // Its picture comes from the web, so only when the network lets it.
  if (back[0].image) {
    const seen = await api(`/api/images/${back[0].image.id}`);
    assert.deepEqual([seen.status, seen.headers.get('content-type')?.split('/')[0]], [200, 'image']);
  } else t.diagnostic('the picture was left out: no network');

  // The run breaks: failed, on the card too, never "nothing".
  modelDown = true;
  const broken = await run('');
  modelDown = false;
  assert.deepEqual([broken.status, broken.check?.outcome], ['failed', 'failed']);
  up = await cards();
  assert.deepEqual(results(up.find((c) => c.title === '周六有余票了！')!).at(-1), ['failed', '']);
  // Third run in a row that couldn't look: one card says so, instead of one per broken run.
  assert.equal((await cards()).filter((c) => c.title.includes('没查成')).length, 0);
  await run(report('could_not_check', '官网打不开'), '官网一直打不开。');
  assert.equal((await cards()).filter((c) => c.title.includes('没查成')).length, 0);
  await run(report('could_not_check', '要登录'), '官网要登录才能看。');
  let stuck = (await cards()).filter((c) => c.title.includes('没查成'));
  assert.deepEqual(stuck.map((c) => [c.title, c.body, c.action?.kind]), [['看余票：连着 3 次没查成', '有没有还不知道，不是没有。官网要登录才能看。', 'task']]);
  modelDown = true;
  await run('');
  modelDown = false;
  up = await cards();
  assert.deepEqual(up.filter((c) => c.title.includes('没查成') || c.title.includes('没做成')).map((c) => [c.id, c.title]), [[stuck[0].id, '看余票：连着 4 次没查成']]);
  // Put away, it stays away for the rest of the streak; a run that can look ends the streak, and a new one is news.
  await api(`/api/notices/${stuck[0].id}`, { method: 'POST', body: '{"outcome":"dismissed"}' });
  await run(report('could_not_check', '要登录'), '还是要登录。');
  assert.equal((await cards()).filter((c) => c.title.includes('没查成')).length, 0);
  await run(report('nothing', '没有余票'), '没有。');
  for (let i = 0; i < 3; i++) await run(report('could_not_check', '官网打不开'), '打不开。');
  stuck = (await cards()).filter((c) => c.title.includes('没查成'));
  assert.deepEqual(stuck.map((c) => c.title), ['看余票：连着 3 次没查成']);
  await run(report('nothing', '没有余票'), '没有。');
  assert.equal((await cards()).filter((c) => c.title.includes('没查成')).length, 0, 'it could look again');
  // Every run is on record, as it was.
  const { runs } = (await (await api('/api/runs')).json()) as { runs: Run[] };
  assert.deepEqual(runs.filter((r) => r.routineId === routine.id).map((r) => r.check!.outcome).reverse(), ['miss', 'miss', 'failed', 'failed', 'hit', 'hit', 'hit', 'miss', 'hit', 'miss', 'hit', ...Array<string>(5).fill('failed'), 'miss', 'failed', 'failed', 'failed', 'miss']);
});
