import { Hono } from 'hono';
import type { D1AgentStore } from '../d1Store';
import type { UserProfile, WorkerEnv } from '../types';
import { messageTask, routerStub } from '../agent/tasks';
import { TaskStore } from '../agent/taskStore';
import {
  computerForView,
  deleteWorkspaceFile,
  forgetVaultSite,
  getSession,
  listWorkspace,
  normalizeWorkspacePath,
  setTakeover,
  syncVault,
  vaultSites,
  workspaceObject,
} from './sessions';

type Env = {
  Bindings: WorkerEnv;
  Variables: { store: D1AgentStore; user: UserProfile; sessionToken: string };
};

/** The app's side of the cloud computer: live screen, takeover input and handback, workspace, saved logins. */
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
 *  base64 JSON in X-Naiwa-Frame. 304 when the picture hasn't changed since If-None-Match. A computer without
 *  the browser bridge (older template) sends its whole screen as a PNG instead. 410 once the computer is gone. */
computerRoutes.get('/tasks/:id/computer/screen', async (c) => {
  const view = await computerForView(c.env, c.get('user').id, c.req.param('id')).catch(() => null);
  if (!view) return c.json({ error: 'No computer running for this task' }, 410);
  const etag = c.req.header('If-None-Match');
  const live = await view.computer.live('/frame', { headers: etag ? { 'If-None-Match': etag } : {} }).catch(() => null);
  if (live && (live.ok || live.status === 304)) {
    const headers = new Headers({ 'Cache-Control': 'no-store' });
    for (const h of ['Content-Type', 'ETag', 'X-Naiwa-Frame']) {
      const v = live.headers.get(h);
      if (v) headers.set(h, v);
    }
    return new Response(live.status === 304 ? null : live.body, { status: live.status, headers });
  }
  await live?.body?.cancel();
  const res = await view.computer.fetch('/v1/browser/screenshot', { headers: { Accept: 'image/png' } });
  if (!res.ok || !res.body) return c.json({ error: `screenshot failed (${res.status})` }, 502);
  return new Response(res.body, { headers: { 'Content-Type': res.headers.get('content-type') || 'image/png', 'Cache-Control': 'no-store' } });
});

type InputBody = { type?: string; x?: number; y?: number; dx?: number; dy?: number; velocity?: number; text?: string; key?: string; index?: number; width?: number; height?: number };

/** The user's hands on the screen while they have the computer. On the bridge, coordinates are page (CSS)
 *  pixels: tap, swipe (dx/dy finger travel + release velocity), text, key, back, forward, reload, choose (an
 *  option of the <select> a tap returned). `viewport` (the app's screen size) is allowed while just watching. */
computerRoutes.post('/tasks/:id/computer/input', async (c) => {
  const view = await computerForView(c.env, c.get('user').id, c.req.param('id')).catch(() => null);
  if (!view) return c.json({ error: 'No computer running for this task' }, 410);
  const body = (await c.req.json().catch(() => ({}))) as InputBody;
  if (body.type !== 'viewport' && view.session.status !== 'takeover') return c.json({ error: 'Naiwa is using the computer right now' }, 409);
  if (typeof body.text === 'string') body.text = body.text.slice(0, 2000);
  const live = await view.computer
    .live('/input', { method: 'POST', body: JSON.stringify(body), headers: { 'Content-Type': 'application/json' }, signal: AbortSignal.timeout(20_000) })
    .catch(() => null);
  if (live && live.status !== 502 && live.status !== 401 && live.status !== 404) {
    const json = (await live.json().catch(() => ({ ok: false, error: `input failed (${live.status})` }))) as Record<string, unknown>;
    return c.json(json, live.ok ? 200 : 502);
  }
  await live?.body?.cancel();
  return legacyInput(c, view.computer, body);
});

/** Screen-pixel input on a computer without the bridge (the AIO API's xdotool actions). */
async function legacyInput(c: { json: (body: unknown, status?: 200 | 400) => Response }, computer: { input: (a: Record<string, unknown>) => Promise<void> }, body: InputBody) {
  const n = (v: unknown) => Math.round(Number(v) || 0);
  let action: Record<string, unknown>;
  switch (body.type) {
    case 'tap':
      action = { action_type: 'CLICK', x: n(body.x), y: n(body.y) };
      break;
    case 'text':
      if (!body.text) return c.json({ error: 'text is required' }, 400);
      action = { action_type: 'TYPING', text: String(body.text) };
      break;
    case 'key':
      action = { action_type: 'PRESS', key: String(body.key || 'Enter') };
      break;
    case 'scroll':
    case 'swipe':
      action = { action_type: 'SCROLL', dx: 0, dy: body.type === 'swipe' ? -n(body.dy) : n(body.dy) };
      break;
    case 'viewport':
      return c.json({ ok: true });
    default:
      return c.json({ error: 'unsupported input on this computer' }, 400);
  }
  if (body.x != null && body.y != null) await computer.input({ action_type: 'MOVE_TO', x: n(body.x), y: n(body.y) }).catch(() => {});
  await computer.input(action);
  return c.json({ ok: true });
}

/** The user is done (logged in, solved the check): save their login for every task, then wake the worker. */
computerRoutes.post('/tasks/:id/computer/handback', async (c) => {
  const user = c.get('user');
  const taskId = c.req.param('id');
  const session = await getSession(c.env, taskId);
  if (!session || session.userId !== user.id || session.status === 'closed') return c.json({ error: 'No computer running for this task' }, 410);
  const saved = await syncVault(c.env, user.id, taskId).catch((err) => {
    console.warn('vault sync on handback failed', taskId, err instanceof Error ? err.message : err);
    return 0;
  });
  await setTakeover(c.env, taskId, null);
  const sent = await messageTask(
    c.env,
    user.id,
    taskId,
    '[接手结束] 用户在电脑上处理完了，把电脑交还给你。先 browser_snapshot 看看现在的页面，再继续。',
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

computerRoutes.get('/computer/logins', async (c) => c.json({ logins: await vaultSites(c.env, c.get('user').id) }));

computerRoutes.delete('/computer/logins/:site', async (c) => {
  await forgetVaultSite(c.env, c.get('user').id, c.req.param('site'));
  return c.json({ ok: true });
});
