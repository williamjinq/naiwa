import type { ResolvedBrain } from '../llm';
import type { ToolExecutionResult, ToolSpec } from '../tools';
import type { ToolEvent } from '../types';
import { runModelRound, type ToolCall, type Turn } from './model';
import { lf, type Span } from '../observability/langfuse';
import { dataUrlBytes, imagePlaceholder } from '../chatImages';
import { answerLength, isProcessNarration, stripProcessNarration } from './narration';

export interface LoopToolkit {
  specs: ToolSpec[];
  execute(name: string, args: Record<string, unknown>): Promise<ToolExecutionResult>;
}

export interface LoopResult {
  /**
   * The answer: what the model said across rounds, minus process narration and minus the text of a
   * tool-calling round that was only a preamble («我先搜一下。»), which never streams either.
   */
  content: string;
  toolEvents: ToolEvent[];
  transcript: Turn[];
  /** Stopped early because the user sent a new message; `content` is what had streamed by then. */
  interrupted?: boolean;
}

/**
 * Runs one round's tool calls concurrently (e.g. several searches) and returns them in order.
 * With `trace`, each call is recorded as a tool span under it.
 */
export async function executeCalls(toolkit: LoopToolkit, calls: ToolCall[], trace?: Span): Promise<ToolExecutionResult[]> {
  return Promise.all(
    calls.map(async (c) => {
      const span = trace?.child(c.name, 'tool', { 'langfuse.observation.input': lf.json(c.args) });
      try {
        const r = await toolkit.execute(c.name, c.args);
        span?.end({ 'langfuse.observation.output': lf.json(r.output) }, r.event.status === 'error' ? r.event.detail || 'tool error' : undefined);
        return r;
      } catch (err) {
        span?.end({}, err instanceof Error ? err.message : String(err));
        throw err;
      }
    }),
  );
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
    /** Langfuse: each round becomes a generation under this span, each tool call a tool span. */
    trace?: Span;
  },
): Promise<LoopResult> {
  const transcript = [...opts.transcript];
  const toolEvents: ToolEvent[] = [];
  let content = '';
  let tracedUpTo = 0;
  // Rounds allowed; grows by one (once) when the model wrote a tool call as text on the last round.
  let maxRounds = opts.maxRounds;
  let bonusUsed = false;
  let nudged = false;

  for (let round = 0; round < maxRounds; round++) {
    const forceAnswer = round === maxRounds - 1;
    if (opts.signal?.aborted) break;
    const started = Date.now();
    let streamed = '';
    const said = roundFilter((chunk) => {
      if (opts.signal?.aborted) return;
      streamed += chunk;
      opts.onToken?.(chunk);
    });
    let res;
    // The generation's input is what's new since the last round (the first round: the whole transcript).
    const gen = opts.trace?.child(`round ${round}`, 'generation', {
      'langfuse.observation.model.name': brain.model,
      'langfuse.observation.input': lf.json(transcript.slice(round === 0 ? 0 : tracedUpTo).map(traceTurn)),
      ...(brain.thinkingLevel ? { 'langfuse.observation.model.parameters': JSON.stringify({ thinkingLevel: brain.thinkingLevel, forceAnswer }) } : {}),
    });
    tracedUpTo = transcript.length;
    try {
      res = await runModelRound(brain, {
        system: opts.system,
        transcript,
        tools: opts.toolkit.specs,
        forceAnswer,
        maxTokens: opts.maxTokens,
        onToken: said.push,
        signal: opts.signal,
      });
    } catch (err) {
      gen?.end({ 'langfuse.observation.output': lf.json(streamed) }, opts.signal?.aborted ? 'interrupted' : err instanceof Error ? err.message : String(err));
      if (!opts.signal?.aborted) throw err;
      content += streamed;
      break;
    }
    gen?.end({
      'langfuse.observation.output': lf.json(res.calls.length ? { text: res.text, calls: res.calls.map((c) => ({ name: c.name, args: c.args })) } : res.text),
      ...(res.usage ? { 'langfuse.observation.usage_details': JSON.stringify({ input: res.usage.input, output: res.usage.output, total: res.usage.input + res.usage.output }) } : {}),
    });
    // Interrupted after the model finished but before its tools ran: keep what it said, skip the tools.
    if (opts.signal?.aborted) {
      content += streamed;
      break;
    }
    // Text in a round that also calls tools is a preamble unless it already says something real (then it
    // streamed and stays). A preamble («搜索没搜到合适的信息，我再看看。») is never shown or saved, and is
    // left out of the transcript too, so the model writes its whole answer after the tool results.
    const text = stripProcessNarration(res.text);
    // A reaction (quiet tool) next to a short line isn't a lookup: that line is the reply.
    const quietOnly = res.calls.length > 0 && res.calls.every((c) => opts.quietTools?.includes(c.name));
    if (quietOnly) said.flush();
    const preamble = res.calls.length > 0 && !quietOnly && !said.released;
    if (res.calls.length > 0 && !preamble) said.flush();
    if (preamble && res.text.trim()) console.log(`dropped pre-tool text: ${res.text.slice(0, 80)}`);
    const roundText = preamble ? '' : isProcessNarration(text) && res.calls.length > 0 ? '' : text;
    content += roundText;
    console.log(`${brain.provider} round ${round}: ${Date.now() - started}ms, ${res.calls.length} tool calls`);

    // The model wrote a tool call as text (DeepSeek's DSML): the markup is already stripped from res.text and
    // parsed into res.calls where possible. On the last round, allow one more so it can still answer in prose.
    if (res.textualCalls && forceAnswer && !bonusUsed && (res.calls.length > 0 || !content.trim())) {
      bonusUsed = true;
      maxRounds++;
    }

    if (res.calls.length === 0) {
      // An empty reply isn't kept in the transcript: a request may not end on a model turn.
      if (roundText) transcript.push({ role: 'assistant', text: roundText, raw: res.raw });
      // 「我帮你查一下。」 and nothing else: there is no later turn, so make it do the lookup now.
      if (!nudged && opts.toolkit.specs.length && toolEvents.length === 0 && round < maxRounds - 1 && (ANNOUNCE_ONLY.test(res.text.trim()) || ANNOUNCE_ONLY_EN.test(res.text.trim()))) {
        nudged = true;
        // The redo replaces it: the saved reply (which replaces what streamed) is only the real answer.
        if (roundText && content.endsWith(roundText)) content = content.slice(0, content.length - roundText.length);
        if (roundText) transcript.pop();
        transcript.push({ role: 'user', text: '[Not from the user: you announced a lookup but called no tool. Call the tool now in this reply (web_search, delegate_task, …) and give the answer; no more announcing.]' });
        continue;
      }
      // Held back while it might have been a preamble: no tool call came, so it's the answer.
      said.flush();
      if (content.trim()) break;
      // Only unparseable tool-call markup and no prose: ask again, tools off.
      if (res.textualCalls && round < maxRounds - 1) {
        round = maxRounds - 2;
        continue;
      }
      // Nothing at all after tool results: ask once more, tools off.
      if (forceAnswer || toolEvents.length === 0) break;
      if (opts.quietTools && toolEvents.every((e) => opts.quietTools!.includes(e.name))) break;
      round = maxRounds - 2;
      continue;
    }

    transcript.push({ role: 'assistant', text: roundText, calls: res.calls, raw: res.raw });
    const results = await executeCalls(opts.toolkit, res.calls, opts.trace);
    results.forEach((r, i) => {
      toolEvents.push(r.event);
      opts.onToolEvent?.(r.event);
    });
    transcript.push({
      role: 'tool',
      results: res.calls.map((c, i) => ({ id: c.id, name: c.name, output: results[i].output })),
    });
  }

  return { content: content.trim(), toolEvents, transcript, interrupted: opts.signal?.aborted || undefined };
}

/**
 * Release threshold: a round has said something real once this many characters survive the narration filter.
 * Letters say less than Chinese characters: "Let me look that up." is only a preamble too.
 */
const RELEASE_CHARS = 12;
const RELEASE_LETTERS = 40;

/**
 * Streams one round's text clause by clause, dropping narrating clauses, and holds the start back until
 * RELEASE_CHARS of real answer have come: a round that turns out to call tools after «我先搜一下。» then
 * never showed it. `flush` lets out what's held once it's known the round is the answer.
 */
function roundFilter(emit: (chunk: string) => void): { push: (chunk: string) => void; flush: () => void; readonly released: boolean } {
  let clause = '';
  let held = '';
  let released = false;
  const out = (s: string) => {
    if (!s) return;
    if (released) return emit(s);
    held += s;
    if (answerLength(held) >= (/[\u3040-\u30ff\u4e00-\u9fff\uac00-\ud7af]/.test(held) ? RELEASE_CHARS : RELEASE_LETTERS)) {
      released = true;
      emit(held);
      held = '';
    }
  };
  const endClause = () => {
    if (!isProcessNarration(clause)) out(clause);
    else if (/\n+$/.test(clause)) out(/\n+$/.exec(clause)![0]);
    clause = '';
  };
  return {
    push(chunk) {
      for (const ch of chunk) {
        // Trailing punctuation and line breaks stay with the clause they close.
        if (clause && /[，,；;。！？!?\n]/.test(clause[clause.length - 1]) && !/[，,；;。！？!?\n]/.test(ch)) endClause();
        clause += ch;
      }
    },
    flush() {
      if (clause) endClause();
      if (held) {
        released = true;
        emit(held.replace(/^[\s，,；;。]+/, ''));
        held = '';
      }
    },
    get released() {
      return released;
    },
  };
}

/** A short reply that only announces a lookup («我帮你查一下。», «稍等，我去看看», «好，我去刷刷看。»). */
const ANNOUNCE_ONLY = /^.{0,24}(查一下|查查|看一下|看看|找一下|找找|翻一下|翻翻|搜一下|搜搜|刷一下|刷刷|稍等|等我|马上|这就去|去查|去找|去搜|去刷|去翻)[^。！？\n]{0,12}[。…~]?$/s;

/** The same in English: "Let me check.", "One sec, I'll look that up." */
const ANNOUNCE_ONLY_EN = /^(?:(?:ok(?:ay)?|sure|got it|on it|one sec(?:ond)?|give me a (?:sec(?:ond)?|minute|moment)|hang on|hold on)[,.!— ]+)*(?:let me|i(?:'|’)ll|i will|i(?:'|’)m going to)\s+(?:just |quickly |go )?(?:check|look|search|find|see|pull|dig)\b[^.!?\n]{0,40}[.!…]*$/i;

/** A transcript turn as shown in Langfuse: provider-neutral, without the provider's raw parts. */
function traceTurn(t: Turn): unknown {
  // Photos show as 「[image 312 KB]」, never their base64.
  if (t.role === 'user') return { role: 'user', content: t.text, ...(t.images?.length ? { images: t.images.map((u) => imagePlaceholder(dataUrlBytes(u))) } : {}) };
  if (t.role === 'assistant') return { role: 'assistant', content: t.text, ...(t.calls?.length ? { tool_calls: t.calls.map((c) => ({ name: c.name, args: c.args })) } : {}) };
  return { role: 'tool', content: t.results.map((r) => ({ name: r.name, output: r.output })) };
}
