import assert from 'node:assert/strict';
import { spawn } from 'node:child_process';
import { existsSync, mkdirSync, mkdtempSync, readdirSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { createServer } from 'node:http';
import { homedir } from 'node:os';
import { join } from 'node:path';
import { DatabaseSync } from 'node:sqlite';
import { after, before, test } from 'node:test';
import { fileURLToPath } from 'node:url';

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

/** Plays both roles: the chat router delegates; the task worker walks through its tools, one per round. */
function script(messages: Msg[], tools: string[]): { text?: string; tool?: [string, object] } {
  const results = messages.filter((m) => m.role === 'tool').map((m) => String(m.content));
  if (!tools.includes('computer_run')) {
    const last = JSON.stringify(messages.at(-1)?.content ?? '');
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
  const { text, tool } = script(body.messages, (body.tools ?? []).map((t) => t.function.name));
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
const api = (path: string, init: RequestInit = {}) =>
  fetch(base + path, { ...init, headers: { Authorization: `Bearer ${token}`, 'Content-Type': 'application/json' }, signal: AbortSignal.timeout(30_000) });

async function until<T>(what: string, ms: number, probe: () => Promise<T | null | undefined | false>): Promise<T> {
  const end = Date.now() + ms;
  while (Date.now() < end) {
    if (host.exitCode !== null) throw new Error(`the host quit\n${log.slice(-3000)}`);
    const v = await probe().catch(() => null);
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
  assert.equal((await post('/api/pair', { code: 'ABCDEFGH' })).status, 410);
});

test('pair, and read the host page', async () => {
  const { createCode } = await import('../src/pairing.ts');
  const res = await fetch(`${base}/api/pair`, { method: 'POST', body: JSON.stringify({ code: createCode(), device: 'test phone' }) });
  assert.equal(res.status, 201);
  const paired = (await res.json()) as { token: string; user: { id: string }; host: { kind: string } };
  assert.equal(paired.host.kind, 'mac');
  token = paired.token;
  const info = (await (await api('/api/host')).json()) as { llm: { model: string }; host: { freeDiskGB: number } };
  assert.equal(info.llm.model, 'scripted');
  assert.ok(info.host.freeDiskGB > 0);
  assert.equal((await api('/api/bootstrap')).status, 200);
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
