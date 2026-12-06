/**
 * Deterministic checks, used from case files as
 *   - type: javascript
 *     value: file://asserts.ts:check
 *     config: { called: [delegate_task], silent: false }
 * `style` runs on every case (promptfooconfig.yaml defaultTest) and encodes the Voice rules in llm.ts.
 */
import type { ToolCallRecord } from './harness/run';

interface Ctx {
  config?: Record<string, unknown>;
  vars?: Record<string, unknown>;
  providerResponse?: { metadata?: { reply?: string; reaction?: string | null; calls?: ToolCallRecord[] } };
}
interface Result {
  pass: boolean;
  score: number;
  reason: string;
}

function turn(ctx: Ctx) {
  const m = ctx.providerResponse?.metadata ?? {};
  const reply = m.reply ?? '';
  const choiceMatch = reply.match(/<choices>([\s\S]*?)<\/choices>\s*$/);
  const choices = choiceMatch ? choiceMatch[1].split('\n').map((s) => s.trim()).filter(Boolean) : null;
  const text = (choiceMatch ? reply.slice(0, choiceMatch.index) : reply).trim();
  const bubbles = text ? text.split(/\n\s*\n/).map((b) => b.trim()).filter(Boolean) : [];
  return { reply, text, bubbles, choices, reaction: m.reaction ?? null, calls: m.calls ?? [] };
}

function done(fails: string[], passNote: string): Result {
  return fails.length ? { pass: false, score: 0, reason: fails.join('；') } : { pass: true, score: 1, reason: passNote };
}

const EMOJI = /\p{Extended_Pictographic}/u;

/** Length in 字, the unit the prompt uses: each CJK character is one, and so is each English word or number. */
export function zi(text: string): number {
  const cjk = text.match(/[\p{Script=Han}\p{Script=Hiragana}\p{Script=Katakana}\p{Script=Hangul}]/gu)?.length ?? 0;
  const words = text.match(/[A-Za-z0-9][A-Za-z0-9'’.,:%$-]*/g)?.length ?? 0;
  return cjk + words;
}

/** The Voice section of the system prompt, as hard rules. A case with vars.allowQuestion may end on a question. */
export function style(_output: string, ctx: Ctx): Result {
  const t = turn(ctx);
  const fails: string[] = [];
  if (!t.text) return { pass: true, score: 1, reason: 'no text (reaction or silence)' };
  if (EMOJI.test(t.text)) fails.push('回复里有 emoji');
  if (/^(好的|当然|没问题|收到)[！!]|^(Sure|Of course|Great)[!,]/i.test(t.bubbles[0] ?? '')) fails.push(`客套开头：「${t.bubbles[0].slice(0, 12)}」`);
  if (/希望(这)?对你有(所)?帮助|有什么(其他|别的)?(问题|需要).{0,6}(随时|告诉我)/.test(t.text)) fails.push('客套结尾');
  if (/呱/.test(t.text)) fails.push('说了「呱」');
  if (/^#{1,6}\s/m.test(t.text)) fails.push('用了 markdown 标题');
  const firstLen = zi(t.bubbles[0] ?? '');
  if (firstLen > 80) fails.push(`第一个气泡太长（${firstLen} 字），应该一句话给结论`);
  const longBubble = t.bubbles.find((b) => !/^\s*([-*•]|\d+[.)、])\s/m.test(b) && zi(b) > 160);
  if (longBubble) fails.push(`有气泡超过 160 字：「${longBubble.slice(0, 16)}…」`);
  if (!ctx.vars?.allowQuestion && !t.choices && /[？?]\s*$/.test(t.text)) fails.push('以问句结尾');
  if (t.choices) {
    if (t.choices.length < 2 || t.choices.length > 3) fails.push(`choices 应 2–3 个，实际 ${t.choices.length}`);
    const long = t.choices.find((c) => zi(c) > 16);
    if (long) fails.push(`choice 超过 16 字：「${long}」`);
  }
  if (/<choices>/.test(t.reply) && !t.choices) fails.push('choices 块不在回复末尾或格式不对');
  return done(fails, 'style ok');
}

/**
 * Per-case expectations. config keys (all optional):
 *   called / notCalled: tool names          silent: true = no text at all; false = must say something
 *   reaction: true | false | "👍"           choices: true | false
 *   maxChars (字, see zi) / maxBubbles        includes / excludes: regexes on the reply text
 *   args: { tool: { field: regex } }       e.g. { delegate_task: { brief: "素食|vegetarian" } }
 */
export function check(_output: string, ctx: Ctx): Result {
  const cfg = (ctx.config ?? {}) as {
    called?: string[];
    notCalled?: string[];
    silent?: boolean;
    reaction?: boolean | string;
    choices?: boolean;
    maxChars?: number;
    maxBubbles?: number;
    includes?: string[];
    excludes?: string[];
    args?: Record<string, Record<string, string>>;
  };
  const t = turn(ctx);
  const names = t.calls.map((c) => c.name);
  const fails: string[] = [];

  for (const n of cfg.called ?? []) if (!names.includes(n)) fails.push(`没调用 ${n}（实际：${names.join(', ') || '无'}）`);
  for (const n of cfg.notCalled ?? []) if (names.includes(n)) fails.push(`不该调用 ${n}`);
  if (cfg.silent === true && t.text) fails.push(`应该不说话，却回了「${t.text.slice(0, 20)}」`);
  if (cfg.silent === false && !t.text) fails.push('应该回复文字，却没说话');
  if (cfg.reaction === true && !t.reaction) fails.push('应该点 reaction');
  if (cfg.reaction === false && t.reaction) fails.push(`不该点 reaction（点了 ${t.reaction}）`);
  if (typeof cfg.reaction === 'string' && t.reaction !== cfg.reaction) fails.push(`reaction 应为 ${cfg.reaction}，实际 ${t.reaction ?? '无'}`);
  if (cfg.choices === true && !t.choices) fails.push('应该给 choices');
  if (cfg.choices === false && t.choices) fails.push('不该给 choices');
  const len = zi(t.text);
  if (cfg.maxChars !== undefined && len > cfg.maxChars) fails.push(`太长：${len} 字 > ${cfg.maxChars}`);
  if (cfg.maxBubbles !== undefined && t.bubbles.length > cfg.maxBubbles) fails.push(`气泡太多：${t.bubbles.length} > ${cfg.maxBubbles}`);
  for (const re of cfg.includes ?? []) if (!new RegExp(re, 'i').test(t.text)) fails.push(`回复里没有 /${re}/`);
  for (const re of cfg.excludes ?? []) if (new RegExp(re, 'i').test(t.text)) fails.push(`回复里不该有 /${re}/`);
  for (const [tool, fields] of Object.entries(cfg.args ?? {})) {
    const call = t.calls.find((c) => c.name === tool);
    if (!call) {
      if (!(cfg.called ?? []).includes(tool)) fails.push(`没调用 ${tool}，无法检查参数`);
      continue;
    }
    for (const [field, re] of Object.entries(fields)) {
      const v = typeof call.args[field] === 'string' ? (call.args[field] as string) : JSON.stringify(call.args[field] ?? '');
      if (!new RegExp(re, 'i').test(v)) fails.push(`${tool}.${field} 不匹配 /${re}/：「${v.slice(0, 40)}」`);
    }
  }
  return done(fails, 'checks ok');
}
