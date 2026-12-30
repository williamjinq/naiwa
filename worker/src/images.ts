import { shortId } from './auth';
import { Computer } from './computer/mac';
import { stripImage, type CleanImage } from './imageBytes';
import { isPrivateHost } from './tools';
import type { WorkerEnv } from './types';

/**
 * Pictures the user or the agent keeps: photos the user picked, and ones from the web with their credit. Private per
 * user: every read names the user, and an id that belongs to someone else is simply not there. On a Mac the host
 * fetches and redraws them (mac/src/images.ts); elsewhere they are checked and stripped of metadata here.
 */
export interface ImageCredit {
  title?: string;
  author?: string;
  licence?: string;
  licenceUrl?: string;
  /** The page to read about it, not the file. */
  page?: string;
}

export interface SavedImage {
  id: string;
  width: number;
  height: number;
  mime: string;
}

export interface SaveImageOptions {
  /** Longest side in pixels. Default 1600. */
  edge?: number;
  /** 'space': deleted once no space uses it. Anything else stays until deleteImages. */
  scope?: string;
  credit?: ImageCredit;
}

export const MAX_IMAGE_UPLOAD = 15 * 1024 * 1024;
/** Without a Mac to shrink it, a picture has to be reasonable already. */
const MAX_AS_IS = 4 * 1024 * 1024;
const UNUSED_DAYS = 3;
export const IMAGE_ID = /^img_[a-z0-9]{10}$/;
/** Every image id mentioned in a text (a space's page or data). */
export const imageIdsIn = (text: string): string[] => [...new Set(text.match(/\bimg_[a-z0-9]{10}\b/g) ?? [])];

const key = (userId: string, id: string) => `images/${userId}/${id}`;

/** Fetches a picture and keeps it. The same address again returns the one already here. Throws a readable reason. */
export async function saveImageFromUrl(env: WorkerEnv, userId: string, url: string, opts: SaveImageOptions = {}): Promise<SavedImage> {
  const href = new URL(url).href;
  const have = await env.DB.prepare('SELECT id, width, height, mime FROM images WHERE user_id = ? AND source_url = ? AND scope = ?').bind(userId, href, opts.scope ?? '').first<SavedImage>();
  if (have) {
    await env.DB.prepare('UPDATE images SET unused_at = NULL WHERE id = ?').bind(have.id).run();
    return have;
  }
  const got = env.MAC_BRIDGE_URL
    ? await onMac(env, '/image/fetch', { body: JSON.stringify({ url: href, edge: opts.edge ?? 1600 }) })
    : await asIs(await download(href));
  return store(env, userId, got, opts, href);
}

/** Keeps a picture the user picked. */
export async function saveImageBytes(env: WorkerEnv, userId: string, bytes: Uint8Array, mime: string, opts: SaveImageOptions = {}): Promise<SavedImage> {
  if (!bytes.length || bytes.length > MAX_IMAGE_UPLOAD) throw new Error('That picture is empty or too big.');
  if (/svg|xml|html/i.test(mime)) throw new Error('That kind of picture is not supported.');
  const got = env.MAC_BRIDGE_URL ? await onMac(env, `/image/clean?edge=${opts.edge ?? 1600}`, { body: bytes }) : await asIs(bytes);
  return store(env, userId, got, opts);
}

export async function getImage(env: WorkerEnv, userId: string, id: string): Promise<(SavedImage & { bytes: ArrayBuffer; credit: ImageCredit | null }) | null> {
  if (!IMAGE_ID.test(id) || !env.WORKSPACE) return null;
  const row = await env.DB.prepare('SELECT id, width, height, mime, credit FROM images WHERE user_id = ? AND id = ?').bind(userId, id).first<SavedImage & { credit: string | null }>();
  const obj = row && (await env.WORKSPACE.get(key(userId, id)));
  return obj ? { ...row, bytes: await obj.arrayBuffer(), credit: row.credit ? (JSON.parse(row.credit) as ImageCredit) : null } : null;
}

/** Of these ids, the ones that are really this user's. */
export async function ownImages(env: WorkerEnv, userId: string, ids: string[]): Promise<SavedImage[]> {
  const out: SavedImage[] = [];
  for (let i = 0; i < ids.length; i += 80) {
    const some = ids.slice(i, i + 80);
    const res = await env.DB.prepare(`SELECT id, width, height, mime FROM images WHERE user_id = ? AND id IN (${some.map(() => '?').join(',')})`).bind(userId, ...some).all<SavedImage>();
    out.push(...(res.results ?? []));
  }
  return out;
}

export async function deleteImages(env: WorkerEnv, userId: string, ids: string[]): Promise<void> {
  for (const id of ids.filter((x) => IMAGE_ID.test(x))) {
    await env.DB.prepare('DELETE FROM images WHERE user_id = ? AND id = ?').bind(userId, id).run();
    await env.WORKSPACE?.delete(key(userId, id));
  }
}

/** Pictures made for spaces that no space has used for three days (long enough for a phone that was offline) go. */
export async function sweepImages(env: WorkerEnv, now = Date.now()): Promise<number> {
  const used = 'EXISTS (SELECT 1 FROM spaces s WHERE s.user_id = images.user_id AND (instr(s.data, images.id) OR instr(s.html, images.id)))';
  await env.DB.batch([
    env.DB.prepare(`UPDATE images SET unused_at = NULL WHERE scope = 'space' AND unused_at IS NOT NULL AND ${used}`),
    env.DB.prepare(`UPDATE images SET unused_at = ? WHERE scope = 'space' AND unused_at IS NULL AND NOT ${used}`).bind(new Date(now).toISOString()),
  ]);
  const old = await env.DB.prepare("SELECT id, user_id FROM images WHERE scope = 'space' AND unused_at < ? LIMIT 200").bind(new Date(now - UNUSED_DAYS * 86_400_000).toISOString()).all<{ id: string; user_id: string }>();
  for (const x of old.results ?? []) await deleteImages(env, x.user_id, [x.id]);
  return old.results?.length ?? 0;
}

// ---------------------------------------------------------------------------------------------------------------

async function store(env: WorkerEnv, userId: string, img: CleanImage, opts: SaveImageOptions, sourceUrl?: string): Promise<SavedImage> {
  if (!env.WORKSPACE) throw new Error('Pictures need the WORKSPACE bucket.');
  const id = shortId('img');
  await env.WORKSPACE.put(key(userId, id), img.bytes, { httpMetadata: { contentType: img.mime } });
  const text = (v: unknown, max: number) => (typeof v === 'string' && v.trim() ? v.replace(/\s+/g, ' ').trim().slice(0, max) : undefined);
  const web = (v: unknown) => (typeof v === 'string' && /^https?:\/\//.test(v) ? v.slice(0, 1000) : undefined);
  const c = opts.credit;
  const credit = c && { title: text(c.title, 200), author: text(c.author, 200), licence: text(c.licence, 60), licenceUrl: web(c.licenceUrl), page: web(c.page) };
  try {
    await env.DB
      .prepare('INSERT INTO images (id, user_id, mime, width, height, bytes, scope, source_url, credit, created_at) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)')
      .bind(id, userId, img.mime, img.width, img.height, img.bytes.length, opts.scope ?? '', sourceUrl ?? null, credit ? JSON.stringify(credit) : null, new Date().toISOString())
      .run();
  } catch (err) {
    await env.WORKSPACE.delete(key(userId, id)).catch(() => {});
    throw err;
  }
  return { id, width: img.width, height: img.height, mime: img.mime };
}

async function onMac(env: WorkerEnv, path: string, init: RequestInit): Promise<CleanImage> {
  const res = await new Computer(env, 'images').fetch(path, { ...init, method: 'POST', signal: AbortSignal.timeout(50_000) });
  if (!res.ok) throw new Error(((await res.json().catch(() => ({}))) as { error?: string }).error || 'That picture could not be read.');
  const about = JSON.parse(res.headers.get('X-Naiwa-Image') ?? '{}') as Omit<CleanImage, 'bytes'>;
  return { ...about, bytes: new Uint8Array(await res.arrayBuffer()) };
}

/** On Cloudflare: its network can't reach anyone's home, so the name is enough to check. */
async function download(href: string): Promise<Uint8Array> {
  let url = new URL(href);
  const signal = AbortSignal.timeout(20_000);
  for (let hop = 0; hop < 5; hop++) {
    if (url.protocol !== 'https:' || isPrivateHost(url.hostname)) throw new Error('Only public https addresses can be fetched.');
    const res = await fetch(url, { redirect: 'manual', signal, headers: { 'User-Agent': 'NaiwaAgent/1.0', Accept: 'image/jpeg,image/png,image/webp' } });
    const location = res.status >= 300 && res.status < 400 ? res.headers.get('location') : null;
    if (location) {
      await res.body?.cancel();
      url = new URL(location, url);
      continue;
    }
    if (!res.ok || !res.body) throw new Error(`The picture's site answered ${res.status}.`);
    const chunks: Uint8Array[] = [];
    let size = 0;
    for await (const c of res.body as unknown as AsyncIterable<Uint8Array>) {
      size += c.length;
      if (size > MAX_AS_IS) throw new Error('That picture is too big.');
      chunks.push(c);
    }
    const out = new Uint8Array(size);
    chunks.reduce((at, c) => (out.set(c, at), at + c.length), 0);
    return out;
  }
  throw new Error('Too many redirects.');
}

async function asIs(bytes: Uint8Array): Promise<CleanImage> {
  if (bytes.length > MAX_AS_IS) throw new Error('That picture is too big.');
  const clean = stripImage(bytes);
  if (!clean) throw new Error('That file is not a JPEG, PNG or WebP picture.');
  return clean;
}
