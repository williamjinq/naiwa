import type { ResolvedBrain } from '../llm';
import type { ToolExecutionResult, ToolSpec } from '../tools';
import type { ToolEvent } from '../types';
import { runModelRound, type ToolCall, type Turn } from './model';

export interface LoopToolkit {
  specs: ToolSpec[];
  execute(name: string, args: Record<string, unknown>): Promise<ToolExecutionResult>;
}

export interface LoopResult {
  /** Everything the model said across rounds (what the user saw streaming). */
  content: string;
  toolEvents: ToolEvent[];
  transcript: Turn[];
  /** Stopped early because the user sent a new message; `content` is what had streamed by then. */
  interrupted?: boolean;
}

/** Runs one round's tool calls concurrently (e.g. several searches) and returns them in order. */
export async function executeCalls(toolkit: LoopToolkit, calls: ToolCall[]): Promise<ToolExecutionResult[]> {
  return Promise.all(calls.map((c) => toolkit.execute(c.name, c.args)));
}

/**
 * The agent loop: call the model, run the tools it asks for, feed results back, until it answers.
 * The last round has tools off, so a turn that kept searching still ends with an answer.
 */
export async function runToolLoop(
  brain: ResolvedBrain,
  opts: {
    system: string;
    transcript: Turn[];
    toolkit: LoopToolkit;
    maxRounds: number;
    maxTokens?: number;
    onToken?: (chunk: string) => void;
    onToolEvent?: (event: ToolEvent) => void;
    /** Tools that are a complete reply on their own (e.g. a reaction): no need to ask for text after them. */
    quietTools?: string[];
    /** Aborted when the user sends a new message: stop where we are (no further rounds or tools). */
    signal?: AbortSignal;
  },
): Promise<LoopResult> {
  const transcript = [...opts.transcript];
  const toolEvents: ToolEvent[] = [];
  let content = '';

  for (let round = 0; round < opts.maxRounds; round++) {
    const forceAnswer = round === opts.maxRounds - 1;
    if (opts.signal?.aborted) break;
    const started = Date.now();
    let streamed = '';
    let res;
    try {
      res = await runModelRound(brain, {
        system: opts.system,
        transcript,
        tools: opts.toolkit.specs,
        forceAnswer,
        maxTokens: opts.maxTokens,
        onToken: (chunk) => {
          if (opts.signal?.aborted) return;
          streamed += chunk;
          opts.onToken?.(chunk);
        },
        signal: opts.signal,
      });
    } catch (err) {
      if (!opts.signal?.aborted) throw err;
      content += streamed;
      break;
    }
    // Interrupted after the model finished but before its tools ran: keep what it said, skip the tools.
    if (opts.signal?.aborted) {
      content += streamed;
      break;
    }
    content += res.text;
    console.log(`${brain.provider} round ${round}: ${Date.now() - started}ms, ${res.calls.length} tool calls`);

    if (res.calls.length === 0) {
      // An empty reply isn't kept in the transcript: a request may not end on a model turn.
      if (res.text) transcript.push({ role: 'assistant', text: res.text, raw: res.raw });
      // Nothing at all after tool results: ask once more, tools off.
      if (content.trim() || forceAnswer || toolEvents.length === 0) break;
      if (opts.quietTools && toolEvents.every((e) => opts.quietTools!.includes(e.name))) break;
      round = opts.maxRounds - 2;
      continue;
    }

    transcript.push({ role: 'assistant', text: res.text, calls: res.calls, raw: res.raw });
    const results = await executeCalls(opts.toolkit, res.calls);
    for (const r of results) {
      toolEvents.push(r.event);
      opts.onToolEvent?.(r.event);
    }
    transcript.push({
      role: 'tool',
      results: res.calls.map((c, i) => ({ id: c.id, name: c.name, output: results[i].output })),
    });
  }

  return { content: content.trim(), toolEvents, transcript, interrupted: opts.signal?.aborted || undefined };
}
