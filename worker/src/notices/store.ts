import { tr, type Lang } from '../i18n';
import { shortId } from '../auth';
import type { RoutineCheck } from '../types';
import { ATTENTION_MS, quietTopics, topicKey, type QuietTopic, type TopicCard } from './attention';

export type NoticeStatus = 'open' | 'done' | 'dismissed' | 'muted';

export interface NoticeAction {
  label: string;
  /** chat: puts value in the composer; url: opens it; space / task: opens that id. */
  kind: 'chat' | 'url' | 'space' | 'task';
  value: string;
}

/** Something that needs the user's attention. */
export interface Notice {
  id: string;
  title: string;
  body: string;
  weight: 'urgent' | 'fyi';
  topic: string;
  source: string;
  action: NoticeAction | null;
  dueAt: string | null;
  taskId: string | null;
  status: NoticeStatus;
  createdAt: string;
  decidedAt: string | null;
  /** A picture of the user's own store (/api/images/:id). */
  image: NoticeImage | null;
  /** The routine that raised it, while it still exists. */
  routine: { name: string; intervalMinutes: number; watch: string | null } | null;
  /** That routine's last few recorded runs, oldest first, read fresh each time: also the ones since the card went up. */
  checks: RoutineCheck[];
}

export interface NoticeImage {
  id: string;
  width: number;
  height: number;
}

const CHECKS_SHOWN = 3;
/** Every read goes through this, so a card's history always comes from the runs themselves. */
const CARD = `notices.*,
  (SELECT json_object('name', r.name, 'intervalMinutes', r.interval_minutes, 'watch', r.watch)
   FROM routines r WHERE r.id = notices.routine_id AND r.user_id = notices.user_id) AS routine,
  (SELECT json_group_array(json_object('at', c.started_at, 'outcome', c.check_outcome, 'result', COALESCE(c.check_result, '')))
   FROM (SELECT started_at, check_outcome, check_result FROM routine_runs run
         WHERE run.routine_id = notices.routine_id AND run.user_id = notices.user_id AND run.check_outcome IS NOT NULL
         ORDER BY run.started_at DESC LIMIT ${CHECKS_SHOWN}) c) AS checks`;

/** The patrol: a quiet background look through calendar, mail, reminders and spaces for things worth a card. */
export interface ScanState {
  every: 'off' | 'daily' | '4h';
  running: boolean;
  lastAt: string | null;
  /** Why the last one failed, in a line for the user; null when it worked. */
  error: string | null;
}

export const NOTICE_STATUSES: NoticeStatus[] = ['open', 'done', 'dismissed', 'muted'];
const ACTION_KINDS: NoticeAction['kind'][] = ['chat', 'url', 'space', 'task'];

export interface NoticeInput {
  /** Which real-world thing this is about; the same thing always gets the same key. */
  key: string;
  title: string;
  body?: string;
  weight?: Notice['weight'];
  topic?: string;
  source?: string;
  action?: NoticeAction | null;
  dueAt?: string | null;
  taskId?: string | null;
  /** What is lost if the user misses it; such a card is never quieted. */
  risk?: 'payment' | 'security' | 'deadline' | 'none';
  atStake?: boolean;
  routineId?: string | null;
  image?: NoticeImage | null;
}

export interface NoticeWithKey extends Notice {
  key: string;
}

export class NoticeStore {
  constructor(private db: D1Database) {}

  async listOpen(userId: string): Promise<NoticeWithKey[]> {
    const res = await this.db
      .prepare(
        `SELECT ${CARD} FROM notices WHERE user_id = ? AND status = 'open'
         ORDER BY weight = 'urgent' DESC, due_at IS NULL, due_at ASC, created_at DESC LIMIT 100`,
      )
      .bind(userId)
      .all<Record<string, unknown>>();
    return (res.results || []).map(mapNotice);
  }

  async listHandled(userId: string, opts: { limit: number; since?: string }): Promise<NoticeWithKey[]> {
    const res = await this.db
      .prepare(`SELECT ${CARD} FROM notices WHERE user_id = ? AND status != 'open' AND decided_at >= ? ORDER BY decided_at DESC LIMIT ?`)
      .bind(userId, opts.since ?? '', opts.limit)
      .all<Record<string, unknown>>();
    return (res.results || []).map(mapNotice);
  }

  /** What the user did with each topic's cards lately, newest first. */
  async topicCards(userId: string, now = Date.now()): Promise<TopicCard[]> {
    const res = await this.db
      .prepare(
        `SELECT topic, status, created_at, seen_at, acted_at, at_stake FROM notices
         WHERE user_id = ?1 AND topic != '' AND (created_at >= ?2 OR acted_at >= ?2 OR status = 'muted') ORDER BY created_at DESC`,
      )
      .bind(userId, new Date(now - ATTENTION_MS).toISOString())
      .all<Record<string, string | null>>();
    return (res.results || []).map((r) => ({ topic: r.topic!, status: r.status!, createdAt: r.created_at!, seenAt: r.seen_at, actedAt: r.acted_at, atStake: !!Number(r.at_stake) }));
  }

  async quietTopics(userId: string): Promise<QuietTopic[]> {
    const now = Date.now();
    return quietTopics(await this.topicCards(userId, now), now);
  }

  /** The user wants this topic after all: what they ignored before is forgotten, and its muted cards become plain dismissed ones. */
  async welcomeTopic(userId: string, topic: string): Promise<void> {
    const { results } = await this.db.prepare("SELECT DISTINCT topic FROM notices WHERE user_id = ? AND topic != ''").bind(userId).all<{ topic: string }>();
    const same = (results || []).map((r) => r.topic).filter((t) => topicKey(t) === topicKey(topic));
    await this.db
      .prepare(
        `UPDATE notices SET acted_at = ?, status = CASE status WHEN 'muted' THEN 'dismissed' ELSE status END
         WHERE user_id = ? AND topic IN (SELECT value FROM json_each(?))`,
      )
      .bind(new Date().toISOString(), userId, JSON.stringify(same))
      .run();
  }

  async markSeen(userId: string): Promise<void> {
    await this.db.prepare("UPDATE notices SET seen_at = ? WHERE user_id = ? AND status = 'open' AND seen_at IS NULL").bind(new Date().toISOString(), userId).run();
  }

  /** The user pressed the card's button. The card stays. */
  async markUsed(userId: string, id: string): Promise<void> {
    await this.db.prepare('UPDATE notices SET acted_at = ? WHERE user_id = ? AND id = ?').bind(new Date().toISOString(), userId, id).run();
  }

  async get(userId: string, id: string): Promise<NoticeWithKey | null> {
    const row = await this.db.prepare(`SELECT ${CARD} FROM notices WHERE user_id = ? AND id = ?`).bind(userId, id).first<Record<string, unknown>>();
    return row ? mapNotice(row) : null;
  }

  async countByTask(userId: string, taskId: string): Promise<number> {
    const row = await this.db.prepare('SELECT COUNT(*) AS n FROM notices WHERE user_id = ? AND task_id = ?').bind(userId, taskId).first<{ n: number }>();
    return Number(row?.n ?? 0);
  }

  /** The card for the same thing: the same key, or the very same title. A routine's find goes by key alone: sold out and back again is news under the same title. */
  async find(userId: string, input: NoticeInput): Promise<NoticeWithKey | null> {
    const row = await this.db
      .prepare(
        `SELECT ${CARD} FROM notices WHERE user_id = ?1 AND (dedupe_key = ?2 OR (?2 NOT LIKE 'watch:%' AND title = ?3 AND created_at > ?4))
         ORDER BY dedupe_key = ?2 DESC, created_at DESC LIMIT 1`,
      )
      .bind(userId, input.key, input.title, new Date(Date.now() - 14 * 86_400_000).toISOString())
      .first<Record<string, unknown>>();
    return row ? mapNotice(row) : null;
  }

  /** An open card for the same thing is refreshed; one the user already handled stays handled. */
  async upsert(userId: string, input: NoticeInput): Promise<{ notice: NoticeWithKey; outcome: 'created' | 'updated' | 'handled' }> {
    const existing = await this.find(userId, input);
    const now = new Date().toISOString();
    const action = input.action ? JSON.stringify(input.action) : null;
    const image = input.image ? JSON.stringify(input.image) : null;
    if (!existing) {
      const id = shortId('ntc');
      const res = await this.db
        .prepare(
          `INSERT INTO notices (id, user_id, dedupe_key, title, body, weight, topic, source, action, due_at, task_id, at_stake, routine_id, image, status, created_at)
           VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, 'open', ?) ON CONFLICT (user_id, dedupe_key) DO NOTHING`,
        )
        .bind(id, userId, input.key, input.title, input.body ?? '', input.weight ?? 'fyi', input.topic ?? '', input.source ?? '', action, input.dueAt ?? null, input.taskId ?? null, input.atStake ? 1 : 0, input.routineId ?? null, image, now)
        .run();
      // Two calls at once for the same thing: the other one won, so this one refreshes it.
      if (!res.meta?.changes) return this.upsert(userId, input);
      return { notice: (await this.get(userId, id))!, outcome: 'created' };
    }
    if (existing.status !== 'open') return { notice: existing, outcome: 'handled' };
    await this.db
      .prepare("UPDATE notices SET title = ?, body = ?, weight = ?, topic = ?, source = ?, action = ?, due_at = ?, at_stake = ?, routine_id = COALESCE(?, routine_id), image = COALESCE(?, image) WHERE id = ? AND status = 'open'")
      .bind(input.title, input.body ?? '', input.weight ?? 'fyi', input.topic || existing.topic, input.source || existing.source, action, input.dueAt ?? null, input.atStake ? 1 : 0, input.routineId ?? null, image, existing.id)
      .run();
    return { notice: (await this.get(userId, existing.id)) ?? existing, outcome: 'updated' };
  }

  /** byUser: 知道了 or putting a card back says they want this kind of thing; an automatic close says nothing. */
  async setStatus(userId: string, id: string, status: NoticeStatus, byUser: boolean): Promise<NoticeWithKey | null> {
    const now = new Date().toISOString();
    const wanted = byUser && (status === 'done' || status === 'open');
    await this.db
      .prepare('UPDATE notices SET status = ?, decided_at = ?, acted_at = COALESCE(?, acted_at) WHERE user_id = ? AND id = ?')
      .bind(status, status === 'open' ? null : now, wanted ? now : null, userId, id)
      .run();
    return this.get(userId, id);
  }

  /** Open cards for what a routine was waiting for, or the one saying it can't look. */
  async openFromWatch(userId: string, routineId: string, kind: 'watch' | 'blocked' = 'watch'): Promise<NoticeWithKey[]> {
    const res = await this.db
      .prepare(`SELECT ${CARD} FROM notices WHERE user_id = ? AND routine_id = ? AND status = 'open' AND dedupe_key LIKE ?`)
      .bind(userId, routineId, `${kind}:%`)
      .all<Record<string, unknown>>();
    return (res.results || []).map(mapNotice);
  }

  /** Open cards a routine's earlier runs left behind: a newer run replaces them. */
  async openFromRoutine(userId: string, routineId: string, exceptTaskId: string): Promise<NoticeWithKey[]> {
    const res = await this.db
      .prepare(
        `SELECT ${CARD} FROM notices JOIN tasks ON tasks.id = notices.task_id
         WHERE notices.user_id = ? AND notices.status = 'open' AND tasks.routine_id = ? AND tasks.id != ?
           AND (notices.dedupe_key = 'task:' || tasks.id OR notices.dedupe_key = 'run:' || tasks.id)`,
      )
      .bind(userId, routineId, exceptTaskId)
      .all<Record<string, unknown>>();
    return (res.results || []).map(mapNotice);
  }
}

/** What the app gets: everything but the key. */
export function publicNotice({ key: _key, ...notice }: NoticeWithKey): Notice {
  return notice;
}

function mapNotice(r: Record<string, unknown>): NoticeWithKey {
  const s = (v: unknown) => (v == null ? null : String(v));
  const json = <T>(v: unknown): T | null => {
    try {
      return v ? (JSON.parse(String(v)) as T) : null;
    } catch {
      return null;
    }
  };
  return {
    id: String(r.id),
    key: String(r.dedupe_key),
    title: String(r.title),
    body: String(r.body ?? ''),
    weight: r.weight === 'urgent' ? 'urgent' : 'fyi',
    topic: String(r.topic ?? ''),
    source: String(r.source ?? ''),
    action: json<NoticeAction>(r.action),
    dueAt: s(r.due_at),
    taskId: s(r.task_id),
    status: String(r.status) as NoticeStatus,
    createdAt: String(r.created_at),
    decidedAt: s(r.decided_at),
    image: json<NoticeImage>(r.image),
    routine: json<NonNullable<Notice['routine']>>(r.routine),
    checks: (json<RoutineCheck[]>(r.checks) ?? []).sort((a, b) => a.at.localeCompare(b.at)),
  };
}

/** Checks a card's button: a real target, or an error the model can act on. */
export async function checkAction(db: D1Database, userId: string, raw: unknown, taskId: string | null, lang: Lang): Promise<NoticeAction | null> {
  if (raw === undefined || raw === null) return null;
  const a = raw as Record<string, unknown>;
  const kind = String(a.kind ?? '') as NoticeAction['kind'];
  if (!ACTION_KINDS.includes(kind)) throw new Error(`action.kind must be one of ${ACTION_KINDS.join(', ')}`);
  let value = String(a.value ?? '').trim();
  const label = String(a.label ?? '').trim().slice(0, lang === 'en' ? 24 : 12);
  if (kind === 'task' && !value && taskId) value = taskId;
  if (!value) throw new Error('action.value is empty');
  if (kind === 'url') {
    let url: URL | null = null;
    try {
      url = new URL(value);
    } catch {}
    if (!url || !/^https?:$/.test(url.protocol)) throw new Error('A url action needs a full http(s) link.');
  }
  if (kind === 'space' || kind === 'task') {
    const row = await db.prepare(`SELECT id FROM ${kind === 'space' ? 'spaces' : 'tasks'} WHERE user_id = ? AND id = ?`).bind(userId, value).first();
    if (!row) throw new Error(`There is no ${kind} with id ${value}.`);
  }
  const fallback = { chat: tr(lang, '问奶蛙', 'Ask Naiwa'), url: tr(lang, '打开链接', 'Open link'), space: tr(lang, '打开空间', 'Open space'), task: tr(lang, '看看', 'View') }[kind];
  return { label: label || fallback, kind, value: value.slice(0, 2000) };
}
