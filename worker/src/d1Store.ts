import { LANGUAGE_KEY, tr, userLang, type Lang } from './i18n';
import { parseLocalTime } from './tools';
import { generateSessionToken, hashPassword, normalizeEmail, shortId, verifyPassword } from './auth';
import type {
  AgentSettings,
  ChatFile,
  ChatMessage,
  LLMProvider,
  MemoryCard,
  MemoryKind,
  PublicAgentSettings,
  Routine,
  RoutineCheck,
  RoutineRun,
  StickerColor,
  ToolEvent,
  UserProfile,
  WorkerEnv,
} from './types';

import { keyDestination, openApiKey, sealApiKey } from './brainSettings';

export interface ServerLLMDefaults {
  provider: 'gemini' | 'openai' | 'anthropic' | 'demo';
  baseUrl: string;
  model: string;
  apiKey: string;
}

/** user_settings keys for memory dreaming (internal, not part of AgentSettings). */
export const MEMORY_PROFILE_KEY = 'memory_profile';
export const LAST_DREAM_AT_KEY = 'last_dream_at';
export const DREAM_LOG_KEY = 'dream_log';
/** Internal: provider|host the saved apiKey was entered for. */
const LLM_KEY_DEST_KEY = 'llm_key_dest';

export function getServerLLMDefaults(env: WorkerEnv): ServerLLMDefaults {
  const apiKey = (env.LLM_API_KEY || '').trim();
  const rawProvider = (env.LLM_PROVIDER || 'gemini').trim().toLowerCase();
  const provider: 'gemini' | 'openai' | 'anthropic' | 'demo' =
    apiKey && (rawProvider === 'gemini' || rawProvider === 'openai' || rawProvider === 'anthropic')
      ? rawProvider
      : apiKey
        ? 'gemini'
        : 'demo';

  const fallbackBaseUrl =
    provider === 'gemini'
      ? 'https://generativelanguage.googleapis.com/v1beta'
      : provider === 'anthropic'
        ? 'https://api.anthropic.com'
        : 'https://api.openai.com/v1';

  const fallbackModel =
    provider === 'gemini'
      ? 'gemini-4-neon'
      : provider === 'anthropic'
        ? 'claude-3-5-sonnet-latest'
        : 'gpt-4o-mini';

  return {
    provider,
    baseUrl: env.LLM_BASE_URL || fallbackBaseUrl,
    model: env.LLM_MODEL || fallbackModel,
    apiKey,
  };
}

export function maskApiKey(key: string): string {
  if (!key) return '';
  if (key.length <= 8) return '••••';
  return `${key.slice(0, 4)}••••${key.slice(-4)}`;
}

export class D1AgentStore {
  constructor(
    private db: D1Database,
    readonly env: WorkerEnv,
  ) {}

  // Auth
  async registerUser(input: {
    email: string;
    password: string;
    displayName?: string;
    language?: Lang | null;
  }): Promise<{ user: UserProfile; token: string }> {
    const email = normalizeEmail(input.email);
    const existing = await this.db.prepare('SELECT id FROM users WHERE email = ?').bind(email).first();
    if (existing) {
      throw new Error('EMAIL_EXISTS');
    }

    const displayName = (input.displayName || email.split('@')[0] || 'Friend').trim().slice(0, 40);
    const user: UserProfile = {
      id: shortId('usr'),
      email,
      displayName,
      createdAt: new Date().toISOString(),
    };
    const passwordHash = await hashPassword(input.password);

    await this.db
      .prepare('INSERT INTO users (id, email, display_name, password_hash, created_at) VALUES (?, ?, ?, ?, ?)')
      .bind(user.id, user.email, user.displayName, passwordHash, user.createdAt)
      .run();

    await this.seedUserWorkspace(user.id, user.displayName, input.language);
    const token = await this.createSession(user.id);
    return { user, token };
  }

  async authenticateUser(emailRaw: string, password: string): Promise<{ user: UserProfile; token: string } | null> {
    const email = normalizeEmail(emailRaw);
    const row = await this.db
      .prepare('SELECT id, email, display_name, password_hash, created_at FROM users WHERE email = ?')
      .bind(email)
      .first<Record<string, unknown>>();
    if (!row) return null;
    const valid = await verifyPassword(password, String(row.password_hash));
    if (!valid) return null;

    const user: UserProfile = {
      id: String(row.id),
      email: String(row.email),
      displayName: String(row.display_name),
      createdAt: String(row.created_at),
    };
    const token = await this.createSession(user.id);
    return { user, token };
  }

  async createSession(userId: string): Promise<string> {
    const token = generateSessionToken();
    const now = Date.now();
    const createdAt = new Date(now).toISOString();
    const expiresAt = new Date(now + 90 * 24 * 60 * 60 * 1000).toISOString();
    await this.db
      .prepare('INSERT INTO sessions (token, user_id, created_at, expires_at) VALUES (?, ?, ?, ?)')
      .bind(token, userId, createdAt, expiresAt)
      .run();
    return token;
  }

  async getUserBySessionToken(token: string): Promise<UserProfile | null> {
    const now = new Date().toISOString();
    const row = await this.db
      .prepare(
        `SELECT u.id, u.email, u.display_name, u.created_at
         FROM sessions s
         JOIN users u ON u.id = s.user_id
         WHERE s.token = ? AND s.expires_at > ?`,
      )
      .bind(token, now)
      .first<Record<string, unknown>>();
    if (!row) return null;
    return {
      id: String(row.id),
      email: String(row.email),
      displayName: String(row.display_name),
      createdAt: String(row.created_at),
    };
  }

  async revokeSession(token: string): Promise<void> {
    await this.db.prepare('DELETE FROM sessions WHERE token = ?').bind(token).run();
  }

  async upsertOAuthUser(input: {
    provider: 'apple' | 'google' | 'mac';
    providerSub: string;
    email?: string | null;
    displayName?: string | null;
    /** The app's, when it said so: a new account starts in it. */
    language?: Lang | null;
  }): Promise<{ user: UserProfile; token: string }> {
    const existingLink = await this.db
      .prepare(
        `SELECT u.id, u.email, u.display_name, u.created_at
         FROM oauth_identities oi
         JOIN users u ON u.id = oi.user_id
         WHERE oi.provider = ? AND oi.provider_sub = ?`,
      )
      .bind(input.provider, input.providerSub)
      .first<Record<string, unknown>>();

    if (existingLink) {
      const user: UserProfile = {
        id: String(existingLink.id),
        email: String(existingLink.email),
        displayName: String(existingLink.display_name),
        createdAt: String(existingLink.created_at),
      };
      const token = await this.createSession(user.id);
      return { user, token };
    }

    const email = input.email
      ? normalizeEmail(input.email)
      : `${input.provider}_${input.providerSub.slice(0, 12)}@oauth.naiwa.app`;

    const existingByEmail = await this.db
      .prepare('SELECT id, email, display_name, created_at FROM users WHERE email = ?')
      .bind(email)
      .first<Record<string, unknown>>();

    let user: UserProfile;
    const now = new Date().toISOString();

    if (existingByEmail) {
      user = {
        id: String(existingByEmail.id),
        email: String(existingByEmail.email),
        displayName: String(existingByEmail.display_name),
        createdAt: String(existingByEmail.created_at),
      };
    } else {
      const displayName = (input.displayName || email.split('@')[0] || 'Friend').trim().slice(0, 40);
      user = {
        id: shortId('usr'),
        email,
        displayName,
        createdAt: now,
      };
      const randomSecret = `oauth:${crypto.randomUUID()}`;
      await this.db
        .prepare('INSERT INTO users (id, email, display_name, password_hash, created_at) VALUES (?, ?, ?, ?, ?)')
        .bind(user.id, user.email, user.displayName, randomSecret, user.createdAt)
        .run();
      await this.seedUserWorkspace(user.id, user.displayName, input.language);
    }

    await this.db
      .prepare(
        `INSERT INTO oauth_identities (provider, provider_sub, user_id, created_at)
         VALUES (?, ?, ?, ?)
         ON CONFLICT(provider, provider_sub) DO NOTHING`,
      )
      .bind(input.provider, input.providerSub, user.id, now)
      .run();

    const token = await this.createSession(user.id);
    return { user, token };
  }

  async createOAuthState(state: string, codeVerifier: string, redirectScheme: string): Promise<void> {
    const expiresAt = new Date(Date.now() + 10 * 60_000).toISOString();
    await this.db
      .prepare('INSERT INTO oauth_states (state, code_verifier, redirect_scheme, expires_at) VALUES (?, ?, ?, ?)')
      .bind(state, codeVerifier, redirectScheme, expiresAt)
      .run();
  }

  async consumeOAuthState(state: string): Promise<{ codeVerifier: string; redirectScheme: string } | null> {
    const row = await this.db
      .prepare('SELECT code_verifier, redirect_scheme, expires_at FROM oauth_states WHERE state = ?')
      .bind(state)
      .first<Record<string, unknown>>();
    await this.db.prepare('DELETE FROM oauth_states WHERE state = ?').bind(state).run();
    if (!row) return null;
    if (String(row.expires_at) <= new Date().toISOString()) return null;
    return {
      codeVerifier: String(row.code_verifier),
      redirectScheme: String(row.redirect_scheme),
    };
  }

  private async seedUserWorkspace(userId: string, displayName: string, language: Lang | null = null): Promise<void> {
    const lang = language ?? 'en';
    // Saved right away: the welcome message below would otherwise make this look like an old, Chinese account.
    await this.setUserValue(userId, LANGUAGE_KEY, lang);
    const tz = this.env.TZ || 'Asia/Shanghai';
    const now = new Date();


    const r1 = await this.addRoutine(userId, {
      name: 'Morning Lilypad Brief',
      prompt: "Brief me for today. First read today's chat (read_chat) and check my calendar: if I'm already planning or doing something today, build on that plan (timing, weather, what to book or bring, anything that changed) instead of making a new one. Otherwise use my pinned memories for a calm 3-bullet plan.",
      intervalMinutes: 1440,
      scheduleLabel: 'Daily · 08:30',
      nextRunAt: nextLocalTime(8, 30, tz),
      emoji: '☀️',
      color: 'butter',
    });
    await this.addRoutine(userId, {
      name: 'Evening Unwind',
      prompt: 'Send me one gentle reflection question and summarize anything I pinned today.',
      intervalMinutes: 1440,
      scheduleLabel: 'Daily · 22:00',
      nextRunAt: nextLocalTime(22, 0, tz),
      emoji: '🌙',
      color: 'lilac',
    });

    await this.addRoutineRun(userId, {
      routineId: r1.id,
      routineName: r1.name,
      emoji: r1.emoji,
      status: 'completed',
      summary: `Welcome postcard for ${displayName} · Naiwa is awake`,
      output: tr(
        lang,
        `嘎嘎滴辣虾~ 欢迎你，${displayName}！\n\n我是 Naiwa，就住在你自己的 Mac 上，一直开着：直接问我任何问题、让我搜网页、贴链接总结、记住偏好，或者定个定时任务让我准时寄明信片给你。`,
        `Welcome, ${displayName}!\n\nI'm Naiwa. I live on your own Mac and I'm always on: ask me anything, have me search the web, send a link for a summary, tell me what to remember, or set a routine and I'll report back on time.`,
      ),
      startedAt: new Date(now.getTime() - 5 * 60_000).toISOString(),
      finishedAt: new Date(now.getTime() - 4 * 60_000).toISOString(),
    });

    await this.addMessage(userId, {
      role: 'assistant',
      content: tr(
        lang,
        `安迪！你好呀 **${displayName}**，我是住在你 Mac 上的助手 **Naiwa**。\n\n现在就可以直接用我啦——问我任何问题、让我上网搜资料、丢链接给我总结、让我记住你的习惯，或者定个到点自动跑的任务。要用浏览器、跑命令的活，我在你这台 Mac 上做。想先聊点什么？`,
        `Hi **${displayName}**, I'm **Naiwa**, the assistant living on your Mac.\n\nAsk me anything, have me look something up, send a link for a summary, tell me your habits so I remember them, or set a task that runs on a schedule. When a job needs a browser or the command line, I do it here on this Mac. What's first?`,
      ),
      toolEvents: [],
    });
  }

  // Settings
  async getSettings(userId: string): Promise<AgentSettings> {
    const res = await this.db
      .prepare('SELECT key, value FROM user_settings WHERE user_id = ?')
      .bind(userId)
      .all<{ key: string; value: string }>();
    const map = new Map((res.results || []).map((r) => [r.key, r.value]));
    const saved = map.get(LANGUAGE_KEY);
    const language = saved === 'zh' || saved === 'en' ? saved : await userLang(this.db, userId);
    return {
      provider: (map.get('provider') as LLMProvider) || 'cloud',
      baseUrl: map.get('baseUrl') || this.env.LLM_BASE_URL || 'https://api.openai.com/v1',
      model: map.get('model') || this.env.LLM_MODEL || 'gemini-4-neon',
      apiKey: await openApiKey(this.env, map.get('apiKey') ?? ''),
      personaName: map.get('personaName') || this.env.AGENT_NAME || tr(language, '奶蛙', 'Naiwa'),
      timezone: map.get('timezone') || this.env.TZ || 'Asia/Shanghai',
      language,
    };
  }

  async getPublicSettings(userId: string): Promise<PublicAgentSettings> {
    const s = await this.getSettings(userId);
    const defaults = getServerLLMDefaults(this.env);
    return {
      provider: s.provider,
      baseUrl: s.baseUrl,
      model: s.model,
      personaName: s.personaName,
      timezone: s.timezone,
      language: s.language,
      hasApiKey: Boolean(s.apiKey),
      apiKeyHint: maskApiKey(s.apiKey),
      apiKeyFor: s.apiKey ? ((await this.getUserValue(userId, LLM_KEY_DEST_KEY)) ?? keyDestination(s.provider, s.baseUrl)) : '',
      cloudBrainReady: defaults.provider !== 'demo',
    };
  }

  /** The saved key, but only for the provider and host it was entered for. */
  async savedKeyFor(userId: string, provider: LLMProvider, baseUrl: string): Promise<string> {
    const s = await this.getSettings(userId);
    if (!s.apiKey) return '';
    const dest = (await this.getUserValue(userId, LLM_KEY_DEST_KEY)) ?? keyDestination(s.provider, s.baseUrl);
    return dest === keyDestination(provider, baseUrl) ? s.apiKey : '';
  }

  async updateSettings(userId: string, patch: Partial<AgentSettings>): Promise<PublicAgentSettings> {
    const current = await this.getSettings(userId);
    const next: AgentSettings = {
      provider: patch.provider ?? current.provider,
      baseUrl: patch.baseUrl ?? current.baseUrl,
      model: patch.model?.trim() || current.model,
      apiKey: patch.apiKey !== undefined ? patch.apiKey.trim() : current.apiKey,
      personaName: patch.personaName ?? current.personaName,
      timezone: patch.timezone && isTimeZone(patch.timezone) ? patch.timezone : current.timezone,
      language: current.language,
    };
    // A saved key only ever goes where it was entered for: pointing it at another provider or host
    // without typing a key again drops it, so it can't be sent somewhere else. (Switching to the
    // cloud brain and back keeps it.)
    const usesOwnKey = next.provider !== 'cloud' && next.provider !== 'demo';
    let keyDest = (await this.getUserValue(userId, LLM_KEY_DEST_KEY)) ?? keyDestination(current.provider, current.baseUrl);
    if (patch.apiKey !== undefined) {
      keyDest = keyDestination(next.provider, next.baseUrl);
    } else if (usesOwnKey && next.apiKey && keyDestination(next.provider, next.baseUrl) !== keyDest) {
      next.apiKey = '';
    }

    // The language is the phone's to set (see the auth middleware), not this form's.
    const { language: _, ...rest } = next;
    const stored = { ...rest, apiKey: await sealApiKey(this.env, next.apiKey), [LLM_KEY_DEST_KEY]: keyDest };
    const stmts = Object.entries(stored).map(([k, v]) =>
      this.db
        .prepare(
          `INSERT INTO user_settings (user_id, key, value) VALUES (?, ?, ?)
           ON CONFLICT(user_id, key) DO UPDATE SET value = excluded.value`,
        )
        .bind(userId, k, String(v)),
    );
    await this.db.batch(stmts);
    // Routines set for a time of day follow the user to their new timezone.
    if (next.timezone !== current.timezone) {
      for (const r of await this.listRoutines(userId)) {
        if (r.runOnce) continue;
        const nextRunAt = nextRoutineRun(r, next.timezone);
        if (nextRunAt !== r.nextRunAt) await this.db.prepare('UPDATE routines SET next_run_at = ? WHERE id = ?').bind(nextRunAt, r.id).run();
      }
    }
    return this.getPublicSettings(userId);
  }

  // Memories
  async listMemories(userId: string): Promise<MemoryCard[]> {
    const res = await this.db
      .prepare('SELECT * FROM memories WHERE user_id = ? ORDER BY pinned DESC, updated_at DESC')
      .bind(userId)
      .all<Record<string, unknown>>();
    return (res.results || []).map(mapMemory);
  }

  async searchMemories(userId: string, query: string): Promise<MemoryCard[]> {
    // Any of the words, so "咖啡 偏好" finds entries mentioning either.
    const terms = query.trim().toLowerCase().split(/\s+/).filter(Boolean).slice(0, 6);
    if (terms.length === 0) return this.listMemories(userId);
    const where = terms.map(() => '(lower(title) LIKE ? OR lower(content) LIKE ?)').join(' OR ');
    const res = await this.db
      .prepare(`SELECT * FROM memories WHERE user_id = ? AND (${where}) ORDER BY pinned DESC, updated_at DESC LIMIT 20`)
      .bind(userId, ...terms.flatMap((t) => [`%${t}%`, `%${t}%`]))
      .all<Record<string, unknown>>();
    return (res.results || []).map(mapMemory);
  }

  async addMemory(
    userId: string,
    input: { kind: MemoryKind; title: string; content: string; color?: StickerColor; pinned?: boolean },
  ): Promise<MemoryCard> {
    const now = new Date().toISOString();
    const card: MemoryCard = {
      id: shortId('mem'),
      kind: input.kind || 'note',
      title: input.title.trim(),
      content: input.content.trim(),
      color: input.color || 'butter',
      pinned: Boolean(input.pinned),
      createdAt: now,
      updatedAt: now,
    };
    await this.db
      .prepare(
        `INSERT INTO memories (id, user_id, kind, title, content, color, pinned, created_at, updated_at)
         VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)`,
      )
      .bind(
        card.id,
        userId,
        card.kind,
        card.title,
        card.content,
        card.color,
        card.pinned ? 1 : 0,
        card.createdAt,
        card.updatedAt,
      )
      .run();
    return card;
  }

  async deleteMemory(userId: string, id: string): Promise<boolean> {
    const info = await this.db.prepare('DELETE FROM memories WHERE user_id = ? AND id = ?').bind(userId, id).run();
    return (info.meta?.changes ?? 0) > 0;
  }

  async getMemory(userId: string, id: string): Promise<MemoryCard | null> {
    const row = await this.db
      .prepare('SELECT * FROM memories WHERE user_id = ? AND id = ?')
      .bind(userId, id)
      .first<Record<string, unknown>>();
    return row ? mapMemory(row) : null;
  }

  async updateMemory(
    userId: string,
    id: string,
    patch: { kind?: MemoryKind; title?: string; content?: string; pinned?: boolean },
  ): Promise<MemoryCard | null> {
    const current = await this.getMemory(userId, id);
    if (!current) return null;
    const next: MemoryCard = {
      ...current,
      kind: patch.kind ?? current.kind,
      title: patch.title?.trim() || current.title,
      content: patch.content?.trim() || current.content,
      pinned: patch.pinned ?? current.pinned,
      updatedAt: new Date().toISOString(),
    };
    await this.db
      .prepare('UPDATE memories SET kind = ?, title = ?, content = ?, pinned = ?, updated_at = ? WHERE user_id = ? AND id = ?')
      .bind(next.kind, next.title, next.content, next.pinned ? 1 : 0, next.updatedAt, userId, id)
      .run();
    return next;
  }

  // Per-user internal state (memory profile, dreaming bookkeeping), kept out of AgentSettings.
  async getUserValue(userId: string, key: string): Promise<string | null> {
    const row = await this.db
      .prepare('SELECT value FROM user_settings WHERE user_id = ? AND key = ?')
      .bind(userId, key)
      .first<{ value: string }>();
    return row?.value ?? null;
  }

  async setUserValue(userId: string, key: string, value: string): Promise<void> {
    await this.db
      .prepare(
        `INSERT INTO user_settings (user_id, key, value) VALUES (?, ?, ?)
         ON CONFLICT(user_id, key) DO UPDATE SET value = excluded.value`,
      )
      .bind(userId, key, value)
      .run();
  }

  /** Users who have said something since their last dream, with their timezone and last dream time. */
  async listUsersWithNewChat(limit = 50): Promise<Array<{ userId: string; lastDreamAt: string | null; timezone: string | null }>> {
    const res = await this.db
      .prepare(
        `SELECT u.id AS user_id,
                (SELECT value FROM user_settings s WHERE s.user_id = u.id AND s.key = 'last_dream_at') AS last_dream_at,
                (SELECT value FROM user_settings s WHERE s.user_id = u.id AND s.key = 'timezone') AS timezone
         FROM users u
         WHERE EXISTS (
           SELECT 1 FROM messages m
           WHERE m.user_id = u.id AND m.role = 'user'
             AND m.created_at > COALESCE((SELECT value FROM user_settings s WHERE s.user_id = u.id AND s.key = 'last_dream_at'), '')
         )
         LIMIT ?`,
      )
      .bind(limit)
      .all<{ user_id: string; last_dream_at: string | null; timezone: string | null }>();
    return (res.results || []).map((r) => ({ userId: r.user_id, lastDreamAt: r.last_dream_at, timezone: r.timezone }));
  }

  async listMessagesSince(userId: string, sinceIso: string | null, limit = 150): Promise<ChatMessage[]> {
    const res = await this.db
      .prepare(
        `SELECT * FROM (
           SELECT * FROM messages WHERE user_id = ? AND created_at > ? ORDER BY created_at DESC LIMIT ?
         ) ORDER BY created_at ASC`,
      )
      .bind(userId, sinceIso ?? '', limit)
      .all<Record<string, unknown>>();
    return (res.results || []).map(mapMessage);
  }

  // Routines
  async listRoutines(userId: string): Promise<Routine[]> {
    const res = await this.db
      .prepare('SELECT * FROM routines WHERE user_id = ? ORDER BY enabled DESC, next_run_at ASC')
      .bind(userId)
      .all<Record<string, unknown>>();
    return (res.results || []).map(mapRoutine);
  }

  async getRoutine(userId: string, id: string): Promise<Routine | null> {
    const row = await this.db
      .prepare('SELECT * FROM routines WHERE user_id = ? AND id = ?')
      .bind(userId, id)
      .first<Record<string, unknown>>();
    return row ? mapRoutine(row) : null;
  }

  /**
   * Takes a due routine before running it, so the next cron tick (every minute) can't start it again
   * while a slow run is still going: one-time tasks are disabled, recurring ones move to their next slot.
   * Only the caller whose update matched gets true.
   */
  async claimRoutine(routine: Routine & { timezone?: string | null }): Promise<boolean> {
    const next = Date.parse(nextRoutineRun(routine, routine.timezone || this.env.TZ || 'Asia/Shanghai'));
    const info = routine.runOnce
      ? await this.db
          .prepare('UPDATE routines SET enabled = 0 WHERE id = ? AND enabled = 1 AND next_run_at = ?')
          .bind(routine.id, routine.nextRunAt)
          .run()
      : await this.db
          .prepare('UPDATE routines SET next_run_at = ? WHERE id = ? AND enabled = 1 AND next_run_at = ?')
          .bind(new Date(next).toISOString(), routine.id, routine.nextRunAt)
          .run();
    return (info.meta?.changes ?? 0) === 1;
  }

  async listAllDueRoutines(nowIso = new Date().toISOString()): Promise<Array<Routine & { userId: string; timezone: string | null }>> {
    const res = await this.db
      .prepare(
        `SELECT r.*, (SELECT value FROM user_settings s WHERE s.user_id = r.user_id AND s.key = 'timezone') AS timezone
         FROM routines r WHERE r.enabled = 1 AND r.next_run_at <= ? ORDER BY r.next_run_at ASC LIMIT 20`,
      )
      .bind(nowIso)
      .all<Record<string, unknown>>();
    // Keep the user's timezone: claimRoutine schedules the next run on their wall clock.
    return (res.results || []).map((r) => ({
      ...mapRoutine(r),
      userId: String(r.user_id),
      timezone: r.timezone ? String(r.timezone) : null,
    }));
  }

  async addRoutine(
    userId: string,
    input: {
      name: string;
      prompt: string;
      intervalMinutes?: number;
      runOnce?: boolean;
      scheduleLabel?: string;
      nextRunAt?: string;
      emoji?: string;
      color?: StickerColor;
      enabled?: boolean;
      watch?: string | null;
    },
  ): Promise<Routine> {
    const now = new Date();
    const intervalMinutes = Math.max(1, Math.round(input.intervalMinutes ?? 1440));
    const scheduleLabel = input.scheduleLabel || (input.runOnce ? 'Once' : formatIntervalLabel(intervalMinutes));
    const nextRunAt =
      input.nextRunAt ||
      nextRoutineRun(
        { intervalMinutes, runOnce: Boolean(input.runOnce), scheduleLabel, nextRunAt: new Date(now.getTime() + intervalMinutes * 60_000).toISOString() },
        (await this.getSettings(userId)).timezone,
      );
    const routine: Routine = {
      id: shortId('rtn'),
      name: input.name.trim(),
      prompt: input.prompt.trim(),
      intervalMinutes,
      runOnce: Boolean(input.runOnce),
      scheduleLabel,
      nextRunAt,
      lastRunAt: null,
      lastOutput: null,
      enabled: input.enabled ?? true,
      emoji: input.emoji || '🐸',
      color: input.color || 'mint',
      createdAt: now.toISOString(),
      watch: input.watch?.trim() || null,
    };
    await this.db
      .prepare(
        `INSERT INTO routines
        (id, user_id, name, prompt, interval_minutes, run_once, schedule_label, next_run_at, last_run_at, last_output, enabled, emoji, color, created_at, watch)
        VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)`,
      )
      .bind(
        routine.id,
        userId,
        routine.name,
        routine.prompt,
        routine.intervalMinutes,
        routine.runOnce ? 1 : 0,
        routine.scheduleLabel,
        routine.nextRunAt,
        routine.lastRunAt,
        routine.lastOutput,
        routine.enabled ? 1 : 0,
        routine.emoji,
        routine.color,
        routine.createdAt,
        routine.watch,
      )
      .run();
    return routine;
  }

  async updateRoutine(
    userId: string,
    id: string,
    patch: Partial<
      Pick<
        Routine,
        'name' | 'prompt' | 'intervalMinutes' | 'scheduleLabel' | 'enabled' | 'nextRunAt' | 'lastRunAt' | 'lastOutput' | 'emoji' | 'color'
      >
    >,
  ): Promise<Routine | null> {
    const current = await this.getRoutine(userId, id);
    if (!current) return null;
    const next: Routine = { ...current, ...patch };
    const rescheduled =
      (patch.scheduleLabel !== undefined && patch.scheduleLabel !== current.scheduleLabel) ||
      (patch.intervalMinutes !== undefined && patch.intervalMinutes !== current.intervalMinutes);
    if (rescheduled && patch.nextRunAt === undefined && current.runOnce) {
      next.nextRunAt = nextRoutineRun(next, (await this.getSettings(userId)).timezone);
    } else if (rescheduled && patch.nextRunAt === undefined) {
      // A new schedule starts over: count from the last run when that's still within one new interval, else from now.
      // (Feeding the old nextRunAt in would keep the old slot, e.g. 「15 小时后」 after switching to every 6 hours.)
      const now = Date.now();
      const last = next.lastRunAt ? Date.parse(next.lastRunAt) : NaN;
      const base = Number.isFinite(last) && last <= now && last + next.intervalMinutes * 60_000 > now ? last : now;
      next.nextRunAt = nextRoutineRun({ ...next, nextRunAt: new Date(base).toISOString() }, (await this.getSettings(userId)).timezone, now);
    }
    await this.db
      .prepare(
        `UPDATE routines SET
          name = ?, prompt = ?, interval_minutes = ?, schedule_label = ?,
          next_run_at = ?, last_run_at = ?, last_output = ?, enabled = ?, emoji = ?, color = ?
         WHERE user_id = ? AND id = ?`,
      )
      .bind(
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
      )
      .run();
    return next;
  }

  async deleteRoutine(userId: string, id: string): Promise<boolean> {
    const info = await this.db.prepare('DELETE FROM routines WHERE user_id = ? AND id = ?').bind(userId, id).run();
    return (info.meta?.changes ?? 0) > 0;
  }

  // Routine Runs
  async listRoutineRuns(userId: string, limit = 30): Promise<RoutineRun[]> {
    const res = await this.db
      .prepare('SELECT * FROM routine_runs WHERE user_id = ? ORDER BY started_at DESC LIMIT ?')
      .bind(userId, limit)
      .all<Record<string, unknown>>();
    return (res.results || []).map((r) => ({
      id: String(r.id),
      routineId: String(r.routine_id),
      routineName: String(r.routine_name),
      emoji: String(r.emoji),
      status: r.status as RoutineRun['status'],
      summary: String(r.summary),
      output: String(r.output),
      startedAt: String(r.started_at),
      finishedAt: r.finished_at ? String(r.finished_at) : null,
      check: r.check_outcome ? { at: String(r.started_at), outcome: r.check_outcome as RoutineCheck['outcome'], result: String(r.check_result ?? '') } : null,
    }));
  }

  async updateRoutineRun(
    userId: string,
    id: string,
    patch: { status: RoutineRun['status']; summary: string; output: string; finishedAt: string },
  ): Promise<void> {
    await this.db
      .prepare('UPDATE routine_runs SET status = ?, summary = ?, output = ?, finished_at = ? WHERE user_id = ? AND id = ?')
      .bind(patch.status, patch.summary, patch.output, patch.finishedAt, userId, id)
      .run();
  }

  async addRoutineRun(userId: string, input: Omit<RoutineRun, 'id'>): Promise<RoutineRun> {
    const run: RoutineRun = { id: shortId('run'), ...input };
    await this.db
      .prepare(
        `INSERT INTO routine_runs
        (id, user_id, routine_id, routine_name, emoji, status, summary, output, started_at, finished_at)
        VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)`,
      )
      .bind(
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
      )
      .run();
    return run;
  }

  // Messages
  /** Messages containing any of the words: the newest 30, oldest first. */
  async searchMessages(userId: string, query: string): Promise<ChatMessage[]> {
    const terms = query.trim().toLowerCase().split(/\s+/).filter(Boolean).slice(0, 6);
    if (terms.length === 0) return [];
    const where = terms.map(() => 'lower(content) LIKE ?').join(' OR ');
    const res = await this.db
      .prepare(`SELECT created_at FROM messages WHERE user_id = ? AND (${where}) ORDER BY created_at DESC LIMIT 30`)
      .bind(userId, ...terms.map((t) => `%${t}%`))
      .all<{ created_at: string }>();
    const times = (res.results || []).map((r) => String(r.created_at));
    if (!times.length) return [];
    const oldest = times[times.length - 1];
    const wanted = new Set(times);
    // Re-read through the normal mapper (just before the oldest hit) and keep the hits.
    const all = await this.listMessagesSince(userId, new Date(Date.parse(oldest) - 1).toISOString(), 5000);
    return all.filter((m) => wanted.has(m.createdAt));
  }

  async listMessages(userId: string, limit = 60): Promise<ChatMessage[]> {
    const res = await this.db
      .prepare(
        `SELECT * FROM (
           SELECT * FROM messages WHERE user_id = ? ORDER BY created_at DESC LIMIT ?
         ) ORDER BY created_at ASC`,
      )
      .bind(userId, limit)
      .all<Record<string, unknown>>();
    return (res.results || []).map(mapMessage);
  }

  async addMessage(
    userId: string,
    input: {
      role: 'user' | 'assistant'; content: string; toolEvents?: ToolEvent[]; createdAt?: string; clientMessageId?: string;
      /** A preassigned id (e.g. when its images were stored under it first). */
      id?: string;
      /** Photo URLs on a user message (see chatImages.ts). */
      images?: string[];
      /** Document metadata on a user message (see chatFiles.ts). */
      files?: ChatFile[];
    },
  ): Promise<ChatMessage> {
    const msg: ChatMessage = {
      id: input.id ?? shortId('msg'),
      role: input.role,
      content: input.content,
      toolEvents: input.toolEvents ?? [],
      createdAt: input.createdAt ?? new Date().toISOString(),
      reactions: [],
      ...(input.images?.length ? { images: input.images } : {}),
      ...(input.files?.length ? { files: input.files } : {}),
    };
    const cols = ['id', 'user_id', 'role', 'content', 'tool_events', 'created_at'];
    const vals: unknown[] = [msg.id, userId, msg.role, msg.content, JSON.stringify(msg.toolEvents), msg.createdAt];
    if (input.clientMessageId) {
      cols.push('client_message_id');
      vals.push(input.clientMessageId);
    }
    if (msg.images) {
      cols.push('images');
      vals.push(JSON.stringify(msg.images));
    }
    if (msg.files) {
      cols.push('files');
      vals.push(JSON.stringify(msg.files));
    }
    await this.db
      .prepare(`INSERT INTO messages (${cols.join(', ')}) VALUES (${cols.map(() => '?').join(', ')})`)
      .bind(...vals)
      .run();
    return msg;
  }

  /**
   * Stores the user's message once per clientMessageId. `duplicate` is true when the app already sent
   * it (a retry after a dropped connection): the existing message comes back and nothing is stored.
   */
  async addUserMessageOnce(
    userId: string,
    content: string,
    clientMessageId?: string,
    extra?: { id?: string; images?: string[]; files?: ChatFile[] },
  ): Promise<{ message: ChatMessage; duplicate: boolean }> {
    const cid = (clientMessageId || '').trim().slice(0, 100);
    if (!cid) return { message: await this.addMessage(userId, { role: 'user', content, ...extra }), duplicate: false };
    const existing = await this.messageByClientId(userId, cid);
    if (existing) return { message: existing, duplicate: true };
    try {
      return { message: await this.addMessage(userId, { role: 'user', content, clientMessageId: cid, ...extra }), duplicate: false };
    } catch (err) {
      // Two copies raced: the unique index let one in.
      const raced = await this.messageByClientId(userId, cid);
      if (raced) return { message: raced, duplicate: true };
      throw err;
    }
  }

  async messageByClientId(userId: string, clientMessageId: string): Promise<ChatMessage | null> {
    const r = await this.db
      .prepare('SELECT * FROM messages WHERE user_id = ? AND client_message_id = ? LIMIT 1')
      .bind(userId, clientMessageId)
      .first<Record<string, unknown>>();
    if (!r) return null;
    return mapMessage(r);
  }

  /**
   * The reply to a user message, once it's saved: the first assistant message after it, before the
   * user's next message (past that, a reply answers the later message instead).
   */
  async replyTo(userId: string, userMsg: ChatMessage): Promise<ChatMessage | null> {
    const res = await this.db
      .prepare('SELECT * FROM messages WHERE user_id = ? AND created_at >= ? AND id != ? ORDER BY created_at ASC LIMIT 20')
      .bind(userId, userMsg.createdAt, userMsg.id)
      .all<Record<string, unknown>>();
    for (const r of res.results || []) {
      if (r.role === 'user') return null;
      if (r.role === 'assistant') {
        return mapMessage(r);
      }
    }
    return null;
  }

  async savePushDevice(userId: string, token: string, environment: 'sandbox' | 'production'): Promise<void> {
    await this.db
      .prepare(
        `INSERT INTO push_devices (token, user_id, environment, updated_at) VALUES (?, ?, ?, ?)
         ON CONFLICT(token) DO UPDATE SET user_id = excluded.user_id, environment = excluded.environment, updated_at = excluded.updated_at`,
      )
      .bind(token, userId, environment, new Date().toISOString())
      .run();
  }

  async listPushDevices(userId: string): Promise<Array<{ token: string; environment: 'sandbox' | 'production' }>> {
    const res = await this.db
      .prepare('SELECT token, environment FROM push_devices WHERE user_id = ?')
      .bind(userId)
      .all<{ token: string; environment: string }>();
    return (res.results || []).map((r) => ({
      token: r.token,
      environment: r.environment === 'sandbox' ? 'sandbox' : 'production',
    }));
  }

  async removePushDevice(token: string, userId?: string): Promise<void> {
    if (userId) {
      await this.db.prepare('DELETE FROM push_devices WHERE token = ? AND user_id = ?').bind(token, userId).run();
    } else {
      await this.db.prepare('DELETE FROM push_devices WHERE token = ?').bind(token).run();
    }
  }

  /**
   * Replaces the emoji reactions on a message (empty clears them), optionally only if it has the
   * given role. Returns false when no such message exists.
   */
  async setMessageReactions(userId: string, messageId: string, reactions: string[], onlyRole?: 'user' | 'assistant'): Promise<boolean> {
    const res = await this.db
      .prepare('UPDATE messages SET reaction = ? WHERE id = ? AND user_id = ? AND (? IS NULL OR role = ?)')
      .bind(reactions.length ? JSON.stringify(reactions) : null, messageId, userId, onlyRole ?? null, onlyRole ?? null)
      .run();
    return (res.meta?.changes ?? 0) > 0;
  }

  /** Adds one emoji to a message's reactions (no-op if already there). Returns the new list. */
  async addMessageReaction(userId: string, messageId: string, emoji: string): Promise<string[]> {
    const row = await this.db
      .prepare('SELECT reaction FROM messages WHERE id = ? AND user_id = ?')
      .bind(messageId, userId)
      .first<{ reaction: unknown }>();
    const reactions = parseReactions(row?.reaction);
    if (!reactions.includes(emoji)) reactions.push(emoji);
    await this.setMessageReactions(userId, messageId, reactions);
    return reactions;
  }

  async clearMessages(userId: string): Promise<void> {
    await this.db.prepare('DELETE FROM messages WHERE user_id = ?').bind(userId).run();
  }
}

/** One messages row as a ChatMessage (`images` / `files` only when it has some). */
function mapMessage(r: Record<string, unknown>): ChatMessage {
  const images = r.images ? safeJsonParse<unknown[]>(String(r.images), []).filter((x): x is string => typeof x === 'string') : [];
  const files = r.files
    ? safeJsonParse<unknown[]>(String(r.files), [])
        .filter((x): x is ChatFile => !!x && typeof x === 'object' && typeof (x as ChatFile).name === 'string')
        .map((f) => ({ name: f.name, mime: String(f.mime ?? ''), chars: Number(f.chars) || 0 }))
    : [];
  return {
    id: String(r.id),
    role: r.role as 'user' | 'assistant',
    content: String(r.content),
    toolEvents: safeJsonParse<ToolEvent[]>(String(r.tool_events), []),
    createdAt: String(r.created_at),
    reactions: parseReactions(r.reaction),
    ...(images.length ? { images } : {}),
    ...(files.length ? { files } : {}),
  };
}

/** messages.reaction: a JSON array of emoji (older rows may hold one bare emoji). */
function parseReactions(raw: unknown): string[] {
  if (raw == null || raw === '') return [];
  const v = String(raw);
  if (!v.startsWith('[')) return [v];
  const list = safeJsonParse<unknown[]>(v, []);
  return Array.isArray(list) ? list.filter((x): x is string => typeof x === 'string') : [];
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
    runOnce: Boolean(r.run_once),
    scheduleLabel: String(r.schedule_label),
    nextRunAt: String(r.next_run_at),
    lastRunAt: r.last_run_at ? String(r.last_run_at) : null,
    lastOutput: r.last_output ? String(r.last_output) : null,
    enabled: Boolean(r.enabled),
    emoji: String(r.emoji),
    color: r.color as StickerColor,
    createdAt: String(r.created_at),
    watch: r.watch ? String(r.watch) : null,
  };
}

function safeJsonParse<T>(raw: string, fallback: T): T {
  try {
    return JSON.parse(raw) as T;
  } catch {
    return fallback;
  }
}

function formatIntervalLabel(minutes: number): string {
  if (minutes < 60) return `Every ${minutes}m`;
  if (minutes === 60) return 'Hourly';
  if (minutes < 1440) return `Every ${Math.round(minutes / 60)}h`;
  if (minutes === 1440) return 'Daily';
  return `Every ${Math.round(minutes / 1440)}d`;
}

/** The next time the clock in `timeZone` reads hh:mm, as ISO. */
/**
 * When a recurring routine runs. Daily-ish routines whose label names a time of day ("Daily · 08:30",
 * 每天 22:00) run at that wall-clock time in the user's timezone, so they stay put across DST and
 * timezone changes instead of drifting with whenever they were created or last claimed. Anything
 * else just steps by its interval.
 */
export function nextRoutineRun(
  routine: Pick<Routine, 'intervalMinutes' | 'runOnce' | 'scheduleLabel' | 'nextRunAt'>,
  timeZone: string,
  after = Date.now(),
): string {
  const days = routine.intervalMinutes / 1440;
  const wall = routine.scheduleLabel.match(/(\d{1,2})[:：](\d{2})/);
  if (!routine.runOnce && wall && Number.isInteger(days) && days >= 1 && +wall[1] < 24 && +wall[2] < 60) {
    const day = new Intl.DateTimeFormat('en-CA', { timeZone, year: 'numeric', month: '2-digit', day: '2-digit' }).format(new Date(after));
    const hhmm = `${wall[1].padStart(2, '0')}:${wall[2]}`;
    let t = parseLocalTime(`${day} ${hhmm}`, timeZone);
    if (t !== null) {
      // Anchor weekly Friday editions to the local calendar, including across DST.
      if (days === 7 && /^(?:周五|(?:every )?fri)/i.test(routine.scheduleLabel)) {
        const date = new Date(day + 'T00:00:00Z');
        const delta = (5 - date.getUTCDay() + 7) % 7;
        date.setUTCDate(date.getUTCDate() + (delta || (t <= after ? 7 : 0)));
        const slot = parseLocalTime(date.toISOString().slice(0, 10) + ' ' + hhmm, timeZone);
        if (slot !== null && slot > after) return new Date(slot).toISOString();
      }
      // Today's slot if it's still ahead, otherwise the next one; a multi-day interval keeps its phase from the old slot.
      while (t <= after) t += 86_400_000;
      if (days > 1) {
        const prev = Date.parse(routine.nextRunAt);
        if (Number.isFinite(prev) && prev > after) {
          const step = days * 86_400_000;
          const k = Math.round((prev - t) / step);
          if (k > 0) t += k * step;
        }
      }
      return new Date(t).toISOString();
    }
  }
  let next = Date.parse(routine.nextRunAt) || after;
  while (next <= after) next += Math.max(1, routine.intervalMinutes) * 60_000;
  return new Date(next).toISOString();
}

function isTimeZone(tz: string): boolean {
  try {
    new Intl.DateTimeFormat('en-US', { timeZone: tz });
    return true;
  } catch {
    return false;
  }
}

function nextLocalTime(hour: number, minute: number, timeZone: string): string {
  const today = new Intl.DateTimeFormat('en-CA', { timeZone, year: 'numeric', month: '2-digit', day: '2-digit' }).format(new Date());
  const hhmm = `${String(hour).padStart(2, '0')}:${String(minute).padStart(2, '0')}`;
  let t = parseLocalTime(`${today} ${hhmm}`, timeZone) ?? Date.now() + 86_400_000;
  if (t <= Date.now()) t += 86_400_000;
  return new Date(t).toISOString();
}
