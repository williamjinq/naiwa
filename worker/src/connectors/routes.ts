import { tr, userLang, type Lang } from '../i18n';
import { Hono } from 'hono';
import type { D1AgentStore } from '../d1Store';
import type { UserProfile, WorkerEnv } from '../types';
import { CONNECTOR_CATALOG, connectorAvailability, connectorName, SUGGEST_DISMISSED_KEY } from './catalog';
import { COMPOSIO_TOOLKIT, composioConfigured, deleteAccount, getAccount, proxyFetch, startLink } from './composio';
import { discoverMcpAuth, McpAuthRequired, McpSession, registerMcpClient } from './mcp';
import {
  CALLBACK_PATH,
  exchangeMcpCode,
  exchangeProviderCode,
  getAccessToken,
  pkce,
  providerAuthUrl,
} from './oauth';
import { ConnectorStore, DEVICE_SNAPSHOT_KEY, publicConnector, type Connector, type ConnectorKind, type PendingAction } from './store';
import { routerStub, wakeTask } from '../agent/tasks';
import { TaskStore } from '../agent/taskStore';
import { notionWorkspaceLabel } from './notion';
import { buildToolkit, type DeviceSnapshot } from './toolkit';

type Env = {
  Bindings: WorkerEnv;
  Variables: { store: D1AgentStore; user: UserProfile; sessionToken: string; lang: Lang };
};

/** Public (no session): the OAuth provider redirects the browser here. */
export const CONNECTOR_PUBLIC_PATHS = [CALLBACK_PATH];

const APP_SCHEME = 'naiwa';

export const connectorRoutes = new Hono<Env>();

const cs = (env: WorkerEnv) => new ConnectorStore(env.DB, env);

const availability = connectorAvailability;

connectorRoutes.get('/connectors', async (c) => {
  const user = c.get('user');
  const [connectors, snapshotRaw] = await Promise.all([
    cs(c.env).list(user.id),
    c.get('store').getUserValue(user.id, DEVICE_SNAPSHOT_KEY),
  ]);
  let device: DeviceSnapshot | null = null;
  try {
    device = snapshotRaw ? (JSON.parse(snapshotRaw) as DeviceSnapshot) : null;
  } catch {}
  return c.json({
    connectors: connectors.filter((x) => x.status !== 'pending').map(publicConnector),
    available: availability(c.env),
    // Every one-tap app, so the app can list new ones without an update.
    catalog: CONNECTOR_CATALOG.map(({ useFor: _useFor, blurbEn, ...entry }) => ({ ...entry, blurb: tr(c.get('lang'), entry.blurb, blurbEn) })),
    secretsReady: cs(c.env).canStoreSecrets,
    device: device
      ? {
          capturedAt: device.capturedAt,
          calendar: Boolean(device.calendar),
          reminders: Boolean(device.reminders),
          health: Boolean(device.health),
        }
      : null,
  });
});

/**
 * Starts connecting an app. Returns { connector, authUrl? }: when authUrl is set the app opens it in
 * ASWebAuthenticationSession and waits for naiwa://connector?status=…
 */
connectorRoutes.post('/connectors/:kind/connect', async (c) => {
  const user = c.get('user');
  const kind = c.req.param('kind') as ConnectorKind;
  const store = cs(c.env);
  const origin = new URL(c.req.url).origin;
  if (!(kind in availability(c.env))) return c.json({ error: `Unknown connector ${kind}` }, 400);
  if (!availability(c.env)[kind]) return c.json({ error: `${kind} isn't configured on this server yet.` }, 503);
  if (!store.canStoreSecrets) return c.json({ error: 'CONNECTOR_SECRET is not set on the worker.' }, 503);

  await store.removePending(user.id, kind);

  try {
    if (kind in COMPOSIO_TOOLKIT) {
      // Several accounts per app (work + personal Gmail, …): each sign-in adds one. `replace` names
      // the account being reconnected; it's dropped once the new sign-in succeeds, as is any
      // existing connection to the same address (see finishConnect).
      const body = (await c.req.json().catch(() => ({}))) as { replace?: string };
      const replace = body.replace ? await store.get(user.id, body.replace) : null;
      const replaces = replace && replace.kind === kind ? replace.id : undefined;
      const label = connectorName(kind);
      const connector = await store.create(user.id, { kind, label, config: { replaces } });
      if (composioConfigured(c.env)) {
        const state = await store.createState(user.id, connector.id, '-');
        const link = await startLink(c.env, kind, user.id, `${origin}${CALLBACK_PATH}?state=${encodeURIComponent(state)}`);
        await store.update(user.id, connector.id, { config: { composioAccountId: link.accountId, replaces } });
        return c.json({ connector: publicConnector(connector), authUrl: link.redirectUrl });
      }
      // Fallback without Composio: our own Google / Microsoft OAuth client.
      return c.json({ connector: publicConnector(connector), authUrl: await providerAuthUrl(c.env, store, connector, origin) });
    }

    // MCP: try the server as-is (public or with a pasted token); on 401 run its OAuth.
    const body = (await c.req.json().catch(() => ({}))) as { url?: string; name?: string; token?: string };
    const url = (body.url || '').trim();
    if (!/^https:\/\/[^\s]+$/i.test(url)) return c.json({ error: 'Enter the server\'s https:// MCP URL.' }, 400);
    const label = (body.name || '').trim().slice(0, 40) || new URL(url).hostname.replace(/^(www|mcp)\./, '');
    const pasted = (body.token || '').trim();
    const connector = await store.create(user.id, { kind: 'mcp', label, config: { url } });

    try {
      const tools = await new McpSession(url, pasted || null).listTools();
      if (pasted) await store.update(user.id, connector.id, { secrets: { accessToken: pasted } });
      await store.update(user.id, connector.id, { status: 'active', config: { url, tools } });
      return c.json({ connector: publicConnector({ ...connector, status: 'active', config: { url, tools } }) });
    } catch (err) {
      if (!(err instanceof McpAuthRequired)) throw err;
      if (pasted) throw new Error('The server rejected that token.');
      const plan = await discoverMcpAuth(url, err.wwwAuthenticate);
      if (!plan.registrationEndpoint) throw new Error("This server needs a pre-registered OAuth client. Paste an access token instead.");
      const client = await registerMcpClient(plan.registrationEndpoint, `${origin}${CALLBACK_PATH}`);
      await store.update(user.id, connector.id, {
        config: { url, tokenEndpoint: plan.tokenEndpoint, resource: plan.resource },
        secrets: { clientId: client.clientId, clientSecret: client.clientSecret },
      });
      const { verifier, challenge } = await pkce();
      const state = await store.createState(user.id, connector.id, verifier);
      const auth = new URL(plan.authorizationEndpoint);
      auth.searchParams.set('response_type', 'code');
      auth.searchParams.set('client_id', client.clientId);
      auth.searchParams.set('redirect_uri', `${origin}${CALLBACK_PATH}`);
      auth.searchParams.set('state', state);
      auth.searchParams.set('code_challenge', challenge);
      auth.searchParams.set('code_challenge_method', 'S256');
      auth.searchParams.set('resource', plan.resource);
      if (plan.scopes.length) auth.searchParams.set('scope', plan.scopes.join(' '));
      return c.json({ connector: publicConnector(connector), authUrl: auth.toString() });
    }
  } catch (err) {
    await store.removePending(user.id, kind);
    return c.json({ error: err instanceof Error ? err.message : String(err) }, 502);
  }
});

/** "Not now" on a suggestion card: Naiwa doesn't suggest this app again for a week. */
connectorRoutes.post('/connectors/:kind/dismiss-suggestion', async (c) => {
  const user = c.get('user');
  const store = c.get('store');
  let dismissed: Record<string, string> = {};
  try {
    dismissed = JSON.parse((await store.getUserValue(user.id, SUGGEST_DISMISSED_KEY)) || '{}') as Record<string, string>;
  } catch {}
  dismissed[c.req.param('kind')] = new Date().toISOString();
  await store.setUserValue(user.id, SUGGEST_DISMISSED_KEY, JSON.stringify(dismissed));
  return c.json({ ok: true });
});

connectorRoutes.get('/connectors/oauth/callback', async (c) => {
  const store = cs(c.env);
  const origin = new URL(c.req.url).origin;
  const back = (params: Record<string, string>) => c.redirect(`${APP_SCHEME}://connector?${new URLSearchParams(params)}`);

  const saved = await store.consumeState(c.req.query('state') || '');
  if (!saved) return back({ status: 'error', error: 'This sign-in link expired. Try connecting again.' });
  const connector = await store.get(saved.userId, saved.connectorId);
  if (!connector) return back({ status: 'error', error: 'Connector not found.' });

  const fail = async (message: string) => {
    await store.remove(saved.userId, connector.id);
    return back({ status: 'error', kind: connector.kind, error: message.slice(0, 200) });
  };

  const providerError = c.req.query('error_description') || c.req.query('error');
  if (providerError) return fail(providerError);

  try {
    if (connector.config.composioAccountId) {
      return await finishComposio(c.env, store, connector, back, fail);
    }
    const code = c.req.query('code') || '';
    if (!code) return fail('Missing authorization code.');

    if (connector.kind === 'mcp') {
      const prev = await store.getSecrets(saved.userId, connector.id);
      const secrets = await exchangeMcpCode(connector, prev, code, saved.codeVerifier, origin);
      const tools = await new McpSession(connector.config.url!, secrets.accessToken!).listTools();
      await store.update(saved.userId, connector.id, { status: 'active', secrets, config: { ...connector.config, tools, error: undefined } });
    } else {
      const { secrets, label } = await exchangeProviderCode(c.env, connector, code, saved.codeVerifier, origin);
      await store.update(saved.userId, connector.id, { status: 'active', label, secrets, config: {} });
      await finishConnect(c.env, store, { ...connector, label });
    }
    return back({ status: 'ok', kind: connector.kind });
  } catch (err) {
    return fail(err instanceof Error ? err.message : String(err));
  }
});

async function finishComposio(
  env: WorkerEnv,
  store: ConnectorStore,
  connector: Connector,
  back: (p: Record<string, string>) => Response,
  fail: (m: string) => Promise<Response>,
): Promise<Response> {
  const accountId = connector.config.composioAccountId!;
  // Composio may still be finishing the token exchange when it redirects.
  for (let i = 0; i < 4; i++) {
    const account = await getAccount(env, accountId);
    if (account.status === 'ACTIVE') {
      const label = account.email || (await accountEmail(env, connector, accountId)) || connector.label;
      await store.update(connector.userId, connector.id, { status: 'active', label, config: { composioAccountId: accountId } });
      await finishConnect(env, store, { ...connector, label });
      return back({ status: 'ok', kind: connector.kind });
    }
    if (account.status === 'FAILED' || account.status === 'EXPIRED') break;
    await new Promise((r) => setTimeout(r, 1000));
  }
  await deleteAccount(env, accountId);
  return fail('Sign-in did not complete.');
}

/**
 * After a successful sign-in: drops the account it was reconnecting, and any other connection of
 * the same kind to the same account (signing in to a@gmail.com twice keeps one). Labels that are
 * just the app's name ("Slack" when the address is unknown) can't tell accounts apart, so those
 * are only replaced explicitly.
 */
async function finishConnect(env: WorkerEnv, store: ConnectorStore, connector: Connector): Promise<void> {
  const known = connector.label !== connectorName(connector.kind);
  const stale = (await store.list(connector.userId)).filter(
    (x) =>
      x.id !== connector.id &&
      x.kind === connector.kind &&
      (x.id === connector.config.replaces || (known && x.status !== 'pending' && x.label.toLowerCase() === connector.label.toLowerCase())),
  );
  for (const old of stale) {
    if (old.config.composioAccountId) await deleteAccount(env, old.config.composioAccountId);
    await store.remove(connector.userId, old.id);
  }
}

/** The account's address, for the label in the app (best effort). */
async function accountEmail(env: WorkerEnv, connector: Connector, accountId: string): Promise<string | null> {
  try {
    const auth = { env, accountId };
    if (connector.kind === 'google_calendar') {
      const { data } = await proxyFetch(auth, 'https://www.googleapis.com/calendar/v3/calendars/primary', {});
      return ((data as { id?: string })?.id || '').includes('@') ? (data as { id: string }).id : null;
    }
    if (connector.kind === 'outlook') {
      const { data } = await proxyFetch(auth, 'https://graph.microsoft.com/v1.0/me?$select=mail,userPrincipalName', {});
      const me = (data || {}) as { mail?: string; userPrincipalName?: string };
      return me.mail || me.userPrincipalName || null;
    }
    if (connector.kind === 'gmail') {
      const { data } = await proxyFetch(auth, 'https://gmail.googleapis.com/gmail/v1/users/me/profile', {});
      return (data as { emailAddress?: string })?.emailAddress || null;
    }
    if (connector.kind === 'notion') return await notionWorkspaceLabel(auth);
    return await appAccountLabel(auth, connector.kind);
  } catch {}
  return null;
}

/**
 * Apps from apps.ts: who signed in, so two accounts of one app don't both read "Slack". Each
 * lookup is best effort (the app's granted scopes may not allow it); null keeps the app's name.
 */
async function appAccountLabel(auth: { env: WorkerEnv; accountId: string }, kind: string): Promise<string | null> {
  const get = async (url: string, init: { method?: string; body?: string } = {}) =>
    (await proxyFetch(auth, url, { ...init, headers: init.body ? { 'Content-Type': 'application/json' } : {} })).data as Record<string, any> | null;
  const first = async (...tries: Array<() => Promise<unknown>>) => {
    for (const t of tries) {
      const v = await t().catch(() => null);
      if (typeof v === 'string' && v.trim()) return v.trim();
    }
    return null;
  };
  if (kind.startsWith('google_')) {
    return first(
      async () => (await get('https://www.googleapis.com/oauth2/v3/userinfo'))?.email,
      async () => (await get('https://www.googleapis.com/drive/v3/about?fields=user'))?.user?.emailAddress,
    );
  }
  if (kind === 'microsoft_todo' || kind === 'onedrive' || kind === 'onenote') {
    return first(async () => {
      const me = await get('https://graph.microsoft.com/v1.0/me?$select=mail,userPrincipalName');
      return me?.mail || me?.userPrincipalName;
    });
  }
  if (kind === 'slack') {
    return first(async () => {
      const r = await get('https://slack.com/api/auth.test');
      return r?.team && r?.user ? `${r.user} · ${r.team}` : r?.team;
    });
  }
  if (kind === 'github') return first(async () => (await get('https://api.github.com/user'))?.login);
  if (kind === 'linear') {
    return first(async () => (await get('https://api.linear.app/graphql', { method: 'POST', body: JSON.stringify({ query: '{ viewer { email } }' }) }))?.data?.viewer?.email);
  }
  if (kind === 'zoom') return first(async () => (await get('https://api.zoom.us/v2/users/me'))?.email);
  if (kind === 'dropbox') {
    return first(async () => (await get('https://api.dropboxapi.com/2/users/get_current_account', { method: 'POST', body: 'null' }))?.email);
  }
  return null;
}

connectorRoutes.delete('/connectors/:id', async (c) => {
  const user = c.get('user');
  const store = cs(c.env);
  const connector = await store.get(user.id, c.req.param('id'));
  if (!connector) return c.json({ ok: false }, 404);
  if (connector.config.composioAccountId) {
    await deleteAccount(c.env, connector.config.composioAccountId);
  } else if (connector.kind === 'google_calendar') {
    const secrets = await store.getSecrets(user.id, connector.id).catch(() => ({}) as { refreshToken?: string });
    if (secrets.refreshToken) {
      await fetch(`https://oauth2.googleapis.com/revoke?token=${encodeURIComponent(secrets.refreshToken)}`, { method: 'POST' }).catch(() => {});
    }
  }
  await store.remove(user.id, connector.id);
  return c.json({ ok: true });
});

/** Re-reads an MCP server's tool list (after the server added tools). */
connectorRoutes.post('/connectors/:id/refresh', async (c) => {
  const user = c.get('user');
  const store = cs(c.env);
  const connector = await store.get(user.id, c.req.param('id'));
  if (!connector || connector.kind !== 'mcp') return c.json({ error: 'Not an MCP connector' }, 404);
  try {
    const secrets = await store.getSecrets(user.id, connector.id);
    const token = secrets.accessToken ? await getAccessToken(c.env, store, connector) : null;
    const tools = await new McpSession(connector.config.url!, token).listTools();
    const config = { ...connector.config, tools, error: undefined };
    await store.update(user.id, connector.id, { status: 'active', config });
    return c.json({ connector: publicConnector({ ...connector, status: 'active', config }) });
  } catch (err) {
    return c.json({ error: err instanceof Error ? err.message : String(err) }, 502);
  }
});

// iPhone data (EventKit / HealthKit) synced by the app. Each part is null when the user turned it off.
connectorRoutes.put('/device/snapshot', async (c) => {
  const raw = await c.req.text();
  if (raw.length > 400_000) return c.json({ error: 'Snapshot too large' }, 413);
  let body: DeviceSnapshot;
  try {
    body = JSON.parse(raw) as DeviceSnapshot;
  } catch {
    return c.json({ error: 'Invalid JSON' }, 400);
  }
  const snapshot: DeviceSnapshot = {
    capturedAt: new Date().toISOString(),
    calendar: body.calendar?.events ? { events: body.calendar.events.slice(0, 300) } : null,
    reminders: Array.isArray(body.reminders) ? body.reminders.slice(0, 300) : null,
    health: body.health?.days ? { days: body.health.days.slice(0, 31) } : null,
  };
  await c.get('store').setUserValue(c.get('user').id, DEVICE_SNAPSHOT_KEY, JSON.stringify(snapshot));
  return c.json({ ok: true, capturedAt: snapshot.capturedAt });
});

// Approvals ------------------------------------------------------------------

connectorRoutes.get('/actions', async (c) => {
  const user = c.get('user');
  const store = cs(c.env);
  const [actions, always] = await Promise.all([store.listActions(user.id, 30), store.listAlwaysAllowed(user.id)]);
  return c.json({ actions, alwaysAllowed: [...always] });
});

connectorRoutes.post('/actions/:id', async (c) => {
  const user = c.get('user');
  const store = cs(c.env);
  const body = (await c.req.json().catch(() => ({}))) as { decision?: 'approve' | 'always' | 'deny' };
  const action = await store.getAction(user.id, c.req.param('id'));
  if (!action) return c.json({ error: 'Action not found' }, 404);
  if (action.status !== 'pending') return c.json({ action });

  if (body.decision === 'deny') {
    await store.claimAction(user.id, action.id, 'denied');
    if (action.taskId) await actionDecided(c.env, user.id, action, 'denied');
    return c.json({ action: { ...action, status: 'denied' } });
  }
  if (body.decision !== 'approve' && body.decision !== 'always') return c.json({ error: 'decision must be approve, always or deny' }, 400);
  if (!(await store.claimAction(user.id, action.id, 'approved'))) {
    return c.json({ action: await store.getAction(user.id, action.id) });
  }
  if (body.decision === 'always' && action.allowAlways) await store.setAlwaysAllowed(user.id, action.toolKey, true);

  const toolkit = await buildToolkit(user.id, c.get('store'), c.env, { origin: 'chat' });
  const result = await toolkit.runApproved(action.toolKey, action.args);
  const ok = result.event.status !== 'error';
  await store.finishAction(user.id, action.id, ok ? 'approved' : 'failed', JSON.stringify(result.output));
  // A background task waiting on this decision carries on (and reports the outcome itself).
  if (action.taskId) await actionDecided(c.env, user.id, action, ok ? 'approved' : 'failed', result.event.detail);
  const message = await c.get('store').addMessage(user.id, {
    role: 'assistant',
    content: ok
      ? tr(c.get('lang'), `✅ ${action.label}：${result.event.detail}`, `✅ ${action.label}: ${result.event.detail}`)
      : tr(c.get('lang'), `⚠️ ${action.label} 没成功：${result.event.detail}`, `⚠️ ${action.label} didn't work: ${result.event.detail}`),
    toolEvents: [result.event],
  });
  return c.json({ action: { ...action, status: ok ? 'approved' : 'failed' }, message });
});

connectorRoutes.delete('/actions/always/:key', async (c) => {
  await cs(c.env).setAlwaysAllowed(c.get('user').id, decodeURIComponent(c.req.param('key')), false);
  return c.json({ ok: true });
});

/** Records the decision in the task's timeline and wakes the worker waiting on it. */
async function actionDecided(env: WorkerEnv, userId: string, action: PendingAction, status: 'approved' | 'denied' | 'failed', detail = ''): Promise<void> {
  const taskId = action.taskId!;
  const lang = await userLang(env.DB, userId);
  const step = await new TaskStore(env.DB).addStep(taskId, {
    kind: 'approval',
    name: action.toolKey,
    label:
      status === 'approved'
        ? tr(lang, `你批准了：${action.label}`, `You approved: ${action.label}`)
        : status === 'denied'
          ? tr(lang, `你拒绝了：${action.label}`, `You declined: ${action.label}`)
          : tr(lang, `${action.label} 没成功`, `${action.label} didn't work`),
    status: status === 'approved' ? 'done' : 'error',
    detail,
    color: status === 'approved' ? 'mint' : 'blush',
    actionId: action.id,
  });
  await routerStub(env, userId).broadcast({ type: 'task_step', taskId, step }).catch(() => {});
  await wakeTask(env, taskId);
}
