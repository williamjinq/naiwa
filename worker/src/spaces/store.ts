import { shortId } from '../auth';
import type { StickerColor } from '../types';
import { applyOps, type SpaceOp } from './ops';

/** A small app the agent built for the user: its page, and the JSON state both of them edit. */
export interface Space {
  id: string;
  title: string;
  /** SF Symbol name. */
  symbol: string;
  color: StickerColor;
  /** One live line for the tile, e.g. 3/12 已收好. */
  summary: string;
  data: Record<string, unknown>;
  /** Bumped on every change to the page or its data. */
  rev: number;
  taskId: string | null;
  createdAt: string;
  updatedAt: string;
}

export const MAX_SPACE_HTML = 200_000;
export const MAX_SPACE_DATA = 256_000;
const COLORS: StickerColor[] = ['butter', 'blush', 'mint', 'sky', 'lilac', 'peach'];

export const spaceColor = (raw: unknown, fallback: StickerColor = 'mint'): StickerColor => (COLORS.includes(raw as StickerColor) ? (raw as StickerColor) : fallback);
/** SF Symbols are lowercase words with dots; anything else (or an "AI magic" sparkle) becomes the plain grid. */
export const spaceSymbol = (raw: unknown, fallback = 'square.grid.2x2'): string =>
  typeof raw === 'string' && /^[a-z0-9]+(\.[a-z0-9]+)*$/.test(raw) && raw.length <= 60 && !/sparkle|wand/.test(raw) ? raw : fallback;
const oneLine = (raw: unknown, max: number) => String(raw ?? '').replace(/\s+/g, ' ').trim().slice(0, max);

export interface SpaceInput {
  title: string;
  symbol?: unknown;
  color?: unknown;
  summary?: string;
  html: string;
  data: Record<string, unknown>;
  taskId?: string | null;
}

export class SpaceStore {
  constructor(private db: D1Database) {}

  async list(userId: string): Promise<Space[]> {
    const res = await this.db.prepare('SELECT * FROM spaces WHERE user_id = ? ORDER BY updated_at DESC LIMIT 200').bind(userId).all<Record<string, unknown>>();
    return (res.results || []).map(mapSpace);
  }

  async get(userId: string, id: string): Promise<(Space & { html: string }) | null> {
    const row = await this.db.prepare('SELECT * FROM spaces WHERE user_id = ? AND id = ?').bind(userId, id).first<Record<string, unknown>>();
    return row ? { ...mapSpace(row), html: String(row.html) } : null;
  }

  /** The ones these tasks made or changed. */
  async forTasks(userId: string, taskIds: string[]): Promise<Space[]> {
    if (!taskIds.length) return [];
    const res = await this.db
      .prepare(`SELECT * FROM spaces WHERE user_id = ? AND task_id IN (${taskIds.map(() => '?').join(',')}) ORDER BY updated_at ASC`)
      .bind(userId, ...taskIds)
      .all<Record<string, unknown>>();
    return (res.results || []).map(mapSpace);
  }

  /** With an id that's already there (a resent request), returns the existing one untouched. */
  async create(userId: string, input: SpaceInput, id = shortId('space')): Promise<Space> {
    const now = new Date().toISOString();
    await this.db
      .prepare('INSERT INTO spaces (id, user_id, title, symbol, color, summary, html, data, rev, task_id, created_at, updated_at) VALUES (?, ?, ?, ?, ?, ?, ?, ?, 1, ?, ?, ?) ON CONFLICT (id) DO NOTHING')
      .bind(id, userId, oneLine(input.title, 40) || '空间', spaceSymbol(input.symbol), spaceColor(input.color), oneLine(input.summary, 40), input.html, checkData(input.data), input.taskId ?? null, now, now)
      .run();
    const made = await this.get(userId, id);
    if (!made) throw new Error('That space id is taken.');
    return withoutHtml(made);
  }

  /**
   * Changes a space. Data edits are ops on whatever is there now, and the write only lands on the version it was
   * computed from (tried again otherwise), so two edits at once don't undo each other.
   */
  async update(
    userId: string,
    id: string,
    patch: { title?: string; symbol?: unknown; color?: unknown; summary?: string; html?: string; data?: Record<string, unknown>; ops?: SpaceOp[]; taskId?: string },
  ): Promise<{ space: Space; skipped: string[] } | null> {
    for (let attempt = 0; attempt < 8; attempt++) {
      const cur = await this.get(userId, id);
      if (!cur) return null;
      const { data, skipped } = applyOps(patch.data ?? cur.data, patch.ops ?? []);
      const res = await this.db
        .prepare('UPDATE spaces SET title = ?, symbol = ?, color = ?, summary = ?, html = ?, data = ?, task_id = ?, rev = rev + 1, updated_at = ? WHERE user_id = ? AND id = ? AND rev = ?')
        .bind(
          patch.title === undefined ? cur.title : oneLine(patch.title, 40) || cur.title,
          spaceSymbol(patch.symbol, cur.symbol),
          spaceColor(patch.color, cur.color),
          patch.summary === undefined ? cur.summary : oneLine(patch.summary, 40),
          patch.html ?? cur.html,
          checkData(data),
          patch.taskId ?? cur.taskId,
          new Date().toISOString(),
          userId,
          id,
          cur.rev,
        )
        .run();
      if (res.meta.changes) return { space: withoutHtml((await this.get(userId, id))!), skipped };
    }
    throw new Error('This space is being changed too fast; try again.');
  }

  async remove(userId: string, id: string): Promise<boolean> {
    return (await this.db.prepare('DELETE FROM spaces WHERE user_id = ? AND id = ?').bind(userId, id).run()).meta.changes > 0;
  }
}

function checkData(data: Record<string, unknown>): string {
  const text = JSON.stringify(data);
  if (text.length > MAX_SPACE_DATA) throw new Error('That is too much data for one space (256 KB).');
  return text;
}

function withoutHtml({ html: _, ...space }: Space & { html: string }): Space {
  return space;
}

function mapSpace(r: Record<string, unknown>): Space {
  let data: Record<string, unknown> = {};
  try {
    data = JSON.parse(String(r.data));
  } catch {}
  return {
    id: String(r.id),
    title: String(r.title),
    symbol: String(r.symbol),
    color: spaceColor(r.color),
    summary: String(r.summary ?? ''),
    data,
    rev: Number(r.rev),
    taskId: r.task_id ? String(r.task_id) : null,
    createdAt: String(r.created_at),
    updatedAt: String(r.updated_at),
  };
}
