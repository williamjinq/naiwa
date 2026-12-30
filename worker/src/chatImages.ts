import type { WorkerEnv } from './types';

/**
 * Photos in chat. The app sends each one as a data URL (`data:image/jpeg;base64,...`); the bytes go to R2
 * under chat-images/<userId>/<messageId>-<n>.jpg (the real content type in the object's metadata), and the
 * user message keeps app-relative URLs (/api/chat/images/<messageId>-<n>.jpg) that only its owner can load.
 */

export const MAX_CHAT_IMAGES = 9;
/** Per image, decoded. */
export const MAX_CHAT_IMAGE_BYTES = 2.5 * 1024 * 1024;
const URL_PREFIX = '/api/chat/images/';
/** <messageId>-<n>.jpg: what GET /api/chat/images/:name accepts. */
export const CHAT_IMAGE_NAME = /^msg_[A-Za-z0-9]{1,40}-\d{1,2}\.jpg$/;

export interface ChatImage {
  mime: string;
  bytes: Uint8Array;
}

/**
 * Checks the request's `images` field. Absent or empty: no images. Anything else that isn't 1–9
 * `data:image/*;base64,` strings of at most MAX_CHAT_IMAGE_BYTES each is an error (the route answers 400).
 */
export function parseChatImages(raw: unknown): { images: ChatImage[] } | { error: string } {
  if (raw === undefined || raw === null) return { images: [] };
  if (!Array.isArray(raw)) return { error: 'images must be an array of data:image/* URLs' };
  if (raw.length > MAX_CHAT_IMAGES) return { error: `at most ${MAX_CHAT_IMAGES} images per message` };
  const images: ChatImage[] = [];
  for (const item of raw) {
    if (typeof item !== 'string') return { error: 'images must be an array of data:image/* URLs' };
    const m = /^data:(image\/[A-Za-z0-9.+-]+);base64,/.exec(item);
    if (!m) return { error: 'each image must be a data:image/*;base64 URL' };
    const b64 = item.slice(m[0].length).replace(/\s+/g, '');
    // Cheap size check before decoding.
    if (Math.floor((b64.length * 3) / 4) - (b64.endsWith('==') ? 2 : b64.endsWith('=') ? 1 : 0) > MAX_CHAT_IMAGE_BYTES) {
      return { error: `each image must be at most ${MAX_CHAT_IMAGE_BYTES / 1024 / 1024} MB` };
    }
    let bytes: Uint8Array;
    try {
      bytes = base64ToBytes(b64);
    } catch {
      return { error: 'an image is not valid base64' };
    }
    if (!bytes.length) return { error: 'an image is empty' };
    images.push({ mime: m[1].toLowerCase(), bytes });
  }
  return { images };
}

function r2Key(userId: string, name: string): string {
  return `chat-images/${userId}/${name}`;
}

/** Stores a message's images; returns their app-relative URLs, in order. */
export async function storeChatImages(env: WorkerEnv, userId: string, messageId: string, images: ChatImage[]): Promise<string[]> {
  if (!images.length) return [];
  if (!env.WORKSPACE) throw new Error('chat images need the WORKSPACE R2 bucket');
  const bucket = env.WORKSPACE;
  const names = images.map((_, i) => `${messageId}-${i + 1}.jpg`);
  await Promise.all(images.map((img, i) => bucket.put(r2Key(userId, names[i]), img.bytes, { httpMetadata: { contentType: img.mime } })));
  return names.map((n) => `${URL_PREFIX}${n}`);
}

/** Removes images stored for a message that ended up not being saved (a raced duplicate). */
export async function deleteChatImages(env: WorkerEnv, userId: string, urls: string[]): Promise<void> {
  const keys = urls.map(nameFromUrl).filter((n): n is string => !!n).map((n) => r2Key(userId, n));
  if (keys.length && env.WORKSPACE) await env.WORKSPACE.delete(keys).catch(() => {});
}

/** Clearing the chat: every image the user sent goes too. */
export async function deleteAllChatImages(env: WorkerEnv, userId: string): Promise<void> {
  const bucket = env.WORKSPACE;
  if (!bucket) return;
  let cursor: string | undefined;
  do {
    const page = await bucket.list({ prefix: `chat-images/${userId}/`, cursor });
    if (page.objects.length) await bucket.delete(page.objects.map((o) => o.key));
    cursor = page.truncated ? page.cursor : undefined;
  } while (cursor);
}

/** One of the user's own images, for GET /api/chat/images/:name. */
export async function getChatImage(env: WorkerEnv, userId: string, name: string): Promise<R2ObjectBody | null> {
  if (!CHAT_IMAGE_NAME.test(name) || !env.WORKSPACE) return null;
  return env.WORKSPACE.get(r2Key(userId, name));
}

/** The user's stored images as data URLs, for the model. Missing ones are skipped. */
export async function loadChatImages(env: WorkerEnv, userId: string, urls: string[]): Promise<string[]> {
  const loaded = await Promise.all(
    urls.map(async (url) => {
      const name = nameFromUrl(url);
      const obj = name ? await getChatImage(env, userId, name).catch(() => null) : null;
      if (!obj) {
        console.warn(`chat image missing: ${url}`);
        return null;
      }
      const bytes = new Uint8Array(await obj.arrayBuffer());
      return `data:${obj.httpMetadata?.contentType || 'image/jpeg'};base64,${bytesToBase64(bytes)}`;
    }),
  );
  return loaded.filter((u): u is string => !!u);
}

function nameFromUrl(url: string): string | null {
  const name = url.startsWith(URL_PREFIX) ? url.slice(URL_PREFIX.length) : '';
  return CHAT_IMAGE_NAME.test(name) ? name : null;
}

/** Decoded size of a data URL's payload, for logs and trace placeholders. */
export function dataUrlBytes(url: string): number {
  const comma = url.indexOf(',');
  const b64 = comma >= 0 ? url.slice(comma + 1) : url;
  return Math.max(0, Math.floor((b64.length * 3) / 4) - (b64.endsWith('==') ? 2 : b64.endsWith('=') ? 1 : 0));
}

/** What a trace shows instead of an image's base64: 「[image 312 KB]」. */
export function imagePlaceholder(bytes: number): string {
  return `[image ${Math.max(1, Math.round(bytes / 1024))} KB]`;
}

function base64ToBytes(b64: string): Uint8Array {
  const bin = atob(b64);
  const out = new Uint8Array(bin.length);
  for (let i = 0; i < bin.length; i++) out[i] = bin.charCodeAt(i);
  return out;
}

export function bytesToBase64(bytes: Uint8Array): string {
  let bin = '';
  for (let i = 0; i < bytes.length; i += 0x8000) bin += String.fromCharCode(...bytes.subarray(i, i + 0x8000));
  return btoa(bin);
}
