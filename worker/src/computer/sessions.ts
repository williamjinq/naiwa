import type { WorkerEnv } from '../types';
import { Computer } from './mac';

/**
 * Who is using the Mac: one row per background task that touched it, from its first computer tool call until the
 * task ends. Tasks share the machine (one workspace folder, one signed-in Chrome profile) but each has its own
 * browser window. Files the user should get go to the workspace store (R2 binding, a local folder on the Mac).
 */

/** Tasks that may use the Mac at once, so an old one isn't swamped with Chrome windows. */
export const MAX_COMPUTERS_PER_USER = 4;
/** Workspace limits: per file and per user. */
export const MAX_WORKSPACE_FILE = 20 * 1024 * 1024;
const MAX_WORKSPACE_TOTAL = 500 * 1024 * 1024;
/** Text files the agent writes directly (create_file). */
const MAX_TEXT_FILE = 2 * 1024 * 1024;
/** A session unused this long is closed by the sweep (its task is presumably gone). */
const STALE_MS = 3 * 3600_000;

export type ComputerStatus = 'active' | 'takeover' | 'closed';

export interface ComputerSession {
  taskId: string;
  userId: string;
  status: ComputerStatus;
  takeoverReason: string | null;
  createdAt: string;
  lastUsedAt: string;
}

export class ComputerBusyError extends Error {}

export function computerEnabled(env: WorkerEnv): boolean {
  return Boolean(env.MAC_BRIDGE_URL && env.NAIWA_HOST_KEY);
}

export async function getSession(env: WorkerEnv, taskId: string): Promise<ComputerSession | null> {
  const row = await env.DB.prepare('SELECT * FROM computer_sessions WHERE task_id = ?').bind(taskId).first<Record<string, unknown>>();
  return row ? mapSession(row) : null;
}

/** The Mac, for this task. */
export async function computerFor(env: WorkerEnv, userId: string, taskId: string): Promise<{ computer: Computer; fresh: boolean }> {
  const now = new Date().toISOString();
  const computer = new Computer(env, taskId);
  const existing = await getSession(env, taskId);
  if (existing?.status === 'closed') throw new Error('This task has already finished with the Mac.');
  if (existing) {
    await env.DB.prepare('UPDATE computer_sessions SET last_used_at = ? WHERE task_id = ?').bind(now, taskId).run();
    return { computer, fresh: false };
  }
  // Counted and claimed in one statement, so tasks starting together can't go over the limit.
  const claimed = await env.DB.prepare(
    `INSERT OR IGNORE INTO computer_sessions (task_id, user_id, status, created_at, last_used_at)
     SELECT ?, ?, 'active', ?, ? WHERE (SELECT COUNT(*) FROM computer_sessions WHERE user_id = ? AND status != 'closed') < ${MAX_COMPUTERS_PER_USER}`,
  )
    .bind(taskId, userId, now, now, userId)
    .run();
  if (!(claimed.meta?.changes ?? 0) && !(await getSession(env, taskId))) {
    throw new ComputerBusyError(`${MAX_COMPUTERS_PER_USER} other tasks are using the Mac. Do the parts that don't need it first, then try again.`);
  }
  return { computer, fresh: true };
}

/** For the app's live view: null once the task is done with the Mac. */
export async function computerForView(env: WorkerEnv, userId: string, taskId: string): Promise<{ session: ComputerSession; computer: Computer } | null> {
  const s = await getSession(env, taskId);
  if (!s || s.userId !== userId || s.status === 'closed' || !computerEnabled(env)) return null;
  return { session: s, computer: new Computer(env, taskId) };
}

export async function setTakeover(env: WorkerEnv, taskId: string, reason: string | null): Promise<void> {
  await env.DB.prepare("UPDATE computer_sessions SET status = ?, takeover_reason = ? WHERE task_id = ? AND status != 'closed'")
    .bind(reason ? 'takeover' : 'active', reason, taskId)
    .run();
}

/** Ends a task's use of the Mac: its browser windows close; files and logins stay. Safe to call twice. */
export async function releaseComputer(env: WorkerEnv, _userId: string, taskId: string): Promise<void> {
  const closed = await env.DB.prepare("UPDATE computer_sessions SET status = 'closed', closed_at = ?, takeover_reason = NULL WHERE task_id = ? AND status != 'closed'")
    .bind(new Date().toISOString(), taskId)
    .run();
  if (!(closed.meta?.changes ?? 0) || !computerEnabled(env)) return;
  await new Computer(env, taskId).call('POST', '/release', {}, 15_000).catch((err) => console.warn('release failed', taskId, err instanceof Error ? err.message : err));
}

/** Cron: closes sessions whose task ended without releasing them, or that sat unused for hours. */
export async function sweepComputers(env: WorkerEnv): Promise<void> {
  if (!computerEnabled(env)) return;
  const open = await env.DB.prepare(
    `SELECT cs.task_id, cs.user_id, cs.last_used_at, t.status AS task_status FROM computer_sessions cs
     LEFT JOIN tasks t ON t.id = cs.task_id WHERE cs.status != 'closed'`,
  ).all<{ task_id: string; user_id: string; last_used_at: string; task_status: string | null }>();
  const active = new Set(['queued', 'running', 'waiting_approval', 'waiting_input']);
  for (const row of open.results || []) {
    const ended = !row.task_status || !active.has(row.task_status);
    if (ended || Date.now() - Date.parse(row.last_used_at) > STALE_MS) await releaseComputer(env, row.user_id, row.task_id);
  }
}

// Sites the user signed into for Naiwa. The cookies live in its Chrome profile on the Mac; these are names. ----

export async function savedLogins(env: WorkerEnv): Promise<Array<{ site: string; updatedAt: string }>> {
  if (!computerEnabled(env)) return [];
  return (await new Computer(env, 'app').call<{ logins: Array<{ site: string; updatedAt: string }> }>('GET', '/logins', undefined, 5000)).logins;
}

/** After a takeover: remembers the site on the task's screen as signed in. */
export async function rememberLogin(env: WorkerEnv, taskId: string): Promise<number> {
  return (await new Computer(env, taskId).call<{ saved: number }>('POST', '/logins', {}, 5000)).saved;
}

export async function forgetLogin(env: WorkerEnv, site: string): Promise<void> {
  await new Computer(env, 'app').call('DELETE', `/logins?site=${encodeURIComponent(site)}`);
}

// Shared workspace ------------------------------------------------------------------------------------

export interface WorkspaceFile {
  path: string;
  size: number;
  updatedAt: string;
  taskId: string | null;
  /** The chat message it was sent with, once it has been. */
  messageId: string | null;
  mime: string;
}

export function normalizeWorkspacePath(raw: string): string | null {
  const parts = raw.replace(/\\/g, '/').split('/').map((p) => p.trim()).filter((p) => p && p !== '.');
  if (!parts.length || parts.some((p) => p === '..') || parts.join('/').length > 200) return null;
  return parts.join('/');
}

const r2Key = (userId: string, path: string) => `ws/${userId}/${path}`;

export async function listWorkspace(env: WorkerEnv, userId: string, opts: { taskId?: string; limit?: number } = {}): Promise<WorkspaceFile[]> {
  const rows = opts.taskId
    ? await env.DB.prepare('SELECT * FROM workspace_files WHERE user_id = ? AND task_id = ? ORDER BY updated_at DESC').bind(userId, opts.taskId).all<Record<string, unknown>>()
    : await env.DB.prepare('SELECT * FROM workspace_files WHERE user_id = ? ORDER BY updated_at DESC LIMIT ?').bind(userId, opts.limit ?? 100).all<Record<string, unknown>>();
  return (rows.results || []).map((r) => ({
    path: String(r.path),
    size: Number(r.size),
    updatedAt: String(r.updated_at),
    taskId: r.task_id == null ? null : String(r.task_id),
    messageId: r.message_id == null ? null : String(r.message_id),
    mime: guessType(String(r.path)),
  }));
}

/** Files made by these tasks (a task and its sub-tasks), newest first. */
export async function filesForTasks(env: WorkerEnv, userId: string, taskIds: string[]): Promise<WorkspaceFile[]> {
  if (!taskIds.length) return [];
  const all = await Promise.all(taskIds.map((id) => listWorkspace(env, userId, { taskId: id })));
  return all.flat().sort((a, b) => b.updatedAt.localeCompare(a.updatedAt));
}

/** Records which chat message delivered these files (the last one wins). */
export async function linkFilesToMessage(env: WorkerEnv, userId: string, paths: string[], messageId: string): Promise<void> {
  if (!paths.length) return;
  await env.DB.batch(
    paths.map((p) => env.DB.prepare('UPDATE workspace_files SET message_id = ? WHERE user_id = ? AND path = ?').bind(messageId, userId, p)),
  );
}

/** Writes a text file (HTML, Markdown, CSV…) straight into the workspace — no shell needed. */
export async function writeWorkspaceText(env: WorkerEnv, userId: string, taskId: string | null, path: string, content: string): Promise<WorkspaceFile> {
  if (!env.WORKSPACE) throw new Error('The workspace (R2) is not configured.');
  const bytes = new TextEncoder().encode(content);
  if (bytes.byteLength > MAX_TEXT_FILE) throw new Error(`That file is ${Math.round(bytes.byteLength / 1024)} KB; files made this way can be up to ${MAX_TEXT_FILE / 1024 / 1024} MB.`);
  await ensureRoom(env, userId, path, bytes.byteLength);
  const mime = guessType(path);
  const obj = await env.WORKSPACE.put(r2Key(userId, path), bytes, {
    httpMetadata: { contentType: mime.startsWith('text/') || mime === 'application/json' ? `${mime}; charset=utf-8` : mime },
  });
  if (!obj) throw new Error('Saving to the workspace failed.');
  return recordFile(env, userId, path, obj, taskId);
}

async function ensureRoom(env: WorkerEnv, userId: string, path: string, size: number): Promise<void> {
  const used = await env.DB.prepare('SELECT COALESCE(SUM(size), 0) AS n FROM workspace_files WHERE user_id = ? AND path != ?').bind(userId, path).first<{ n: number }>();
  if (Number(used?.n ?? 0) + size > MAX_WORKSPACE_TOTAL) throw new Error('The workspace is full; ask the user to clear some files.');
}

/** Upserts a file's row; a rewritten file is new again (not yet sent in chat). */
async function recordFile(env: WorkerEnv, userId: string, path: string, obj: R2Object, taskId: string | null): Promise<WorkspaceFile> {
  const file: WorkspaceFile = { path, size: obj.size, updatedAt: new Date().toISOString(), taskId, messageId: null, mime: guessType(path) };
  await env.DB.prepare(
    `INSERT INTO workspace_files (user_id, path, size, sha, updated_at, task_id, message_id) VALUES (?, ?, ?, ?, ?, ?, NULL)
     ON CONFLICT(user_id, path) DO UPDATE SET size = excluded.size, sha = excluded.sha, updated_at = excluded.updated_at, task_id = excluded.task_id, message_id = NULL`,
  )
    .bind(userId, path, file.size, obj.etag, file.updatedAt, taskId)
    .run();
  return file;
}

/** Copies a file from the Mac into the workspace (streamed: no copy of the bytes in the Worker's JS). */
export async function saveToWorkspace(env: WorkerEnv, computer: Computer, userId: string, taskId: string, from: string, path: string): Promise<WorkspaceFile> {
  if (!env.WORKSPACE) throw new Error('The workspace (R2) is not configured.');
  const res = await computer.fetch(`/file?path=${encodeURIComponent(from)}`);
  if (!res.ok || !res.body) throw new Error(((await res.json().catch(() => ({}))) as { error?: string }).error || `Couldn't read ${from} on the Mac.`);
  const size = Number(res.headers.get('content-length') || 0);
  if (size > MAX_WORKSPACE_FILE) throw new Error(`${from} is ${Math.round(size / 1e6)} MB; the workspace takes files up to ${MAX_WORKSPACE_FILE / 1e6} MB.`);
  await ensureRoom(env, userId, path, size);
  const body = size ? res.body : await res.arrayBuffer();
  const obj = await env.WORKSPACE.put(r2Key(userId, path), body, { httpMetadata: { contentType: guessType(path) } });
  if (!obj) throw new Error('Saving to the workspace failed.');
  return recordFile(env, userId, path, obj, taskId);
}

/** Puts a workspace file onto the Mac. */
export async function fetchFromWorkspace(env: WorkerEnv, computer: Computer, userId: string, path: string, to: string): Promise<number> {
  if (!env.WORKSPACE) throw new Error('The workspace (R2) is not configured.');
  const obj = await env.WORKSPACE.get(r2Key(userId, path));
  if (!obj) throw new Error(`No workspace file "${path}".`);
  const res = await computer.fetch(`/file?path=${encodeURIComponent(to)}`, { method: 'PUT', body: await obj.arrayBuffer() });
  if (!res.ok) throw new Error(`Copying to the Mac failed (${res.status}): ${(await res.text()).slice(0, 200)}`);
  return obj.size;
}

export async function workspaceObject(env: WorkerEnv, userId: string, path: string): Promise<R2ObjectBody | null> {
  return env.WORKSPACE ? env.WORKSPACE.get(r2Key(userId, path)) : null;
}

export async function deleteWorkspaceFile(env: WorkerEnv, userId: string, path: string): Promise<void> {
  await env.WORKSPACE?.delete(r2Key(userId, path));
  await env.DB.prepare('DELETE FROM workspace_files WHERE user_id = ? AND path = ?').bind(userId, path).run();
}

export function guessType(path: string): string {
  const ext = path.split('.').pop()?.toLowerCase() ?? '';
  const types: Record<string, string> = {
    pdf: 'application/pdf', png: 'image/png', jpg: 'image/jpeg', jpeg: 'image/jpeg', gif: 'image/gif', webp: 'image/webp',
    csv: 'text/csv', txt: 'text/plain', md: 'text/markdown', json: 'application/json', html: 'text/html', htm: 'text/html',
    svg: 'image/svg+xml', css: 'text/css', js: 'text/javascript', ics: 'text/calendar', xml: 'application/xml', tsv: 'text/tab-separated-values',
    yaml: 'text/yaml', yml: 'text/yaml',
    xlsx: 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet', docx: 'application/vnd.openxmlformats-officedocument.wordprocessingml.document',
    zip: 'application/zip', mp3: 'audio/mpeg', mp4: 'video/mp4',
  };
  return types[ext] ?? 'application/octet-stream';
}

function mapSession(r: Record<string, unknown>): ComputerSession {
  return {
    taskId: String(r.task_id),
    userId: String(r.user_id),
    status: String(r.status) as ComputerStatus,
    takeoverReason: r.takeover_reason == null ? null : String(r.takeover_reason),
    createdAt: String(r.created_at),
    lastUsedAt: String(r.last_used_at),
  };
}
