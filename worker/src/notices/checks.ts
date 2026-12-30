import { shortId } from '../auth';
import { tr, type Lang } from '../i18n';
import type { ToolExecutionResult, ToolSpec } from '../tools';
import type { RoutineCheck } from '../types';

/**
 * Routines that wait for something (tickets, a price, a new post). Each run records in a few words what it found, on
 * its own row and only while it runs, so the history on a card is what really happened. Nothing found: no card.
 */
export const REPORT_CHECK = 'report_check';
const OUTCOMES = { found: 'hit', still_there: 'hit', nothing: 'miss', could_not_check: 'failed' } as const;

export const CHECK_TOOL: ToolSpec = {
  name: REPORT_CHECK,
  description:
    'Record what this run found, for a routine that waits for something. Call it once you know, before any add_notice. The app keeps it and shows the last few on the card, so never list earlier results yourself.',
  parameters: {
    type: 'object',
    properties: {
      outcome: {
        type: 'string',
        enum: Object.keys(OUTCOMES),
        description:
          "found: what the user is waiting for is there. still_there: the last run already found it and nothing about it is new. nothing: you looked and it isn't there. could_not_check: the page didn't open, wanted a login or didn't show it, so you don't know. Never report nothing when you couldn't look.",
      },
      result: { type: 'string', description: "The result itself in 2–8 characters, in the user's language: 没有余票, 余 4 张, ¥2,980, 官网打不开" },
    },
    required: ['outcome', 'result'],
  },
};

/** The routine run a task is, and what it has recorded so far. */
export interface CheckRun {
  runId: string;
  routineId: string;
  routineName: string;
  watch: string | null;
  outcome: RoutineCheck['outcome'] | null;
  result: string;
  /** Set with a hit: the key of its card. */
  key: string | null;
}

/** null when the task isn't a run of a recurring routine: a one-time one reports to the chat instead. */
export async function checkRun(db: D1Database, userId: string, taskId: string): Promise<CheckRun | null> {
  const row = await db
    .prepare(
      `SELECT run.id, run.check_outcome, run.check_result, run.check_key, r.id AS routine_id, r.name, r.watch
       FROM tasks t JOIN routine_runs run ON run.id = t.run_id JOIN routines r ON r.id = run.routine_id
       WHERE t.user_id = ? AND t.id = ? AND r.run_once = 0`,
    )
    .bind(userId, taskId)
    .first<Record<string, string | null>>();
  return row
    ? {
        runId: row.id!,
        routineId: row.routine_id!,
        routineName: row.name!,
        watch: row.watch || null,
        outcome: (row.check_outcome as CheckRun['outcome']) || null,
        result: row.check_result ?? '',
        key: row.check_key,
      }
    : null;
}

/** The last run before this one that could look, if it found something. Runs that failed say nothing either way. */
export async function lastHit(db: D1Database, routineId: string, exceptRunId = ''): Promise<{ result: string; key: string } | null> {
  const row = await db
    .prepare("SELECT check_outcome, check_result, check_key FROM routine_runs WHERE routine_id = ? AND id != ? AND check_outcome IN ('hit', 'miss') ORDER BY started_at DESC LIMIT 1")
    .bind(routineId, exceptRunId)
    .first<Record<string, string | null>>();
  return row?.check_outcome === 'hit' && row.check_key ? { result: row.check_result ?? '', key: row.check_key } : null;
}

export async function executeCheckTool(db: D1Database, userId: string, taskId: string, args: Record<string, unknown>, lang: Lang): Promise<ToolExecutionResult> {
  const id = shortId('tool');
  const t = (zh: string, en: string) => tr(lang, zh, en);
  const refuse = (error: string): ToolExecutionResult => ({
    event: { id, name: REPORT_CHECK, label: t('结果没记上', "The result wasn't recorded"), status: 'error', detail: error, color: 'blush' },
    output: { error },
  });
  const run = await checkRun(db, userId, taskId);
  if (!run) return refuse('This is not a run of a recurring routine.');
  const said = String(args.outcome ?? '') as keyof typeof OUTCOMES;
  const outcome = OUTCOMES[said];
  if (!outcome) return refuse(`outcome must be one of ${Object.keys(OUTCOMES).join(', ')}`);
  const result = String(args.result ?? '').replace(/\s+/g, ' ').trim();
  const max = lang === 'en' ? 28 : 16;
  if (!result) return refuse('result is required');
  if (result.length > max) return refuse(`result is too long: at most ${max} characters. The details belong in the card.`);
  if (run.outcome === 'hit' && outcome !== 'hit') {
    const raised = await db.prepare('SELECT 1 FROM notices WHERE user_id = ? AND dedupe_key = ? AND task_id = ?').bind(userId, run.key, taskId).first();
    if (raised) return refuse('This run already raised its card.');
  }
  const before = outcome === 'hit' ? await lastHit(db, run.routineId, run.runId) : null;
  const key = outcome !== 'hit' ? null : said === 'still_there' && before ? before.key : `watch:${run.runId}`;
  await db
    .prepare("UPDATE routine_runs SET check_outcome = ?, check_result = ?, check_key = ? WHERE user_id = ? AND id = ? AND status = 'running'")
    .bind(outcome, result, key, userId, run.runId)
    .run();
  return {
    event: { id, name: REPORT_CHECK, label: t('记下了这次的结果', 'Recorded the result'), status: 'done', detail: result, color: outcome === 'hit' ? 'butter' : 'sky' },
    output: {
      recorded: result,
      next:
        outcome !== 'hit'
          ? 'No card this time. Finish with one short sentence.'
          : said === 'still_there' && before
            ? 'The user already got a card for this. Call add_notice only if a fact on it changed.'
            : 'Now call add_notice once, with what they need to act on it.',
    },
  };
}

/** What a watch still owes before it may end: its result, or the card for what it found. */
export async function checkOwes(db: D1Database, userId: string, taskId: string): Promise<'result' | 'card' | null> {
  const run = await checkRun(db, userId, taskId);
  if (!run) return null;
  if (!run.outcome) return run.watch ? 'result' : null;
  if (run.outcome !== 'hit') return null;
  // A card the user already handled, or one left out because its topic is muted, was still taken care of.
  const done = await db
    .prepare(
      `SELECT 1 WHERE EXISTS (SELECT 1 FROM notices WHERE user_id = ?1 AND dedupe_key = ?2)
         OR EXISTS (SELECT 1 FROM task_steps WHERE task_id = ?3 AND name = 'add_notice' AND status = 'done')`,
    )
    .bind(userId, run.key, taskId)
    .first();
  return done ? null : 'card';
}

/** The run is over. One that broke off, or never said what it found, counts as failed: not knowing isn't "nothing". */
export async function closeCheck(db: D1Database, userId: string, run: CheckRun, failed: boolean): Promise<void> {
  if (run.outcome === 'hit' || !(failed ? run.watch || run.outcome : run.watch && !run.outcome)) return;
  await db.prepare("UPDATE routine_runs SET check_outcome = 'failed', check_result = CASE check_outcome WHEN 'failed' THEN check_result ELSE '' END WHERE user_id = ? AND id = ?").bind(userId, run.runId).run();
}

/** How many runs in a row, up to this one, couldn't look, and the key all of them share. Zero when this one could. */
export async function blockedStreak(db: D1Database, run: CheckRun): Promise<{ count: number; key: string }> {
  const { results } = await db
    .prepare(
      `SELECT id FROM routine_runs WHERE routine_id = ?1 AND check_outcome = 'failed'
         AND started_at > COALESCE((SELECT MAX(started_at) FROM routine_runs WHERE routine_id = ?1 AND check_outcome IN ('hit', 'miss')), '')
       ORDER BY started_at`,
    )
    .bind(run.routineId)
    .all<{ id: string }>();
  const count = results.at(-1)?.id === run.runId ? results.length : 0;
  return { count, key: `blocked:${results[0]?.id ?? run.runId}` };
}

/** Instructions for a run of a routine that waits for something. */
export function watchBrief(lang: Lang, watch: string, last: { result: string } | null): string {
  return tr(
    lang,
    `用户在等的是：「${watch}」。查清楚后先调用 ${REPORT_CHECK}，记下这次的结果。没等到就到此为止：不放卡片，最后用一句话收尾。网页打不开、要登录、看不到关键信息，是「没查成」（could_not_check），不是「没有」。等到了，再用 add_notice 放一张卡片到「留意」：标题写等到了什么，正文写具体的时间、数量、价格，和用户自己的安排有关的也说一句；action 用能直接去办这件事的网址（kind: "url"，label 如「去买票」），没有合适的网址就用 chat；imageUrl 填你打开过的网页给出的一张相关图片，没有就不填；不填 key。以前几次的结果 App 会自己附在卡片上，不要写进正文。只查看，不要替用户下单或付款。${last ? `上一次已经等到了：「${last.result}」。这次如果还是同一件事、没有新变化，outcome 用 still_there。` : ''}`,
    `The user is waiting for: "${watch}". Once you know, call ${REPORT_CHECK} first to record this run's result. If it isn't there, stop: no card, and finish with one sentence. A page that won't open, wants a login or doesn't show the key fact is could_not_check, not nothing. If it is there, put one card in Heads-up with add_notice: the title says what is there now; the body gives the time, number or price, and how it fits the user's own plans if it does; action is the address where they can act on it (kind: "url", label such as "Buy tickets"), or chat if there is no such address; imageUrl is one fitting picture given by a page you opened, or left out; leave out key. The app adds the earlier results to the card itself, so don't write them in the body. Only look: never order or pay for the user.${last ? ` The last run already found it: "${last.result}". If this is still the same thing with nothing new, use the outcome still_there.` : ''}`,
  );
}
