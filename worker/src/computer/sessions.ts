import type { WorkerEnv } from '../types';
import { bytesToBase64, Computer, connectSandbox, createSandbox, killSandbox, listSandboxes, type SandboxHandle } from './e2b';

/**
 * One disposable computer per background task, created on its first computer tool call and killed when
 * the task ends. No computer is special: what must outlive them is kept outside —
 *  - logins: the login vault (per site, encrypted in D1), loaded into each new computer's Chrome and
 *    written back per site when a computer ends (or right after the user logs in during a takeover);
 *  - files: the shared workspace (bodies in R2), which tasks save to and fetch from explicitly.
 */

/** Computers a user may have at once (E2B Hobby allows 10 across the whole account). */
export const MAX_COMPUTERS_PER_USER = 4;
/** Sites kept in a user's vault; the least recently written go first. */
const MAX_VAULT_SITES = 200;
/** Workspace limits: per file and per user. */
export const MAX_WORKSPACE_FILE = 20 * 1024 * 1024;
const MAX_WORKSPACE_TOTAL = 500 * 1024 * 1024;
/** Text files the agent writes directly (create_file). */
const MAX_TEXT_FILE = 2 * 1024 * 1024;
/** An open computer unused this long is shut down by the sweep (its task is presumably gone). */
const STALE_MS = 3 * 3600_000;
/** How often a screen view re-asks E2B to keep the sandbox awake (it pauses after 10 idle minutes). */
const KEEPALIVE_MS = 60_000;

export type ComputerStatus = 'starting' | 'active' | 'takeover' | 'closed';

export interface ComputerSession {
  taskId: string;
  userId: string;
  sandboxId: string | null;
  domain: string | null;
  trafficToken: string | null;
  status: ComputerStatus;
  takeoverReason: string | null;
  vaultHashes: Record<string, string>;
  createdAt: string;
  lastUsedAt: string;
  closedAt: string | null;
}

export class ComputerBusyError extends Error {}

export function computerEnabled(env: WorkerEnv): boolean {
  return Boolean(env.E2B_API_KEY);
}

export async function getSession(env: WorkerEnv, taskId: string): Promise<ComputerSession | null> {
  const row = await env.DB.prepare('SELECT * FROM computer_sessions WHERE task_id = ?').bind(taskId).first<Record<string, unknown>>();
  return row ? mapSession(row) : null;
}

function handleOf(s: ComputerSession): SandboxHandle {
  return { sandboxId: s.sandboxId!, domain: s.domain || 'e2b.app', trafficToken: s.trafficToken };
}

/** The task's computer: resumed if it has one (E2B pauses idle ones), else a fresh one with the user's logins. */
export async function computerFor(env: WorkerEnv, userId: string, taskId: string): Promise<{ computer: Computer; fresh: boolean }> {
  const existing = await getSession(env, taskId);
  if (existing?.status === 'closed') throw new Error("This task's computer was already shut down.");
  if (existing?.sandboxId) {
    await connectSandbox(env, existing.sandboxId);
    await env.DB.prepare('UPDATE computer_sessions SET last_used_at = ? WHERE task_id = ?').bind(new Date().toISOString(), taskId).run();
    return { computer: new Computer(env, handleOf(existing)), fresh: false };
  }
  if (existing?.status === 'starting') throw new ComputerBusyError('The computer for this task is still starting; try again in a few seconds.');

  const open = await env.DB.prepare("SELECT COUNT(*) AS n FROM computer_sessions WHERE user_id = ? AND status != 'closed'")
    .bind(userId)
    .first<{ n: number }>();
  if (Number(open?.n ?? 0) >= MAX_COMPUTERS_PER_USER) {
    throw new ComputerBusyError(
      `All ${MAX_COMPUTERS_PER_USER} of the user's cloud computers are in use by other tasks. Do the parts that don't need a computer first, then try again.`,
    );
  }
  const now = new Date().toISOString();
  // The task id is the key, so two calls racing to start one can't both win.
  const claimed = await env.DB.prepare(
    "INSERT OR IGNORE INTO computer_sessions (task_id, user_id, status, created_at, last_used_at) VALUES (?, ?, 'starting', ?, ?)",
  )
    .bind(taskId, userId, now, now)
    .run();
  if (!(claimed.meta?.changes ?? 0)) throw new ComputerBusyError('The computer for this task is still starting; try again in a few seconds.');

  let handle: SandboxHandle;
  try {
    handle = await createSandbox(env, { userId, taskId });
  } catch (err) {
    await env.DB.prepare('DELETE FROM computer_sessions WHERE task_id = ?').bind(taskId).run();
    throw err;
  }
  const computer = new Computer(env, handle);
  try {
    await waitReady(computer);
  } catch (err) {
    await killSandbox(env, handle.sandboxId).catch(() => {});
    await env.DB.prepare('DELETE FROM computer_sessions WHERE task_id = ?').bind(taskId).run();
    throw err;
  }
  let hashes: Record<string, string> = {};
  try {
    hashes = await loadVault(env, computer, userId);
  } catch (err) {
    // Starting logged out beats not starting.
    console.warn('vault load failed', taskId, err instanceof Error ? err.message : err);
  }
  await env.DB.prepare(
    "UPDATE computer_sessions SET sandbox_id = ?, domain = ?, traffic_token = ?, status = 'active', vault_hashes = ?, last_used_at = ? WHERE task_id = ?",
  )
    .bind(handle.sandboxId, handle.domain, handle.trafficToken, JSON.stringify(hashes), new Date().toISOString(), taskId)
    .run();
  return { computer, fresh: true };
}

/** A fresh sandbox's first seconds can see an incomplete filesystem: wait until the browser helper is there. */
async function waitReady(computer: Computer): Promise<void> {
  for (let i = 0; i < 10; i++) {
    const res = await computer.exec('test -f /opt/naiwa/nb.py && python3 -c "import playwright" && echo READY', 15).catch(() => null);
    if (res?.output.includes('READY')) return;
    await new Promise((r) => setTimeout(r, 1000));
  }
  throw new Error("The cloud computer didn't come up; try again in a moment.");
}

/** For the app's live view: the computer if one is open, woken if it paused. */
export async function computerForView(env: WorkerEnv, userId: string, taskId: string): Promise<{ session: ComputerSession; computer: Computer } | null> {
  const s = await getSession(env, taskId);
  if (!s || s.userId !== userId || s.status === 'closed' || !s.sandboxId) return null;
  if (Date.now() - Date.parse(s.lastUsedAt) > KEEPALIVE_MS) {
    await connectSandbox(env, s.sandboxId);
    await env.DB.prepare('UPDATE computer_sessions SET last_used_at = ? WHERE task_id = ?').bind(new Date().toISOString(), taskId).run();
  }
  return { session: s, computer: new Computer(env, handleOf(s)) };
}

export async function setTakeover(env: WorkerEnv, taskId: string, reason: string | null): Promise<void> {
  await env.DB.prepare("UPDATE computer_sessions SET status = ?, takeover_reason = ? WHERE task_id = ? AND status != 'closed'")
    .bind(reason ? 'takeover' : 'active', reason, taskId)
    .run();
}

/** Writes the computer's logins back to the vault now (after a takeover, so parallel tasks get them too). */
export async function syncVault(env: WorkerEnv, userId: string, taskId: string): Promise<number> {
  const s = await getSession(env, taskId);
  if (!s?.sandboxId || s.status === 'closed') return 0;
  const computer = new Computer(env, handleOf(s));
  const { written, hashes } = await saveVault(env, computer, userId, taskId, s.vaultHashes);
  await env.DB.prepare('UPDATE computer_sessions SET vault_hashes = ? WHERE task_id = ?').bind(JSON.stringify(hashes), taskId).run();
  return written;
}

/** Ends a task's computer: logins back to the vault, then the sandbox is deleted. Safe to call twice. */
export async function releaseComputer(env: WorkerEnv, userId: string, taskId: string): Promise<void> {
  const s = await getSession(env, taskId);
  if (!s || s.status === 'closed') return;
  const closed = await env.DB.prepare("UPDATE computer_sessions SET status = 'closed', closed_at = ?, takeover_reason = NULL WHERE task_id = ? AND status != 'closed'")
    .bind(new Date().toISOString(), taskId)
    .run();
  if (!(closed.meta?.changes ?? 0) || !s.sandboxId) return;
  try {
    await connectSandbox(env, s.sandboxId);
    await saveVault(env, new Computer(env, handleOf(s)), userId, taskId, s.vaultHashes);
  } catch (err) {
    console.warn('vault save on release failed', taskId, err instanceof Error ? err.message : err);
  }
  await killSandbox(env, s.sandboxId).catch((err) => console.warn('kill failed', s.sandboxId, err instanceof Error ? err.message : err));
}

/**
 * Cron: closes computers whose task ended without releasing them (or that sat unused for hours), and
 * kills sandboxes on E2B that no open session knows about.
 */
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
  const known = new Set(
    ((await env.DB.prepare("SELECT sandbox_id FROM computer_sessions WHERE status != 'closed' AND sandbox_id IS NOT NULL").all<{ sandbox_id: string }>()).results || []).map(
      (r) => r.sandbox_id,
    ),
  );
  for (const sbx of await listSandboxes(env)) {
    // Give one being created right now (row not updated yet) a few minutes.
    const young = sbx.startedAt && Date.now() - Date.parse(sbx.startedAt) < 5 * 60_000;
    if (!known.has(sbx.sandboxID) && !young) await killSandbox(env, sbx.sandboxID).catch(() => {});
  }
}

// Login vault ----------------------------------------------------------------------------------------

interface SiteState {
  cookies: unknown[];
  origins: unknown[];
}

async function loadVault(env: WorkerEnv, computer: Computer, userId: string): Promise<Record<string, string>> {
  const rows = await env.DB.prepare('SELECT site, state, hash FROM login_vault WHERE user_id = ?').bind(userId).all<{ site: string; state: string; hash: string }>();
  const list = rows.results || [];
  if (!list.length || !vaultReady(env)) return {};
  const key = await vaultKey(env);
  const sites: Record<string, SiteState> = {};
  const hashes: Record<string, string> = {};
  for (const r of list) {
    try {
      sites[r.site] = JSON.parse(await decrypt(key, r.state)) as SiteState;
      hashes[r.site] = r.hash;
    } catch {
      // A row written under another secret: skip it.
    }
  }
  const res = await computer.browser('state_import', { sites });
  if (res.ok === false) throw new Error(String(res.error));
  return hashes;
}

async function saveVault(
  env: WorkerEnv,
  computer: Computer,
  userId: string,
  taskId: string,
  loaded: Record<string, string>,
): Promise<{ written: number; hashes: Record<string, string> }> {
  if (!vaultReady(env)) return { written: 0, hashes: loaded };
  const res = await computer.browser('state_export');
  if (res.ok === false) throw new Error(String(res.error));
  const sites = (res.sites ?? {}) as Record<string, SiteState>;
  const key = await vaultKey(env);
  const now = new Date().toISOString();
  const hashes: Record<string, string> = {};
  const writes: D1PreparedStatement[] = [];
  for (const [site, state] of Object.entries(sites)) {
    // Only sites with cookies are worth keeping; a site's state is everything for it, last writer wins.
    if (!state.cookies?.length) continue;
    const json = JSON.stringify(state);
    const hash = await sha256(json);
    hashes[site] = hash;
    if (loaded[site] === hash) continue;
    writes.push(
      env.DB.prepare(
        `INSERT INTO login_vault (user_id, site, state, hash, updated_at, updated_by_task) VALUES (?, ?, ?, ?, ?, ?)
         ON CONFLICT(user_id, site) DO UPDATE SET state = excluded.state, hash = excluded.hash, updated_at = excluded.updated_at, updated_by_task = excluded.updated_by_task`,
      ).bind(userId, site, await encrypt(key, json), hash, now, taskId),
    );
  }
  // Logged out of a site (it had cookies when this computer started, none now): forget it.
  for (const site of Object.keys(loaded)) {
    if (!(site in hashes)) writes.push(env.DB.prepare('DELETE FROM login_vault WHERE user_id = ? AND site = ? AND hash = ?').bind(userId, site, loaded[site]));
  }
  writes.push(
    env.DB.prepare(
      `DELETE FROM login_vault WHERE user_id = ? AND site NOT IN (SELECT site FROM login_vault WHERE user_id = ? ORDER BY updated_at DESC LIMIT ${MAX_VAULT_SITES})`,
    ).bind(userId, userId),
  );
  await env.DB.batch(writes);
  return { written: writes.length - 1, hashes };
}

/** Sites in the vault, for the worker's prompt and the app (names only, never contents). */
export async function vaultSites(env: WorkerEnv, userId: string): Promise<Array<{ site: string; updatedAt: string }>> {
  const rows = await env.DB.prepare('SELECT site, updated_at FROM login_vault WHERE user_id = ? ORDER BY updated_at DESC LIMIT 60')
    .bind(userId)
    .all<{ site: string; updated_at: string }>();
  return (rows.results || []).map((r) => ({ site: r.site, updatedAt: r.updated_at }));
}

export async function forgetVaultSite(env: WorkerEnv, userId: string, site: string): Promise<void> {
  await env.DB.prepare('DELETE FROM login_vault WHERE user_id = ? AND site = ?').bind(userId, site).run();
}

function vaultReady(env: WorkerEnv): boolean {
  return (env.CONNECTOR_SECRET || '').length >= 16;
}

async function vaultKey(env: WorkerEnv): Promise<CryptoKey> {
  const material = await crypto.subtle.digest('SHA-256', new TextEncoder().encode(`naiwa-login-vault:${env.CONNECTOR_SECRET}`));
  return crypto.subtle.importKey('raw', material, 'AES-GCM', false, ['encrypt', 'decrypt']);
}

async function encrypt(key: CryptoKey, plain: string): Promise<string> {
  const iv = crypto.getRandomValues(new Uint8Array(12));
  const ct = new Uint8Array(await crypto.subtle.encrypt({ name: 'AES-GCM', iv }, key, new TextEncoder().encode(plain)));
  const out = new Uint8Array(iv.length + ct.length);
  out.set(iv);
  out.set(ct, iv.length);
  return bytesToBase64(out);
}

async function decrypt(key: CryptoKey, stored: string): Promise<string> {
  const bytes = base64ToBytes(stored);
  return new TextDecoder().decode(await crypto.subtle.decrypt({ name: 'AES-GCM', iv: bytes.subarray(0, 12) }, key, bytes.subarray(12)));
}

async function sha256(text: string): Promise<string> {
  return bytesToBase64(new Uint8Array(await crypto.subtle.digest('SHA-256', new TextEncoder().encode(text))));
}

function base64ToBytes(b64: string): Uint8Array {
  const bin = atob(b64);
  const bytes = new Uint8Array(bin.length);
  for (let i = 0; i < bin.length; i++) bytes[i] = bin.charCodeAt(i);
  return bytes;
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

/** Writes a text file (HTML, Markdown, CSV…) straight into the workspace — no computer needed. */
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

/** Copies a file from the computer into the workspace (streamed: no copy of the bytes in the Worker's JS). */
export async function saveToWorkspace(env: WorkerEnv, computer: Computer, userId: string, taskId: string, from: string, path: string): Promise<WorkspaceFile> {
  if (!env.WORKSPACE) throw new Error('The workspace (R2) is not configured.');
  const res = await computer.fetch(`/v1/file/download?path=${encodeURIComponent(from)}`);
  if (!res.ok || !res.body) throw new Error(`Couldn't read ${from} on the computer (${res.status}).`);
  const size = Number(res.headers.get('content-length') || 0);
  if (size > MAX_WORKSPACE_FILE) throw new Error(`${from} is ${Math.round(size / 1e6)} MB; the workspace takes files up to ${MAX_WORKSPACE_FILE / 1e6} MB.`);
  await ensureRoom(env, userId, path, size);
  const body = size ? res.body : await res.arrayBuffer();
  const obj = await env.WORKSPACE.put(r2Key(userId, path), body, { httpMetadata: { contentType: res.headers.get('content-type') || guessType(path) } });
  if (!obj) throw new Error('Saving to the workspace failed.');
  return recordFile(env, userId, path, obj, taskId);
}

/** Puts a workspace file onto the computer. */
export async function fetchFromWorkspace(env: WorkerEnv, computer: Computer, userId: string, path: string, to: string): Promise<number> {
  if (!env.WORKSPACE) throw new Error('The workspace (R2) is not configured.');
  const obj = await env.WORKSPACE.get(r2Key(userId, path));
  if (!obj) throw new Error(`No workspace file "${path}".`);
  const form = new FormData();
  form.append('file', new Blob([await obj.arrayBuffer()]), path.split('/').pop() || 'file');
  form.append('path', to);
  const res = await computer.fetch('/v1/file/upload', { method: 'POST', body: form });
  if (!res.ok) throw new Error(`Upload to the computer failed (${res.status}): ${(await res.text()).slice(0, 200)}`);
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
  const s = (v: unknown) => (v == null ? null : String(v));
  let hashes: Record<string, string> = {};
  try {
    hashes = r.vault_hashes ? (JSON.parse(String(r.vault_hashes)) as Record<string, string>) : {};
  } catch {
    hashes = {};
  }
  return {
    taskId: String(r.task_id),
    userId: String(r.user_id),
    sandboxId: s(r.sandbox_id),
    domain: s(r.domain),
    trafficToken: s(r.traffic_token),
    status: String(r.status) as ComputerStatus,
    takeoverReason: s(r.takeover_reason),
    vaultHashes: hashes,
    createdAt: String(r.created_at),
    lastUsedAt: String(r.last_used_at),
    closedAt: s(r.closed_at),
  };
}
