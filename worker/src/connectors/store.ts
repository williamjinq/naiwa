import { shortId } from '../auth';
import type { WorkerEnv } from '../types';

/** The hand-written ones, plus any app kind from apps.ts (e.g. 'todoist'). */
export type ConnectorKind = 'google_calendar' | 'gmail' | 'outlook' | 'notion' | 'mcp' | (string & {});
export type ConnectorStatus = 'pending' | 'active' | 'error';

/** Non-secret connector settings, safe to show to the app. */
export interface ConnectorConfig {
  /** mcp: the server's Streamable HTTP endpoint. */
  url?: string;
  /** mcp: tools from tools/list, cached at connect time. */
  tools?: McpToolInfo[];
  /** mcp: OAuth endpoints discovered for this server. */
  tokenEndpoint?: string;
  resource?: string;
  /** Composio-backed kinds (gmail, google_calendar, outlook, notion, apps.ts): connected account id. */
  composioAccountId?: string;
  /** While signing in: the connector this sign-in reconnects (removed once it succeeds). */
  replaces?: string;
  /** Last error shown to the user, e.g. "reconnect needed". */
  error?: string;
}

export interface McpToolInfo {
  name: string;
  description: string;
  inputSchema: Record<string, unknown>;
  readOnly: boolean;
}

/** Encrypted at rest; never leaves the worker. */
export interface ConnectorSecrets {
  accessToken?: string;
  refreshToken?: string;
  /** epoch ms */
  expiresAt?: number;
  clientId?: string;
  clientSecret?: string;
}

export interface Connector {
  id: string;
  userId: string;
  kind: ConnectorKind;
  status: ConnectorStatus;
  label: string;
  config: ConnectorConfig;
  createdAt: string;
  updatedAt: string;
}

export interface PendingAction {
  id: string;
  toolKey: string;
  label: string;
  summary: string;
  args: Record<string, unknown>;
  allowAlways: boolean;
  status: 'pending' | 'approved' | 'denied' | 'failed';
  result: string | null;
  createdAt: string;
  decidedAt: string | null;
  /** Set when a background task's worker proposed the action; the task waits for the decision. */
  taskId: string | null;
  /** listActions only: the top-level task it belongs to (the parent, for a sub-task's action), and titles. */
  rootTaskId?: string | null;
  taskTitle?: string | null;
  rootTaskTitle?: string | null;
}

export const DEVICE_SNAPSHOT_KEY = 'device_snapshot';
export const ALWAYS_ALLOW_PREFIX = 'always_allow:';

export class ConnectorStore {
  constructor(
    private db: D1Database,
    private env: WorkerEnv,
  ) {}

  get canStoreSecrets(): boolean {
    return (this.env.CONNECTOR_SECRET || '').length >= 16;
  }

  async list(userId: string): Promise<Connector[]> {
    const res = await this.db
      .prepare('SELECT * FROM connectors WHERE user_id = ? ORDER BY created_at ASC')
      .bind(userId)
      .all<Record<string, unknown>>();
    return (res.results || []).map(mapConnector);
  }

  async get(userId: string, id: string): Promise<Connector | null> {
    const row = await this.db
      .prepare('SELECT * FROM connectors WHERE user_id = ? AND id = ?')
      .bind(userId, id)
      .first<Record<string, unknown>>();
    return row ? mapConnector(row) : null;
  }

  async create(userId: string, input: { kind: ConnectorKind; label: string; config: ConnectorConfig }): Promise<Connector> {
    const now = new Date().toISOString();
    const c: Connector = {
      id: shortId('con'),
      userId,
      kind: input.kind,
      status: 'pending',
      label: input.label,
      config: input.config,
      createdAt: now,
      updatedAt: now,
    };
    await this.db
      .prepare(
        'INSERT INTO connectors (id, user_id, kind, status, label, config, secrets, created_at, updated_at) VALUES (?, ?, ?, ?, ?, ?, NULL, ?, ?)',
      )
      .bind(c.id, userId, c.kind, c.status, c.label, JSON.stringify(c.config), now, now)
      .run();
    return c;
  }

  async update(
    userId: string,
    id: string,
    patch: { status?: ConnectorStatus; label?: string; config?: ConnectorConfig; secrets?: ConnectorSecrets },
  ): Promise<void> {
    const sets: string[] = ['updated_at = ?'];
    const binds: unknown[] = [new Date().toISOString()];
    if (patch.status) { sets.push('status = ?'); binds.push(patch.status); }
    if (patch.label !== undefined) { sets.push('label = ?'); binds.push(patch.label); }
    if (patch.config) { sets.push('config = ?'); binds.push(JSON.stringify(patch.config)); }
    if (patch.secrets) { sets.push('secrets = ?'); binds.push(await this.encrypt(JSON.stringify(patch.secrets))); }
    await this.db
      .prepare(`UPDATE connectors SET ${sets.join(', ')} WHERE user_id = ? AND id = ?`)
      .bind(...binds, userId, id)
      .run();
  }

  async remove(userId: string, id: string): Promise<boolean> {
    const res = await this.db.prepare('DELETE FROM connectors WHERE user_id = ? AND id = ?').bind(userId, id).run();
    return (res.meta?.changes ?? 0) > 0;
  }

  /** Drops abandoned half-finished connects of one kind (the user closed the sign-in sheet). */
  async removePending(userId: string, kind: ConnectorKind): Promise<void> {
    await this.db
      .prepare("DELETE FROM connectors WHERE user_id = ? AND kind = ? AND status = 'pending'")
      .bind(userId, kind)
      .run();
  }

  async getSecrets(userId: string, id: string): Promise<ConnectorSecrets> {
    const row = await this.db
      .prepare('SELECT secrets FROM connectors WHERE user_id = ? AND id = ?')
      .bind(userId, id)
      .first<{ secrets: string | null }>();
    if (!row?.secrets) return {};
    return JSON.parse(await this.decrypt(row.secrets)) as ConnectorSecrets;
  }

  // OAuth state for connector sign-in
  async createState(userId: string, connectorId: string, codeVerifier: string): Promise<string> {
    const state = shortId('st') + crypto.randomUUID().replace(/-/g, '');
    const expiresAt = new Date(Date.now() + 15 * 60_000).toISOString();
    await this.db
      .prepare('INSERT INTO connector_states (state, user_id, connector_id, code_verifier, expires_at) VALUES (?, ?, ?, ?, ?)')
      .bind(state, userId, connectorId, codeVerifier, expiresAt)
      .run();
    return state;
  }

  async consumeState(state: string): Promise<{ userId: string; connectorId: string; codeVerifier: string } | null> {
    const row = await this.db
      .prepare('SELECT * FROM connector_states WHERE state = ?')
      .bind(state)
      .first<Record<string, unknown>>();
    await this.db
      .prepare('DELETE FROM connector_states WHERE state = ? OR expires_at < ?')
      .bind(state, new Date().toISOString())
      .run();
    if (!row || String(row.expires_at) <= new Date().toISOString()) return null;
    return { userId: String(row.user_id), connectorId: String(row.connector_id), codeVerifier: String(row.code_verifier) };
  }

  // Approvals
  async addAction(
    userId: string,
    input: { toolKey: string; label: string; summary: string; args: Record<string, unknown>; allowAlways: boolean; taskId?: string | null },
  ): Promise<PendingAction> {
    const action: PendingAction = {
      id: shortId('act'),
      ...input,
      taskId: input.taskId ?? null,
      status: 'pending',
      result: null,
      createdAt: new Date().toISOString(),
      decidedAt: null,
    };
    await this.db
      .prepare(
        'INSERT INTO pending_actions (id, user_id, tool_key, label, summary, args, allow_always, status, result, created_at, decided_at, task_id) VALUES (?, ?, ?, ?, ?, ?, ?, ?, NULL, ?, NULL, ?)',
      )
      .bind(action.id, userId, action.toolKey, action.label, action.summary, JSON.stringify(action.args), action.allowAlways ? 1 : 0, action.status, action.createdAt, action.taskId)
      .run();
    return action;
  }

  async getAction(userId: string, id: string): Promise<PendingAction | null> {
    const row = await this.db
      .prepare('SELECT * FROM pending_actions WHERE user_id = ? AND id = ?')
      .bind(userId, id)
      .first<Record<string, unknown>>();
    return row ? mapAction(row) : null;
  }

  /** Pending actions first (all of them), then the most recent decided ones, with their task context. */
  async listActions(userId: string, limit = 50): Promise<PendingAction[]> {
    const res = await this.db
      .prepare(
        `SELECT a.*, t.title AS task_title, COALESCE(t.parent_id, a.task_id) AS root_task_id, p.title AS parent_title
         FROM pending_actions a
         LEFT JOIN tasks t ON t.id = a.task_id
         LEFT JOIN tasks p ON p.id = t.parent_id
         WHERE a.user_id = ?
         ORDER BY (a.status = 'pending') DESC, a.created_at DESC
         LIMIT ?`,
      )
      .bind(userId, limit)
      .all<Record<string, unknown>>();
    return (res.results || []).map((r) => ({
      ...mapAction(r),
      rootTaskId: r.root_task_id == null ? null : String(r.root_task_id),
      taskTitle: r.task_title == null ? null : String(r.task_title),
      rootTaskTitle: r.parent_title != null ? String(r.parent_title) : r.task_title == null ? null : String(r.task_title),
    }));
  }

  /** Moves a pending action to its decided state; false if someone else already decided it. */
  async claimAction(userId: string, id: string, status: PendingAction['status']): Promise<boolean> {
    const res = await this.db
      .prepare("UPDATE pending_actions SET status = ?, decided_at = ? WHERE user_id = ? AND id = ? AND status = 'pending'")
      .bind(status, new Date().toISOString(), userId, id)
      .run();
    return (res.meta?.changes ?? 0) > 0;
  }

  async finishAction(userId: string, id: string, status: PendingAction['status'], result: string): Promise<void> {
    await this.db
      .prepare('UPDATE pending_actions SET status = ?, result = ? WHERE user_id = ? AND id = ?')
      .bind(status, result.slice(0, 4000), userId, id)
      .run();
  }

  // "Always allow" grants, stored as user_settings rows keyed always_allow:<toolKey>.
  async listAlwaysAllowed(userId: string): Promise<Set<string>> {
    const res = await this.db
      .prepare("SELECT key FROM user_settings WHERE user_id = ? AND key LIKE 'always_allow:%'")
      .bind(userId)
      .all<{ key: string }>();
    return new Set((res.results || []).map((r) => r.key.slice(ALWAYS_ALLOW_PREFIX.length)));
  }

  async setAlwaysAllowed(userId: string, toolKey: string, allowed: boolean): Promise<void> {
    const key = `${ALWAYS_ALLOW_PREFIX}${toolKey}`;
    if (allowed) {
      await this.db
        .prepare("INSERT INTO user_settings (user_id, key, value) VALUES (?, ?, '1') ON CONFLICT(user_id, key) DO UPDATE SET value = '1'")
        .bind(userId, key)
        .run();
    } else {
      await this.db.prepare('DELETE FROM user_settings WHERE user_id = ? AND key = ?').bind(userId, key).run();
    }
  }

  // AES-GCM with a key derived from CONNECTOR_SECRET; stored as base64(iv || ciphertext).
  private async key(): Promise<CryptoKey> {
    const secret = this.env.CONNECTOR_SECRET || '';
    if (secret.length < 16) throw new Error('CONNECTOR_SECRET is not configured on the worker (wrangler secret put CONNECTOR_SECRET).');
    const digest = await crypto.subtle.digest('SHA-256', new TextEncoder().encode(`naiwa-connectors:${secret}`));
    return crypto.subtle.importKey('raw', digest, 'AES-GCM', false, ['encrypt', 'decrypt']);
  }

  private async encrypt(plain: string): Promise<string> {
    const iv = crypto.getRandomValues(new Uint8Array(12));
    const ct = new Uint8Array(await crypto.subtle.encrypt({ name: 'AES-GCM', iv }, await this.key(), new TextEncoder().encode(plain)));
    const out = new Uint8Array(iv.length + ct.length);
    out.set(iv);
    out.set(ct, iv.length);
    let bin = '';
    for (const b of out) bin += String.fromCharCode(b);
    return btoa(bin);
  }

  private async decrypt(stored: string): Promise<string> {
    const bin = atob(stored);
    const bytes = new Uint8Array(bin.length);
    for (let i = 0; i < bin.length; i++) bytes[i] = bin.charCodeAt(i);
    const pt = await crypto.subtle.decrypt({ name: 'AES-GCM', iv: bytes.subarray(0, 12) }, await this.key(), bytes.subarray(12));
    return new TextDecoder().decode(pt);
  }
}

/** What the app sees: no secrets, MCP tools reduced to names. */
export function publicConnector(c: Connector) {
  return {
    id: c.id,
    kind: c.kind,
    status: c.status,
    label: c.label,
    url: c.config.url ?? null,
    tools: (c.config.tools ?? []).map((t) => t.name),
    error: c.config.error ?? null,
    createdAt: c.createdAt,
  };
}

function mapConnector(r: Record<string, unknown>): Connector {
  return {
    id: String(r.id),
    userId: String(r.user_id),
    kind: String(r.kind) as ConnectorKind,
    status: String(r.status) as ConnectorStatus,
    label: String(r.label),
    config: safeJson<ConnectorConfig>(String(r.config || '{}'), {}),
    createdAt: String(r.created_at),
    updatedAt: String(r.updated_at),
  };
}

function mapAction(r: Record<string, unknown>): PendingAction {
  return {
    id: String(r.id),
    toolKey: String(r.tool_key),
    label: String(r.label),
    summary: String(r.summary),
    args: safeJson<Record<string, unknown>>(String(r.args || '{}'), {}),
    allowAlways: Number(r.allow_always) === 1,
    status: String(r.status) as PendingAction['status'],
    result: r.result == null ? null : String(r.result),
    createdAt: String(r.created_at),
    decidedAt: r.decided_at == null ? null : String(r.decided_at),
    taskId: r.task_id == null ? null : String(r.task_id),
  };
}

function safeJson<T>(raw: string, fallback: T): T {
  try {
    return JSON.parse(raw) as T;
  } catch {
    return fallback;
  }
}
