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
  // Only an app that also reports used buttons says seen: for an older one, a card left open proves nothing.
  if (c.req.query('seen')) await notices.markSeen(userId);
  const [open, handled, scan, quiet] = await Promise.all([notices.listOpen(userId), notices.listHandled(userId, { limit: 30 }), scanState(c.get('store'), userId), notices.quietTopics(userId)]);
  return c.json({ notices: open.map(publicNotice), handled: handled.map(publicNotice), scan, quiet });
});

noticeRoutes.post('/notices/scan', async (c) => c.json({ scan: await startPatrol(c.get('store'), c.env, c.get('user').id, { manual: true }) }, 202));

noticeRoutes.put('/notices/settings', async (c) => {
  const { every } = (await c.req.json().catch(() => ({}))) as { every?: ScanState['every'] };
  if (!every || !['off', 'daily', '4h'].includes(every)) return c.json({ error: 'every must be off, daily or 4h' }, 400);
  return c.json({ scan: await setScanEvery(c.get('store'), c.get('user').id, every) });
});

/** Brings a topic back that was quieted or muted. */
noticeRoutes.post('/notices/topics', async (c) => {
  const userId = c.get('user').id;
  const { topic } = (await c.req.json().catch(() => ({}))) as { topic?: string };
  if (!topic || typeof topic !== 'string') return c.json({ error: 'topic is required' }, 400);
  const notices = new NoticeStore(c.env.DB);
  await notices.welcomeTopic(userId, topic);
  return c.json({ quiet: await notices.quietTopics(userId) });
});

noticeRoutes.post('/notices/:id/used', async (c) => {
  await new NoticeStore(c.env.DB).markUsed(c.get('user').id, c.req.param('id'));
  return c.json({ ok: true });
});

noticeRoutes.post('/notices/:id', async (c) => {
  const userId = c.get('user').id;
  const { outcome } = (await c.req.json().catch(() => ({}))) as { outcome?: NoticeStatus };
  if (!outcome || !NOTICE_STATUSES.includes(outcome)) return c.json({ error: 'outcome must be done, dismissed, muted or open' }, 400);
  const notice = await new NoticeStore(c.env.DB).setStatus(userId, c.req.param('id'), outcome, true);
  if (!notice) return c.json({ error: 'Notice not found' }, 404);
  await broadcastNotice(c.env, userId, notice);
  return c.json({ notice: publicNotice(notice) });
});
