import { tr, userLang, type Lang } from '../i18n';
import { shortId } from '../auth';
import type { D1AgentStore } from '../d1Store';
import { buildToolkit, SUGGEST_TOOL } from '../connectors/toolkit';
import { AGENT_TOOLS, executeTool, formatLocal, type ToolExecutionResult, type ToolSpec } from '../tools';
import type { ChatMessage, WorkerEnv } from '../types';
import { ACTIVE_STATUSES, TaskStore, type AgentTask, type TaskStep } from './taskStore';
import type { LoopToolkit } from './loop';
import { releaseComputer } from '../computer/sessions';
import { ADD_NOTICE, executeNoticeTool, noticesPromptBlock, NOTICE_TOOLS, RESOLVE_NOTICE } from '../notices/tools';
import type { Notice, ScanState } from '../notices/store';
import { RECOMMEND, recommend, SavedStore } from '../saved';
import { SpaceStore, type Space } from '../spaces/store';
import { buildBrief, executeSpaceTool, isSpaceTool, ROUTER_SPACE_TOOLS, spacesPromptBlock, spaceTaskTitle } from '../spaces/tools';

/** Live events the router pushes to the app over its WebSocket. */
export type RouterEvent =
  | { type: 'task'; task: AgentTask }
  | { type: 'task_step'; taskId: string; step: TaskStep }
  | { type: 'message'; message: ChatMessage }
  | { type: 'space'; space: Space }
  | { type: 'space_deleted'; id: string }
  | { type: 'notice'; notice: Notice }
  /** The patrol started, ended, or its settings changed. */
  | { type: 'notice_scan'; scan: ScanState };

export const MAX_PARALLEL_TASKS = 3;

export function routerStub(env: WorkerEnv, userId: string) {
  return env.ROUTER.get(env.ROUTER.idFromName(userId));
}

/** Creates the task row and starts its worker. */
export async function startTask(
  env: WorkerEnv,
  userId: string,
  input: { title: string; brief: string; origin?: 'chat' | 'routine' | 'scan'; parentId?: string; routineId?: string; runId?: string },
): Promise<AgentTask> {
  const tasks = new TaskStore(env.DB);
  const task = await tasks.create(userId, input);
  try {
    await env.TASK_WORKFLOW.create({ id: task.id, params: { taskId: task.id, userId } });
  } catch (err) {
    const error = err instanceof Error ? err.message : String(err);
    await tasks.finish(userId, task.id, { status: 'failed', error });
    return { ...task, status: 'failed', error };
  }
  return task;
}

/** Wakes a worker that is waiting for the user (an approval or an answer). Harmless otherwise. */
export async function wakeTask(env: WorkerEnv, taskId: string): Promise<void> {
  try {
    await (await env.TASK_WORKFLOW.get(taskId)).sendEvent({ type: 'wake', payload: {} });
  } catch (err) {
    console.warn('wake task failed', taskId, err instanceof Error ? err.message : err);
  }
}

export async function cancelTask(env: WorkerEnv, userId: string, taskId: string): Promise<AgentTask | null> {
  const tasks = new TaskStore(env.DB);
  const task = await tasks.get(userId, taskId);
  if (!task) return null;
  if (!ACTIVE_STATUSES.includes(task.status)) return task;
  await tasks.finish(userId, taskId, { status: 'cancelled' });
  try {
    await (await env.TASK_WORKFLOW.get(taskId)).terminate();
  } catch (err) {
    console.warn('terminate task failed', taskId, err instanceof Error ? err.message : err);
  }
  await releaseComputer(env, userId, taskId).catch((err) => console.warn('computer release failed', taskId, err instanceof Error ? err.message : err));
  // Its sub-tasks stop with it.
  for (const child of await tasks.listChildren(userId, taskId)) {
    if (ACTIVE_STATUSES.includes(child.status)) await cancelTask(env, userId, child.id);
  }
  if (task.parentId) await wakeTask(env, task.parentId);
  return tasks.get(userId, taskId);
}

/** Passes a message from the user to a running task; the worker reads it before its next round. */
export async function messageTask(env: WorkerEnv, userId: string, taskId: string, text: string): Promise<{ task: AgentTask; step: TaskStep } | null> {
  const tasks = new TaskStore(env.DB);
  const task = await tasks.get(userId, taskId);
  if (!task || !ACTIVE_STATUSES.includes(task.status)) return null;
  const step = await tasks.addSteer(taskId, text.slice(0, 4000), await userLang(env.DB, userId));
  await wakeTask(env, taskId);
  return { task, step };
}

/** What the router knows about background work, injected into its system prompt every turn. */
export async function tasksPromptBlock(env: WorkerEnv, userId: string, timezone: string, lang: Lang): Promise<string> {
  const recent = await new TaskStore(env.DB).list(userId, 12);
  const dayAgo = Date.now() - 86_400_000;
  const active = recent.filter((t) => ACTIVE_STATUSES.includes(t.status));
  const finished = recent.filter((t) => !ACTIVE_STATUSES.includes(t.status) && Date.parse(t.finishedAt ?? t.createdAt) > dayAgo).slice(0, 5);
  const line = (t: AgentTask) => {
    const parts = [`- ${t.title} (${t.id}) — ${t.status}`];
    if (t.status === 'waiting_input' && t.question) parts.push(`  waiting for the user's answer to: ${t.question}`);
    else if (ACTIVE_STATUSES.includes(t.status) && t.progressNote) parts.push(`  now: ${t.progressNote}`);
    if (t.resultSummary) parts.push(`  result: ${t.resultSummary}`);
    if (t.error) parts.push(`  error: ${t.error.slice(0, 120)}`);
    if (t.finishedAt) parts.push(`  finished ${formatLocal(t.finishedAt, timezone, lang)}`);
    return parts.join('\n');
  };
  return `## Background tasks
Running:
${active.length ? active.map(line).join('\n') : '(none)'}

Finished in the last 24h:
${finished.length ? finished.map(line).join('\n') : '(none)'}`;
}

const ROUTER_TASK_TOOLS: ToolSpec[] = [
  {
    name: 'delegate_task',
    description:
      'Start a background task. A worker with every tool (web search and reading pages, the user\'s connected apps, many steps) does it in its own session while you keep chatting; the result comes back to this chat when it is done.',
    parameters: {
      type: 'object',
      properties: {
        title: { type: 'string', description: "Short title in the user's language, 4–12 characters, e.g. 周末市集调研" },
        brief: {
          type: 'string',
          description:
            "Self-contained instruction for the worker, who can't see this chat: the goal, what a good result looks like, constraints and preferences you know, relevant links, and the language to answer in.",
        },
      },
      required: ['title', 'brief'],
    },
  },
  {
    name: 'list_tasks',
    description: 'List recent background tasks with their status.',
    parameters: { type: 'object', properties: {} },
  },
  {
    name: 'get_task',
    description: "Read a background task's full result (or its progress if still running).",
    parameters: { type: 'object', properties: { taskId: { type: 'string' } }, required: ['taskId'] },
  },
  {
    name: 'message_task',
    description:
      "Pass the user's message to a running task: extra details, a change of plan, or the answer to a question the task asked. The worker reads it before its next step.",
    parameters: {
      type: 'object',
      properties: { taskId: { type: 'string' }, message: { type: 'string' } },
      required: ['taskId', 'message'],
    },
  },
  {
    name: 'cancel_task',
    description: 'Stop a running background task.',
    parameters: { type: 'object', properties: { taskId: { type: 'string' } }, required: ['taskId'] },
  },
];

/**
 * Connector tools the router may call itself: one call, fast, and structured data — answering
 * "what's on tomorrow" shouldn't wait for a background task. Creating an event is a single call
 * behind an approval card anyway. Email, Notion and MCP stay with workers: they're multi-step and
 * return text written by third parties, which is kept out of the router's context (it holds memory
 * and can start tasks) and read in a worker's isolated session instead.
 */
const ROUTER_CONNECTOR_TOOLS = new Set(['calendar_list_events', 'calendar_create_event', 'reminders_list', 'health_summary', SUGGEST_TOOL]);

/** Router tools: quick ones it runs itself, plus delegating to and managing background tasks. */
export async function buildRouterToolkit(
  userId: string,
  store: D1AgentStore,
  env: WorkerEnv,
  emit: (event: RouterEvent) => void,
): Promise<LoopToolkit & { promptBlock: string }> {
  const tasks = new TaskStore(env.DB);
  const [lang, full, noticesBlock, spacesBlock, savedCount] = await Promise.all([
    userLang(env.DB, userId),
    buildToolkit(userId, store, env, { origin: 'chat' }),
    noticesPromptBlock(env, userId),
    spacesPromptBlock(env, userId),
    new SavedStore(env.DB).count(userId).catch(() => 0),
  ]);
  const direct = full.specs.filter((t) => ROUTER_CONNECTOR_TOOLS.has(t.name));
  const directNames = direct.map((t) => t.name).filter((n) => n !== SUGGEST_TOOL);
  const t = (zh: string, en: string) => tr(lang, zh, en);
  let searches = 0;
  // A suggestion may check two things (is it on, what's the weather); its card may only link to what came back.
  let suggesting = false;
  let suggested = false;
  const found: Array<{ title: string; url: string }> = [];

  const event = (name: string, label: string, detail: string, extra: Partial<ToolExecutionResult['event']> = {}): ToolExecutionResult['event'] => ({
    id: shortId('tool'),
    name,
    label,
    status: 'done',
    detail,
    color: 'sky',
    ...extra,
  });

  return {
    specs: [...AGENT_TOOLS.filter((t) => t.name !== 'fetch_webpage'), ...direct, ...ROUTER_TASK_TOOLS, ...ROUTER_SPACE_TOOLS, ...NOTICE_TOOLS, RECOMMEND],
    promptBlock: `${full.promptBlock}

Which of these you use yourself: ${
      directNames.length ? directNames.join(', ') : 'none right now'
    } (quick lookups, and creating a calendar event). Everything else in the connected apps — email, Notion, files, to-do apps, Slack, GitHub and the rest, MCP servers — only a background task can use: delegate it.${
      direct.some((t) => t.name === SUGGEST_TOOL)
        ? ` Before delegating something that needs an app that isn't connected yet, call ${SUGGEST_TOOL} yourself instead (a task can't show the card).`
        : ''
    }

${spacesBlock}

## Saved items
${savedCount ? `${savedCount} on the user's list (search_saved reads them).` : '(none yet: they save links and notes from any app with the share sheet)'}

${noticesBlock}`,

    async execute(name, args): Promise<ToolExecutionResult> {
      const str = (k: string) => String(args[k] ?? '').trim();
      switch (name) {
        case 'web_search': {
          if (++searches > (suggesting ? 2 : 1)) {
            return {
              event: event(name, 'Search skipped', 'one quick search per reply', { status: 'error', color: 'blush' }),
              output: { error: suggesting ? 'That was the last search for this reply: suggest from what you have.' : 'You get one quick search per reply. For anything that needs more, use delegate_task.' },
            };
          }
          const res = await executeTool(userId, name, args, store);
          found.push(...((res.output as { results?: typeof found }).results ?? []));
          return res;
        }

        case 'search_saved':
          suggesting = true;
          return executeTool(userId, name, args, store);

        case RECOMMEND.name: {
          if (suggested) return { event: event(name, 'Card skipped', 'one card per reply', { status: 'error', color: 'blush' }), output: { error: 'The card is already shown. Write your reply.' } };
          const res = await recommend(env, userId, args, found, lang);
          suggested = res.event.status === 'done';
          return res;
        }

        case 'delegate_task': {
          const title = str('title') || t('后台任务', 'Background task');
          const brief = str('brief');
          if (!brief) return { event: event(name, 'Task not started', 'missing brief', { status: 'error', color: 'blush' }), output: { error: 'brief is required' } };
          const running = (await tasks.listActive(userId)).length;
          const task = await startTask(env, userId, { title, brief });
          emit({ type: 'task', task });
          if (task.status === 'failed') {
            return { event: event(name, 'Task failed to start', task.error ?? '', { status: 'error', color: 'blush', taskId: task.id }), output: { error: task.error } };
          }
          return {
            event: event(name, 'Started a task', title, { taskId: task.id }),
            output: {
              taskId: task.id,
              status: 'started',
              note:
                running >= MAX_PARALLEL_TASKS
                  ? `Queued: ${running} tasks are already running; it starts when one finishes. Tell the user in one line.`
                  : 'Running in the background. Tell the user in one short line that you are on it; the result comes back to this chat.',
            },
          };
        }

        case 'build_space': {
          const request = str('request');
          const space = str('spaceId') ? await new SpaceStore(env.DB).get(userId, str('spaceId')) : null;
          if (!request || (str('spaceId') && !space)) {
            return { event: event(name, t('空间没开始做', "The space wasn't started"), request ? t('找不到这个空间', "Can't find that space") : t('没说要什么', 'Nothing to make was given'), { status: 'error', color: 'blush' }), output: { error: request ? 'No space with that id.' : 'request is required' } };
          }
          const task = await startTask(env, userId, { title: spaceTaskTitle(lang, space, str('title')), brief: buildBrief(request, space, lang) });
          emit({ type: 'task', task });
          if (task.status === 'failed') return { event: event(name, t('空间没开始做', "The space wasn't started"), task.error ?? '', { status: 'error', color: 'blush', taskId: task.id }), output: { error: task.error } };
          return {
            event: event(name, space ? t('去改空间了', 'Changing the space') : t('去做空间了', 'Making the space'), space?.title ?? str('title'), { taskId: task.id }),
            output: { taskId: task.id, status: 'started', note: 'Being built in the background, about a minute or two. Tell the user in one short line; it comes back to this chat.' },
          };
        }

        case 'list_tasks': {
          const list = await tasks.list(userId, 10);
          return {
            event: event(name, 'Checked tasks', `${list.length} tasks`),
            output: list.map((t) => ({ id: t.id, title: t.title, status: t.status, progress: t.progressNote, question: t.question, summary: t.resultSummary, createdAt: t.createdAt })),
          };
        }

        case 'get_task': {
          const task = await tasks.get(userId, str('taskId'));
          if (!task) return { event: event(name, 'Task not found', str('taskId'), { status: 'error', color: 'blush' }), output: { error: 'no such task' } };
          const children = await tasks.listChildren(userId, task.id);
          return {
            event: event(name, 'Read task', task.title, { taskId: task.id }),
            output: {
              id: task.id,
              title: task.title,
              status: task.status,
              brief: task.brief,
              progress: task.progressNote,
              question: task.question,
              summary: task.resultSummary,
              result: task.result?.slice(0, 8000) ?? null,
              error: task.error,
              ...(children.length ? { subtasks: children.map((c) => ({ title: c.title, status: c.status, summary: c.resultSummary })) } : {}),
            },
          };
        }

        case 'message_task': {
          const sent = await messageTask(env, userId, str('taskId'), str('message'));
          if (!sent) return { event: event(name, 'Task not running', str('taskId'), { status: 'error', color: 'blush' }), output: { error: 'That task is not running anymore.' } };
          emit({ type: 'task_step', taskId: sent.task.id, step: sent.step });
          return { event: event(name, 'Told the task', sent.task.title, { taskId: sent.task.id }), output: { ok: true, note: 'Delivered; the worker reads it before its next step.' } };
        }

        case 'cancel_task': {
          const task = await cancelTask(env, userId, str('taskId'));
          if (!task) return { event: event(name, 'Task not found', str('taskId'), { status: 'error', color: 'blush' }), output: { error: 'no such task' } };
          emit({ type: 'task', task });
          return { event: event(name, 'Stopped a task', task.title, { taskId: task.id }), output: { ok: true, status: task.status } };
        }

        case ADD_NOTICE:
        case RESOLVE_NOTICE:
          return executeNoticeTool(store, userId, name, args, { from: 'chat' });

        default:
          if (isSpaceTool(name)) return executeSpaceTool(env, userId, name, args, { onChange: (space) => emit({ type: 'space', space }) });
          if (ROUTER_CONNECTOR_TOOLS.has(name)) return full.execute(name, args);
          return executeTool(userId, name, args, store);
      }
    },
  };
}
