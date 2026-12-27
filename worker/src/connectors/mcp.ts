import { VERSION } from '../version';
import type { McpToolInfo } from './store';

/**
 * Minimal MCP client over the Streamable HTTP transport (spec 2025-06-18), enough for
 * initialize → tools/list → tools/call from a Worker. Remote servers only: stdio / localhost
 * servers can't be reached from the cloud.
 */

const PROTOCOL_VERSION = '2025-06-18';

export class McpAuthRequired extends Error {
  constructor(public wwwAuthenticate: string) {
    super('MCP server requires sign-in');
  }
}

export class McpSession {
  private sessionId: string | null = null;
  private protocolVersion = PROTOCOL_VERSION;
  private nextId = 1;
  private ready: Promise<void> | null = null;

  constructor(
    private url: string,
    private accessToken: string | null,
  ) {}

  private async post(body: Record<string, unknown>): Promise<Response> {
    const headers: Record<string, string> = {
      'Content-Type': 'application/json',
      Accept: 'application/json, text/event-stream',
      'MCP-Protocol-Version': this.protocolVersion,
    };
    if (this.accessToken) headers.Authorization = `Bearer ${this.accessToken}`;
    if (this.sessionId) headers['Mcp-Session-Id'] = this.sessionId;
    const res = await fetch(this.url, { method: 'POST', headers, body: JSON.stringify(body) });
    if (res.status === 401) throw new McpAuthRequired(res.headers.get('WWW-Authenticate') || '');
    const sid = res.headers.get('Mcp-Session-Id');
    if (sid) this.sessionId = sid;
    return res;
  }

  private async request(method: string, params: Record<string, unknown>): Promise<Record<string, unknown>> {
    const id = this.nextId++;
    const res = await this.post({ jsonrpc: '2.0', id, method, params });
    if (!res.ok) {
      const text = await res.text().catch(() => '');
      throw new Error(`MCP ${method} failed (HTTP ${res.status}): ${text.slice(0, 200)}`);
    }
    const message = (res.headers.get('Content-Type') || '').includes('text/event-stream')
      ? await readSseResponse(res, id)
      : ((await res.json()) as Record<string, unknown>);
    if (message.error) {
      const e = message.error as { message?: string; code?: number };
      throw new Error(`MCP ${method} error: ${e.message || JSON.stringify(e)}`);
    }
    return (message.result ?? {}) as Record<string, unknown>;
  }

  private async notify(method: string): Promise<void> {
    const res = await this.post({ jsonrpc: '2.0', method });
    await res.body?.cancel().catch(() => {});
  }

  initialize(): Promise<void> {
    this.ready ??= (async () => {
      const result = await this.request('initialize', {
        protocolVersion: PROTOCOL_VERSION,
        capabilities: {},
        clientInfo: { name: 'Naiwa', version: VERSION },
      });
      if (typeof result.protocolVersion === 'string') this.protocolVersion = result.protocolVersion;
      await this.notify('notifications/initialized');
    })();
    return this.ready;
  }

  async listTools(): Promise<McpToolInfo[]> {
    await this.initialize();
    const tools: McpToolInfo[] = [];
    let cursor: string | undefined;
    for (let page = 0; page < 5; page++) {
      const result = await this.request('tools/list', cursor ? { cursor } : {});
      for (const t of (result.tools as Array<Record<string, unknown>>) || []) {
        const name = String(t.name || '');
        if (!name) continue;
        const annotations = (t.annotations || {}) as { readOnlyHint?: boolean };
        tools.push({
          name,
          description: String(t.description || t.title || name).slice(0, 600),
          inputSchema: (t.inputSchema as Record<string, unknown>) || { type: 'object', properties: {} },
          readOnly: annotations.readOnlyHint ?? /^(get|list|search|read|fetch|query|find|retrieve|describe|view|show|lookup|ask|check|count|summari[sz]e)[_-]?/i.test(name),
        });
      }
      cursor = typeof result.nextCursor === 'string' ? result.nextCursor : undefined;
      if (!cursor) break;
    }
    return tools;
  }

  async callTool(name: string, args: Record<string, unknown>): Promise<{ text: string; isError: boolean; structured?: unknown }> {
    await this.initialize();
    const result = await this.request('tools/call', { name, arguments: args });
    const parts = (result.content as Array<Record<string, unknown>>) || [];
    const text = parts
      .map((p) =>
        p.type === 'text'
          ? String(p.text ?? '')
          : p.type === 'resource' && p.resource && typeof (p.resource as { text?: string }).text === 'string'
            ? String((p.resource as { text: string }).text)
            : `[${String(p.type)} content]`,
      )
      .join('\n');
    return { text: text.slice(0, 12_000), isError: Boolean(result.isError), structured: result.structuredContent };
  }
}

async function readSseResponse(res: Response, id: number): Promise<Record<string, unknown>> {
  const reader = res.body!.getReader();
  const decoder = new TextDecoder();
  let buffer = '';
  let data = '';
  try {
    while (true) {
      const { done, value } = await reader.read();
      if (done) break;
      buffer += decoder.decode(value, { stream: true });
      const lines = buffer.split(/\r?\n/);
      buffer = lines.pop() ?? '';
      for (const line of lines) {
        if (line.startsWith('data:')) {
          data += (data ? '\n' : '') + line.slice(5).trimStart();
        } else if (line === '' && data) {
          try {
            const msg = JSON.parse(data) as Record<string, unknown>;
            if (msg.id === id && ('result' in msg || 'error' in msg)) return msg;
          } catch {
            // ignore malformed events
          }
          data = '';
        }
      }
    }
  } finally {
    reader.cancel().catch(() => {});
  }
  if (data) return JSON.parse(data) as Record<string, unknown>;
  throw new Error('MCP stream ended without a response');
}

// ---------------------------------------------------------------------------
// OAuth discovery (RFC 9728 protected resource metadata → RFC 8414 AS metadata → RFC 7591 DCR)

export interface McpAuthPlan {
  authorizationEndpoint: string;
  tokenEndpoint: string;
  registrationEndpoint: string | null;
  scopes: string[];
  resource: string;
}

async function getJson(url: string): Promise<Record<string, unknown> | null> {
  try {
    const res = await fetch(url, { headers: { Accept: 'application/json', 'MCP-Protocol-Version': PROTOCOL_VERSION } });
    if (!res.ok) return null;
    return (await res.json()) as Record<string, unknown>;
  } catch {
    return null;
  }
}

export async function discoverMcpAuth(mcpUrl: string, wwwAuthenticate: string): Promise<McpAuthPlan> {
  const u = new URL(mcpUrl);
  const path = u.pathname === '/' ? '' : u.pathname.replace(/\/+$/, '');

  const hinted = wwwAuthenticate.match(/resource_metadata="([^"]+)"/)?.[1];
  const resourceCandidates = [
    hinted,
    `${u.origin}/.well-known/oauth-protected-resource${path}`,
    `${u.origin}/.well-known/oauth-protected-resource`,
  ].filter(Boolean) as string[];

  let resourceMeta: Record<string, unknown> | null = null;
  for (const c of resourceCandidates) {
    resourceMeta = await getJson(c);
    if (resourceMeta) break;
  }

  const issuer = ((resourceMeta?.authorization_servers as string[] | undefined)?.[0] || u.origin).replace(/\/+$/, '');
  const iu = new URL(issuer);
  const ipath = iu.pathname === '/' ? '' : iu.pathname;
  const asCandidates = ipath
    ? [
        `${iu.origin}/.well-known/oauth-authorization-server${ipath}`,
        `${iu.origin}/.well-known/openid-configuration${ipath}`,
        `${issuer}/.well-known/openid-configuration`,
      ]
    : [`${iu.origin}/.well-known/oauth-authorization-server`, `${iu.origin}/.well-known/openid-configuration`];

  let asMeta: Record<string, unknown> | null = null;
  for (const c of asCandidates) {
    asMeta = await getJson(c);
    if (asMeta) break;
  }

  // Servers on the 2025-03-26 spec without metadata use default paths on the MCP origin.
  const fallback = !asMeta;
  return {
    authorizationEndpoint: String(asMeta?.authorization_endpoint || `${iu.origin}/authorize`),
    tokenEndpoint: String(asMeta?.token_endpoint || `${iu.origin}/token`),
    registrationEndpoint: asMeta?.registration_endpoint
      ? String(asMeta.registration_endpoint)
      : fallback
        ? `${iu.origin}/register`
        : null,
    scopes: ((resourceMeta?.scopes_supported as string[] | undefined) || []).slice(0, 20),
    resource: String(resourceMeta?.resource || mcpUrl),
  };
}

export async function registerMcpClient(
  registrationEndpoint: string,
  redirectUri: string,
): Promise<{ clientId: string; clientSecret?: string }> {
  const res = await fetch(registrationEndpoint, {
    method: 'POST',
    headers: { 'Content-Type': 'application/json', Accept: 'application/json' },
    body: JSON.stringify({
      client_name: 'Naiwa',
      redirect_uris: [redirectUri],
      grant_types: ['authorization_code', 'refresh_token'],
      response_types: ['code'],
      token_endpoint_auth_method: 'none',
    }),
  });
  const json = (await res.json().catch(() => ({}))) as { client_id?: string; client_secret?: string; error_description?: string };
  if (!res.ok || !json.client_id) {
    throw new Error(`This server didn't accept Naiwa's client registration (${json.error_description || `HTTP ${res.status}`}). Paste an access token instead.`);
  }
  return { clientId: json.client_id, clientSecret: json.client_secret };
}

// ---------------------------------------------------------------------------
// JSON Schema → the subset every provider accepts (Gemini is the strictest).

const SCHEMA_KEYS = new Set([
  'type', 'description', 'properties', 'items', 'required', 'enum', 'format', 'nullable',
  'minimum', 'maximum', 'minItems', 'maxItems',
]);

export function sanitizeSchema(schema: unknown, depth = 0): Record<string, unknown> {
  if (!schema || typeof schema !== 'object' || depth > 6) return { type: 'string' };
  const src = schema as Record<string, unknown>;
  const out: Record<string, unknown> = {};

  let type = src.type;
  if (Array.isArray(type)) {
    const nonNull = type.filter((t) => t !== 'null');
    if (nonNull.length < type.length) out.nullable = true;
    type = nonNull[0] ?? 'string';
  }
  if (!type) {
    const alt = (src.anyOf || src.oneOf) as unknown[] | undefined;
    if (Array.isArray(alt) && alt.length) return sanitizeSchema(alt.find((a) => (a as { type?: string })?.type !== 'null') ?? alt[0], depth + 1);
    type = src.properties ? 'object' : 'string';
  }
  out.type = type;

  for (const [k, v] of Object.entries(src)) {
    if (!SCHEMA_KEYS.has(k) || k === 'type' || k === 'properties' || k === 'items') continue;
    if (k === 'enum' && Array.isArray(v)) out.enum = v.filter((x) => typeof x === 'string');
    else if (k === 'description') out.description = String(v).slice(0, 400);
    else out[k] = v;
  }
  if (Array.isArray(out.enum) && (out.enum as unknown[]).length === 0) delete out.enum;
  if (out.format && !['date-time', 'enum'].includes(String(out.format))) delete out.format;

  if (type === 'object') {
    const props: Record<string, unknown> = {};
    for (const [k, v] of Object.entries((src.properties as Record<string, unknown>) || {})) props[k] = sanitizeSchema(v, depth + 1);
    out.properties = props;
    if (Array.isArray(out.required)) out.required = (out.required as string[]).filter((r) => r in props);
  }
  if (type === 'array') out.items = sanitizeSchema(src.items ?? { type: 'string' }, depth + 1);
  return out;
}
