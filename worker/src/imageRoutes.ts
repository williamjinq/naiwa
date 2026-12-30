import { Hono } from 'hono';
import { tr, type Lang } from './i18n';
import { getImage, MAX_IMAGE_UPLOAD, saveImageBytes } from './images';
import { describeGarment } from './spaces/photos';
import type { UserProfile, WorkerEnv } from './types';

/** Pictures for spaces and cards. An id that isn't this user's is a 404, like one that never existed. */
export const imageRoutes = new Hono<{ Bindings: WorkerEnv; Variables: { user: UserProfile; lang: Lang } }>();

/** The file itself as the body. ?scope=space for one a space will use. */
imageRoutes.post('/images', async (c) => {
  const say = (zh: string, en: string) => c.json({ error: tr(c.get('lang'), zh, en) }, 400);
  if (Number(c.req.header('Content-Length') ?? 0) > MAX_IMAGE_UPLOAD) return say('这张图太大了。', 'That picture is too big.');
  const bytes = new Uint8Array(await c.req.arrayBuffer());
  try {
    return c.json({ image: await saveImageBytes(c.env, c.get('user').id, bytes, c.req.header('Content-Type') ?? '', { scope: c.req.query('scope') === 'space' ? 'space' : '' }) }, 201);
  } catch (err) {
    console.warn('image refused', err instanceof Error ? err.message : err);
    return say('这张图读不了，换一张试试。', "That picture can't be read. Try another one.");
  }
});

imageRoutes.get('/images/:id', async (c) => {
  const img = await getImage(c.env, c.get('user').id, c.req.param('id'));
  if (!img) return c.json({ error: 'image not found' }, 404);
  return new Response(img.bytes, {
    headers: {
      'Content-Type': img.mime,
      'Content-Length': String(img.bytes.byteLength),
      'Cache-Control': 'private, max-age=31536000, immutable',
      'X-Content-Type-Options': 'nosniff',
      'Content-Security-Policy': "default-src 'none'",
      // { title, author, licence, licenceUrl, page }, URI-encoded: names are in every script.
      ...(img.credit ? { 'X-Naiwa-Credit': encodeURIComponent(JSON.stringify(img.credit)) } : {}),
    },
  });
});

/** Names a garment the user added to a wardrobe: { name, category, color }, empty where the model can't tell. */
imageRoutes.post('/images/:id/describe', async (c) => {
  const b = (await c.req.json().catch(() => ({}))) as { categories?: unknown };
  const categories = (Array.isArray(b.categories) ? b.categories : []).filter((x): x is string => typeof x === 'string' && !!x.trim()).map((x) => x.trim().slice(0, 40)).slice(0, 20);
  const said = await describeGarment(c.env, c.get('user').id, c.req.param('id'), categories, c.get('lang'));
  return said ? c.json(said) : c.json({ error: 'image not found' }, 404);
});
