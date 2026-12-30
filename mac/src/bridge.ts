import { timingSafeEqual } from 'node:crypto';
import { createReadStream, createWriteStream, mkdirSync, readFileSync, statSync, writeFileSync } from 'node:fs';
import { createServer, type IncomingMessage, type Server, type ServerResponse } from 'node:http';
import { dirname } from 'node:path';
import { pipeline } from 'node:stream/promises';
import type { Browser } from './browser.ts';
import { cleanImage, fetchImage, MAX_IMAGE_BYTES, type CleanImage } from './images.ts';
import { allowedPath, run, type Policy } from './sandbox.ts';
import { checkSpace, type SpacePhoto } from './spaceCheck.ts';

/**
 * The agent's hands on this Mac: shell, files and browser over loopback HTTP, for the backend only (it runs in
 * workerd, which can't start processes). Every request carries the host key; X-Naiwa-Task says whose window it is.
 */
export function createBridge(opts: { key: string; policy: Policy; browser: Browser }): Server {
  const { policy, browser } = opts;
  return createServer((req, res) => {
    handle(req, res).catch((err) => {
      if (!res.headersSent) json(res, 500, { ok: false, error: err instanceof Error ? err.message.slice(0, 600) : String(err) });
      else res.destroy();
    });
  });

  async function handle(req: IncomingMessage, res: ServerResponse): Promise<void> {
    if (!sameKey(String(req.headers['x-naiwa-key'] ?? ''), opts.key)) return json(res, 401, { ok: false, error: 'unauthorized' });
    const url = new URL(req.url ?? '/', 'http://bridge');
    const task = String(req.headers['x-naiwa-task'] ?? 'default');
    const path = `${req.method} ${url.pathname}`;

    if (path === 'POST /exec') {
      const b = await body(req);
      const timeout = Math.min(300, Math.max(1, Number(b.timeout) || 60));
      return json(res, 200, { ok: true, ...(await run(policy, String(b.command ?? ''), timeout, b.full === true)) });
    }
    if (path === 'POST /file/read') {
      const file = allowedPath(policy, String((await body(req)).path ?? ''), 'read');
      if (statSync(file).size > 5_000_000) throw new Error('That file is over 5 MB; read part of it with computer_run (head, sed).');
      return json(res, 200, { ok: true, path: file, content: readFileSync(file, 'utf8') });
    }
    if (path === 'POST /file/write') {
      const b = await body(req);
      const file = allowedPath(policy, String(b.path ?? ''), 'write');
      mkdirSync(dirname(file), { recursive: true });
      writeFileSync(file, String(b.content ?? ''));
      return json(res, 200, { ok: true, path: file });
    }
    if (path === 'GET /file') {
      const file = allowedPath(policy, url.searchParams.get('path') ?? '', 'read');
      const info = statSync(file);
      if (!info.isFile()) throw new Error('Not a file.');
      res.writeHead(200, { 'Content-Type': 'application/octet-stream', 'Content-Length': info.size });
      return pipeline(createReadStream(file), res);
    }
    if (path === 'PUT /file') {
      const file = allowedPath(policy, url.searchParams.get('path') ?? '', 'write');
      mkdirSync(dirname(file), { recursive: true });
      await pipeline(req, createWriteStream(file));
      return json(res, 200, { ok: true, path: file });
    }

    if (path === 'POST /image/fetch') {
      const b = await body(req);
      return image(res, await cleanImage((await fetchImage(String(b.url ?? ''))).bytes, Number(b.edge)));
    }
    if (path === 'POST /image/clean') return image(res, await cleanImage(await bytes(req, MAX_IMAGE_BYTES), Number(url.searchParams.get('edge'))));
    if (path === 'POST /space/check') {
      const b = await body(req);
      return json(res, 200, { ok: true, ...(await checkSpace(String(b.html ?? ''), (Array.isArray(b.photos) ? b.photos : []) as SpacePhoto[])) });
    }
    if (req.method === 'POST' && url.pathname.startsWith('/browser/')) {
      const b = await body(req);
      // Failures go back to the model as text, not as HTTP errors.
      const out = await browser.command(task, url.pathname.slice(9), b).catch((err) => ({ ok: false, error: message(err) }));
      return json(res, 200, out);
    }
    if (path === 'GET /frame') {
      const { image, meta, etag } = await browser.frame(task);
      const headers = { 'X-Naiwa-Frame': Buffer.from(JSON.stringify(meta)).toString('base64'), ETag: etag, 'Cache-Control': 'no-store' };
      if (req.headers['if-none-match'] === etag) return void res.writeHead(304, headers).end();
      return void res.writeHead(200, { ...headers, 'Content-Type': 'image/jpeg', 'Content-Length': image.length }).end(image);
    }
    if (path === 'POST /input') return json(res, 200, await browser.input(task, await body(req)));
    if (path === 'POST /release') {
      await browser.release(task);
      return json(res, 200, { ok: true });
    }
    if (path === 'GET /logins') return json(res, 200, { logins: browser.logins() });
    if (path === 'POST /logins') return json(res, 200, { saved: browser.rememberLogin(task) });
    if (path === 'DELETE /logins') {
      await browser.forgetLogin(url.searchParams.get('site') ?? '');
      return json(res, 200, { ok: true });
    }
    json(res, 404, { ok: false, error: 'not found' });
  }
}

const message = (err: unknown) => (err instanceof Error ? err.message.split('\nCall log:')[0].slice(0, 500) : String(err));

export function sameKey(a: string, b: string): boolean {
  const [x, y] = [Buffer.from(a), Buffer.from(b)];
  return x.length === y.length && timingSafeEqual(x, y);
}

export function json(res: ServerResponse, status: number, value: unknown): void {
  const text = JSON.stringify(value);
  res.writeHead(status, { 'Content-Type': 'application/json; charset=utf-8', 'Content-Length': Buffer.byteLength(text) }).end(text);
}

function image(res: ServerResponse, { bytes, ...about }: CleanImage): void {
  res.writeHead(200, { 'Content-Type': about.mime, 'Content-Length': bytes.length, 'X-Naiwa-Image': JSON.stringify(about) }).end(bytes);
}

async function bytes(req: IncomingMessage, max: number): Promise<Buffer> {
  const chunks: Buffer[] = [];
  let size = 0;
  for await (const c of req as AsyncIterable<Buffer>) {
    size += c.length;
    if (size > max) throw new Error('request too large');
    chunks.push(c);
  }
  return Buffer.concat(chunks);
}

export async function body(req: IncomingMessage, max = 30_000_000): Promise<Record<string, unknown>> {
  const text = (await bytes(req, max)).toString('utf8');
  if (!text) return {};
  const value: unknown = JSON.parse(text);
  return value && typeof value === 'object' ? (value as Record<string, unknown>) : {};
}
