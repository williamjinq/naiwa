/**
 * Langfuse REST helpers for the eval harness (Langfuse v4 public API). Traces go out from the
 * worker code itself (worker/src/observability/langfuse.ts); this only manages the dataset the
 * cases live in and writes scores.
 */
import { createHash } from 'node:crypto';

export const DATASET = 'naiwa-router';

export function langfuseConfigured(): boolean {
  return Boolean(process.env.LANGFUSE_PUBLIC_KEY?.trim() && process.env.LANGFUSE_SECRET_KEY?.trim());
}

function base(): string {
  return (process.env.LANGFUSE_BASE_URL?.trim() || 'https://cloud.langfuse.com').replace(/\/+$/, '');
}

function auth(): string {
  return `Basic ${Buffer.from(`${process.env.LANGFUSE_PUBLIC_KEY!.trim()}:${process.env.LANGFUSE_SECRET_KEY!.trim()}`).toString('base64')}`;
}

export async function lfApi<T = unknown>(method: 'GET' | 'POST', path: string, body?: unknown): Promise<{ status: number; data: T }> {
  const res = await fetch(`${base()}/api/public/${path}`, {
    method,
    headers: { Authorization: auth(), ...(body ? { 'Content-Type': 'application/json' } : {}) },
    body: body ? JSON.stringify(body) : undefined,
  });
  const text = await res.text();
  let data: unknown = text;
  try {
    data = JSON.parse(text);
  } catch {
    /* not JSON */
  }
  return { status: res.status, data: data as T };
}

let datasetId: Promise<string> | undefined;

/** The id of the `naiwa-router` dataset, created on first use. */
export function ensureDataset(): Promise<string> {
  datasetId ??= (async () => {
    const got = await lfApi<{ id?: string }>('GET', `v2/datasets/${DATASET}`);
    if (got.status === 200 && got.data.id) return got.data.id;
    const made = await lfApi<{ id?: string }>('POST', 'v2/datasets', {
      name: DATASET,
      description: 'Naiwa chat-router eval cases (eval/cases/*.yaml)',
    });
    if (!made.data.id) throw new Error(`Langfuse: could not create dataset ${DATASET}: ${made.status} ${JSON.stringify(made.data).slice(0, 200)}`);
    return made.data.id;
  })();
  return datasetId;
}

/** Same case (suite + description) → same item id across runs, so experiments line up per case. */
export function caseItemId(suite: string | undefined, description: string | undefined, vars: unknown): string {
  const key = `${suite ?? ''}|${description ?? JSON.stringify(vars)}`;
  return `case-${createHash('sha256').update(key).digest('hex').slice(0, 16)}`;
}

/** Upserts the case as a dataset item (input = the case's vars). */
export async function upsertItem(id: string, input: unknown, metadata: Record<string, unknown>): Promise<void> {
  const res = await lfApi('POST', 'dataset-items', { datasetName: DATASET, id, input, metadata });
  if (res.status >= 300) throw new Error(`Langfuse: dataset item ${id}: ${res.status} ${JSON.stringify(res.data).slice(0, 200)}`);
}

export function experimentId(run: string): string {
  return `exp-${createHash('sha256').update(run).digest('hex').slice(0, 16)}`;
}
