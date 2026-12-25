import type { ToolSpec } from '../tools';
import type { ResolvedBrain } from '../llm';
import { createMarkupStreamFilter, extractTextualToolCalls } from './textToolCalls';

/**
 * One provider-neutral conversation, so the same loop can run over Gemini, Anthropic and
 * OpenAI-compatible APIs — and so a task Workflow can persist it between steps (plain JSON).
 */
export interface ToolCall {
  id: string;
  name: string;
  args: Record<string, unknown>;
}

export type Turn =
  /** images: data URLs (data:image/jpeg;base64,...) shown to the model with this message. */
  | { role: 'user'; text: string; images?: string[] }
  /** raw: the provider's own parts (Gemini thoughtSignature must be echoed back verbatim). */
  | { role: 'assistant'; text: string; calls?: ToolCall[]; raw?: unknown[] }
  | { role: 'tool'; results: Array<{ id: string; name: string; output: unknown }> };

export interface RoundResult {
  text: string;
  calls: ToolCall[];
  raw?: unknown[];
  /** Tokens billed for this call (input includes the whole transcript; output includes thinking). */
  usage?: { input: number; output: number };
  /**
   * The model wrote tool-call markup as text (DeepSeek DSML etc.). It has been stripped from `text`;
   * any calls it could be parsed into are in `calls`.
   */
  textualCalls?: boolean;
}

export interface RoundOptions {
  system: string;
  transcript: Turn[];
  tools: ToolSpec[];
  /** Tools off for this round, so the model has to answer in text. */
  forceAnswer?: boolean;
  maxTokens?: number;
  onToken?: (chunk: string) => void;
  /** Aborts the request (and its stream) when the user interrupts the turn. */
  signal?: AbortSignal;
  /**
   * Gives up on a round when the model sends nothing for this long: no first token, or a stream that
   * stalled (then retries once if nothing reached the user). Default 45 s. A stream that keeps
   * producing runs on, up to ROUND_CEILING_MS (or this, if longer).
   */
  timeoutMs?: number;
  /** Internal: called on every chunk of the model's stream, to keep the idle timer from firing. */
  onActivity?: () => void;
}

/** One model call: streams text through onToken and returns the text plus any tool calls. */
export async function runModelRound(brain: ResolvedBrain, opts: RoundOptions): Promise<RoundResult> {
  // One retry on 429 / 5xx / network errors / a stall, but only while nothing has reached the user yet.
  for (let attempt = 0; ; attempt++) {
    let emitted = false;
    const idleMs = opts.timeoutMs ?? ROUND_TIMEOUT_MS;
    const timeout = new AbortController();
    let stalled = false;
    let idle: ReturnType<typeof setTimeout> | null = null;
    const arm = () => {
      if (idle) clearTimeout(idle);
      idle = setTimeout(() => {
        stalled = true;
        timeout.abort(new Error('model stream idle timeout'));
      }, idleMs);
    };
    arm();
    const ceiling = setTimeout(() => timeout.abort(new Error('model round ceiling')), Math.max(ROUND_CEILING_MS, idleMs));
    const signal = opts.signal ? AbortSignal.any([opts.signal, timeout.signal]) : timeout.signal;
    try {
      return await providerRound(brain, {
        ...opts,
        signal,
        onActivity: arm,
        onToken: (chunk) => {
          if (chunk) emitted = true;
          opts.onToken?.(chunk);
        },
      });
    } catch (err) {
      if (opts.signal?.aborted) throw err;
      const timedOut = timeout.signal.aborted;
      // A stall is worth one more try; a round that hit the ceiling while producing is not.
      const retryable = stalled || (!timedOut && isRetryable(err));
      console.warn(`model round failed (attempt ${attempt + 1}${timedOut ? ', timeout' : ''}): ${err instanceof Error ? err.message : String(err)}`);
      if (attempt === 0 && retryable && !emitted) {
        await new Promise((r) => setTimeout(r, timedOut ? 0 : 800));
        continue;
      }
      throw new ModelUnavailableError(timedOut ? 'timeout' : err instanceof Error ? err.message : String(err));
    } finally {
      if (idle) clearTimeout(idle);
      clearTimeout(ceiling);
    }
  }
}

/** A model round that ran out of time or retries. Shown to users only as a short, human fallback line. */
export class ModelUnavailableError extends Error {}

/** Per round: a slow first token or a stream silent this long gives up (then one retry). */
const ROUND_TIMEOUT_MS = 45_000;
/** Per round: even a stream still producing stops here. */
const ROUND_CEILING_MS = 120_000;

function isRetryable(err: unknown): boolean {
  const m = err instanceof Error ? err.message : String(err);
  return /\((429|5\d\d)\)|\b(429|5\d\d)\b|network|fetch failed|connection|ECONN|socket|terminated|timed? ?out/i.test(m);
}

function providerRound(brain: ResolvedBrain, opts: RoundOptions): Promise<RoundResult> {
  if (brain.provider === 'gemini') return geminiRound(brain, opts);
  if (brain.provider === 'anthropic') return anthropicRound(brain, opts);
  return openAIRound(brain, opts);
}

// Gemini (Vertex / AI Studio) ------------------------------------------------

/** Gemini only returns call ids on some models; ids we made up must not be echoed back. */
const LOCAL_ID = 'lc_';

function geminiContents(transcript: Turn[]): Array<{ role: string; parts: unknown[] }> {
  const out: Array<{ role: string; parts: unknown[] }> = [];
  const push = (role: string, parts: unknown[]) => {
    if (!parts.length) return;
    const last = out[out.length - 1];
    if (last && last.role === role) last.parts.push(...parts);
    else out.push({ role, parts: [...parts] });
  };
  for (const t of transcript) {
    if (t.role === 'user') {
      const imageParts = (t.images ?? []).map(splitDataUrl).filter((d) => !!d).map((d) => ({ inlineData: { mimeType: d!.mime, data: d!.data } }));
      if (imageParts.length) {
        push('user', [...(t.text ? [{ text: t.text }] : []), ...imageParts]);
        continue;
      }
      if (!t.text) continue;
      // Gemini rejects a user content that mixes functionResponse and text parts, so a note that follows
      // tool results (sub-task results, approvals, the user's answer) rides on the last function response.
      const last = out[out.length - 1];
      const fr = last?.role === 'user' ? (last.parts[last.parts.length - 1] as { functionResponse?: { response: Record<string, unknown> } }) : undefined;
      if (fr?.functionResponse) {
        const r = fr.functionResponse.response;
        r.followup = r.followup ? `${r.followup}\n\n${t.text}` : t.text;
      } else push('user', [{ text: t.text }]);
    }
    else if (t.role === 'assistant') {
      if (t.raw?.length) push('model', t.raw);
      else
        push('model', [
          ...(t.text ? [{ text: t.text }] : []),
          ...(t.calls ?? []).map((c) => ({ functionCall: { name: c.name, args: c.args, ...(c.id.startsWith(LOCAL_ID) ? {} : { id: c.id }) } })),
        ]);
    } else {
      push(
        'user',
        t.results.map((r) => ({
          functionResponse: { name: r.name, response: { result: r.output }, ...(r.id.startsWith(LOCAL_ID) ? {} : { id: r.id }) },
        })),
      );
    }
  }
  return out;
}

async function geminiRound(brain: ResolvedBrain, opts: RoundOptions): Promise<RoundResult> {
  const baseUrl = brain.baseUrl.replace(/\/+$/, '');
  const endpoint = `${baseUrl}/models/${encodeURIComponent(brain.model)}:streamGenerateContent?alt=sse`;
  const generationConfig: Record<string, unknown> = {};
  if (brain.thinkingLevel) generationConfig.thinkingConfig = { thinkingLevel: brain.thinkingLevel };
  if (opts.maxTokens) generationConfig.maxOutputTokens = opts.maxTokens;

  const res = await fetch(endpoint, {
    method: 'POST',
    signal: opts.signal,
    headers: { 'Content-Type': 'application/json', 'x-goog-api-key': brain.apiKey },
    body: JSON.stringify({
      systemInstruction: { parts: [{ text: opts.system }] },
      contents: geminiContents(opts.transcript),
      ...(opts.tools.length
        ? { tools: [{ functionDeclarations: opts.tools.map((t) => ({ name: t.name, description: t.description, parameters: t.parameters })) }] }
        : {}),
      ...(opts.forceAnswer && opts.tools.length ? { toolConfig: { functionCallingConfig: { mode: 'NONE' } } } : {}),
      ...(Object.keys(generationConfig).length ? { generationConfig } : {}),
    }),
  });
  if (!res.ok || !res.body) {
    const errText = await res.text().catch(() => res.statusText);
    const shape = geminiContents(opts.transcript)
      .map((c) => `${c.role}[${c.parts.map((p) => Object.keys(p as object).filter((k) => k !== 'thoughtSignature').join('+')).join(',')}]`)
      .join(' ');
    console.error(`Gemini ${res.status}; contents: ${shape}`);
    throw new Error(`Gemini API error (${res.status}): ${errText.slice(0, 300)}`);
  }

  const raw: Array<Record<string, unknown>> = [];
  const calls: ToolCall[] = [];
  let text = '';
  let usage: RoundResult['usage'];
  for await (const data of readSSEData(res.body, opts.onActivity)) {
    if (!data || data === '[DONE]') continue;
    let parsed: Record<string, unknown>;
    try {
      parsed = JSON.parse(data) as Record<string, unknown>;
    } catch {
      continue;
    }
    const meta = parsed.usageMetadata as { promptTokenCount?: number; candidatesTokenCount?: number; thoughtsTokenCount?: number } | undefined;
    if (meta) usage = { input: meta.promptTokenCount ?? 0, output: (meta.candidatesTokenCount ?? 0) + (meta.thoughtsTokenCount ?? 0) };
    const candidates = parsed.candidates as Array<{ content?: { parts?: Array<Record<string, unknown>> } }> | undefined;
    for (const part of candidates?.[0]?.content?.parts ?? []) {
      raw.push(part);
      if (typeof part.text === 'string' && part.text.length > 0 && !part.thought) {
        text += part.text;
        opts.onToken?.(part.text);
      }
      const fc = part.functionCall as { name?: string; args?: Record<string, unknown>; id?: string } | undefined;
      if (fc?.name) calls.push({ id: fc.id || `${LOCAL_ID}${calls.length}_${crypto.randomUUID().slice(0, 6)}`, name: fc.name, args: fc.args ?? {} });
    }
  }
  return { text, calls, raw, usage };
}

// Anthropic ------------------------------------------------------------------

function anthropicMessages(transcript: Turn[]): Array<{ role: string; content: unknown[] }> {
  const out: Array<{ role: string; content: unknown[] }> = [];
  const push = (role: string, blocks: unknown[]) => {
    if (!blocks.length) return;
    const last = out[out.length - 1];
    if (last && last.role === role) last.content.push(...blocks);
    else out.push({ role, content: [...blocks] });
  };
  for (const t of transcript) {
    if (t.role === 'user')
      push('user', [
        ...(t.images ?? []).map(splitDataUrl).filter((d) => !!d).map((d) => ({ type: 'image', source: { type: 'base64', media_type: d!.mime, data: d!.data } })),
        ...(t.text ? [{ type: 'text', text: t.text }] : []),
      ]);
    else if (t.role === 'assistant')
      push('assistant', [
        ...(t.text ? [{ type: 'text', text: t.text }] : []),
        ...(t.calls ?? []).map((c) => ({ type: 'tool_use', id: c.id, name: c.name, input: c.args })),
      ]);
    else push('user', t.results.map((r) => ({ type: 'tool_result', tool_use_id: r.id, content: JSON.stringify(r.output) })));
  }
  return out;
}

async function anthropicRound(brain: ResolvedBrain, opts: RoundOptions): Promise<RoundResult> {
  const baseUrl = (brain.baseUrl || 'https://api.anthropic.com').replace(/\/+$/, '');
  const endpoint = baseUrl.endsWith('/v1') ? `${baseUrl}/messages` : `${baseUrl}/v1/messages`;
  const res = await fetch(endpoint, {
    method: 'POST',
    signal: opts.signal,
    headers: { 'Content-Type': 'application/json', 'x-api-key': brain.apiKey, 'anthropic-version': '2023-06-01' },
    body: JSON.stringify({
      model: brain.model || 'claude-sonnet-5-5',
      max_tokens: opts.maxTokens ?? 1024,
      system: opts.system,
      messages: anthropicMessages(opts.transcript),
      ...(opts.tools.length
        ? {
            tools: opts.tools.map((t) => ({ name: t.name, description: t.description, input_schema: t.parameters })),
            ...(opts.forceAnswer ? { tool_choice: { type: 'none' } } : {}),
          }
        : {}),
      stream: true,
    }),
  });
  if (!res.ok || !res.body) {
    const errText = await res.text().catch(() => res.statusText);
    throw new Error(`Anthropic API error (${res.status}): ${errText.slice(0, 300)}`);
  }

  const pending = new Map<number, { id: string; name: string; json: string }>();
  let text = '';
  const usage = { input: 0, output: 0 };
  for await (const data of readSSEData(res.body, opts.onActivity)) {
    let parsed: Record<string, unknown>;
    try {
      parsed = JSON.parse(data) as Record<string, unknown>;
    } catch {
      continue;
    }
    const idx = Number(parsed.index ?? 0);
    if (parsed.type === 'message_start') {
      const u = (parsed.message as { usage?: { input_tokens?: number; cache_read_input_tokens?: number; cache_creation_input_tokens?: number } } | undefined)?.usage;
      usage.input = (u?.input_tokens ?? 0) + (u?.cache_read_input_tokens ?? 0) + (u?.cache_creation_input_tokens ?? 0);
    } else if (parsed.type === 'message_delta') {
      usage.output = (parsed.usage as { output_tokens?: number } | undefined)?.output_tokens ?? usage.output;
    } else if (parsed.type === 'content_block_start') {
      const block = parsed.content_block as Record<string, unknown> | undefined;
      if (block?.type === 'tool_use') pending.set(idx, { id: String(block.id || `toolu_${idx}`), name: String(block.name || ''), json: '' });
    } else if (parsed.type === 'content_block_delta') {
      const delta = parsed.delta as Record<string, unknown> | undefined;
      if (delta?.type === 'text_delta' && typeof delta.text === 'string') {
        text += delta.text;
        opts.onToken?.(delta.text);
      } else if (delta?.type === 'input_json_delta' && typeof delta.partial_json === 'string') {
        const p = pending.get(idx);
        if (p) p.json += delta.partial_json;
      }
    }
  }
  const calls = [...pending.entries()]
    .sort((a, b) => a[0] - b[0])
    .map(([, p]) => ({ id: p.id, name: p.name, args: parseArgs(p.json) }));
  return { text, calls, usage };
}

// OpenAI-compatible ------------------------------------------------------------

function openAIMessages(system: string, transcript: Turn[]): Array<Record<string, unknown>> {
  const out: Array<Record<string, unknown>> = [{ role: 'system', content: system }];
  for (const t of transcript) {
    if (t.role === 'user')
      out.push({
        role: 'user',
        content: t.images?.length
          ? [...(t.text ? [{ type: 'text', text: t.text }] : []), ...t.images.map((url) => ({ type: 'image_url', image_url: { url } }))]
          : t.text,
      });
    else if (t.role === 'assistant')
      out.push({
        role: 'assistant',
        content: t.text || null,
        // DeepSeek thinking mode rejects a tool-call turn whose reasoning isn't echoed back.
        ...(openAIReasoning(t.raw) ? { reasoning_content: openAIReasoning(t.raw) } : {}),
        ...(t.calls?.length
          ? { tool_calls: t.calls.map((c) => ({ id: c.id, type: 'function', function: { name: c.name, arguments: JSON.stringify(c.args) } })) }
          : {}),
      });
    else for (const r of t.results) out.push({ role: 'tool', tool_call_id: r.id, content: JSON.stringify(r.output) });
  }
  return out;
}

/** The reasoning an OpenAI-compatible round kept in `raw` (see openAIRound). */
function openAIReasoning(raw: unknown[] | undefined): string | undefined {
  const r = (raw?.[0] as { reasoning_content?: unknown } | undefined)?.reasoning_content;
  return typeof r === 'string' && r ? r : undefined;
}

async function openAIRound(brain: ResolvedBrain, opts: RoundOptions): Promise<RoundResult> {
  const baseUrl = brain.baseUrl.replace(/\/+$/, '');
  const roundStart = Date.now();
  let firstDeltaMs = -1;
  const res = await fetch(`${baseUrl}/chat/completions`, {
    method: 'POST',
    signal: opts.signal,
    headers: { 'Content-Type': 'application/json', Authorization: `Bearer ${brain.apiKey}` },
    body: JSON.stringify({
      model: brain.model,
      messages: openAIMessages(opts.system, opts.transcript),
      ...(opts.tools.length
        ? {
            tools: opts.tools.map((t) => ({ type: 'function', function: { name: t.name, description: t.description, parameters: t.parameters } })),
            ...(opts.forceAnswer ? { tool_choice: 'none' } : {}),
          }
        : {}),
      ...(opts.maxTokens ? { max_tokens: opts.maxTokens } : {}),
      ...(brain.thinkingDisabled ? { thinking: { type: 'disabled' } } : brain.reasoningEffort ? { reasoning_effort: brain.reasoningEffort } : {}),
      stream: true,
      stream_options: { include_usage: true },
    }),
  });
  if (!res.ok || !res.body) {
    const errText = await res.text().catch(() => res.statusText);
    throw new Error(`OpenAI API error (${res.status}): ${errText.slice(0, 300)}`);
  }

  let text = '';
  let reasoning = '';
  let usage: RoundResult['usage'];
  const pending = new Map<number, { id: string; name: string; args: string }>();
  // Hold back anything that might be textual tool-call markup so it never flashes on the client.
  const stream = createMarkupStreamFilter((chunk) => opts.onToken?.(chunk));
  for await (const data of readSSEData(res.body, opts.onActivity)) {
    if (data === '[DONE]') break;
    let parsed: Record<string, unknown>;
    try {
      parsed = JSON.parse(data) as Record<string, unknown>;
    } catch {
      continue;
    }
    const u = parsed.usage as { prompt_tokens?: number; completion_tokens?: number } | undefined;
    if (u) usage = { input: u.prompt_tokens ?? 0, output: u.completion_tokens ?? 0 };
    const delta = (parsed.choices as Array<{ delta?: Record<string, unknown> }> | undefined)?.[0]?.delta;
    if (!delta) continue;
    if (firstDeltaMs < 0 && (delta.content || delta.tool_calls)) firstDeltaMs = Date.now() - roundStart;
    if (typeof delta.reasoning_content === 'string') reasoning += delta.reasoning_content;
    if (typeof delta.content === 'string' && delta.content.length > 0) {
      text += delta.content;
      stream.push(delta.content);
    }
    const tcList = delta.tool_calls as Array<{ index: number; id?: string; function?: { name?: string; arguments?: string } }> | undefined;
    for (const tc of tcList ?? []) {
      const cur = pending.get(tc.index) ?? { id: tc.id || `call_${tc.index}`, name: '', args: '' };
      if (tc.id) cur.id = tc.id;
      if (tc.function?.name) cur.name += tc.function.name;
      if (tc.function?.arguments) cur.args += tc.function.arguments;
      pending.set(tc.index, cur);
    }
  }
  stream.flush();
  console.log(`openai round ${brain.model}${brain.thinkingDisabled ? ' (no thinking)' : brain.reasoningEffort ? ` (${brain.reasoningEffort})` : ''}: first output ${firstDeltaMs} ms, total ${Date.now() - roundStart} ms, reasoning ${reasoning.length} chars`);
  const calls: ToolCall[] = [...pending.entries()]
    .sort((a, b) => a[0] - b[0])
    .map(([, c]) => ({ id: c.id, name: c.name, args: parseArgs(c.args) }));
  const raw = reasoning ? [{ reasoning_content: reasoning }] : undefined;
  const textual = extractTextualToolCalls(text, opts.tools.map((t) => t.name));
  if (!textual.found) return { text, calls, raw, usage };
  console.warn(`openai: stripped textual tool-call markup (${textual.calls.map((c) => c.name).join(', ') || 'unparsed'})`);
  return { text: textual.text, calls: [...calls, ...textual.calls], raw, usage, textualCalls: true };
}

// Helpers -----------------------------------------------------------------------

/** A data URL's media type and base64 payload (Gemini / Anthropic take them apart). */
function splitDataUrl(url: string): { mime: string; data: string } | null {
  const m = /^data:([^;,]+);base64,/.exec(url);
  if (!m) {
    console.warn('model: skipped an image that is not a base64 data URL');
    return null;
  }
  return { mime: m[1], data: url.slice(m[0].length) };
}

function parseArgs(raw: string): Record<string, unknown> {
  try {
    const v = JSON.parse(raw || '{}');
    return v && typeof v === 'object' ? (v as Record<string, unknown>) : {};
  } catch {
    return {};
  }
}

export async function* readSSEData(body: ReadableStream<Uint8Array>, onData?: () => void): AsyncGenerator<string> {
  const reader = body.getReader();
  const decoder = new TextDecoder();
  let buffer = '';
  while (true) {
    const { done, value } = await reader.read();
    if (done) break;
    buffer += decoder.decode(value, { stream: true });
    const lines = buffer.split(/\r?\n/);
    buffer = lines.pop() ?? '';
    for (const line of lines) {
      if (line.startsWith('data:')) {
        onData?.();
        yield line.slice(5).trim();
      }
    }
  }
}
