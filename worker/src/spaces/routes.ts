import { Hono } from 'hono';
import { routerStub, startTask } from '../agent/tasks';
import type { UserProfile, WorkerEnv } from '../types';
import { CHECKLIST_HTML, checklistData } from './checklist';
import { parseOps } from './ops';
import { renderSpacePage } from './runtime';
import { SpaceStore, type Space } from './store';
import { buildBrief } from './tools';

/** The app's side of 空间: the tiles, one space's page, edits from the page, and asking for a new one. */
export const spaceRoutes = new Hono<{ Bindings: WorkerEnv; Variables: { user: UserProfile } }>();

const announce = (env: WorkerEnv, userId: string, space: Space) => routerStub(env, userId).broadcast({ type: 'space', space }).catch(() => {});
const json = (c: { req: { json(): Promise<unknown> } }) => c.req.json().catch(() => ({})) as Promise<Record<string, unknown>>;
const str = (v: unknown) => (typeof v === 'string' ? v.trim() : '');

spaceRoutes.get('/spaces', async (c) => c.json({ spaces: await new SpaceStore(c.env.DB).list(c.get('user').id) }));

spaceRoutes.post('/spaces', async (c) => {
  const user = c.get('user');
  const b = await json(c);
  if (!str(b.title)) return c.json({ error: '给空间起个名字。' }, 400);
  // The same request sent twice (a lost answer) makes one space.
  const clientId = str(b.clientId).replace(/[^\w-]/g, '').slice(0, 60);
  const store = new SpaceStore(c.env.DB);
  const data = checklistData(b.data);
  const done = data.items.filter((x) => (x as { done: boolean }).done).length;
  const space = await store.create(
    user.id,
    { title: str(b.title), symbol: b.symbol ?? 'checklist', color: b.color, html: CHECKLIST_HTML, data, summary: data.items.length ? `${done}/${data.items.length} 已完成` : '空清单' },
    clientId ? `space_${clientId}` : undefined,
  );
  await announce(c.env, user.id, space);
  return c.json({ space, page: await renderSpacePage({ ...space, html: CHECKLIST_HTML }) }, 201);
});

spaceRoutes.post('/spaces/build', async (c) => {
  const user = c.get('user');
  const b = await json(c);
  const prompt = str(b.prompt).slice(0, 8000);
  if (!prompt) return c.json({ error: '说说想要个什么空间。' }, 400);
  const space = str(b.spaceId) ? await new SpaceStore(c.env.DB).get(user.id, str(b.spaceId)) : null;
  if (str(b.spaceId) && !space) return c.json({ error: '这个空间已经不在了。' }, 404);
  const title = space ? `改空间：${space.title}` : `做空间：${prompt.split('\n')[0].slice(0, 16)}`;
  const task = await startTask(c.env, user.id, { title, brief: buildBrief(prompt, space) });
  await routerStub(c.env, user.id).broadcast({ type: 'task', task }).catch(() => {});
  return c.json({ task }, 201);
});

spaceRoutes.get('/spaces/:id', async (c) => {
  const found = await new SpaceStore(c.env.DB).get(c.get('user').id, c.req.param('id'));
  if (!found) return c.json({ error: '这个空间已经不在了。' }, 404);
  const { html, ...space } = found;
  return c.json({ space, page: await renderSpacePage(found) });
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
  if (!res) return c.json({ error: '这个空间已经不在了。' }, 404);
  await announce(c.env, user.id, res.space);
  return c.json({ space: res.space });
});

spaceRoutes.delete('/spaces/:id', async (c) => {
  const user = c.get('user');
  const id = c.req.param('id');
  await new SpaceStore(c.env.DB).remove(user.id, id);
  await routerStub(c.env, user.id).broadcast({ type: 'space_deleted', id }).catch(() => {});
  return c.json({ ok: true });
});
