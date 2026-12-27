import { tr, type Lang } from '../i18n';
import { Hono } from 'hono';
import type { D1AgentStore } from '../d1Store';
import type { UserProfile, WorkerEnv } from '../types';
import { messageTask, routerStub } from '../agent/tasks';
import { TaskStore } from '../agent/taskStore';
import {
  computerForView,
  deleteWorkspaceFile,
  forgetLogin,
  getSession,
  listWorkspace,
  normalizeWorkspacePath,
  setTakeover,
  rememberLogin,
  savedLogins,
  workspaceObject,
} from './sessions';

type Env = {
  Bindings: WorkerEnv;
  Variables: { store: D1AgentStore; user: UserProfile; sessionToken: string; lang: Lang };
};

/** The app's side of the Mac: live browser, takeover input and handback, workspace, saved logins. */
export const computerRoutes = new Hono<Env>();

computerRoutes.get('/tasks/:id/computer', async (c) => {
  const user = c.get('user');
  const taskId = c.req.param('id');
  const [session, files] = await Promise.all([getSession(c.env, taskId), listWorkspace(c.env, user.id, { taskId })]);
  const mine = session && session.userId === user.id ? session : null;
  return c.json({
    computer: mine ? { status: mine.status, takeoverReason: mine.takeoverReason, startedAt: mine.createdAt } : null,
    files,
  });
});

/** One frame of the live view: the phone-shaped page as a JPEG, plus its state (url, title, what has focus)
 *  base64 JSON in X-Naiwa-Frame. 304 when the picture hasn't changed since If-None-Match. 410 once the task
 *  is done with the Mac. */
computerRoutes.get('/tasks/:id/computer/screen', async (c) => {
  const view = await computerForView(c.env, c.get('user').id, c.req.param('id')).catch(() => null);
  if (!view) return c.json({ error: 'No computer running for this task' }, 410);
  const etag = c.req.header('If-None-Match');
  const live = await view.computer.fetch('/frame', { headers: etag ? { 'If-None-Match': etag } : {}, signal: AbortSignal.timeout(20_000) }).catch(() => null);
  if (!live || !(live.ok || live.status === 304)) {
    await live?.body?.cancel();
    return c.json({ error: tr(c.get('lang'), '暂时看不到 Mac 的浏览器', "Can't see the Mac's browser right now.") }, 502);
  }
  const headers = new Headers({ 'Cache-Control': 'no-store' });
  for (const h of ['Content-Type', 'ETag', 'X-Naiwa-Frame']) {
    const v = live.headers.get(h);
    if (v) headers.set(h, v);
  }
  return new Response(live.status === 304 ? null : live.body, { status: live.status, headers });
});

type InputBody = { type?: string; x?: number; y?: number; dx?: number; dy?: number; velocity?: number; text?: string; key?: string; index?: number; width?: number; height?: number };

/** The user's hands on the browser while they have it. Coordinates are page (CSS)
 *  pixels: tap, swipe (dx/dy finger travel + release velocity), text, key, back, forward, reload, choose (an
 *  option of the <select> a tap returned). `viewport` (the app's screen size) is allowed while just watching. */
computerRoutes.post('/tasks/:id/computer/input', async (c) => {
  const view = await computerForView(c.env, c.get('user').id, c.req.param('id')).catch(() => null);
  if (!view) return c.json({ error: 'No computer running for this task' }, 410);
  const body = (await c.req.json().catch(() => ({}))) as InputBody;
  if (body.type !== 'viewport' && view.session.status !== 'takeover') return c.json({ error: tr(c.get('lang'), '奶蛙正在用浏览器', 'Naiwa is using the browser.') }, 409);
  if (typeof body.text === 'string') body.text = body.text.slice(0, 2000);
  const live = await view.computer
    .fetch('/input', { method: 'POST', body: JSON.stringify(body), headers: { 'Content-Type': 'application/json' }, signal: AbortSignal.timeout(20_000) })
    .catch(() => null);
  if (!live) return c.json({ ok: false, error: tr(c.get('lang'), '没连上 Mac 的浏览器', "Couldn't reach the Mac's browser.") }, 502);
  const json = (await live.json().catch(() => ({ ok: false, error: `input failed (${live.status})` }))) as Record<string, unknown>;
  return c.json(json, live.ok ? 200 : 502);
});

/** The user is done (logged in, solved the check): remember the site, then wake the worker. */
computerRoutes.post('/tasks/:id/computer/handback', async (c) => {
  const user = c.get('user');
  const taskId = c.req.param('id');
  const session = await getSession(c.env, taskId);
  if (!session || session.userId !== user.id || session.status === 'closed') return c.json({ error: 'No computer running for this task' }, 410);
  const saved = await rememberLogin(c.env, taskId).catch((err) => {
    console.warn('remembering the login failed', taskId, err instanceof Error ? err.message : err);
    return 0;
  });
  await setTakeover(c.env, taskId, null);
  const sent = await messageTask(
    c.env,
    user.id,
    taskId,
    tr(
      c.get('lang'),
      '[接手结束] 用户在浏览器里处理完了，交还给你。先 browser_snapshot 看看现在的页面，再继续。',
      '[Browser handed back] The user is done in the browser. Take a browser_snapshot to see where the page is now, then carry on.',
    ),
  );
  const task = await new TaskStore(c.env.DB).get(user.id, taskId);
  if (task) await routerStub(c.env, user.id).broadcast({ type: 'task', task });
  if (sent) await routerStub(c.env, user.id).broadcast({ type: 'task_step', taskId, step: sent.step });
  return c.json({ ok: true, savedLogins: saved, task });
});

// Workspace ----------------------------------------------------------------------------------------------

computerRoutes.get('/workspace', async (c) => c.json({ files: await listWorkspace(c.env, c.get('user').id, { limit: 200 }) }));

computerRoutes.get('/workspace/file', async (c) => {
  const path = normalizeWorkspacePath(c.req.query('path') || '');
  if (!path) return c.json({ error: 'path is required' }, 400);
  const obj = await workspaceObject(c.env, c.get('user').id, path);
  if (!obj) return c.json({ error: 'Not found' }, 404);
  const name = path.split('/').pop() || 'file';
  return new Response(obj.body, {
    headers: {
      'Content-Type': obj.httpMetadata?.contentType || 'application/octet-stream',
      'Content-Length': String(obj.size),
      'Content-Disposition': `attachment; filename*=UTF-8''${encodeURIComponent(name)}`,
    },
  });
});

computerRoutes.delete('/workspace/file', async (c) => {
  const path = normalizeWorkspacePath(c.req.query('path') || '');
  if (!path) return c.json({ error: 'path is required' }, 400);
  await deleteWorkspaceFile(c.env, c.get('user').id, path);
  return c.json({ ok: true });
});

// Saved logins (names only) ---------------------------------------------------------------------------

computerRoutes.get('/computer/logins', async (c) => c.json({ logins: await savedLogins(c.env).catch(() => []) }));

computerRoutes.delete('/computer/logins/:site', async (c) => {
  await forgetLogin(c.env, c.req.param('site'));
  return c.json({ ok: true });
});
