/**
 * Process narration: the agent describing its own steps (「我先搜了一下」「让我看看」「根据搜索结果」). A chat
 * bubble holds only the final answer; steps belong on the status line. Checked per clause (split on
 * ，。！？；\n) so a narrating clause can go while the rest of the sentence stays. 「没搜到」 is not narration:
 * coming up empty is something the user needs to hear.
 */
export const PROCESS_NARRATION = new RegExp(
  [
    '(搜索|检索|查询)(了一下|了一圈|了下)',
    '(我|刚|刚才|刚刚)(先|又|再)?(搜|查|翻)了',
    '我(先|又|再)?看了(一下|一圈|下|一遍)',
    '(根据|从|按)(刚才的?|这次的?)?(搜索|查询|检索)(结果|到的)',
    // Announcing a step: 「我先搜一下」「让我看看」「等我查查」「稍等我查」. Not 「我去翻翻，弄好叫你」: after
    // delegate_task that's the answer (a short pre-tool 「我去查查。」 is held back by the loop anyway).
    '(让我|我先|先让我|等我)(搜|查|看|找|翻|想|确认|核实)',
    '稍等.{0,4}(搜|查|看|找|翻)',
    '^\\s*看看网上',
    '^\\s*(搜|翻)了一(下|圈)',
  ].join('|'),
);

const CLAUSE = /[^，,；;。！？!?\n]*[，,；;。！？!?\n]*/g;

/** One clause (or sentence) narrates the agent's process. */
export function isProcessNarration(text: string): boolean {
  return PROCESS_NARRATION.test(text);
}

/**
 * Drops clauses that narrate the process. A sentence whose clauses all go is dropped whole; a dropped
 * clause that ended a sentence hands its 。 to the clause before it. Leaves the text alone when nothing
 * else would remain (a reply that is only narration is better than none; the caller decides).
 */
export function stripProcessNarration(text: string): string {
  if (!PROCESS_NARRATION.test(text)) return text;
  let out = '';
  for (const clause of text.match(CLAUSE) ?? []) {
    if (!clause) continue;
    if (!isProcessNarration(clause)) {
      out += clause;
      continue;
    }
    // Keep the sentence end (and line breaks) of a dropped clause: 「A，搜了没搜到。」 → 「A。」
    const end = /[。！？!?\n]+$/.exec(clause)?.[0] ?? '';
    if (end) out = out.replace(/[，,；;]\s*$/, '') + (out && !/[。！？!?\n]$/.test(out) ? end : end.replace(/[^\n]/g, ''));
  }
  const cleaned = out
    .replace(/^[\s，,；;。]+/, '')
    .replace(/\n[ \t]*[，,；;。]+/g, '\n')
    .replace(/\n{3,}/g, '\n\n')
    .trim();
  return cleaned || text;
}

/** Visible length of what's left after stripping: punctuation and spaces don't count. */
export function answerLength(text: string): number {
  return text.replace(/[\p{P}\p{S}\s]/gu, '').length;
}
