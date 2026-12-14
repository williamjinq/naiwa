import { nextSlot } from './wallTime.js';
import fs from 'node:fs';
import path from 'node:path';
import crypto from 'node:crypto';
import { DatabaseSync } from 'node:sqlite';
import { generateSessionToken, hashPassword, normalizeEmail, verifyPassword } from './auth.js';
import type {
  AgentSettings,
  ChatMessage,
  LLMProvider,
  MemoryCard,
  MemoryKind,
  PublicAgentSettings,
  Routine,
  RoutineRun,
  StickerColor,
  ToolEvent,
  UserProfile,
} from './types.js';

export interface StoreOptions {
  dbPath?: string;
}

export interface ServerLLMDefaults {
  provider: 'openai' | 'anthropic' | 'demo';
  baseUrl: string;
  model: string;
  apiKey: string;
}

export function getServerLLMDefaults(): ServerLLMDefaults {
  const apiKey = (process.env.LLM_API_KEY || '').trim();
  const rawProvider = (process.env.LLM_PROVIDER || '').trim().toLowerCase();
  const provider: 'openai' | 'anthropic' | 'demo' =
    apiKey && (rawProvider === 'openai' || rawProvider === 'anthropic')
      ? rawProvider
      : apiKey
        ? 'openai'
        : 'demo';

  return {
    provider,
    baseUrl:
      process.env.LLM_BASE_URL ||
      (provider === 'anthropic' ? 'https://api.anthropic.com' : 'https://api.openai.com/v1'),
    model:
      process.env.LLM_MODEL ||
      (provider === 'anthropic' ? 'claude-3-5-sonnet-latest' : 'gpt-4o-mini'),
    apiKey,
  };
}

const DEFAULT_USER_SETTINGS: AgentSettings = {
  provider: 'cloud',
  baseUrl: 'https://api.openai.com/v1',
  model: 'gpt-4o-mini',
  apiKey: '',
  personaName: process.env.AGENT_NAME || '奶蛙',
  timezone: process.env.TZ || 'Asia/Shanghai',
};

export function maskApiKey(key: string): string {
  if (!key) return '';
  if (key.length <= 8) return '••••';
  return `${key.slice(0, 4)}••••${key.slice(-4)}`;
}

export class AgentStore {
  private db: DatabaseSync;

  constructor(options: StoreOptions = {}) {
    const dataDir = process.env.NAIWA_DATA_DIR || process.env.MILKFROG_DATA_DIR || './data';
    const dbPath = options.dbPath ?? path.join(dataDir, 'naiwa.db');
    if (dbPath !== ':memory:') {
      fs.mkdirSync(path.dirname(dbPath), { recursive: true });
      // Before the rename to Naiwa the database file was milkfrog.db; carry it over once.
      const legacyPath = path.join(path.dirname(dbPath), 'milkfrog.db');
      if (!options.dbPath && !fs.existsSync(dbPath) && fs.existsSync(legacyPath)) {
        fs.renameSync(legacyPath, dbPath);
      }
    }
    this.db = new DatabaseSync(dbPath);
    this.db.exec('PRAGMA journal_mode = WAL;');
    this.db.exec('PRAGMA foreign_keys = ON;');
    this.migrate();
  }

  close(): void {
    this.db.close();
  }

  private migrate(): void {
    this.db.exec(`
      CREATE TABLE IF NOT EXISTS users (
        id TEXT PRIMARY KEY,
        email TEXT NOT NULL UNIQUE,
        display_name TEXT NOT NULL,
        password_hash TEXT NOT NULL,
        created_at TEXT NOT NULL
      );

      CREATE TABLE IF NOT EXISTS sessions (
        token TEXT PRIMARY KEY,
        user_id TEXT NOT NULL,
        created_at TEXT NOT NULL,
        expires_at TEXT NOT NULL,
        FOREIGN KEY (user_id) REFERENCES users(id) ON DELETE CASCADE
      );

      CREATE TABLE IF NOT EXISTS user_settings (
        user_id TEXT NOT NULL,
        key TEXT NOT NULL,
        value TEXT NOT NULL,
        PRIMARY KEY (user_id, key),
        FOREIGN KEY (user_id) REFERENCES users(id) ON DELETE CASCADE
      );

      CREATE TABLE IF NOT EXISTS memories (
        id TEXT PRIMARY KEY,
        user_id TEXT NOT NULL,
        kind TEXT NOT NULL,
        title TEXT NOT NULL,
        content TEXT NOT NULL,
        color TEXT NOT NULL,
        pinned INTEGER NOT NULL DEFAULT 0,
        created_at TEXT NOT NULL,
        updated_at TEXT NOT NULL,
        FOREIGN KEY (user_id) REFERENCES users(id) ON DELETE CASCADE
      );


      CREATE TABLE IF NOT EXISTS routines (
        id TEXT PRIMARY KEY,
        user_id TEXT NOT NULL,
        name TEXT NOT NULL,
        prompt TEXT NOT NULL,
        interval_minutes INTEGER NOT NULL,
        schedule_label TEXT NOT NULL,
        next_run_at TEXT NOT NULL,
        last_run_at TEXT,
        last_output TEXT,
        enabled INTEGER NOT NULL DEFAULT 1,
        emoji TEXT NOT NULL,
        color TEXT NOT NULL,
        created_at TEXT NOT NULL,
        FOREIGN KEY (user_id) REFERENCES users(id) ON DELETE CASCADE
      );

      CREATE TABLE IF NOT EXISTS routine_runs (
        id TEXT PRIMARY KEY,
        user_id TEXT NOT NULL,
        routine_id TEXT NOT NULL,
        routine_name TEXT NOT NULL,
        emoji TEXT NOT NULL,
        status TEXT NOT NULL,
        summary TEXT NOT NULL,
        output TEXT NOT NULL,
        started_at TEXT NOT NULL,
        finished_at TEXT,
        FOREIGN KEY (user_id) REFERENCES users(id) ON DELETE CASCADE
      );

      CREATE TABLE IF NOT EXISTS messages (
        id TEXT PRIMARY KEY,
        user_id TEXT NOT NULL,
        role TEXT NOT NULL,
        content TEXT NOT NULL,
        tool_events TEXT NOT NULL,
        created_at TEXT NOT NULL,
        FOREIGN KEY (user_id) REFERENCES users(id) ON DELETE CASCADE
      );

      CREATE INDEX IF NOT EXISTS idx_memories_user ON memories(user_id, pinned DESC, updated_at DESC);
      CREATE INDEX IF NOT EXISTS idx_routines_user ON routines(user_id, enabled DESC, next_run_at ASC);
      CREATE INDEX IF NOT EXISTS idx_runs_user ON routine_runs(user_id, started_at DESC);
      CREATE INDEX IF NOT EXISTS idx_messages_user ON messages(user_id, created_at DESC);
      -- The Sticker Board (clips) was removed.
      DROP INDEX IF EXISTS idx_clips_user;
      DROP TABLE IF EXISTS clips;
    `);
  }

  // Auth & Users
  registerUser(input: { email: string; password: string; displayName?: string }): { user: UserProfile; token: string } {
    const email = normalizeEmail(input.email);
    const existing = this.db.prepare('SELECT id FROM users WHERE email = ?').get(email);
    if (existing) {
      throw new Error('EMAIL_EXISTS');
    }

    const displayName = (input.displayName || email.split('@')[0] || 'Friend').trim().slice(0, 40);
    const user: UserProfile = {
      id: `usr_${crypto.randomUUID().slice(0, 10)}`,
      email,
      displayName,
      createdAt: new Date().toISOString(),
    };

    const passwordHash = hashPassword(input.password);
    this.db
      .prepare('INSERT INTO users (id, email, display_name, password_hash, created_at) VALUES (?, ?, ?, ?, ?)')
      .run(user.id, user.email, user.displayName, passwordHash, user.createdAt);

    this.seedUserWorkspace(user.id, user.displayName);
    const token = this.createSession(user.id);
    return { user, token };
  }

  authenticateUser(emailRaw: string, password: string): { user: UserProfile; token: string } | null {
    const email = normalizeEmail(emailRaw);
    const row = this.db
      .prepare('SELECT id, email, display_name, password_hash, created_at FROM users WHERE email = ?')
      .get(email) as Record<string, unknown> | undefined;
    if (!row) return null;
    if (!verifyPassword(password, String(row.password_hash))) return null;

    const user: UserProfile = {
      id: String(row.id),
      email: String(row.email),
      displayName: String(row.display_name),
      createdAt: String(row.created_at),
    };
    const token = this.createSession(user.id);
    return { user, token };
  }

  createSession(userId: string): string {
    const token = generateSessionToken();
    const now = Date.now();
    const createdAt = new Date(now).toISOString();
    const expiresAt = new Date(now + 90 * 24 * 60 * 60 * 1000).toISOString();
    this.db
      .prepare('INSERT INTO sessions (token, user_id, created_at, expires_at) VALUES (?, ?, ?, ?)')
      .run(token, userId, createdAt, expiresAt);
    return token;
  }

  getUserBySessionToken(token: string): UserProfile | null {
    const now = new Date().toISOString();
    const row = this.db
      .prepare(
        `SELECT u.id, u.email, u.display_name, u.created_at
         FROM sessions s
         JOIN users u ON u.id = s.user_id
         WHERE s.token = ? AND s.expires_at > ?`,
      )
      .get(token, now) as Record<string, unknown> | undefined;
    if (!row) return null;
    return {
      id: String(row.id),
      email: String(row.email),
      displayName: String(row.display_name),
      createdAt: String(row.created_at),
    };
  }

  revokeSession(token: string): void {
    this.db.prepare('DELETE FROM sessions WHERE token = ?').run(token);
  }

  private seedUserWorkspace(userId: string, displayName: string): void {
    const now = new Date();
    const inMinutes = (m: number) => new Date(now.getTime() + m * 60_000).toISOString();


    const r1 = this.addRoutine(userId, {
      name: 'Morning Lilypad Brief',
      prompt: 'Check my pinned memories and write a calm 3-bullet plan for today.',
      intervalMinutes: 1440,
      scheduleLabel: 'Daily · 08:30',
      nextRunAt: inMinutes(30),
      emoji: '☀️',
      color: 'butter',
    });
    this.addRoutine(userId, {
      name: 'Evening Unwind',
      prompt: 'Send me one gentle reflection question and summarize anything I pinned today.',
      intervalMinutes: 1440,
      scheduleLabel: 'Daily · 22:00',
      nextRunAt: inMinutes(360),
      emoji: '🌙',
      color: 'lilac',
    });

    this.addRoutineRun(userId, {
      routineId: r1.id,
      routineName: r1.name,
      emoji: r1.emoji,
      status: 'completed',
      summary: `Welcome postcard for ${displayName} · Naiwa is awake`,
      output: `嘎嘎滴辣虾~ 欢迎你，${displayName}！\n\n我一直在云端值守：你可以直接找我聊天、查资料、贴链接、记住偏好，或者定个定时任务让我每天准时给你寄明信片。`,
      startedAt: new Date(now.getTime() - 5 * 60_000).toISOString(),
      finishedAt: new Date(now.getTime() - 4 * 60_000).toISOString(),
    });

    this.addMessage(userId, {
      role: 'assistant',
      content: `安迪！你好呀 **${displayName}**，我是你的云端通用奶蛙助手 **奶蛙 (Naiwa)**。\n\n登录后你现在就可以直接用我啦——问我任何问题、让我上网搜资料、丢链接给我总结、让我记住你的习惯，或者帮你在云端设一个定时任务。想先聊点什么？`,
      toolEvents: [],
    });
  }

  // Settings (per user)
  getSettings(userId: string): AgentSettings {
    const rows = this.db
      .prepare('SELECT key, value FROM user_settings WHERE user_id = ?')
      .all(userId) as Array<{ key: string; value: string }>;
    const map = new Map(rows.map((r) => [r.key, r.value]));
    return {
      provider: (map.get('provider') as LLMProvider) || DEFAULT_USER_SETTINGS.provider,
      baseUrl: map.get('baseUrl') || DEFAULT_USER_SETTINGS.baseUrl,
      model: map.get('model') || DEFAULT_USER_SETTINGS.model,
      apiKey: map.get('apiKey') ?? '',
      personaName: map.get('personaName') || DEFAULT_USER_SETTINGS.personaName,
      timezone: map.get('timezone') || DEFAULT_USER_SETTINGS.timezone,
    };
  }

  getPublicSettings(userId: string): PublicAgentSettings {
    const s = this.getSettings(userId);
    const defaults = getServerLLMDefaults();
    return {
      provider: s.provider,
      baseUrl: s.baseUrl,
      model: s.model,
      personaName: s.personaName,
      timezone: s.timezone,
      hasApiKey: Boolean(s.apiKey),
      apiKeyHint: maskApiKey(s.apiKey),
      cloudBrainReady: defaults.provider !== 'demo',
    };
  }

  updateSettings(userId: string, patch: Partial<AgentSettings>): PublicAgentSettings {
    const current = this.getSettings(userId);
    const next: AgentSettings = {
      provider: patch.provider ?? current.provider,
      baseUrl: patch.baseUrl ?? current.baseUrl,
      model: patch.model ?? current.model,
      apiKey: patch.apiKey !== undefined ? patch.apiKey : current.apiKey,
      personaName: patch.personaName ?? current.personaName,
      timezone: patch.timezone ?? current.timezone,
    };
    const stmt = this.db.prepare(
      `INSERT INTO user_settings (user_id, key, value) VALUES (?, ?, ?)
       ON CONFLICT(user_id, key) DO UPDATE SET value = excluded.value`,
    );
    for (const [k, v] of Object.entries(next)) {
      stmt.run(userId, k, String(v));
    }
    return this.getPublicSettings(userId);
  }

  // Memories
  listMemories(userId: string): MemoryCard[] {
    const rows = this.db
      .prepare('SELECT * FROM memories WHERE user_id = ? ORDER BY pinned DESC, updated_at DESC')
      .all(userId) as Array<Record<string, unknown>>;
    return rows.map(mapMemory);
  }

  searchMemories(userId: string, query: string): MemoryCard[] {
    const q = `%${query.trim().toLowerCase()}%`;
    const rows = this.db
      .prepare(
        `SELECT * FROM memories
         WHERE user_id = ? AND (lower(title) LIKE ? OR lower(content) LIKE ?)
         ORDER BY pinned DESC, updated_at DESC`,
      )
      .all(userId, q, q) as Array<Record<string, unknown>>;
    return rows.map(mapMemory);
  }

  addMemory(
    userId: string,
    input: {
      kind: MemoryKind;
      title: string;
      content: string;
      color?: StickerColor;
      pinned?: boolean;
    },
  ): MemoryCard {
    const now = new Date().toISOString();
    const card: MemoryCard = {
      id: `mem_${crypto.randomUUID().slice(0, 8)}`,
      kind: input.kind || 'note',
      title: input.title.trim(),
      content: input.content.trim(),
      color: input.color || 'butter',
      pinned: Boolean(input.pinned),
      createdAt: now,
      updatedAt: now,
    };
    this.db
      .prepare(
        `INSERT INTO memories (id, user_id, kind, title, content, color, pinned, created_at, updated_at)
         VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)`,
      )
      .run(
        card.id,
        userId,
        card.kind,
        card.title,
        card.content,
        card.color,
        card.pinned ? 1 : 0,
        card.createdAt,
        card.updatedAt,
      );
    return card;
  }

  deleteMemory(userId: string, id: string): boolean {
    const info = this.db.prepare('DELETE FROM memories WHERE user_id = ? AND id = ?').run(userId, id);
    return Number(info.changes) > 0;
  }

  // Routines
  listRoutines(userId: string): Routine[] {
    const rows = this.db
      .prepare('SELECT * FROM routines WHERE user_id = ? ORDER BY enabled DESC, next_run_at ASC')
      .all(userId) as Array<Record<string, unknown>>;
    return rows.map(mapRoutine);
  }

  getRoutine(userId: string, id: string): Routine | null {
    const row = this.db
      .prepare('SELECT * FROM routines WHERE user_id = ? AND id = ?')
      .get(userId, id) as Record<string, unknown> | undefined;
    return row ? mapRoutine(row) : null;
  }

  listAllDueRoutines(nowIso = new Date().toISOString()): Array<Routine & { userId: string }> {
    const rows = this.db
      .prepare('SELECT * FROM routines WHERE enabled = 1 AND next_run_at <= ? ORDER BY next_run_at ASC')
      .all(nowIso) as Array<Record<string, unknown>>;
    return rows.map((r) => ({ ...mapRoutine(r), userId: String(r.user_id) }));
  }

  addRoutine(
    userId: string,
    input: {
      name: string;
      prompt: string;
      intervalMinutes?: number;
      scheduleLabel?: string;
      nextRunAt?: string;
      emoji?: string;
      color?: StickerColor;
      enabled?: boolean;
    },
  ): Routine {
    const now = new Date();
    const intervalMinutes = Math.max(1, Math.round(input.intervalMinutes ?? 1440));
    const routine: Routine = {
      id: `rtn_${crypto.randomUUID().slice(0, 8)}`,
      name: input.name.trim(),
      prompt: input.prompt.trim(),
      intervalMinutes,
      scheduleLabel: input.scheduleLabel || formatIntervalLabel(intervalMinutes),
      nextRunAt: input.nextRunAt || nextSlot(input.scheduleLabel, intervalMinutes, this.getSettings(userId).timezone, now),
      lastRunAt: null,
      lastOutput: null,
      enabled: input.enabled ?? true,
      emoji: input.emoji || '🐸',
      color: input.color || 'mint',
      createdAt: now.toISOString(),
    };
    this.db
      .prepare(
        `INSERT INTO routines
        (id, user_id, name, prompt, interval_minutes, schedule_label, next_run_at, last_run_at, last_output, enabled, emoji, color, created_at)
        VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)`,
      )
      .run(
        routine.id,
        userId,
        routine.name,
        routine.prompt,
        routine.intervalMinutes,
        routine.scheduleLabel,
        routine.nextRunAt,
        routine.lastRunAt,
        routine.lastOutput,
        routine.enabled ? 1 : 0,
        routine.emoji,
        routine.color,
        routine.createdAt,
      );
    return routine;
  }

  updateRoutine(
    userId: string,
    id: string,
    patch: Partial<
      Pick<
        Routine,
        'name' | 'prompt' | 'intervalMinutes' | 'scheduleLabel' | 'enabled' | 'nextRunAt' | 'lastRunAt' | 'lastOutput' | 'emoji' | 'color'
      >
    >,
  ): Routine | null {
    const current = this.getRoutine(userId, id);
    if (!current) return null;
    const next: Routine = { ...current, ...patch };
    this.db
      .prepare(
        `UPDATE routines SET
          name = ?, prompt = ?, interval_minutes = ?, schedule_label = ?,
          next_run_at = ?, last_run_at = ?, last_output = ?, enabled = ?, emoji = ?, color = ?
         WHERE user_id = ? AND id = ?`,
      )
      .run(
        next.name,
        next.prompt,
        next.intervalMinutes,
        next.scheduleLabel,
        next.nextRunAt,
        next.lastRunAt,
        next.lastOutput,
        next.enabled ? 1 : 0,
        next.emoji,
        next.color,
        userId,
        id,
      );
    return next;
  }

  deleteRoutine(userId: string, id: string): boolean {
    const info = this.db.prepare('DELETE FROM routines WHERE user_id = ? AND id = ?').run(userId, id);
    return Number(info.changes) > 0;
  }

  // Routine Runs
  listRoutineRuns(userId: string, limit = 30): RoutineRun[] {
    const rows = this.db
      .prepare('SELECT * FROM routine_runs WHERE user_id = ? ORDER BY started_at DESC LIMIT ?')
      .all(userId, limit) as Array<Record<string, unknown>>;
    return rows.map((r) => ({
      id: String(r.id),
      routineId: String(r.routine_id),
      routineName: String(r.routine_name),
      emoji: String(r.emoji),
      status: r.status as RoutineRun['status'],
      summary: String(r.summary),
      output: String(r.output),
      startedAt: String(r.started_at),
      finishedAt: r.finished_at ? String(r.finished_at) : null,
    }));
  }

  addRoutineRun(userId: string, input: Omit<RoutineRun, 'id'>): RoutineRun {
    const run: RoutineRun = {
      id: `run_${crypto.randomUUID().slice(0, 8)}`,
      ...input,
    };
    this.db
      .prepare(
        `INSERT INTO routine_runs
        (id, user_id, routine_id, routine_name, emoji, status, summary, output, started_at, finished_at)
        VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)`,
      )
      .run(
        run.id,
        userId,
        run.routineId,
        run.routineName,
        run.emoji,
        run.status,
        run.summary,
        run.output,
        run.startedAt,
        run.finishedAt,
      );
    return run;
  }

  // Chat Messages
  listMessages(userId: string, limit = 60): ChatMessage[] {
    const rows = this.db
      .prepare(
        `SELECT * FROM (
           SELECT * FROM messages WHERE user_id = ? ORDER BY created_at DESC LIMIT ?
         ) ORDER BY created_at ASC`,
      )
      .all(userId, limit) as Array<Record<string, unknown>>;
    return rows.map((r) => ({
      id: String(r.id),
      role: r.role as 'user' | 'assistant',
      content: String(r.content),
      toolEvents: safeJsonParse<ToolEvent[]>(String(r.tool_events), []),
      createdAt: String(r.created_at),
    }));
  }

  addMessage(userId: string, input: { role: 'user' | 'assistant'; content: string; toolEvents?: ToolEvent[] }): ChatMessage {
    const msg: ChatMessage = {
      id: `msg_${crypto.randomUUID().slice(0, 8)}`,
      role: input.role,
      content: input.content,
      toolEvents: input.toolEvents ?? [],
      createdAt: new Date().toISOString(),
    };
    this.db
      .prepare('INSERT INTO messages (id, user_id, role, content, tool_events, created_at) VALUES (?, ?, ?, ?, ?, ?)')
      .run(msg.id, userId, msg.role, msg.content, JSON.stringify(msg.toolEvents), msg.createdAt);
    return msg;
  }

  clearMessages(userId: string): void {
    this.db.prepare('DELETE FROM messages WHERE user_id = ?').run(userId);
  }
}

function mapMemory(r: Record<string, unknown>): MemoryCard {
  return {
    id: String(r.id),
    kind: r.kind as MemoryKind,
    title: String(r.title),
    content: String(r.content),
    color: r.color as StickerColor,
    pinned: Boolean(r.pinned),
    createdAt: String(r.created_at),
    updatedAt: String(r.updated_at),
  };
}

function mapRoutine(r: Record<string, unknown>): Routine {
  return {
    id: String(r.id),
    name: String(r.name),
    prompt: String(r.prompt),
    intervalMinutes: Number(r.interval_minutes),
    scheduleLabel: String(r.schedule_label),
    nextRunAt: String(r.next_run_at),
    lastRunAt: r.last_run_at ? String(r.last_run_at) : null,
    lastOutput: r.last_output ? String(r.last_output) : null,
    enabled: Boolean(r.enabled),
    emoji: String(r.emoji),
    color: r.color as StickerColor,
    createdAt: String(r.created_at),
  };
}

function safeJsonParse<T>(raw: string, fallback: T): T {
  try {
    return JSON.parse(raw) as T;
  } catch {
    return fallback;
  }
}

export function formatIntervalLabel(minutes: number): string {
  if (minutes < 60) return `Every ${minutes}m`;
  if (minutes === 60) return 'Hourly';
  if (minutes < 1440) return `Every ${Math.round(minutes / 60)}h`;
  if (minutes === 1440) return 'Daily';
  return `Every ${Math.round(minutes / 1440)}d`;
}
