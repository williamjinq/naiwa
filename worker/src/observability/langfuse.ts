/**
 * Langfuse tracing over OTLP/HTTP JSON, without an SDK: a turn collects its spans in memory and
 * sends them in one request when it ends (one subrequest per turn, so it fits the Workers Free
 * budget). Off unless LANGFUSE_PUBLIC_KEY and LANGFUSE_SECRET_KEY are set; never throws.
 *
 * Shape of one chat turn in Langfuse:
 *   chat.router (agent)       input: the user's message + system prompt, output: the reply
 *     round 0 (generation)    input: turns new since the last round, output: text + tool calls, usage
 *       web_search (tool)     input: args, output: result
 *     round 1 (generation)
 */

import { dataUrlBytes, imagePlaceholder } from '../chatImages';
import { redactFileBlocks } from '../chatFiles';

export interface LangfuseEnv {
  LANGFUSE_PUBLIC_KEY?: string;
  LANGFUSE_SECRET_KEY?: string;
  /** Default https://cloud.langfuse.com (EU). US: https://us.cloud.langfuse.com. */
  LANGFUSE_BASE_URL?: string;
  /** production (default) or eval: keeps eval runs apart from real chats. */
  LANGFUSE_ENVIRONMENT?: string;
}

/**
 * Marks a trace as one item of a Langfuse experiment (v4: experiments are built from these OTel
 * attributes; there is no run-items API). See langfuse.com/integrations/native/opentelemetry/experiments.
 */
export interface ExperimentItem {
  /** Unique per run, stable for the run (all items share it). */
  id: string;
  name: string;
  datasetId: string;
  /** The DatasetItem id this trace answers. */
  itemId: string;
  description?: string;
  metadata?: Record<string, string>;
}

type Attr = { key: string; value: { stringValue?: string; intValue?: string; boolValue?: boolean; arrayValue?: { values: Array<{ stringValue: string }> } } };

interface SpanRecord {
  spanId: string;
  parentSpanId?: string;
  name: string;
  start: number;
  end?: number;
  attrs: Record<string, string | number | boolean | string[]>;
  error?: string;
}

/** Longest string kept per input/output, so a huge tool result can't blow up the request. */
const MAX_FIELD = 40_000;

/** Inline image data (data:image/...;base64,...) anywhere in a traced value. */
const DATA_IMAGE = /data:image\/[A-Za-z0-9.+-]+;base64,[A-Za-z0-9+/=]+/g;

function json(value: unknown): string {
  // Never send image bytes to Langfuse: each becomes 「[image 312 KB]」. A document's text (<file> blocks in
  // a user turn) keeps its first ~300 characters, the rest becomes 「[… N 字]」.
  const s = (typeof value === 'string' ? redactFileBlocks(value) : JSON.stringify(value, (_, v) => (typeof v === 'string' ? redactFileBlocks(v) : v))).replace(
    DATA_IMAGE,
    (m) => imagePlaceholder(dataUrlBytes(m)),
  );
  return s.length > MAX_FIELD ? `${s.slice(0, MAX_FIELD)}…[truncated ${s.length - MAX_FIELD} chars]` : s;
}

function hex(bytes: number): string {
  const a = new Uint8Array(bytes);
  crypto.getRandomValues(a);
  return [...a].map((b) => b.toString(16).padStart(2, '0')).join('');
}

/** A stable trace id for a seed (e.g. the user message id), so a later score can find the trace. */
export async function traceIdFor(seed: string): Promise<string> {
  const digest = new Uint8Array(await crypto.subtle.digest('SHA-256', new TextEncoder().encode(`naiwa:${seed}`)));
  return [...digest.slice(0, 16)].map((b) => b.toString(16).padStart(2, '0')).join('');
}

export function langfuseEnabled(env: LangfuseEnv): boolean {
  return Boolean(env.LANGFUSE_PUBLIC_KEY?.trim() && env.LANGFUSE_SECRET_KEY?.trim());
}

export class Span {
  constructor(
    private readonly trace: TurnTrace,
    readonly record: SpanRecord,
  ) {}

  set(attrs: SpanRecord['attrs']): this {
    Object.assign(this.record.attrs, attrs);
    return this;
  }

  child(name: string, type: string, attrs: SpanRecord['attrs'] = {}): Span {
    return this.trace.span(name, type, attrs, this.record.spanId);
  }

  end(attrs: SpanRecord['attrs'] = {}, error?: string): void {
    if (this.record.end) return;
    this.set(attrs);
    this.record.end = Date.now();
    if (error) {
      this.record.error = error;
      this.record.attrs['langfuse.observation.level'] = 'ERROR';
      this.record.attrs['langfuse.observation.status_message'] = error.slice(0, 500);
    }
  }
}

export class TurnTrace {
  readonly spans: SpanRecord[] = [];
  readonly root: Span;
  /** On every span: Langfuse only filters on trace attributes that every span carries. */
  private readonly common: SpanRecord['attrs'];

  constructor(
    readonly traceId: string,
    name: string,
    opts: { userId: string; sessionId?: string; environment: string; tags?: string[]; metadata?: Record<string, string>; experiment?: ExperimentItem },
  ) {
    this.common = {
      'langfuse.trace.name': name,
      'langfuse.user.id': opts.userId,
      'langfuse.environment': opts.environment,
      ...(opts.sessionId ? { 'langfuse.session.id': opts.sessionId } : {}),
      ...(opts.tags?.length ? { 'langfuse.trace.tags': opts.tags } : {}),
      ...Object.fromEntries(Object.entries(opts.metadata ?? {}).map(([k, v]) => [`langfuse.trace.metadata.${k}`, v])),
    };
    this.root = this.span(name, 'agent');
    const x = opts.experiment;
    if (x) {
      // Experiment and item identity on every span; the root also names itself as the item's root.
      Object.assign(this.common, {
        'langfuse.experiment.id': x.id,
        'langfuse.experiment.name': x.name,
        'langfuse.experiment.dataset.id': x.datasetId,
        'langfuse.experiment.item.id': x.itemId,
        'langfuse.experiment.item.root_observation_id': this.root.record.spanId,
        ...Object.fromEntries(Object.entries(x.metadata ?? {}).map(([k, v]) => [`langfuse.experiment.metadata.${k}`, v])),
      });
      if (x.description) this.root.set({ 'langfuse.experiment.description': x.description });
    }
  }

  /** The root observation's id: experiment-item scores attach to it. */
  get rootObservationId(): string {
    return this.root.record.spanId;
  }

  span(name: string, type: string, attrs: SpanRecord['attrs'] = {}, parentSpanId?: string): Span {
    const record: SpanRecord = {
      spanId: hex(8),
      parentSpanId: parentSpanId ?? this.root?.record.spanId,
      name,
      start: Date.now(),
      attrs: { 'langfuse.observation.type': type, ...attrs },
    };
    this.spans.push(record);
    return new Span(this, record);
  }

  /** Adds trace metadata after the fact (e.g. the saved reply's id). */
  metadata(values: Record<string, string>): void {
    for (const [k, v] of Object.entries(values)) this.common[`langfuse.trace.metadata.${k}`] = v;
  }

  toOTLP(): unknown {
    const now = Date.now();
    const attr = (key: string, v: string | number | boolean | string[]): Attr =>
      Array.isArray(v)
        ? { key, value: { arrayValue: { values: v.map((s) => ({ stringValue: s })) } } }
        : typeof v === 'number'
          ? { key, value: Number.isInteger(v) ? { intValue: String(v) } : { stringValue: String(v) } }
          : typeof v === 'boolean'
            ? { key, value: { boolValue: v } }
            : { key, value: { stringValue: v } };
    return {
      resourceSpans: [
        {
          resource: { attributes: [attr('service.name', 'naiwa-worker')] },
          scopeSpans: [
            {
              scope: { name: 'naiwa' },
              spans: this.spans.map((s) => ({
                traceId: this.traceId,
                spanId: s.spanId,
                ...(s.parentSpanId ? { parentSpanId: s.parentSpanId } : {}),
                name: s.name,
                kind: 1,
                startTimeUnixNano: `${s.start}000000`,
                endTimeUnixNano: `${s.end ?? now}000000`,
                attributes: Object.entries({ ...this.common, ...s.attrs }).map(([k, v]) => attr(k, v)),
                status: s.error ? { code: 2, message: s.error.slice(0, 500) } : { code: 1 },
              })),
            },
          ],
        },
      ],
    };
  }
}

/** Starts a trace, or returns undefined when Langfuse isn't configured. */
export async function startTrace(
  env: LangfuseEnv,
  name: string,
  opts: { userId: string; seed?: string; sessionId?: string; tags?: string[]; metadata?: Record<string, string>; environment?: string; experiment?: ExperimentItem },
): Promise<TurnTrace | undefined> {
  if (!langfuseEnabled(env)) return undefined;
  const traceId = opts.seed ? await traceIdFor(opts.seed) : hex(16);
  return new TurnTrace(traceId, name, {
    ...opts,
    environment: opts.environment ?? (env.LANGFUSE_ENVIRONMENT?.trim() || 'production'),
  });
}

function baseUrl(env: LangfuseEnv): string {
  return (env.LANGFUSE_BASE_URL?.trim() || 'https://cloud.langfuse.com').replace(/\/+$/, '');
}

export function langfuseAuth(env: LangfuseEnv): string {
  return `Basic ${btoa(`${env.LANGFUSE_PUBLIC_KEY!.trim()}:${env.LANGFUSE_SECRET_KEY!.trim()}`)}`;
}

/** Sends the trace. Never throws: tracing must not break a chat turn. */
export async function sendTrace(env: LangfuseEnv, trace: TurnTrace | undefined): Promise<void> {
  if (!trace || !langfuseEnabled(env)) return;
  trace.root.end();
  try {
    const res = await fetch(`${baseUrl(env)}/api/public/otel/v1/traces`, {
      method: 'POST',
      headers: {
        'Content-Type': 'application/json',
        Authorization: langfuseAuth(env),
        'x-langfuse-ingestion-version': '4',
      },
      body: JSON.stringify(trace.toOTLP()),
    });
    if (!res.ok) console.error('langfuse export failed', res.status, (await res.text()).slice(0, 300));
  } catch (err) {
    console.error('langfuse export failed', err instanceof Error ? err.message : err);
  }
}

/** For callers that build observation input/output. */
export const lf = { json };
