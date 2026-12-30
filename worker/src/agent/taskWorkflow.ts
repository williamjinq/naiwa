import { languageRule, specsFor, tr, userLang, type Lang } from '../i18n';
import { WorkerEntrypoint, WorkflowEntrypoint, type WorkflowEvent, type WorkflowStep } from 'cloudflare:workers';
import { shortId } from '../auth';
import { ConnectorStore } from '../connectors/store';
import { buildToolkit } from '../connectors/toolkit';
import { D1AgentStore, MEMORY_PROFILE_KEY } from '../d1Store';
import { personalInfoPromptSection } from '../personalInfo';
import { resolveEffectiveBrain } from '../llm';
import { formatLocal, type ToolExecutionResult, type ToolSpec } from '../tools';
import { patrolEnded, patrolPrompt, patrolToolkit } from '../notices/scan';
import { CHECK_TOOL, checkOwes, checkRun, executeCheckTool, REPORT_CHECK } from '../notices/checks';
import { ADD_NOTICE, executeNoticeTool, noticeTaskEnded, TASK_ERRORS, TASK_NOTICE_TOOL } from '../notices/tools';
import type { ToolEvent, WorkerEnv } from '../types';
import { executeSpaceTool, isSpaceTool, SPACE_TOOLS } from '../spaces/tools';
import { executeCalls, type LoopToolkit } from './loop';
import { runModelRound, type RoundResult, type Turn } from './model';
import { MAX_PARALLEL_TASKS, routerStub, startTask, wakeTask, type RouterEvent } from './tasks';
import { ACTIVE_STATUSES, TaskStore, type AgentTask } from './taskStore';
import { computerEnabled, releaseComputer } from '../computer/sessions';
import { COMPUTER_SPECS, computerPromptBlock, executeComputerTool, isComputerTool, TAKEOVER_SPEC, TAKEOVER_TOOL } from '../computer/tools';

export interface TaskParams {
  taskId: string;
  userId: string;
}

/**
 * Limits. Workflows have no request timeout, so rounds aren't capped by the platform any more; what
 * stops a task is its token budget (with a "wrap up" nudge first), plus a high round cap and repeat
 * detection as safety nets against a model stuck in a loop.
 */
const MAX_ROUNDS = 100;
/** Separate invocation for model calls and tool runs (fresh subrequest/CPU limits each time). */
export interface TaskRunnerRpc {
  modelRound(params: string): Promise<string>;
  toolStep(params: string): Promise<string>;
  releaseComputer(params: string): Promise<void>;
}
/** Default token budget per task (input + output, summed over rounds); TASK_TOKEN_BUDGET overrides. */
const DEFAULT_TOKEN_BUDGET = 2_000_000;
/** A patrol only skims; it runs every day. */
const SCAN_TOKEN_BUDGET = 300_000;
/** Share of the budget (or rounds) after which the worker is told to wrap up. */
const WRAP_UP_AT = 0.8;
/** Nobody watches a worker's stream, and a model that thinks, then writes a whole file into one call, is silent for
 *  minutes: the chat's 45 s would cut it off every time. */
const ROUND_IDLE_MS = 240_000;
/** The same call (tool + arguments) runs at most this many times per task. */
const MAX_SAME_CALL = 2;
/** Output cap per model call. Gemini counts thinking toward it, so it must leave room to think. */
const MAX_TOKENS = 32768;
/** Per tool result kept in the transcript. */
const TOOL_OUTPUT_CHARS = 12_000;
/** Beyond this the oldest tool results are trimmed before each model call. */
const TRANSCRIPT_BUDGET = 400_000;
/**
 * Waiting for the user (approval / answer) or sub-tasks: wake on an event, else re-check D1 every
 * hour, for 24h. Kept coarse because every check is a step (Workers Free allows 1,024 per instance).
 */
const WAIT_CHECKS = 24;
const ASK_TOOL = 'ask_user';

const ASK_SPEC: ToolSpec = {
  name: ASK_TOOL,
  description:
    "Ask the user one question when you truly can't continue without something only they know. The task pauses until they answer (the answer arrives as the next message). Prefer a sensible assumption instead.",
  parameters: {
    type: 'object',
    properties: {
      question: { type: 'string', description: "One short question in the user's language; say what you'll assume if they don't answer." },
    },
    required: ['question'],
  },
};

const SPAWN_TOOL = 'spawn_subtasks';
/** Sub-tasks per call, and in total per task. */
const MAX_SUBTASKS_PER_CALL = 4;
const MAX_SUBTASKS = 8;

const SPAWN_SPEC: ToolSpec = {
  name: SPAWN_TOOL,
  description:
    'Split off independent parts of this task to run in parallel, each by its own worker with a fresh context (e.g. research 3 cities at once). Use it only for parts that are big and independent; small lookups are faster done yourself. The task waits until all of them finish, then their reports arrive as the next message.',
  parameters: {
    type: 'object',
    properties: {
      subtasks: {
        type: 'array',
        description: `At most ${MAX_SUBTASKS_PER_CALL}.`,
        items: {
          type: 'object',
          properties: {
            title: { type: 'string', description: 'Short title, 4–12 characters' },
            brief: { type: 'string', description: "Self-contained instruction: the sub-worker sees only this, not your task or the user's chat." },
          },
          required: ['title', 'brief'],
        },
      },
    },
    required: ['subtasks'],
  },
};

/** What this worker may do beyond its tools, by kind of task. */
export interface WorkerRole {
  /** A user is around to answer (not for routines or sub-tasks). */
  canAsk: boolean;
  /** Top-level tasks may split; sub-tasks may not split again. */
  canSpawn: boolean;
  /** The patrol for 留意: read-only tools, a prompt of its own, no slot, never shown as a task. */
  scan?: boolean;
  /** A run of a recurring routine: it can record what it found. */
  check?: boolean;
  /** Part of a routine's run: it reports to its parent, and only the parent raises cards. */
  noCards?: boolean;
}

export interface TaskMeta {
  brief: string;
  parentId: string | null;
  routineId: string | null;
  runId: string | null;
  origin: 'chat' | 'routine' | 'scan';
  check?: boolean;
  /** Missing on tasks started before the app said its language. */
  lang?: Lang;
}

interface ToolStepOutput {
  outputs: unknown[];
  awaiting: string[];
  question: string | null;
  children: string[];
}

/**
 * A background task worker: its own session and context, every tool, up to 30 rounds.
 * Each model call and each batch of tool calls is a Workflow step, so the task survives restarts,
 * and it can pause for hours waiting on the user's approval or answer.
 */
export class TaskWorkflow extends WorkflowEntrypoint<WorkerEnv, TaskParams> {
  async run(event: WorkflowEvent<TaskParams>, step: WorkflowStep): Promise<void> {
    const { taskId, userId } = event.payload;
    const env = this.env;
    const tasks = new TaskStore(env.DB);
    const emit = (ev: RouterEvent) => routerStub(env, userId).broadcast(ev).catch(() => {});
    const emitTask = async () => {
      const t = await tasks.get(userId, taskId);
      if (t && t.origin !== 'scan') await emit({ type: 'task', task: t });
    };
    // Model calls and tool runs happen in a separate invocation (TaskRunner), each with fresh
    // subrequest and CPU limits; this instance itself only makes a few internal calls per step.
    const runner = env.TASK_RUNNER ?? {
      modelRound: (p: string) => modelRoundJob(env, p),
      toolStep: (p: string) => toolStepJob(env, p),
      releaseComputer: (p: string) => releaseComputerJob(env, p),
    };
    // The task's browser windows on the Mac (if any) close when it ends.
    const release = () =>
      step.do('computer-release', { retries: { limit: 2, delay: '10 seconds' }, timeout: '5 minutes' }, () => runner.releaseComputer(JSON.stringify({ userId, taskId })));

    let meta: TaskMeta = { brief: '', parentId: null, routineId: null, runId: null, origin: 'chat' };
    try {
      meta = JSON.parse(
        await step.do('meta', async () => {
          const [t, lang, run] = await Promise.all([tasks.get(userId, taskId), userLang(env.DB, userId), checkRun(env.DB, userId, taskId)]);
          return JSON.stringify({
            lang,
            check: !!run,
            brief: t?.brief ?? '', parentId: t?.parentId ?? null, routineId: t?.routineId ?? null, runId: t?.runId ?? null, origin: t?.origin ?? 'chat' });
        }),
      ) as TaskMeta;
      const lang = meta.lang ?? 'zh';
      const l = (zh: string, en: string) => tr(lang, zh, en);
      const scan = meta.origin === 'scan';
      const role: WorkerRole = scan
        ? { canAsk: false, canSpawn: false, scan }
        : { canAsk: !meta.parentId && meta.origin !== 'routine', canSpawn: !meta.parentId, check: meta.check, noCards: !!meta.parentId && meta.origin === 'routine' };

      // Wait for a free worker slot (at most MAX_PARALLEL_TASKS per user; sub-tasks run on their parent's).
      for (let i = 0; ; i++) {
        const slot = await step.do(`slot-${i}`, async () => {
          const t = await tasks.get(userId, taskId);
          if (!t || !ACTIVE_STATUSES.includes(t.status)) return 'gone';
          if (!meta.parentId && !scan && (await tasks.countRunning(userId, taskId)) >= MAX_PARALLEL_TASKS) return 'wait';
          await tasks.update(userId, taskId, { status: 'running', startedAt: new Date().toISOString(), progressNote: l('开始干活', 'Getting started') });
          await emitTask();
          return 'go';
        });
        if (slot === 'gone') return;
        if (slot === 'go') break;
        // Each check is a step: look every minute for 4 hours.
        if (i >= 240) throw new Error(TASK_ERRORS.queue[lang]);
        await step.sleep(`slot-wait-${i}`, '1 minute');
      }

      const ready = await step.do('check-brain', async () => {
        const brain = await resolveEffectiveBrain(userId, new D1AgentStore(env.DB, env), env, 'task');
        return brain.provider !== 'demo' && !!brain.apiKey;
      });
      if (!ready) throw new Error(TASK_ERRORS.noModel[lang]);

      const transcript: Turn[] = [{ role: 'user', text: meta.brief }];
      let spawned = 0;
      let report = '';
      const budget = scan ? SCAN_TOKEN_BUDGET : Number(env.TASK_TOKEN_BUDGET) > 0 ? Number(env.TASK_TOKEN_BUDGET) : DEFAULT_TOKEN_BUDGET;
      let used = 0;
      let nudged = false;
      let mustAnswer = false;
      let reminded = false;
      const callCounts = new Map<string, number>();

      for (let r = 0; r < MAX_ROUNDS; r++) {
        const steers = await step.do(`steer-${r}`, () => tasks.takeSteers(taskId));
        if (steers.length) transcript.push({ role: 'user', text: steers.map((s) => `${l('[用户补充]', '[User added]')} ${s}`).join('\n\n') });

        // Near the budget (or the round cap): tell the worker to finish with what it has.
        if (!nudged && (used >= budget * WRAP_UP_AT || r >= MAX_ROUNDS * WRAP_UP_AT)) {
          nudged = true;
          transcript.push({
            role: 'user',
            text: l(
              '[预算提醒] 这个任务的预算快用完了。不要再开新的搜索或阅读，最多再补一两个关键查询，然后基于已有信息给出最终报告，并说明哪些还没核实。',
              "[Budget reminder] This task's budget is nearly used up. Start no new searches or reading; make one or two more key lookups at most, then give the final report from what you have and say what is still unchecked.",
            ),
          });
        }
        const forceAnswer = mustAnswer || used >= budget || r === MAX_ROUNDS - 1;
        const round = JSON.parse(
          await step.do(
            `llm-${r}`,
            { retries: { limit: 3, delay: '10 seconds', backoff: 'exponential' }, timeout: '10 minutes' },
            () => runner.modelRound(JSON.stringify({ userId, taskId, role, meta, transcript, forceAnswer } satisfies ModelRoundParams)),
          ),
        ) as RoundResult;
        used += (round.usage?.input ?? 0) + (round.usage?.output ?? 0);

        if (!round.calls.length) {
          if (round.text.trim()) {
            transcript.push({ role: 'assistant', text: round.text, raw: round.raw });
            report = round.text.trim();
            // A routine that waits for something may not end without its result, or a find without its card. Asked once.
            if (role.check && !reminded && !forceAnswer) {
              reminded = true;
              const owes = await step.do(`owes-${r}`, () => checkOwes(env.DB, userId, taskId));
              if (owes) {
                transcript.push({
                  role: 'user',
                  text:
                    owes === 'result'
                      ? l(`[还差一步] 这次的结果还没记下：调用 ${REPORT_CHECK}，等到了再放卡片，然后收尾。`, `[One thing left] This run's result isn't recorded: call ${REPORT_CHECK}, then add_notice if it's there, then finish.`)
                      : l(`[还差一步] 等到了，但还没放卡片：调用 ${ADD_NOTICE}，然后收尾。`, `[One thing left] You found it but there is no card yet: call ${ADD_NOTICE}, then finish.`),
                });
                continue;
              }
            }
            break;
          }
          // An empty reply (e.g. all the output went to thinking) isn't kept: a request may not end
          // on a model turn. Ask once more for the report, tools off; give up after that.
          if (forceAnswer && mustAnswer) break;
          transcript.push({ role: 'user', text: l('[请直接写最终报告] 基于以上信息，现在就给出最终报告，不要再调用工具。', '[Write the final report now] From the information above, with no more tool calls.') });
          mustAnswer = true;
          continue;
        }
        transcript.push({ role: 'assistant', text: round.text, calls: round.calls, raw: round.raw });

        // Repeat detection: an identical call that already ran MAX_SAME_CALL times is not run again.
        const blocked = round.calls.map((c) => {
          const key = `${c.name}:${JSON.stringify(c.args)}`;
          const n = (callCounts.get(key) ?? 0) + 1;
          callCounts.set(key, n);
          return n > MAX_SAME_CALL;
        });
        // A round of nothing but repeats means the worker is going in circles: make it answer.
        if (blocked.every(Boolean)) mustAnswer = true;

        // Tool side effects must not repeat, so this step is never retried.
        const out = JSON.parse(
          await step.do(`tools-${r}`, { retries: { limit: 0, delay: 0 }, timeout: '10 minutes' }, () =>
            runner.toolStep(JSON.stringify({ userId, taskId, role, meta, round, blocked, spawned } satisfies ToolStepParams)),
          ),
        ) as ToolStepOutput;
        transcript.push({ role: 'tool', results: round.calls.map((c, i) => ({ id: c.id, name: c.name, output: out.outputs[i] })) });

        spawned += out.children.length;
        if (out.children.length) transcript.push({ role: 'user', text: await this.waitForChildren(step, r, userId, taskId, out.children, emitTask, lang) });
        if (out.awaiting.length) transcript.push({ role: 'user', text: await this.waitForApprovals(step, r, userId, taskId, out.awaiting, emitTask, lang) });
        if (out.question) {
          await step.do(`ask-${r}`, { retries: { limit: 1, delay: '5 seconds' } }, () => routerStub(env, userId).relayTask(userId, taskId, 'question'));
          transcript.push({ role: 'user', text: await this.waitForAnswer(step, r, userId, taskId, emitTask, lang) });
        }
      }

      console.log(`task ${taskId} finished: ${used} tokens of ${budget}`);
      await release().catch((err) => console.warn('computer release failed', taskId, err instanceof Error ? err.message : err));
      const finished = await step.do('finish', async () => {
        const body = report || l('这次没整理出结果。', 'This one came back without a result.');
        const summary = summarize(body);
        const ok = await tasks.finish(userId, taskId, { status: 'done', resultSummary: summary, result: body });
        if (ok) {
          await afterFinish(env, userId, taskId, meta, { status: 'completed', summary, output: body });
          await emitTask();
        }
        return ok;
      });
      // Sub-task reports go to the parent worker, not the chat; a patrol's only output is its cards.
      if (finished && !meta.parentId && !scan) {
        await step.do('relay-done', { retries: { limit: 1, delay: '5 seconds' } }, () => routerStub(env, userId).relayTask(userId, taskId, 'done'));
      }
    } catch (err) {
      const error = err instanceof Error ? err.message : String(err);
      console.error('task failed', taskId, error);
      await release().catch(() => {});
      const changed = await step.do('fail', async () => {
        const ok = await tasks.finish(userId, taskId, { status: 'failed', error: error.slice(0, 500) });
        if (ok) {
          await afterFinish(env, userId, taskId, meta, { status: 'failed', summary: `Failed: ${error.slice(0, 60)}`, output: error });
          await emitTask();
        }
        return ok;
      });
      if (changed && !meta.parentId && meta.origin !== 'scan') {
        await step.do('relay-failed', { retries: { limit: 1, delay: '5 seconds' } }, () => routerStub(env, userId).relayTask(userId, taskId, 'failed'));
      }
    }
  }

  /** Pauses until every sub-task has ended; returns their reports, for the model. */
  private async waitForChildren(step: WorkflowStep, r: number, userId: string, taskId: string, childIds: string[], emitTask: () => Promise<void>, lang: Lang): Promise<string> {
    const l = (zh: string, en: string) => tr(lang, zh, en);
    const tasks = new TaskStore(this.env.DB);
    const report = (children: AgentTask[]) =>
      children
        .map((c) =>
          c.status === 'done'
            ? `### ${c.title}\n${(c.result ?? '').slice(0, 6000)}`
            : `### ${c.title}\n(${c.status === 'cancelled' ? l('被取消了', 'cancelled') : c.status === 'failed' ? l(`失败：${c.error ?? ''}`, `failed: ${c.error ?? ''}`) : l('没在时限内完成', 'not finished in time')})`,
        )
        .join('\n\n');
    for (let k = 0; k < WAIT_CHECKS; k++) {
      const note = await step.do(`children-${r}-${k}`, async () => {
        const children = (await Promise.all(childIds.map((id) => tasks.get(userId, id)))).filter((c): c is AgentTask => Boolean(c));
        if (children.some((c) => ACTIVE_STATUSES.includes(c.status))) return '';
        await tasks.update(userId, taskId, { progressNote: l('子任务都完成了，汇总中', 'All parts are done, putting them together') });
        await emitTask();
        return `${l('[子任务结果]', '[Sub-task results]')}\n${report(children)}`;
      });
      if (note) return note;
      await waitForWake(step, `children-wait-${r}-${k}`);
    }
    return step.do(`children-timeout-${r}`, async () => {
      const children = (await Promise.all(childIds.map((id) => tasks.get(userId, id)))).filter((c): c is AgentTask => Boolean(c));
      return `${l('[子任务结果] 等了 24 小时还有子任务没完成，用已有的结果继续。', '[Sub-task results] After 24 hours some sub-tasks are still not done; carry on with what there is.')}\n${report(children)}`;
    });
  }

  /** Pauses until every proposed write action is approved or denied; returns what happened, for the model. */
  private async waitForApprovals(step: WorkflowStep, r: number, userId: string, taskId: string, actionIds: string[], emitTask: () => Promise<void>, lang: Lang): Promise<string> {
    const l = (zh: string, en: string) => tr(lang, zh, en);
    const cstore = new ConnectorStore(this.env.DB, this.env);
    const tasks = new TaskStore(this.env.DB);
    for (let k = 0; k < WAIT_CHECKS; k++) {
      const note = await step.do(`approval-${r}-${k}`, async () => {
        const actions = await Promise.all(actionIds.map((id) => cstore.getAction(userId, id)));
        if (actions.some((a) => a?.status === 'pending')) return '';
        const lines = actions.map((a) => {
          if (!a) return l('- 一个操作找不到了，当作没执行。', '- One action could not be found: treat it as not done.');
          if (a.status === 'approved') return `${l(`- 「${a.label}」用户批准了，已执行。结果：`, `- "${a.label}": the user approved it and it ran. Result: `)}${(a.result ?? '').slice(0, 1500)}`;
          if (a.status === 'denied') return l(`- 「${a.label}」用户拒绝了：没有执行，也不要换个方式绕过去。`, `- "${a.label}": the user declined it. It did not run; don't look for a way around that.`);
          return `${l(`- 「${a.label}」执行失败：`, `- "${a.label}" failed: `)}${(a.result ?? '').slice(0, 500)}`;
        });
        await tasks.update(userId, taskId, { status: 'running', progressNote: l('收到你的决定，继续', 'Got your decision, carrying on') });
        await emitTask();
        return `${l('[审批结果]', '[Approval results]')}\n${lines.join('\n')}`;
      });
      if (note) return note;
      await waitForWake(step, `approval-wait-${r}-${k}`);
    }
    await step.do(`approval-timeout-${r}`, async () => {
      await tasks.update(userId, taskId, { status: 'running', progressNote: l('审批超时，继续', 'No decision came, carrying on without it') });
      await emitTask();
    });
    return l('[审批结果] 用户 24 小时内没有处理，这些操作没有执行。在报告里说明需要用户之后自己确认。', '[Approval results] The user did not decide within 24 hours, so these actions did not run. Say in the report that they still need the user.');
  }

  /** Pauses until the user answers the worker's question (relayed by the router). */
  private async waitForAnswer(step: WorkflowStep, r: number, userId: string, taskId: string, emitTask: () => Promise<void>, lang: Lang): Promise<string> {
    const l = (zh: string, en: string) => tr(lang, zh, en);
    const tasks = new TaskStore(this.env.DB);
    for (let k = 0; k < WAIT_CHECKS; k++) {
      const answer = await step.do(`answer-${r}-${k}`, async () => {
        const got = await tasks.takeSteers(taskId);
        if (!got.length) return '';
        await tasks.update(userId, taskId, { status: 'running', question: null, progressNote: l('收到你的回复，继续', 'Got your answer, carrying on') });
        await emitTask();
        return got.join('\n\n');
      });
      if (answer) return `${l('[用户回复]', '[User answered]')} ${answer}`;
      await waitForWake(step, `answer-wait-${r}-${k}`);
    }
    await step.do(`answer-timeout-${r}`, async () => {
      await tasks.update(userId, taskId, { status: 'running', question: null, progressNote: l('没等到回复，按假设继续', 'No answer came, carrying on with an assumption') });
      await emitTask();
    });
    return l('[用户 24 小时内没有回复] 按最合理的假设继续，并在报告里写明你的假设。', '[No answer within 24 hours] Carry on with the most sensible assumption and state it in the report.');
  }
}

export interface ModelRoundParams {
  userId: string;
  taskId: string;
  role: WorkerRole;
  meta: TaskMeta;
  transcript: Turn[];
  forceAnswer: boolean;
}

/** One model call for a task worker; returns a RoundResult as JSON. */
export async function modelRoundJob(env: WorkerEnv, raw: string): Promise<string> {
  const { userId, taskId, role, meta, transcript, forceAnswer } = JSON.parse(raw) as ModelRoundParams;
  const store = new D1AgentStore(env.DB, env);
  const [brain, toolkit] = await Promise.all([
    resolveEffectiveBrain(userId, store, env, 'task'),
    workerToolkit(userId, store, env, taskId, role, { onAsk: () => {}, onSpawn: () => {} }),
  ]);
  // A page is a lot of writing and little puzzling: with high thinking one takes minutes.
  if (brain.thinkingLevel === 'high' && meta.brief.startsWith('[build_space')) brain.thinkingLevel = 'medium';
  const res = await runModelRound(brain, {
    system: role.scan ? await patrolPrompt(userId, store, toolkit.promptBlock) : await workerPrompt(userId, store, toolkit.promptBlock, role, meta),
    transcript: compact(transcript),
    tools: forceAnswer ? [] : specsFor(meta.lang ?? 'zh', toolkit.specs),
    maxTokens: MAX_TOKENS,
    timeoutMs: ROUND_IDLE_MS,
  });
  return JSON.stringify(res);
}

export interface ToolStepParams {
  userId: string;
  taskId: string;
  role: WorkerRole;
  meta: TaskMeta;
  round: RoundResult;
  blocked: boolean[];
  spawned: number;
}

/** Runs one round's tool calls and records them; returns a ToolStepOutput as JSON. */
export async function toolStepJob(env: WorkerEnv, raw: string): Promise<string> {
  const { userId, taskId, role, meta, round, blocked, spawned } = JSON.parse(raw) as ToolStepParams;
  const lang = meta.lang ?? 'zh';
  const tasks = new TaskStore(env.DB);
  const emit = async (ev: RouterEvent): Promise<void> => {
    if (!role.scan) await routerStub(env, userId).broadcast(ev).catch(() => {});
  };
  const emitTask = async () => {
    const t = await tasks.get(userId, taskId);
    if (t) await emit({ type: 'task', task: t });
  };
  const store = new D1AgentStore(env.DB, env);
  let question: string | null = null;
  const children: string[] = [];
  const toolkit = await workerToolkit(userId, store, env, taskId, role, {
    onAsk: (q) => (question = q),
    onSpawn: async (subtasks) => {
      const room = Math.max(0, MAX_SUBTASKS - spawned);
      const started: AgentTask[] = [];
      for (const sub of subtasks.slice(0, Math.min(room, MAX_SUBTASKS_PER_CALL))) {
        const child = await startTask(env, userId, { title: sub.title, brief: sub.brief, origin: meta.origin, parentId: taskId });
        children.push(child.id);
        started.push(child);
        await emit({ type: 'task', task: child });
      }
      return started;
    },
  });
  const results = await executeCalls(
    {
      specs: toolkit.specs,
      execute: async (name, args) => {
        const i = round.calls.findIndex((c) => c.name === name && c.args === args);
        if (i >= 0 && blocked[i]) {
          return {
            event: { id: shortId('tool'), name, label: 'Skipped a repeat', status: 'error', detail: `${name} with the same input ran ${MAX_SAME_CALL} times already`, color: 'blush' },
            output: { error: `You already ran this exact call ${MAX_SAME_CALL} times. Use the earlier results or try something different.` },
          };
        }
        return toolkit.execute(name, args);
      },
    },
    round.calls,
  );
  if (round.text.trim()) {
    const note = await tasks.addStep(taskId, { kind: 'note', name: null, label: tr(lang, '想法', 'Thought'), status: 'done', detail: round.text.trim(), color: null, actionId: null });
    await emit({ type: 'task_step', taskId, step: note });
  }
  for (const res of results) {
    const s = await tasks.addStep(taskId, {
      kind: 'tool',
      name: res.event.name,
      label: res.event.label,
      status: res.event.status,
      detail: res.event.detail,
      color: res.event.color,
      actionId: res.event.actionId ?? null,
    });
    await emit({ type: 'task_step', taskId, step: s });
  }
  const last = results[results.length - 1].event;
  const awaitingEvents = results.map((x) => x.event).filter((e) => e.status === 'awaiting' && e.actionId);
  await tasks.update(userId, taskId, {
    progressNote: `${last.label}${last.detail ? `${tr(lang, '：', ': ')}${last.detail}` : ''}`.replace(/\s+/g, ' ').slice(0, 80),
    ...(awaitingEvents.length ? { status: 'waiting_approval' } : question ? { status: 'waiting_input', question } : {}),
  });
  await emitTask();
  if (awaitingEvents.length) await postApprovalCard(env, userId, taskId, awaitingEvents, emit);
  if (children.length) await tasks.update(userId, taskId, { progressNote: tr(lang, `等 ${children.length} 个子任务完成`, `Waiting for ${children.length} part${children.length === 1 ? '' : 's'} to finish`) });
  const output: ToolStepOutput = {
    outputs: results.map((x) => clip(x.output)),
    awaiting: awaitingEvents.map((e) => e.actionId!),
    question,
    children,
  };
  return JSON.stringify(output);
}

/** Runs a task worker's model calls and tool batches, each call in its own invocation. */
export class TaskRunner extends WorkerEntrypoint<WorkerEnv> implements TaskRunnerRpc {
  modelRound(params: string): Promise<string> {
    return modelRoundJob(this.env, params);
  }
  toolStep(params: string): Promise<string> {
    return toolStepJob(this.env, params);
  }
  releaseComputer(params: string): Promise<void> {
    return releaseComputerJob(this.env, params);
  }
}

export async function releaseComputerJob(env: WorkerEnv, raw: string): Promise<void> {
  const { userId, taskId } = JSON.parse(raw) as { userId: string; taskId: string };
  await releaseComputer(env, userId, taskId);
}

/** Bookkeeping when a task ends: wake the parent waiting on it, or record the routine run it was. */
async function afterFinish(
  env: WorkerEnv,
  userId: string,
  taskId: string,
  meta: TaskMeta,
  outcome: { status: 'completed' | 'failed'; summary: string; output: string },
): Promise<void> {
  if (meta.parentId) await wakeTask(env, meta.parentId);
  else {
    // 留意 must never keep a task from ending.
    try {
      const store = new D1AgentStore(env.DB, env);
      const task = await new TaskStore(env.DB).get(userId, taskId);
      if (task) await (task.origin === 'scan' ? patrolEnded(store, userId, task) : noticeTaskEnded(env, store, userId, task));
    } catch (err) {
      console.error('notice after task failed', taskId, err instanceof Error ? err.message : err);
    }
  }
  if (meta.runId || meta.routineId) {
    const store = new D1AgentStore(env.DB, env);
    const finishedAt = new Date().toISOString();
    if (meta.runId) {
      await store.updateRoutineRun(userId, meta.runId, { status: outcome.status, summary: outcome.summary.slice(0, 72), output: outcome.output, finishedAt });
    }
    if (meta.routineId) await store.updateRoutine(userId, meta.routineId, { lastRunAt: finishedAt, lastOutput: outcome.summary.slice(0, 72) });
  }
}

async function waitForWake(step: WorkflowStep, name: string): Promise<void> {
  try {
    await step.waitForEvent(name, { type: 'wake', timeout: '1 hour' });
  } catch {
    // Timed out: re-check D1 anyway (covers a wake that was sent before we started waiting, or lost).
  }
}

/** The worker's tools: everything the user's connectors offer, plus ask_user / spawn_subtasks by role. */
async function workerToolkit(
  userId: string,
  store: D1AgentStore,
  env: WorkerEnv,
  taskId: string,
  role: WorkerRole,
  hooks: { onAsk: (q: string) => void; onSpawn: (subtasks: Array<{ title: string; brief: string }>) => Promise<AgentTask[]> | void },
): Promise<LoopToolkit & { promptBlock: string }> {
  if (role.scan) return patrolToolkit(userId, store, env, taskId);
  const computerOn = computerEnabled(env);
  const [toolkit, computerBlock] = await Promise.all([
    buildToolkit(userId, store, env, { origin: 'task', taskId }),
    computerOn ? computerPromptBlock(env, userId) : Promise.resolve(''),
  ]);
  const lang = await userLang(env.DB, userId);
  let asked = false;
  let split = false;
  return {
    specs: [
      ...toolkit.specs,
      ...(role.noCards ? [] : [TASK_NOTICE_TOOL]),
      ...(role.check ? [CHECK_TOOL] : []),
      ...SPACE_TOOLS,
      ...(computerOn ? COMPUTER_SPECS : []),
      ...(computerOn && role.canAsk ? [TAKEOVER_SPEC] : []),
      ...(role.canAsk ? [ASK_SPEC] : []),
      ...(role.canSpawn ? [SPAWN_SPEC] : []),
    ],
    promptBlock: computerBlock ? `${toolkit.promptBlock}\n\n${computerBlock}` : toolkit.promptBlock,
    async execute(name, args): Promise<ToolExecutionResult> {
      if (name === REPORT_CHECK && role.check) return executeCheckTool(env.DB, userId, taskId, args, lang);
      if (name === ADD_NOTICE && !role.noCards) return executeNoticeTool(store, userId, name, args, { from: 'task', taskId });
      if (isSpaceTool(name)) {
        return executeSpaceTool(env, userId, name, args, { taskId, onChange: (space) => void routerStub(env, userId).broadcast({ type: 'space', space }).catch(() => {}) });
      }
      if (isComputerTool(name)) {
        if (name === TAKEOVER_TOOL && asked) {
          return {
            event: { id: shortId('tool'), name, label: 'Question skipped', status: 'error', detail: 'one question at a time', color: 'blush' },
            output: { error: 'You already asked the user something this round; wait for that first.' },
          };
        }
        return executeComputerTool(env, userId, taskId, name, args, {
          onTakeover: role.canAsk
            ? (reason) => {
                asked = true;
                hooks.onAsk(tr(lang, `需要你接手浏览器：${reason}`, `The browser needs you: ${reason}`));
              }
            : undefined,
        });
      }
      if (name === SPAWN_TOOL && role.canSpawn) {
        const id = shortId('tool');
        const list = (Array.isArray(args.subtasks) ? args.subtasks : [])
          .map((x) => ({ title: String((x as Record<string, unknown>)?.title ?? '').trim() || tr(lang, '子任务', 'Part'), brief: String((x as Record<string, unknown>)?.brief ?? '').trim() }))
          .filter((x) => x.brief);
        if (!list.length || split) {
          return {
            event: { id, name, label: 'Split skipped', status: 'error', detail: split ? 'one split per round' : 'no subtasks', color: 'blush' },
            output: { error: split ? 'Split once per round.' : 'subtasks must be a list of {title, brief}.' },
          };
        }
        split = true;
        const started = (await hooks.onSpawn(list)) ?? [];
        if (!started.length) {
          return {
            event: { id, name, label: 'Split skipped', status: 'error', detail: `limit of ${MAX_SUBTASKS} sub-tasks reached`, color: 'blush' },
            output: { error: `This task already used its ${MAX_SUBTASKS} sub-tasks. Do the rest yourself.` },
          };
        }
        return {
          event: { id, name, label: tr(lang, `拆成了 ${started.length} 个子任务`, `Split into ${started.length} part${started.length === 1 ? '' : 's'}`), status: 'done', detail: started.map((t) => t.title).join(tr(lang, '、', ', ')), color: 'sky' },
          output: {
            started: started.map((t) => ({ id: t.id, title: t.title })),
            ...(started.length < list.length ? { note: `Only ${started.length} started (limit reached); do the rest yourself.` } : {}),
            then: 'Running in parallel. Their reports arrive as the next message; wait for them before writing your report.',
          },
        };
      }
      if (name !== ASK_TOOL || !role.canAsk) return toolkit.execute(name, args);
      const question = String(args.question ?? '').trim();
      const id = shortId('tool');
      if (!question || asked) {
        return {
          event: { id, name, label: 'Question skipped', status: 'error', detail: question ? 'one question at a time' : 'empty question', color: 'blush' },
          output: { error: question ? 'Ask one question at a time.' : 'question is required' },
        };
      }
      asked = true;
      hooks.onAsk(question.slice(0, 500));
      return {
        event: { id, name, label: tr(lang, '问了你一个问题', 'Asked you a question'), status: 'done', detail: question, color: 'sky' },
        output: { status: 'sent', note: "The task pauses until the user answers; their answer arrives as the next message." },
      };
    },
  };
}

async function workerPrompt(userId: string, store: D1AgentStore, connectorsBlock: string, role: WorkerRole, meta: TaskMeta): Promise<string> {
  const [settings, profile, memories, personalInfo] = await Promise.all([
    store.getSettings(userId),
    store.getUserValue(userId, MEMORY_PROFILE_KEY),
    store.listMemories(userId),
    personalInfoPromptSection(store.env, userId),
  ]);
  const about =
    profile?.trim() ||
    memories
      .filter((m) => m.pinned)
      .slice(0, 8)
      .map((m) => `- ${m.title}: ${m.content}`)
      .join('\n') ||
    '(Nothing yet.)';

  return `You are the background worker of ${settings.personaName} (Naiwa${tr(settings.language, ' / 奶蛙', '')}), a personal agent in the user's iPhone app. The chat agent handed you one task, written as the first message. Do it fully on your own with your tools, then report back. The user doesn't watch your steps; they get your final report (the chat agent tells them the gist).

How to work:
- Plan briefly, then act. Run independent tool calls in parallel (several searches at once). When details matter, read the actual page (fetch_webpage) instead of trusting a snippet.
- If you have the user's Mac (see below), use it when the job needs a real browser (logins, forms, JavaScript-heavy sites), files, or code; browser actions run one after another, not in parallel.
${
    role.canAsk
      ? "- Prefer finishing with a sensible, stated assumption over asking. Use ask_user only when you truly can't continue without something only the user knows."
      : meta.parentId
        ? '- You are a sub-task of a bigger task: do exactly your part. Nobody can answer questions, so make sensible, stated assumptions.'
        : "- This is a scheduled routine: the user isn't around to answer, so make sensible, stated assumptions."
  }${
    role.canSpawn
      ? '\n- For a big task with clearly independent parts (several cities, products, or sources to research in depth), spawn_subtasks runs them in parallel; then combine their reports. Don\'t split small jobs.'
      : ''
  }
- Write actions (sending email, creating events, writing to Notion, MCP actions that change things) need the user's approval: call the tool and the task pauses until they decide; you'll be told the outcome. Never claim an action happened unless the outcome says so.
- You don't see the chat with the user. When the task depends on what they're in the middle of (today's plans, something they just asked about, a decision they made), read it with read_chat instead of guessing.
- Messages starting with ${tr(settings.language, '[用户补充]', '[User added]')} are the user adding details or changing the plan mid-task: follow them.
${
    role.noCards
      ? ''
      : `- ${ADD_NOTICE} is for what the user must see or decide and would otherwise miss: something they asked you to watch, or a deadline or problem you ran into on the way. ${
          meta.origin === 'routine' ? 'The brief says when this run deserves one.' : "Not for this task's own result: that goes to the chat anyway."
        }\n`
  }- Stop as soon as the task is done. Don't pad.
- ${languageRule(settings.language)}

Final report (your last message, with no tool calls):
- In the user's language. The first line is the conclusion in one plain sentence (no heading, no bold); it is shown as the summary.
- Then the details in Markdown: concise and concrete (numbers, dates, names, prices), with source links for facts from the web. No emoji.

## About the user
${about}

${personalInfo}

${connectorsBlock}

Now: ${formatLocal(new Date().toISOString(), settings.timezone, settings.language)} (${settings.timezone}).`;
}

/** Puts the approve/deny cards for a task's write actions into the chat. */
async function postApprovalCard(env: WorkerEnv, userId: string, taskId: string, events: ToolEvent[], emit: (ev: RouterEvent) => Promise<void>): Promise<void> {
  const tasks = new TaskStore(env.DB);
  const task = await tasks.get(userId, taskId);
  const store = new D1AgentStore(env.DB, env);
  const lang = await userLang(env.DB, userId);
  const message = await store.addMessage(userId, {
    role: 'assistant',
    content: tr(lang, `「${task?.title ?? '后台任务'}」这一步要你点个头：`, `"${task?.title ?? 'Background task'}" needs your OK for this step:`),
    toolEvents: events.map((e) => ({ ...e, taskId })),
  });
  await emit({ type: 'message', message });
}

function clip(output: unknown): unknown {
  const text = JSON.stringify(output) ?? 'null';
  return text.length <= TOOL_OUTPUT_CHARS ? output : { truncated: text.slice(0, TOOL_OUTPUT_CHARS), note: 'Output cut to fit.' };
}

/** Keeps the transcript under budget by trimming the oldest tool results (the last few stay whole). */
function compact(transcript: Turn[]): Turn[] {
  let size = JSON.stringify(transcript).length;
  if (size <= TRANSCRIPT_BUDGET) return transcript;
  const out = transcript.map((t) => ({ ...t })) as Turn[];
  const toolIdx = out.map((t, i) => (t.role === 'tool' ? i : -1)).filter((i) => i >= 0);
  for (const i of toolIdx.slice(0, -4)) {
    const t = out[i] as Extract<Turn, { role: 'tool' }>;
    const before = JSON.stringify(t).length;
    out[i] = { role: 'tool', results: t.results.map((x) => ({ ...x, output: { trimmed: 'Earlier result removed to save space; re-run the tool if you need it.' } })) };
    size -= before - JSON.stringify(out[i]).length;
    if (size <= TRANSCRIPT_BUDGET) break;
  }
  return out;
}

/** The report's first line, without Markdown, as a one-line summary. */
function summarize(report: string): string {
  const line = report.split('\n').map((l) => l.replace(/^[#>\-*\s]+/, '').replace(/[*_`]/g, '').trim()).find(Boolean) ?? '';
  return line.slice(0, 140);
}
