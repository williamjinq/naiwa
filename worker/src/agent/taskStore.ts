import { tr, type Lang } from '../i18n';
import { shortId } from '../auth';
import type { StickerColor } from '../types';

export type TaskStatus = 'queued' | 'running' | 'waiting_approval' | 'waiting_input' | 'done' | 'failed' | 'cancelled';

export const ACTIVE_STATUSES: TaskStatus[] = ['queued', 'running', 'waiting_approval', 'waiting_input'];

export interface AgentTask {
  id: string;
  title: string;
  brief: string;
  status: TaskStatus;
  origin: 'chat' | 'routine' | 'scan';
  /** One line of what the worker is doing right now. */
  progressNote: string | null;
  /** status waiting_input: what the worker asked the user. */
  question: string | null;
  resultSummary: string | null;
  result: string | null;
  error: string | null;
  createdAt: string;
  startedAt: string | null;
  finishedAt: string | null;
  /** Set on a sub-task: the task whose worker split it off. */
  parentId: string | null;
  /** Set when a routine run is executed as this task. */
  routineId: string | null;
  runId: string | null;
  /** The task's use of the Mac, if it needed it: active | takeover (waiting for the user) | closed. */
  computer: { status: string; takeoverReason: string | null } | null;
}

export interface TaskStep {
  id: string;
  taskId: string;
  /** tool: a tool call; note: worker narration; steer: a message from the user; approval: a decision. */
  kind: 'tool' | 'note' | 'steer' | 'approval';
  name: string | null;
  label: string;
  status: string;
  detail: string;
  color: StickerColor | null;
  actionId: string | null;
  createdAt: string;
}

export class TaskStore {
  constructor(private db: D1Database) {}

  async create(
    userId: string,
    input: { title: string; brief: string; origin?: 'chat' | 'routine' | 'scan'; parentId?: string; routineId?: string; runId?: string },
  ): Promise<AgentTask> {
    const task: AgentTask = {
      id: shortId('task'),
      title: input.title.slice(0, 80),
      brief: input.brief,
      status: 'queued',
      origin: input.origin ?? 'chat',
      progressNote: null,
      question: null,
      resultSummary: null,
      result: null,
      error: null,
      createdAt: new Date().toISOString(),
      startedAt: null,
      finishedAt: null,
      parentId: input.parentId ?? null,
      routineId: input.routineId ?? null,
      runId: input.runId ?? null,
      computer: null,
    };
    await this.db
      .prepare('INSERT INTO tasks (id, user_id, title, brief, status, origin, created_at, parent_id, routine_id, run_id) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)')
      .bind(task.id, userId, task.title, task.brief, task.status, task.origin, task.createdAt, task.parentId, task.routineId, task.runId)
      .run();
    return task;
  }

  async get(userId: string, id: string): Promise<AgentTask | null> {
    const row = await this.db.prepare(`SELECT tasks.*, cs.status AS computer_status, cs.takeover_reason AS computer_reason FROM tasks LEFT JOIN computer_sessions cs ON cs.task_id = tasks.id WHERE tasks.user_id = ? AND tasks.id = ?`).bind(userId, id).first<Record<string, unknown>>();
    return row ? mapTask(row) : null;
  }

  /** Top-level tasks (sub-tasks show inside their parent; patrols for 留意 aren't shown at all). */
  async list(userId: string, limit = 30): Promise<AgentTask[]> {
    const res = await this.db
      .prepare(`SELECT tasks.*, cs.status AS computer_status, cs.takeover_reason AS computer_reason FROM tasks LEFT JOIN computer_sessions cs ON cs.task_id = tasks.id WHERE tasks.user_id = ? AND tasks.parent_id IS NULL AND tasks.origin != 'scan' ORDER BY tasks.created_at DESC LIMIT ?`)
      .bind(userId, limit)
      .all<Record<string, unknown>>();
    return (res.results || []).map(mapTask);
  }

  async listActive(userId: string): Promise<AgentTask[]> {
    const res = await this.db
      .prepare(`SELECT tasks.*, cs.status AS computer_status, cs.takeover_reason AS computer_reason FROM tasks LEFT JOIN computer_sessions cs ON cs.task_id = tasks.id WHERE tasks.user_id = ? AND tasks.parent_id IS NULL AND tasks.origin != 'scan' AND tasks.status IN (${ACTIVE_STATUSES.map(() => '?').join(',')}) ORDER BY tasks.created_at ASC`)
      .bind(userId, ...ACTIVE_STATUSES)
      .all<Record<string, unknown>>();
    return (res.results || []).map(mapTask);
  }

  async listChildren(userId: string, parentId: string): Promise<AgentTask[]> {
    const res = await this.db
      .prepare(`SELECT tasks.*, cs.status AS computer_status, cs.takeover_reason AS computer_reason FROM tasks LEFT JOIN computer_sessions cs ON cs.task_id = tasks.id WHERE tasks.user_id = ? AND tasks.parent_id = ? ORDER BY tasks.created_at ASC`)
      .bind(userId, parentId)
      .all<Record<string, unknown>>();
    return (res.results || []).map(mapTask);
  }

  /** Top-level tasks that ended after `since` (for the nightly memory dream). */
  async listFinishedSince(userId: string, since: string | null, limit = 20): Promise<AgentTask[]> {
    const res = await this.db
      .prepare(
        "SELECT * FROM tasks WHERE user_id = ? AND parent_id IS NULL AND origin != 'scan' AND status IN ('done', 'failed') AND finished_at > ? ORDER BY finished_at ASC LIMIT ?",
      )
      .bind(userId, since ?? '', limit)
      .all<Record<string, unknown>>();
    return (res.results || []).map(mapTask);
  }

  /** Top-level tasks holding a worker slot (queued ones wait for one; sub-tasks don't need one). */
  async countRunning(userId: string, exceptId: string): Promise<number> {
    const row = await this.db
      .prepare("SELECT COUNT(*) AS n FROM tasks WHERE user_id = ? AND id != ? AND parent_id IS NULL AND origin != 'scan' AND status IN ('running', 'waiting_approval', 'waiting_input')")
      .bind(userId, exceptId)
      .first<{ n: number }>();
    return Number(row?.n ?? 0);
  }

  async update(
    userId: string,
    id: string,
    patch: Partial<Pick<AgentTask, 'status' | 'progressNote' | 'question' | 'resultSummary' | 'result' | 'error' | 'startedAt' | 'finishedAt'>>,
  ): Promise<void> {
    const cols: Record<string, string> = {
      status: 'status',
      progressNote: 'progress_note',
      question: 'question',
      resultSummary: 'result_summary',
      result: 'result',
      error: 'error',
      startedAt: 'started_at',
      finishedAt: 'finished_at',
    };
    const keys = Object.keys(patch).filter((k) => k in cols) as Array<keyof typeof patch>;
    if (!keys.length) return;
    await this.db
      .prepare(`UPDATE tasks SET ${keys.map((k) => `${cols[k]} = ?`).join(', ')} WHERE user_id = ? AND id = ?`)
      .bind(...keys.map((k) => patch[k] ?? null), userId, id)
      .run();
  }

  /** Marks a task finished unless it already is (e.g. cancelled while the last step ran). */
  async finish(userId: string, id: string, patch: { status: 'done' | 'failed' | 'cancelled'; resultSummary?: string; result?: string; error?: string }): Promise<boolean> {
    const res = await this.db
      .prepare(
        `UPDATE tasks SET status = ?, result_summary = ?, result = ?, error = ?, finished_at = ?, question = NULL
         WHERE user_id = ? AND id = ? AND status NOT IN ('done', 'failed', 'cancelled')`,
      )
      .bind(patch.status, patch.resultSummary ?? null, patch.result ?? null, patch.error ?? null, new Date().toISOString(), userId, id)
      .run();
    return (res.meta?.changes ?? 0) > 0;
  }

  async addStep(taskId: string, input: Omit<TaskStep, 'id' | 'taskId' | 'createdAt'>): Promise<TaskStep> {
    const step: TaskStep = { id: shortId('step'), taskId, createdAt: new Date().toISOString(), ...input };
    await this.db
      .prepare('INSERT INTO task_steps (id, task_id, kind, name, label, status, detail, color, action_id, created_at) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)')
      .bind(step.id, taskId, step.kind, step.name, step.label, step.status, step.detail.slice(0, 2000), step.color, step.actionId, step.createdAt)
      .run();
    return step;
  }

  async listSteps(taskId: string): Promise<TaskStep[]> {
    const res = await this.db
      .prepare('SELECT * FROM task_steps WHERE task_id = ? ORDER BY created_at ASC, rowid ASC')
      .bind(taskId)
      .all<Record<string, unknown>>();
    return (res.results || []).map(mapStep);
  }

  /** A message from the user for a running task; the worker picks it up before its next round. */
  async addSteer(taskId: string, text: string, lang: Lang): Promise<TaskStep> {
    return this.addStep(taskId, { kind: 'steer', name: null, label: tr(lang, '你补充了', 'You added'), status: 'pending', detail: text, color: 'sky', actionId: null });
  }

  /** Returns unread user messages for the task and marks them read. */
  async takeSteers(taskId: string): Promise<string[]> {
    const res = await this.db
      .prepare("UPDATE task_steps SET status = 'read' WHERE task_id = ? AND kind = 'steer' AND status = 'pending' RETURNING detail, created_at")
      .bind(taskId)
      .all<{ detail: string; created_at: string }>();
    return (res.results || []).sort((a, b) => a.created_at.localeCompare(b.created_at)).map((r) => r.detail);
  }

  /** What the user said to a task mid-way (read or not), for the memory dream. */
  async listSteers(taskId: string): Promise<string[]> {
    const res = await this.db
      .prepare("SELECT detail FROM task_steps WHERE task_id = ? AND kind = 'steer' ORDER BY created_at ASC")
      .bind(taskId)
      .all<{ detail: string }>();
    return (res.results || []).map((r) => r.detail);
  }
}

function mapTask(r: Record<string, unknown>): AgentTask {
  const s = (v: unknown) => (v == null ? null : String(v));
  return {
    id: String(r.id),
    title: String(r.title),
    brief: String(r.brief),
    status: String(r.status) as TaskStatus,
    origin: (String(r.origin) as AgentTask['origin']) || 'chat',
    progressNote: s(r.progress_note),
    question: s(r.question),
    resultSummary: s(r.result_summary),
    result: s(r.result),
    error: s(r.error),
    createdAt: String(r.created_at),
    startedAt: s(r.started_at),
    finishedAt: s(r.finished_at),
    parentId: s(r.parent_id),
    routineId: s(r.routine_id),
    runId: s(r.run_id),
    computer: r.computer_status ? { status: String(r.computer_status), takeoverReason: s(r.computer_reason) } : null,
  };
}

function mapStep(r: Record<string, unknown>): TaskStep {
  return {
    id: String(r.id),
    taskId: String(r.task_id),
    kind: String(r.kind) as TaskStep['kind'],
    name: r.name == null ? null : String(r.name),
    label: String(r.label),
    status: String(r.status),
    detail: String(r.detail ?? ''),
    color: r.color == null ? null : (String(r.color) as StickerColor),
    actionId: r.action_id == null ? null : String(r.action_id),
    createdAt: String(r.created_at),
  };
}
