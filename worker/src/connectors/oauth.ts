import { generateRandomBase64Url, sha256Base64Url } from '../oauth';
import type { WorkerEnv } from '../types';
import type { Connector, ConnectorSecrets, ConnectorStore } from './store';

/**
 * OAuth for connectors (authorization code + PKCE). One callback serves every provider:
 *   {origin}/api/connectors/oauth/callback
 * Register that redirect URI on the Google Cloud OAuth client and the Microsoft Entra app.
 */
export const CALLBACK_PATH = '/api/connectors/oauth/callback';

export const GOOGLE_CALENDAR_SCOPES = 'openid email https://www.googleapis.com/auth/calendar.events';
export const OUTLOOK_SCOPES = 'offline_access openid email User.Read Mail.Read Mail.Send Calendars.ReadWrite';

const GOOGLE_TOKEN = 'https://oauth2.googleapis.com/token';
const MS_AUTHORIZE = 'https://login.microsoftonline.com/common/oauth2/v2.0/authorize';
const MS_TOKEN = 'https://login.microsoftonline.com/common/oauth2/v2.0/token';

export class ReconnectNeeded extends Error {}

export function googleConfigured(env: WorkerEnv): boolean {
  return Boolean(env.GOOGLE_CLIENT_ID && env.GOOGLE_CLIENT_SECRET);
}

export function outlookConfigured(env: WorkerEnv): boolean {
  return Boolean(env.MS_CLIENT_ID && env.MS_CLIENT_SECRET);
}

export async function pkce(): Promise<{ verifier: string; challenge: string }> {
  const verifier = generateRandomBase64Url(32);
  return { verifier, challenge: await sha256Base64Url(verifier) };
}

/** Sign-in URL for a Google Calendar or Outlook connector row. */
export async function providerAuthUrl(
  env: WorkerEnv,
  cstore: ConnectorStore,
  connector: Connector,
  origin: string,
): Promise<string> {
  const { verifier, challenge } = await pkce();
  const state = await cstore.createState(connector.userId, connector.id, verifier);
  const redirectUri = `${origin}${CALLBACK_PATH}`;

  if (connector.kind === 'google_calendar') {
    const url = new URL('https://accounts.google.com/o/oauth2/v2/auth');
    url.searchParams.set('client_id', (env.GOOGLE_CLIENT_ID || '').trim());
    url.searchParams.set('redirect_uri', redirectUri);
    url.searchParams.set('response_type', 'code');
    url.searchParams.set('scope', GOOGLE_CALENDAR_SCOPES);
    url.searchParams.set('access_type', 'offline');
    url.searchParams.set('include_granted_scopes', 'true');
    // consent: Google only returns a refresh token on the consent screen.
    url.searchParams.set('prompt', 'consent select_account');
    url.searchParams.set('state', state);
    url.searchParams.set('code_challenge', challenge);
    url.searchParams.set('code_challenge_method', 'S256');
    return url.toString();
  }

  if (connector.kind === 'outlook') {
    const url = new URL(MS_AUTHORIZE);
    url.searchParams.set('client_id', (env.MS_CLIENT_ID || '').trim());
    url.searchParams.set('redirect_uri', redirectUri);
    url.searchParams.set('response_type', 'code');
    url.searchParams.set('response_mode', 'query');
    url.searchParams.set('scope', OUTLOOK_SCOPES);
    url.searchParams.set('prompt', 'select_account');
    url.searchParams.set('state', state);
    url.searchParams.set('code_challenge', challenge);
    url.searchParams.set('code_challenge_method', 'S256');
    return url.toString();
  }

  throw new Error(`No OAuth sign-in for ${connector.kind}`);
}

interface TokenResponse {
  access_token?: string;
  refresh_token?: string;
  expires_in?: number;
  error?: string;
  error_description?: string;
}

async function postToken(endpoint: string, form: Record<string, string>): Promise<TokenResponse> {
  const res = await fetch(endpoint, {
    method: 'POST',
    headers: { 'Content-Type': 'application/x-www-form-urlencoded', Accept: 'application/json' },
    body: new URLSearchParams(form),
  });
  const json = (await res.json().catch(() => ({}))) as TokenResponse;
  if (!res.ok || !json.access_token) {
    const reason = json.error_description || json.error || `HTTP ${res.status}`;
    const err = json.error === 'invalid_grant' ? new ReconnectNeeded(reason) : new Error(`Token request failed: ${reason}`);
    throw err;
  }
  return json;
}

function toSecrets(t: TokenResponse, previous: ConnectorSecrets = {}): ConnectorSecrets {
  return {
    ...previous,
    accessToken: t.access_token,
    // Google omits refresh_token on refresh; Microsoft rotates it.
    refreshToken: t.refresh_token || previous.refreshToken,
    expiresAt: t.expires_in ? Date.now() + t.expires_in * 1000 : undefined,
  };
}

/** Code exchange for Google Calendar / Outlook; returns tokens and the account label. */
export async function exchangeProviderCode(
  env: WorkerEnv,
  connector: Connector,
  code: string,
  verifier: string,
  origin: string,
): Promise<{ secrets: ConnectorSecrets; label: string }> {
  const redirectUri = `${origin}${CALLBACK_PATH}`;
  if (connector.kind === 'google_calendar') {
    const t = await postToken(GOOGLE_TOKEN, {
      grant_type: 'authorization_code',
      code,
      redirect_uri: redirectUri,
      client_id: (env.GOOGLE_CLIENT_ID || '').trim(),
      client_secret: (env.GOOGLE_CLIENT_SECRET || '').trim(),
      code_verifier: verifier,
    });
    const me = await fetch('https://openidconnect.googleapis.com/v1/userinfo', {
      headers: { Authorization: `Bearer ${t.access_token}` },
    }).then((r) => (r.ok ? (r.json() as Promise<{ email?: string }>) : {}));
    return { secrets: toSecrets(t), label: (me as { email?: string }).email || 'Google Calendar' };
  }
  if (connector.kind === 'outlook') {
    const t = await postToken(MS_TOKEN, {
      grant_type: 'authorization_code',
      code,
      redirect_uri: redirectUri,
      client_id: (env.MS_CLIENT_ID || '').trim(),
      client_secret: (env.MS_CLIENT_SECRET || '').trim(),
      code_verifier: verifier,
      scope: OUTLOOK_SCOPES,
    });
    const me = (await fetch('https://graph.microsoft.com/v1.0/me?$select=mail,userPrincipalName', {
      headers: { Authorization: `Bearer ${t.access_token}` },
    }).then((r) => (r.ok ? r.json() : {}))) as { mail?: string; userPrincipalName?: string };
    return { secrets: toSecrets(t), label: me.mail || me.userPrincipalName || 'Outlook' };
  }
  throw new Error(`No OAuth exchange for ${connector.kind}`);
}

/** Code exchange against an MCP server's own authorization server (client from dynamic registration). */
export async function exchangeMcpCode(
  connector: Connector,
  secrets: ConnectorSecrets,
  code: string,
  verifier: string,
  origin: string,
): Promise<ConnectorSecrets> {
  if (!connector.config.tokenEndpoint || !secrets.clientId) throw new Error('MCP sign-in is missing its client registration.');
  const form: Record<string, string> = {
    grant_type: 'authorization_code',
    code,
    redirect_uri: `${origin}${CALLBACK_PATH}`,
    client_id: secrets.clientId,
    code_verifier: verifier,
  };
  if (connector.config.resource) form.resource = connector.config.resource;
  if (secrets.clientSecret) form.client_secret = secrets.clientSecret;
  return toSecrets(await postToken(connector.config.tokenEndpoint, form), secrets);
}

/**
 * A usable access token, refreshed when it's about to expire. A dead refresh token marks the
 * connector as needing a reconnect and throws ReconnectNeeded.
 */
export async function getAccessToken(env: WorkerEnv, cstore: ConnectorStore, connector: Connector): Promise<string> {
  const secrets = await cstore.getSecrets(connector.userId, connector.id);
  if (!secrets.accessToken) throw new ReconnectNeeded(`${connector.label} is not signed in.`);
  if (!secrets.expiresAt || secrets.expiresAt > Date.now() + 60_000) return secrets.accessToken;
  if (!secrets.refreshToken) {
    // Static tokens (pasted MCP keys) have no expiry; an OAuth one without refresh just has to be retried.
    return secrets.accessToken;
  }

  try {
    let t: TokenResponse;
    if (connector.kind === 'google_calendar') {
      t = await postToken(GOOGLE_TOKEN, {
        grant_type: 'refresh_token',
        refresh_token: secrets.refreshToken,
        client_id: (env.GOOGLE_CLIENT_ID || '').trim(),
        client_secret: (env.GOOGLE_CLIENT_SECRET || '').trim(),
      });
    } else if (connector.kind === 'outlook') {
      t = await postToken(MS_TOKEN, {
        grant_type: 'refresh_token',
        refresh_token: secrets.refreshToken,
        client_id: (env.MS_CLIENT_ID || '').trim(),
        client_secret: (env.MS_CLIENT_SECRET || '').trim(),
        scope: OUTLOOK_SCOPES,
      });
    } else if (connector.kind === 'mcp' && connector.config.tokenEndpoint && secrets.clientId) {
      const form: Record<string, string> = {
        grant_type: 'refresh_token',
        refresh_token: secrets.refreshToken,
        client_id: secrets.clientId,
      };
      if (connector.config.resource) form.resource = connector.config.resource;
      if (secrets.clientSecret) form.client_secret = secrets.clientSecret;
      t = await postToken(connector.config.tokenEndpoint, form);
    } else {
      return secrets.accessToken;
    }
    const next = toSecrets(t, secrets);
    await cstore.update(connector.userId, connector.id, { secrets: next });
    return next.accessToken!;
  } catch (err) {
    if (err instanceof ReconnectNeeded) {
      await cstore.update(connector.userId, connector.id, {
        status: 'error',
        config: { ...connector.config, error: 'Sign-in expired. Reconnect in Settings → Connectors.' },
      });
    }
    throw err;
  }
}
