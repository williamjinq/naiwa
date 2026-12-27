import { createServer, request, type IncomingMessage, type Server, type ServerResponse } from 'node:http';
import { connect } from 'node:net';
import { statfsSync } from 'node:fs';
import { uptime } from 'node:os';
import { body, json } from './bridge.ts';
import { chromeInstalled, type Browser } from './browser.ts';
import { expand, readEnv, type Config } from './config.ts';
import { addresses, command, macName, redeemCode, requestLang } from './pairing.ts';

/**
 * The one port other devices can reach. It passes /api on to the backend (which only listens on loopback, with
 * its dev-server endpoints), and answers pairing and host info itself. Signing up or in is closed: the only way
 * to get a session is a pairing code made on this Mac.
 */
const CLOSED = /^\/api\/auth\/(register|login|apple|google)(\/|$)/i;

export function createGateway(config: Config, browser: Browser, version: string): Server {
  const name = macName();
  const model = command('/usr/sbin/sysctl', ['-n', 'hw.model']);
  const chip = command('/usr/sbin/sysctl', ['-n', 'machdep.cpu.brand_string']);
  const os = `macOS ${command('/usr/bin/sw_vers', ['-productVersion'])}`;
  const startedAt = Date.now();
  const host = { kind: 'mac', name };

  const server = createServer((req, res) => {
    handle(req, res).catch((err) => {
      if (!res.headersSent) json(res, 500, { error: err instanceof Error ? err.message : String(err) });
      else res.destroy();
    });
  });
  server.requestTimeout = 0;
  server.on('upgrade', (req, socket, head) => {
    const path = pathOf(req);
    if (!path?.startsWith('/api/')) return void socket.destroy();
    const up = connect(config.workerPort, '127.0.0.1', () => {
      const headers = Object.entries(clean(req)).flatMap(([k, v]) => (Array.isArray(v) ? v : [v]).map((x) => `${k}: ${x}`));
      up.write(`${req.method} ${req.url} HTTP/1.1\r\n${headers.join('\r\n')}\r\n\r\n`);
      if (head.length) up.write(head);
      socket.pipe(up).pipe(socket);
    });
    up.on('error', () => socket.destroy());
    up.on('close', () => socket.destroy());
    socket.on('error', () => up.destroy());
    socket.on('close', () => up.destroy());
  });
  return server;

  async function handle(req: IncomingMessage, res: ServerResponse): Promise<void> {
    const path = pathOf(req);
    if (path === null) return json(res, 400, { error: 'bad request' });
    if (path === '/health') return json(res, 200, { ok: true, service: 'naiwa-mac', version, host });
    if (path === '/api/auth/providers') return json(res, 200, { apple: false, google: false, email: false, pairing: true });
    if (path === '/api/pair' && req.method === 'POST') return pair(req, res);
    if (CLOSED.test(path)) return json(res, 403, { error: say(req, '这台 Mac 只能用配对码连接。在 Mac 上运行 naiwa pair。', 'This Mac only takes pairing codes. Run naiwa pair on it.') });
    if (path === '/api/host') return hostInfo(req, res);
    if (path.startsWith('/api/')) return proxy(req, res);
    json(res, 404, { error: 'Not found' });
  }

  async function pair(req: IncomingMessage, res: ServerResponse): Promise<void> {
    const b = await body(req, 10_000).catch(() => ({}) as Record<string, unknown>);
    const redeemed = redeemCode(String(b.code ?? ''), Date.now(), requestLang(req.headers));
    if (!redeemed.ok) return json(res, redeemed.status, { error: redeemed.error });
    const made = await fetch(`http://127.0.0.1:${config.workerPort}/internal/session`, {
      method: 'POST',
      headers: { 'X-Naiwa-Key': config.hostKey, 'Content-Type': 'application/json', 'X-Naiwa-Language': requestLang(req.headers) },
      body: JSON.stringify({ name: ownerName() }),
      signal: AbortSignal.timeout(20_000),
    }).catch(() => null);
    if (!made?.ok) return json(res, 503, { error: say(req, '奶蛙还在启动，过几秒在 Mac 上重新运行 naiwa pair。', 'Naiwa is still starting. Run naiwa pair on the Mac again in a few seconds.') });
    console.log(`paired: ${String(b.device ?? 'iPhone').slice(0, 60)}`);
    json(res, 201, { ...((await made.json()) as object), host });
  }

  async function hostInfo(req: IncomingMessage, res: ServerResponse): Promise<void> {
    const auth = req.headers.authorization ?? '';
    const me = await fetch(`http://127.0.0.1:${config.workerPort}/api/auth/me`, { headers: { Authorization: auth }, signal: AbortSignal.timeout(10_000) });
    if (!me.ok) return json(res, me.status, await me.json().catch(() => ({ error: 'Sign in required.' })));
    const disk = statfsSync(expand(config.workspace));
    const env = readEnv();
    json(res, 200, {
      host: {
        ...host, model: chip || model, os, version,
        uptimeSeconds: Math.floor((Date.now() - startedAt) / 1000),
        macUptimeSeconds: Math.floor(uptime()),
        freeDiskGB: Math.round((disk.bavail * disk.bsize) / 1e9),
        workspace: config.workspace,
      },
      browser: { installed: chromeInstalled(), ready: browser.ready },
      addresses: addresses(config),
      llm: { ready: Boolean(env.LLM_API_KEY), provider: env.LLM_PROVIDER ?? '', model: env.LLM_MODEL ?? '' },
    });
  }

  function proxy(req: IncomingMessage, res: ServerResponse): void {
    const up = request({ host: '127.0.0.1', port: config.workerPort, method: req.method, path: req.url, headers: clean(req) }, (r) => {
      res.writeHead(r.statusCode ?? 502, r.headers);
      r.pipe(res);
      r.on('error', () => res.destroy());
    });
    up.on('error', () => {
      if (!res.headersSent) json(res, 503, { error: say(req, '奶蛙正在启动，稍等几秒再试。', 'Naiwa is starting up. Try again in a few seconds.') });
      else res.destroy();
    });
    // A phone that locks mid-reply must not cut the reply short: only reads are dropped with the connection.
    res.on('close', () => {
      if (req.method === 'GET') up.destroy();
    });
    req.pipe(up);
  }
}

const say = (req: IncomingMessage, zh: string, en: string) => (requestLang(req.headers) === 'zh' ? zh : en);

/** The request path, or null for anything a proxy could read two ways (dot segments, encoded slashes, absolute URLs). */
function pathOf(req: IncomingMessage): string | null {
  const raw = (req.url ?? '').split('?')[0];
  if (!raw.startsWith('/') || raw.includes('//') || raw.includes('\\') || /%2f|%5c|%2e|\/\.\.?(\/|$)/i.test(raw)) return null;
  try {
    // Decoded, as the backend's router will read it: /api/%61uth/register is /api/auth/register.
    return decodeURIComponent(raw);
  } catch {
    return null;
  }
}

/** Headers for the backend, minus anything that could pose as the host itself. */
function clean(req: IncomingMessage): IncomingMessage['headers'] {
  const headers = { ...req.headers };
  for (const k of Object.keys(headers)) if (/^(x-naiwa-(key|task)|cf-|mf-|x-forwarded-)/.test(k)) delete headers[k];
  return headers;
}

const ownerName = () => command('/usr/bin/id', ['-F']) || process.env.USER || 'Naiwa';
