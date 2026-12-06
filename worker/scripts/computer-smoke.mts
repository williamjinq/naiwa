/**
 * End-to-end check of a task's cloud computer, with the Worker's own client code (src/computer/e2b.ts):
 * start one, run a command, drive the browser (open, snapshot, type), export + import logins, take a
 * live frame, touch input, download a file, kill it.
 *
 *   cd worker && npx tsx scripts/computer-smoke.ts     (reads E2B_API_KEY / SANDBOX_API_KEY from .dev.vars)
 */
import { readFileSync, writeFileSync } from 'node:fs';
import { Computer, createSandbox, killSandbox } from '../src/computer/e2b';

const vars = Object.fromEntries(
  readFileSync(new URL('../.dev.vars', import.meta.url), 'utf8')
    .split('\n')
    .filter((l) => l.includes('='))
    .map((l) => [l.slice(0, l.indexOf('=')), l.slice(l.indexOf('=') + 1)]),
);
const env = { E2B_API_KEY: vars.E2B_API_KEY, SANDBOX_API_KEY: vars.SANDBOX_API_KEY, COMPUTER_TEMPLATE: process.env.COMPUTER_TEMPLATE ?? 'naiwa-computer' } as never;

let t = Date.now();
const lap = (label: string, extra: unknown = '') => {
  console.log(`${label} (${((Date.now() - t) / 1000).toFixed(1)}s)`, extra);
  t = Date.now();
};

const handle = await createSandbox(env, { userId: 'smoke', taskId: `smoke-${Date.now()}` });
lap('created', handle.sandboxId);
const c = new Computer(env, handle);
try {
  lap('exec', await c.exec('echo hi && whoami && python3 -c "import playwright;print(1)" && echo $HOME', 30));
  const open = await c.browser('open', { url: 'https://httpbin.org/forms/post' });
  lap('open', { ok: open.ok, title: open.title, url: open.url, elements: (open.elements as string[] | undefined)?.slice(0, 6), error: open.error });
  const typed = await c.browser('act', { action: 'type', ref: 1, text: '奶蛙测试' });
  lap('type', { ok: typed.ok, first: (typed.elements as string[] | undefined)?.[0], error: typed.error });
  await c.browser('open', { url: 'https://httpbin.org/cookies/set?naiwa=1', same_tab: true });
  const exported = await c.browser('state_export');
  lap('state_export', { ok: exported.ok, sites: Object.keys((exported.sites as object) ?? {}), error: exported.error });
  const imported = await c.browser('state_import', exported);
  lap('state_import', imported);
  // The live view and the user's hands (the browser bridge, live.py): a phone-shaped frame and touch input.
  const ua = await c.browser('open', { url: 'data:text/html,<input placeholder=code style="margin-top:100px"><script>document.title=navigator.userAgent+" "+innerWidth</script>' });
  lap('phone mode', { title: ua.title });
  const tap = await c.live('/input', { method: 'POST', body: JSON.stringify({ type: 'tap', x: 60, y: 110 }), headers: { 'Content-Type': 'application/json' } });
  lap('tap', await tap.json());
  await c.live('/input', { method: 'POST', body: JSON.stringify({ type: 'text', text: '123456' }), headers: { 'Content-Type': 'application/json' } });
  const frame = await c.live('/frame');
  const jpg = new Uint8Array(await frame.arrayBuffer());
  writeFileSync('/tmp/naiwa-smoke.jpg', jpg);
  const meta = JSON.parse(Buffer.from(frame.headers.get('x-naiwa-frame') ?? '', 'base64').toString());
  lap('frame', { status: frame.status, bytes: jpg.length, focus: meta.focus });
  const again = await c.live('/frame', { headers: { 'If-None-Match': frame.headers.get('etag') ?? '' } });
  lap('frame unchanged', again.status);
  const swipe = await c.live('/input', { method: 'POST', body: JSON.stringify({ type: 'swipe', x: 200, y: 600, dx: 0, dy: -200, velocity: 0 }), headers: { 'Content-Type': 'application/json' } });
  lap('swipe', await swipe.json());
  await c.writeFile('/tmp/out.txt', 'hello workspace');
  const dl = await c.fetch(`/v1/file/download?path=${encodeURIComponent('/tmp/out.txt')}`);
  lap('download', { status: dl.status, len: dl.headers.get('content-length'), body: await dl.text() });
  const form = new FormData();
  form.append('file', new Blob([new TextEncoder().encode('uploaded')]), 'in.txt');
  form.append('path', '/home/gem/workspace/sub/in.txt');
  const up = await c.fetch('/v1/file/upload', { method: 'POST', body: form });
  lap('upload', { status: up.status, body: (await up.text()).slice(0, 200), check: (await c.exec('cat /home/gem/workspace/sub/in.txt', 10)).output });
} finally {
  await killSandbox(env, handle.sandboxId);
  lap('killed');
}
