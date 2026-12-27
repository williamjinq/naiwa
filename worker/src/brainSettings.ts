import { tr, type Lang } from './i18n';
import { runModelRound } from './agent/model';
import type { ResolvedBrain } from './llm';
import type { LLMProvider, WorkerEnv } from './types';

/**
 * A user's own model ("自带模型"): the key lives only in D1, encrypted with CONNECTOR_SECRET.
 * The app sends it once and only ever gets a masked hint back.
 */

export const BYO_PROVIDERS = ['openai', 'anthropic', 'gemini'] as const;
export type ByoProvider = (typeof BYO_PROVIDERS)[number];
const ALL_PROVIDERS: LLMProvider[] = ['cloud', 'demo', ...BYO_PROVIDERS];

export function isProvider(v: unknown): v is LLMProvider {
  return typeof v === 'string' && (ALL_PROVIDERS as string[]).includes(v);
}

export function defaultBaseUrl(provider: LLMProvider): string {
  if (provider === 'gemini') return 'https://generativelanguage.googleapis.com/v1beta';
  if (provider === 'anthropic') return 'https://api.anthropic.com';
  return 'https://api.openai.com/v1';
}

/** http(s) URL without a trailing slash, or null when it isn't one. */
export function normalizeBaseUrl(raw: string): string | null {
  const trimmed = raw.trim().replace(/\/+$/, '');
  try {
    const url = new URL(trimmed);
    if (url.protocol !== 'https:' && url.protocol !== 'http:') return null;
    if (url.username || url.password) return null;
    return trimmed;
  } catch {
    return null;
  }
}

/** Where a key gets sent: change either and the old key must not follow. */
export function keyDestination(provider: LLMProvider, baseUrl: string): string {
  try {
    return `${provider}|${new URL(baseUrl).host}`;
  } catch {
    return `${provider}|${baseUrl}`;
  }
}

// Encryption at rest ----------------------------------------------------------

const ENC_PREFIX = 'enc:v1:';

async function boxKey(env: WorkerEnv): Promise<CryptoKey | null> {
  const secret = env.CONNECTOR_SECRET || '';
  if (secret.length < 16) return null;
  const digest = await crypto.subtle.digest('SHA-256', new TextEncoder().encode(`naiwa-llm-key:${secret}`));
  return crypto.subtle.importKey('raw', digest, 'AES-GCM', false, ['encrypt', 'decrypt']);
}

/** AES-GCM when CONNECTOR_SECRET is set (self-hosts without it keep the old plaintext behavior). */
export async function sealApiKey(env: WorkerEnv, plain: string): Promise<string> {
  if (!plain) return '';
  const key = await boxKey(env);
  if (!key) return plain;
  const iv = crypto.getRandomValues(new Uint8Array(12));
  const ct = new Uint8Array(await crypto.subtle.encrypt({ name: 'AES-GCM', iv }, key, new TextEncoder().encode(plain)));
  const out = new Uint8Array(iv.length + ct.length);
  out.set(iv);
  out.set(ct, iv.length);
  let bin = '';
  for (const b of out) bin += String.fromCharCode(b);
  return ENC_PREFIX + btoa(bin);
}

/** Plaintext values from before encryption still read fine; an unreadable one reads as no key. */
export async function openApiKey(env: WorkerEnv, stored: string): Promise<string> {
  if (!stored.startsWith(ENC_PREFIX)) return stored;
  const key = await boxKey(env);
  if (!key) return '';
  try {
    const bytes = Uint8Array.from(atob(stored.slice(ENC_PREFIX.length)), (ch) => ch.charCodeAt(0));
    const plain = await crypto.subtle.decrypt({ name: 'AES-GCM', iv: bytes.slice(0, 12) }, key, bytes.slice(12));
    return new TextDecoder().decode(plain);
  } catch (err) {
    console.warn('llm apiKey decrypt failed', err);
    return '';
  }
}

// Test connection & model list -------------------------------------------------

export interface BrainTestResult {
  ok: boolean;
  /** The model answered but didn't call the tool: chat works, background tasks won't. */
  toolsOk?: boolean;
  latencyMs?: number;
  error?: string;
}

/** One tiny round with one tool, since Naiwa can't work with a model that can't call tools. */
export async function testBrain(brain: ResolvedBrain, lang?: Lang): Promise<BrainTestResult> {
  const started = Date.now();
  const signal = AbortSignal.timeout(25_000);
  try {
    const round = await runModelRound(brain, {
      system: 'You are a connection test. Call the ping tool exactly once.',
      transcript: [{ role: 'user', text: 'ping' }],
      tools: [{ name: 'ping', description: 'Replies pong.', parameters: { type: 'object', properties: {} } }],
      maxTokens: brain.provider === 'gemini' ? undefined : 256,
      signal,
    });
    return { ok: true, toolsOk: round.calls.length > 0, latencyMs: Date.now() - started };
  } catch (err) {
    return { ok: false, error: shortError(err, lang) };
  }
}

/** The provider's model ids, newest-looking first; empty when the endpoint doesn't list them. */
export async function listModels(brain: ResolvedBrain): Promise<string[]> {
  const base = brain.baseUrl.replace(/\/+$/, '');
  const signal = AbortSignal.timeout(10_000);
  let ids: string[] = [];
  if (brain.provider === 'gemini') {
    const res = await fetch(`${base}/models?pageSize=200`, { headers: { 'x-goog-api-key': brain.apiKey }, signal });
    if (!res.ok) throw new Error(await errorText(res));
    const body = (await res.json()) as { models?: Array<{ name: string; supportedGenerationMethods?: string[] }> };
    ids = (body.models ?? [])
      .filter((m) => !m.supportedGenerationMethods || m.supportedGenerationMethods.includes('generateContent'))
      .map((m) => m.name.replace(/^models\//, ''));
  } else if (brain.provider === 'anthropic') {
    const endpoint = base.endsWith('/v1') ? `${base}/models?limit=100` : `${base}/v1/models?limit=100`;
    const res = await fetch(endpoint, { headers: { 'x-api-key': brain.apiKey, 'anthropic-version': '2023-06-01' }, signal });
    if (!res.ok) throw new Error(await errorText(res));
    ids = ((await res.json()) as { data?: Array<{ id: string }> }).data?.map((m) => m.id) ?? [];
  } else {
    const res = await fetch(`${base}/models`, { headers: { Authorization: `Bearer ${brain.apiKey}` }, signal });
    if (!res.ok) throw new Error(await errorText(res));
    ids = ((await res.json()) as { data?: Array<{ id: string }> }).data?.map((m) => m.id) ?? [];
  }
  return [...new Set(ids)].sort((a, b) => b.localeCompare(a)).slice(0, 300);
}

async function errorText(res: Response): Promise<string> {
  const text = await res.text().catch(() => '');
  let message = text;
  try {
    const body = JSON.parse(text) as { error?: { message?: string } | string; message?: string };
    message = (typeof body.error === 'string' ? body.error : body.error?.message) || body.message || text;
  } catch {
    // not JSON
  }
  return `HTTP ${res.status}${message ? `: ${message}` : ''}`;
}

function shortError(err: unknown, lang?: Lang): string {
  let msg = err instanceof Error ? (err.name === 'TimeoutError' ? tr(lang, '25 秒内没有响应', 'No answer within 25 seconds.') : err.message) : String(err);
  // Provider errors arrive as "… (401): {json}": keep the status and the human message.
  const m = msg.match(/^(.*?\((\d{3})\)):?\s*(\{[\s\S]*\})\s*$/);
  if (m) {
    try {
      const body = JSON.parse(m[3]) as { error?: { message?: string } | string; message?: string };
      const inner = (typeof body.error === 'string' ? body.error : body.error?.message) || body.message;
      if (inner) msg = `HTTP ${m[2]}: ${inner}`;
    } catch {
      // keep the raw text
    }
  }
  return msg.length > 300 ? `${msg.slice(0, 300)}…` : msg;
}
