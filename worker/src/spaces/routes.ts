import { tr, type Lang } from '../i18n';
import { sweepImages } from '../images';
import { Hono } from 'hono';
import { routerStub, startTask } from '../agent/tasks';
import type { UserProfile, WorkerEnv } from '../types';
import { checklistData, checklistHtml, checklistSummary } from './checklist';
import { parseOps } from './ops';
import { renderSpacePage } from './runtime';
import { SpaceStore, type Space } from './store';
import { buildBrief, spaceTaskTitle } from './tools';

/** The app's side of 空间: the tiles, one space's page, edits from the page, and asking for a new one. */
export const spaceRoutes = new Hono<{ Bindings: WorkerEnv; Variables: { user: UserProfile; lang: Lang } }>();

const announce = (env: WorkerEnv, userId: string, space: Space) => routerStub(env, userId).broadcast({ type: 'space', space }).catch(() => {});
const json = (c: { req: { json(): Promise<unknown> } }) => c.req.json().catch(() => ({})) as Promise<Record<string, unknown>>;
const str = (v: unknown) => (typeof v === 'string' ? v.trim() : '');

spaceRoutes.get('/spaces', async (c) => c.json({ spaces: await new SpaceStore(c.env.DB).list(c.get('user').id) }));

spaceRoutes.post('/spaces', async (c) => {
  const user = c.get('user');
  const lang = c.get('lang');
  const b = await json(c);
  if (!str(b.title)) return c.json({ error: tr(lang, '给空间起个名字。', 'Give the space a name.') }, 400);
  // The same request sent twice (a lost answer) makes one space.
  const clientId = str(b.clientId).replace(/[^\w-]/g, '').slice(0, 60);
  const store = new SpaceStore(c.env.DB);
  const data = checklistData(b.data);
  const html = checklistHtml(lang);
  const space = await store.create(
    user.id,
    { title: str(b.title), symbol: b.symbol ?? 'checklist', color: b.color, html, data, summary: checklistSummary(data.items, lang) },
    clientId ? `space_${clientId}` : undefined,
  );
  await announce(c.env, user.id, space);
  return c.json({ space, page: await renderSpacePage({ ...space, html }, lang) }, 201);
});

spaceRoutes.post('/spaces/build', async (c) => {
  const user = c.get('user');
  const b = await json(c);
  const prompt = str(b.prompt).slice(0, 8000);
  if (!prompt) return c.json({ error: tr(c.get('lang'), '说说想要个什么空间。', 'Say what kind of space you want.') }, 400);
  const space = str(b.spaceId) ? await new SpaceStore(c.env.DB).get(user.id, str(b.spaceId)) : null;
  if (str(b.spaceId) && !space) return c.json({ error: tr(c.get('lang'), '这个空间已经不在了。', 'That space is gone.') }, 404);
  const title = spaceTaskTitle(c.get('lang'), space, prompt.split('\n')[0]);
  const task = await startTask(c.env, user.id, { title, brief: buildBrief(prompt, space, c.get('lang')) });
  await routerStub(c.env, user.id).broadcast({ type: 'task', task }).catch(() => {});
  return c.json({ task }, 201);
});

spaceRoutes.get('/spaces/:id', async (c) => {
  const found = await new SpaceStore(c.env.DB).get(c.get('user').id, c.req.param('id'));
  if (!found) return c.json({ error: tr(c.get('lang'), '这个空间已经不在了。', 'That space is gone.') }, 404);
  const { html, ...space } = found;
  return c.json({ space, page: await renderSpacePage(found, c.get('lang')) });
});

spaceRoutes.patch('/spaces/:id', async (c) => {
  const user = c.get('user');
  const b = await json(c);
  let ops;
  try {
    ops = b.ops === undefined ? undefined : parseOps(b.ops);
  } catch (err) {
    return c.json({ error: err instanceof Error ? err.message : String(err) }, 400);
  }
  const res = await new SpaceStore(c.env.DB).update(user.id, c.req.param('id'), {
    ...(str(b.title) ? { title: str(b.title) } : {}),
    symbol: b.symbol,
    color: b.color,
    ...(typeof b.summary === 'string' ? { summary: b.summary } : {}),
    ops,
  });
  if (!res) return c.json({ error: tr(c.get('lang'), '这个空间已经不在了。', 'That space is gone.') }, 404);
  await announce(c.env, user.id, res.space);
  return c.json({ space: res.space });
});

spaceRoutes.delete('/spaces/:id', async (c) => {
  const user = c.get('user');
  const id = c.req.param('id');
  await new SpaceStore(c.env.DB).remove(user.id, id);
  c.executionCtx.waitUntil(sweepImages(c.env).catch((err) => console.warn('image sweep failed', err)));
  await routerStub(c.env, user.id).broadcast({ type: 'space_deleted', id }).catch(() => {});
  return c.json({ ok: true });
});
