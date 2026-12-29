import { LANGUAGE_KEY } from '../../worker/src/i18n';
import { D1AgentStore, MEMORY_PROFILE_KEY } from '../../worker/src/d1Store';
import { runAgentTurn } from '../../worker/src/llm';
import { TaskStore, type TaskStatus } from '../../worker/src/agent/taskStore';
import { NoticeStore } from '../../worker/src/notices/store';
import { parseSaved, SavedStore } from '../../worker/src/saved';
import { DEVICE_SNAPSHOT_KEY } from '../../worker/src/connectors/store';
import type { DeviceSnapshot } from '../../worker/src/connectors/toolkit';
import type { ToolExecutionResult } from '../../worker/src/tools';
import type { MemoryKind, WorkerEnv } from '../../worker/src/types';
import { createD1 } from './d1';

/** One eval case: the world the user lives in (memory, tasks, phone data) plus what they send now. */
export interface EvalCase {
  /** What the user types this turn. */
  message?: string;
  /** Or: no typed text, the user tapped this reaction on the last assistant reply. */
  tap?: string;
  history?: Array<{ role: 'user' | 'assistant'; content: string; reactions?: string[] }>;
  /** The dreamed profile ("What you know about the user"). */
  profile?: string;
  memories?: Array<{ title: string; content: string; kind?: MemoryKind; pinned?: boolean }>;
  tasks?: Array<{
    title: string;
    brief?: string;
    status: TaskStatus;
    progress?: string;
    question?: string;
    summary?: string;
    result?: string;
    error?: string;
  }>;
  /** Open cards in 留意. */
  notices?: Array<{ key: string; title: string; body?: string; topic?: string }>;
  /** 收藏, as the phone sends it; savedDaysAgo instead of a date. */
  saved?: Array<{ title: string; note?: string; url?: string; savedDaysAgo?: number }>;
  /** Phone data the app syncs (calendar / reminders / health); turns on the router's quick connector tools. Dates may use @today / @tomorrow. */
  device?: Omit<DeviceSnapshot, 'capturedAt'>;
  /** Connected apps, e.g. [{ kind: gmail, label: me@gmail.com }]: listed in the prompt as connected. Their tools only run in task workers (not evaluated here). */
  connectors?: Array<{ kind: string; label?: string }>;
  /** Tool name → what the tool returns. Tools that reach the network are always stubbed (see NETWORK_TOOLS). */
  mocks?: Record<string, unknown>;
  timezone?: string;
  persona?: string;
}

/** Which model answers; unset fields fall back to the LLM_* env (same names as wrangler.toml / secrets). */
export interface BrainConfig {
  provider?: 'gemini' | 'openai' | 'anthropic';
  baseUrl?: string;
  model?: string;
  /** Name of the env var holding the key (default LLM_API_KEY). */
  apiKeyEnv?: string;
  thinkingLevel?: string;
  /** Prompt experiments without touching llm.ts: appended to / replaced in the system prompt. */
  systemAppend?: string;
  systemReplace?: Array<{ find: string; replace: string }>;
}

export interface ToolCallRecord {
  name: string;
  args: Record<string, unknown>;
  output: unknown;
  mocked: boolean;
  /** Refused by the router's own rules (e.g. a second web_search in one reply). */
  rejected?: boolean;
}

export interface TurnOutcome {
  /** The reply as the user sees it (empty when Naiwa only reacted or stayed silent). */
  reply: string;
  reaction: string | null;
  calls: ToolCallRecord[];
  system: string;
  ms: number;
  /** Langfuse trace of this turn (when LANGFUSE_* keys are set in eval/.env). */
  traceId?: string;
  /** Its root observation: scores attach here. */
  traceRootId?: string;
}

/** Where a case's trace goes in Langfuse: tagged and labelled so runs can be told apart. */
export interface TraceLabel {
  /** Provider column label, e.g. prod / neon-medium. */
  provider: string;
  /** One eval run (all cases of one `npm run eval`). */
  run: string;
  description?: string;
  suite?: string;
  /** Set by the promptfoo provider: this turn is one item of a Langfuse experiment. */
  experiment?: import('../../worker/src/observability/langfuse').ExperimentItem;
}

/** Tools that would hit the network (or start real work); answered from `mocks` instead. */
const NETWORK_TOOLS = new Set(['web_search', 'fetch_webpage']);

const USER_ID = 'eval_user';

function buildEnv(brain: BrainConfig, db: D1Database): WorkerEnv {
  const e = process.env;
  const env: Record<string, unknown> = {
    DB: db,
    AGENT_NAME: 'Naiwa',
    TZ: 'Asia/Shanghai',
    LLM_PROVIDER: brain.provider ?? e.LLM_PROVIDER ?? 'gemini',
    LLM_BASE_URL: brain.baseUrl ?? e.LLM_BASE_URL ?? '',
    LLM_MODEL: brain.model ?? e.LLM_MODEL ?? 'gemini-4-neon',
    LLM_API_KEY: e[brain.apiKeyEnv ?? 'LLM_API_KEY'] ?? '',
    LLM_THINKING_LEVEL: brain.thinkingLevel ?? e.LLM_THINKING_LEVEL ?? 'low',
    TASK_THINKING_LEVEL: 'high',
    // Langfuse: eval turns are traced like production ones, under environment `eval`.
    LANGFUSE_PUBLIC_KEY: e.LANGFUSE_PUBLIC_KEY ?? '',
    LANGFUSE_SECRET_KEY: e.LANGFUSE_SECRET_KEY ?? '',
    LANGFUSE_BASE_URL: e.LANGFUSE_BASE_URL ?? '',
    // Any value turns on the Composio-backed apps (and suggest_connector); the router never calls Composio.
    COMPOSIO_API_KEY: 'eval-sandbox',
    // delegate_task starts a Workflow: record it, run nothing.
    TASK_WORKFLOW: {
      create: async () => ({}),
      get: async () => ({ sendEvent: async () => {}, terminate: async () => {} }),
    },
  };
  return env as unknown as WorkerEnv;
}

async function seed(store: D1AgentStore, db: D1Database, c: EvalCase): Promise<string | undefined> {
  const now = new Date().toISOString();
  await db
    .prepare('INSERT INTO users (id, email, display_name, password_hash, created_at) VALUES (?, ?, ?, ?, ?)')
    .bind(USER_ID, 'eval@example.com', 'Eval', 'x', now)
    .run();
  await store.updateSettings(USER_ID, {
    provider: 'cloud',
    timezone: c.timezone ?? 'Asia/Shanghai',
    ...(c.persona ? { personaName: c.persona } : {}),
  });
  // The cases are in Chinese; so is the app they stand for.
  await store.setUserValue(USER_ID, LANGUAGE_KEY, 'zh');
  if (c.profile) await store.setUserValue(USER_ID, MEMORY_PROFILE_KEY, c.profile);
  for (const m of c.memories ?? []) await store.addMemory(USER_ID, { kind: m.kind ?? 'note', title: m.title, content: m.content, pinned: m.pinned });
  for (const [i, k] of (c.connectors ?? []).entries()) {
    await db
      .prepare('INSERT INTO connectors (id, user_id, kind, status, label, config, created_at, updated_at) VALUES (?, ?, ?, ?, ?, ?, ?, ?)')
      .bind(`con_eval${i}`, USER_ID, k.kind, 'active', k.label ?? k.kind, JSON.stringify({ composioAccountId: `eval_${k.kind}` }), now, now)
      .run();
  }
  if (c.device) await store.setUserValue(USER_ID, DEVICE_SNAPSHOT_KEY, JSON.stringify({ capturedAt: now, ...c.device }));

  const tasks = new TaskStore(db);
  for (const t of c.tasks ?? []) {
    const task = await tasks.create(USER_ID, { title: t.title, brief: t.brief ?? t.title });
    if (['done', 'failed', 'cancelled'].includes(t.status)) {
      await tasks.finish(USER_ID, task.id, { status: t.status as 'done', resultSummary: t.summary, result: t.result, error: t.error });
    } else {
      await tasks.update(USER_ID, task.id, { status: t.status, progressNote: t.progress ?? null, question: t.question ?? null, startedAt: now });
    }
  }

  for (const n of c.notices ?? []) await new NoticeStore(db).upsert(USER_ID, n);

  if (c.saved) {
    const items = c.saved.map((s, i) => ({ ...s, id: `s${i}`, savedAt: new Date(Date.now() - (s.savedDaysAgo ?? i) * 86_400_000).toISOString() }));
    await new SavedStore(db).replace(USER_ID, (await parseSaved({ items }))!);
  }

  // History a minute apart, ending a minute ago.
  const history = c.history ?? [];
  let lastAssistant: { id: string; content: string } | undefined;
  for (const [i, h] of history.entries()) {
    const at = new Date(Date.now() - (history.length - i + 1) * 60_000).toISOString();
    const msg = await store.addMessage(USER_ID, { role: h.role, content: h.content, createdAt: at });
    if (h.reactions?.length) await store.setMessageReactions(USER_ID, msg.id, h.reactions);
    if (h.role === 'assistant') lastAssistant = { id: msg.id, content: h.content };
  }
  if (c.tap) {
    if (!lastAssistant) throw new Error('a tap case needs an assistant message in history');
    await store.addMessageReaction(USER_ID, lastAssistant.id, c.tap);
    return reactionNotice(c.tap, lastAssistant.content, true);
  }
  return undefined;
}

/** Same text as reactionNotice in worker/src/index.ts, in Chinese (kept in sync by hand). */
function reactionNotice(emoji: string, replyText: string, isLatest: boolean): string {
  const snippet = replyText.replace(/\s+/g, ' ').trim().slice(0, 80);
  const which = isLatest ? '你刚才的回复' : '你之前的一条回复';
  return `[用户没有打字，只是对${which}点了 ${emoji}：「${snippet}${replyText.length > 80 ? '…' : ''}」]`;
}

/** @yesterday / @today / @tomorrow in any string of a case become that date (YYYY-MM-DD) in the case's timezone. */
function resolveDates<T>(value: T, tz: string): T {
  const day = (offset: number) => new Date(Date.now() + offset * 86_400_000).toLocaleDateString('en-CA', { timeZone: tz });
  const map: Record<string, string> = { '@yesterday': day(-1), '@today': day(0), '@tomorrow': day(1) };
  const walk = (v: unknown): unknown =>
    typeof v === 'string'
      ? v.replace(/@(yesterday|today|tomorrow)(?![a-z])/g, (m) => map[m])
      : Array.isArray(v)
        ? v.map(walk)
        : v && typeof v === 'object'
          ? Object.fromEntries(Object.entries(v).map(([k, x]) => [k, walk(x)]))
          : v;
  return walk(value) as T;
}

/** Runs one real router turn (the production prompt, tools and loop) against a throwaway database. */
export async function runCase(raw: EvalCase, brain: BrainConfig = {}, label?: TraceLabel): Promise<TurnOutcome> {
  const c = resolveDates(raw, raw.timezone ?? 'Asia/Shanghai');
  const db = createD1();
  const env = buildEnv(brain, db);
  if (!env.LLM_API_KEY) throw new Error(`No API key: set ${brain.apiKeyEnv ?? 'LLM_API_KEY'} in eval/.env`);
  const store = new D1AgentStore(db, env);
  const tapInput = await seed(store, db, c);

  const history = await store.listMessages(USER_ID, 30);
  let input: string;
  let reactTarget: string | undefined;
  if (tapInput) {
    input = tapInput;
  } else {
    input = c.message ?? '';
    reactTarget = (await store.addMessage(USER_ID, { role: 'user', content: input })).id;
  }

  const calls: ToolCallRecord[] = [];
  let system = '';
  const started = Date.now();
  const result = await runAgentTurn(USER_ID, input, store, env, { onToken: () => {}, onToolEvent: () => {} }, {
    history,
    mode: 'router',
    ...(reactTarget ? { reactTarget } : { allowSilent: true }),
    ...(label
      ? {
          trace: {
            environment: 'eval',
            tags: ['eval', `provider:${label.provider}`, ...(label.suite ? [`suite:${label.suite}`] : [])],
            metadata: { run: label.run, provider: label.provider, ...(label.description ? { case: label.description } : {}), ...(label.suite ? { suite: label.suite } : {}) },
            ...(label.experiment ? { experiment: label.experiment } : {}),
          },
        }
      : {}),
    evalHooks: {
      editSystemPrompt: (s) => {
        let out = s;
        for (const r of brain.systemReplace ?? []) {
          if (!out.includes(r.find)) throw new Error(`systemReplace: not found in prompt: ${r.find.slice(0, 60)}`);
          out = out.split(r.find).join(r.replace);
        }
        if (brain.systemAppend) out += `\n\n${brain.systemAppend}`;
        system = out;
        return out;
      },
      wrapToolkit: (tk) => ({
        specs: tk.specs,
        async execute(name, args): Promise<ToolExecutionResult> {
          const mocked = Boolean(c.mocks && name in c.mocks) || NETWORK_TOOLS.has(name);
          let res: ToolExecutionResult;
          if (name === 'web_search' && calls.filter((x) => x.name === 'web_search').length >= (calls.some((x) => x.name === 'search_saved') ? 2 : 1)) {
            // The router allows one quick search per reply, two for a suggestion (buildRouterToolkit); stubbed searches keep that rule.
            res = { event: { id: `ev_${calls.length}`, name, label: 'Search skipped', status: 'error', detail: '', color: 'blush' }, output: { error: 'You get one quick search per reply. For anything that needs more, use delegate_task.' } };
          } else if (mocked) {
            const output = c.mocks?.[name] ?? { note: `(eval sandbox: ${name} has no fixture in this case, so nothing came back)` };
            res = { event: { id: `ev_${calls.length}`, name, label: name, status: 'done', detail: '', color: 'sky' }, output };
          } else {
            res = await tk.execute(name, args);
          }
          calls.push({ name, args, output: res.output, mocked, ...(res.event.status === 'error' ? { rejected: true } : {}) });
          return res;
        },
      }),
    },
  });

  return {
    reply: result.content,
    reaction: result.reaction ?? null,
    calls,
    system,
    ms: Date.now() - started,
    traceId: result.traceId,
    traceRootId: result.traceRootId,
  };
}
