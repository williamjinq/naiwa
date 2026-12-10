import type { WorkerEnv } from '../types';
import { COMPOSIO_APPS } from './apps';
import type { ConnectorKind } from './store';

/**
 * Google Calendar, Gmail, Outlook and Notion all connect through Composio's managed OAuth apps: Composio owns
 * the Google / Microsoft client registrations, verification and CASA, and stores the tokens. Naiwa
 * only needs COMPOSIO_API_KEY. Calendar and Outlook requests go through Composio's proxy (Composio
 * attaches the user's token), so the same Google Calendar / Microsoft Graph calls are used either way.
 *
 * Trade-offs: consent screens say "Composio", data passes through Composio, provider quota is shared.
 * Setup: wrangler secret put COMPOSIO_API_KEY. Keep "callback identity verification" off in the
 * Composio project, or connections stay pending.
 */
const BASE = 'https://backend.composio.dev/api/v3.1';

export const COMPOSIO_TOOLKIT: Partial<Record<ConnectorKind, string>> = {
  gmail: 'gmail',
  google_calendar: 'googlecalendar',
  outlook: 'outlook',
  notion: 'notion',
  // Apps with no app-specific code (apps.ts).
  ...Object.fromEntries(COMPOSIO_APPS.map((a) => [a.kind, a.toolkit])),
};

export function composioConfigured(env: WorkerEnv): boolean {
  return Boolean(env.COMPOSIO_API_KEY);
}

async function call<T>(env: WorkerEnv, method: string, path: string, body?: unknown): Promise<T> {
  const res = await fetch(`${BASE}${path}`, {
    method,
    headers: { 'x-api-key': (env.COMPOSIO_API_KEY || '').trim(), 'Content-Type': 'application/json', Accept: 'application/json' },
    body: body === undefined ? undefined : JSON.stringify(body),
  });
  const json = (await res.json().catch(() => ({}))) as Record<string, unknown>;
  if (!res.ok) {
    const err = json.error as { message?: string } | string | undefined;
    const msg = typeof err === 'string' ? err : err?.message || `HTTP ${res.status}`;
    throw new Error(`Composio: ${msg}`);
  }
  return json as T;
}

// One managed auth config per toolkit, found or created on first use (cached per isolate).
const authConfigCache = new Map<string, string>();

async function managedAuthConfigId(env: WorkerEnv, toolkit: string): Promise<string> {
  // Pinned auth configs, e.g. one with your own OAuth app when Composio's managed app isn't wanted.
  const override = toolkit === 'gmail' ? env.COMPOSIO_GMAIL_AUTH_CONFIG_ID : toolkit === 'notion' ? env.COMPOSIO_NOTION_AUTH_CONFIG_ID : undefined;
  if (override) return override.trim();
  const cached = authConfigCache.get(toolkit);
  if (cached) return cached;

  const list = await call<{ items?: Array<{ id: string; status?: string; is_composio_managed?: boolean; toolkit?: { slug?: string } }> }>(
    env,
    'GET',
    `/auth_configs?toolkit_slug=${encodeURIComponent(toolkit)}&is_composio_managed=true`,
  );
  let id = (list.items || []).find(
    (a) => a.is_composio_managed !== false && a.status !== 'DISABLED' && (!a.toolkit?.slug || a.toolkit.slug === toolkit),
  )?.id;
  if (!id) {
    const created = await call<{ auth_config?: { id?: string } }>(env, 'POST', '/auth_configs', {
      toolkit: { slug: toolkit },
      auth_config: { type: 'use_composio_managed_auth' },
    });
    id = created.auth_config?.id;
  }
  if (!id) throw new Error(`Composio: no auth config for ${toolkit}`);
  authConfigCache.set(toolkit, id);
  return id;
}

/** Starts a connection for a Naiwa user; the user finishes it at redirectUrl. */
export async function startLink(
  env: WorkerEnv,
  kind: ConnectorKind,
  userId: string,
  callbackUrl: string,
): Promise<{ accountId: string; redirectUrl: string }> {
  const toolkit = COMPOSIO_TOOLKIT[kind];
  if (!toolkit) throw new Error(`${kind} is not a Composio connector`);
  const res = await call<{ connected_account_id: string; redirect_url: string }>(env, 'POST', '/connected_accounts/link', {
    auth_config_id: await managedAuthConfigId(env, toolkit),
    user_id: userId,
    callback_url: callbackUrl,
  });
  return { accountId: res.connected_account_id, redirectUrl: res.redirect_url };
}

export async function getAccount(env: WorkerEnv, accountId: string): Promise<{ status: string; email: string | null }> {
  const res = await call<Record<string, unknown>>(env, 'GET', `/connected_accounts/${encodeURIComponent(accountId)}`);
  const params = (res.params || {}) as Record<string, unknown>;
  const state = ((res.state as Record<string, unknown>)?.val || {}) as Record<string, unknown>;
  const email = [params.email, state.email, res.alias, res.word_id].find((v) => typeof v === 'string' && v.includes('@'));
  return { status: String(res.status || ''), email: (email as string) || null };
}

export async function deleteAccount(env: WorkerEnv, accountId: string): Promise<void> {
  await call(env, 'DELETE', `/connected_accounts/${encodeURIComponent(accountId)}`).catch(() => {});
}

export async function runTool(
  env: WorkerEnv,
  userId: string,
  accountId: string,
  slug: string,
  args: Record<string, unknown>,
  /** Toolkit version the caller's schema came from; 'latest' for hand-written calls. */
  version = 'latest',
): Promise<unknown> {
  const res = await call<{ data: unknown; successful: boolean; error: string | null }>(
    env,
    'POST',
    `/tools/execute/${slug}`,
    { connected_account_id: accountId, user_id: userId, arguments: args, version },
  );
  if (!res.successful) throw new Error(res.error || `${slug} failed`);
  return res.data;
}

/** A provider REST call made with the user's Composio-held token. */
export interface ProxyAuth {
  env: WorkerEnv;
  accountId: string;
}

export async function proxyFetch(
  auth: ProxyAuth,
  url: string,
  init: { method?: string; headers?: Record<string, string>; body?: string },
): Promise<{ status: number; data: unknown }> {
  const u = new URL(url);
  const parameters: Array<{ name: string; value: string; type: 'header' | 'query' }> = [];
  u.searchParams.forEach((value, name) => parameters.push({ name, value, type: 'query' }));
  for (const [name, value] of Object.entries(init.headers || {})) {
    if (!/^(authorization|accept|content-type)$/i.test(name)) parameters.push({ name, value, type: 'header' });
  }
  const res = await call<{ status: number; data: unknown }>(auth.env, 'POST', '/tools/execute/proxy', {
    connected_account_id: auth.accountId,
    endpoint: `${u.origin}${u.pathname}`,
    method: init.method || 'GET',
    parameters,
    body: init.body ? JSON.parse(init.body) : undefined,
  });
  return { status: Number(res.status) || 200, data: res.data };
}

/** Reduces GMAIL_FETCH_EMAILS output to what the model needs; tolerant of shape changes. */
export function slimGmailList(data: unknown): unknown {
  const messages = ((data as { messages?: unknown[] })?.messages || []) as Array<Record<string, unknown>>;
  if (!Array.isArray(messages) || messages.length === 0) return data;
  return messages.map((m) => {
    const preview = (m.preview || {}) as { body?: string; subject?: string };
    return {
      id: m.messageId ?? m.id,
      threadId: m.threadId,
      from: m.sender ?? m.from,
      subject: m.subject ?? preview.subject,
      date: m.messageTimestamp ?? m.date,
      snippet: String(preview.body ?? m.snippet ?? m.messageText ?? '').slice(0, 300),
      unread: Array.isArray(m.labelIds) ? (m.labelIds as string[]).includes('UNREAD') : undefined,
    };
  });
}

export function slimGmailMessage(data: unknown): unknown {
  const m = (data || {}) as Record<string, unknown>;
  const text = m.messageText ?? (m.preview as { body?: string } | undefined)?.body ?? '';
  if (!text && !m.subject) return truncateJson(data, 8000);
  return {
    id: m.messageId ?? m.id,
    threadId: m.threadId,
    from: m.sender ?? m.from,
    to: m.to,
    subject: m.subject,
    date: m.messageTimestamp ?? m.date,
    body: String(text).slice(0, 8000),
  };
}

export function truncateJson(value: unknown, max: number): unknown {
  const s = JSON.stringify(value);
  return s && s.length > max ? `${s.slice(0, max)}…(truncated)` : value;
}
