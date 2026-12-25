import { Hono } from 'hono';
import type { D1AgentStore } from '../d1Store';
import type { UserProfile, WorkerEnv } from '../types';
import { scanState, setScanEvery, startPatrol } from './scan';
import { NOTICE_STATUSES, NoticeStore, publicNotice, type NoticeStatus, type ScanState } from './store';
import { broadcastNotice } from './tools';

type Env = { Bindings: WorkerEnv; Variables: { store: D1AgentStore; user: UserProfile; sessionToken: string } };

/** 留意: the cards, what the user did with them, and the patrol that finds them. */
export const noticeRoutes = new Hono<Env>();

noticeRoutes.get('/notices', async (c) => {
  const userId = c.get('user').id;
  const notices = new NoticeStore(c.env.DB);
  const [open, handled, scan] = await Promise.all([notices.listOpen(userId), notices.listHandled(userId, { limit: 30 }), scanState(c.get('store'), userId)]);
  return c.json({ notices: open.map(publicNotice), handled: handled.map(publicNotice), scan });
});

noticeRoutes.post('/notices/scan', async (c) => c.json({ scan: await startPatrol(c.get('store'), c.env, c.get('user').id, { manual: true }) }, 202));

noticeRoutes.put('/notices/settings', async (c) => {
  const { every } = (await c.req.json().catch(() => ({}))) as { every?: ScanState['every'] };
  if (!every || !['off', 'daily', '4h'].includes(every)) return c.json({ error: 'every must be off, daily or 4h' }, 400);
  return c.json({ scan: await setScanEvery(c.get('store'), c.get('user').id, every) });
});

noticeRoutes.post('/notices/:id', async (c) => {
  const userId = c.get('user').id;
  const { outcome } = (await c.req.json().catch(() => ({}))) as { outcome?: NoticeStatus };
  if (!outcome || !NOTICE_STATUSES.includes(outcome)) return c.json({ error: 'outcome must be done, dismissed, muted or open' }, 400);
  const notice = await new NoticeStore(c.env.DB).setStatus(userId, c.req.param('id'), outcome);
  if (!notice) return c.json({ error: 'Notice not found' }, 404);
  await broadcastNotice(c.env, userId, notice);
  return c.json({ notice: publicNotice(notice) });
});
