import { languageRule, ROUTINE_NOTE, userLang } from './i18n';
import { DREAM_LOG_KEY, LAST_DREAM_AT_KEY, MEMORY_PROFILE_KEY, type D1AgentStore } from './d1Store';
import { resolveEffectiveBrain, type ResolvedBrain } from './llm';
import { TaskStore } from './agent/taskStore';
import type { MemoryCard, MemoryKind, WorkerEnv } from './types';

/**
 * Dreaming: an offline pass over the day's chats that keeps memory correct and small.
 * In chat, memories are written on the spot, judged by what seemed important then; here they are
 * checked against what was actually said — duplicates merged, stale or wrong entries fixed, missed
 * facts added — and the short profile injected into every chat is rewritten.
 * After "The components of agent memory" (Anthropic, 2026).
 */

const KINDS: MemoryKind[] = ['preference', 'fact', 'person', 'place', 'habit', 'note'];
/** Dream once a night, around this local hour. */
const DREAM_HOUR = 3;
/** Never dream more often than this, whatever the trigger. */
const MIN_GAP_MS = 20 * 60 * 60 * 1000;
/** Upper bounds per run, so one bad answer can't wipe a memory store. */
const MAX_DELETES = 15;
const MAX_CREATES = 10;
const PROFILE_MAX_CHARS = 900;

type DreamOp =
  | { op: 'update'; id: string; title?: string; content?: string; kind?: string }
  | { op: 'delete'; id: string; reason?: string }
  | { op: 'create'; title: string; content: string; kind?: string };

interface DreamPlan {
  operations?: DreamOp[];
  profile?: string;
  summary?: string;
}

export interface DreamResult {
  ran: boolean;
  reason?: string;
  summary?: string;
  updated: number;
  deleted: number;
  created: number;
  profileChars: number;
}

/** Called from the cron: dreams for users who chatted since their last dream and are in their night window. */
export async function dreamDueUsers(store: D1AgentStore, env: WorkerEnv, now = new Date()): Promise<void> {
  const candidates = await store.listUsersWithNewChat(200);
  const due = candidates.filter((c) => {
    if (c.lastDreamAt && now.getTime() - Date.parse(c.lastDreamAt) < MIN_GAP_MS) return false;
    return localHour(now, c.timezone || env.TZ || 'Asia/Shanghai') === DREAM_HOUR;
  });
  // A handful per tick; the 15-minute cron covers the rest of the hour.
  for (const c of due.slice(0, 8)) {
    await dreamForUser(c.userId, store, env).catch((err) => console.error('dream failed', c.userId, err));
  }
}

export async function dreamForUser(userId: string, store: D1AgentStore, env: WorkerEnv): Promise<DreamResult> {
  const empty = { updated: 0, deleted: 0, created: 0, profileChars: 0 };
  const brain = await resolveEffectiveBrain(userId, store, env);
  if (brain.provider === 'demo' || !brain.apiKey) return { ran: false, reason: 'no model configured', ...empty };

  const startedAt = new Date().toISOString();
  const [lastDreamAt, profile, memories, lang] = await Promise.all([
    store.getUserValue(userId, LAST_DREAM_AT_KEY),
    store.getUserValue(userId, MEMORY_PROFILE_KEY),
    store.listMemories(userId),
    userLang(env.DB, userId),
  ]);
  const transcript = await store.listMessagesSince(userId, lastDreamAt, 150);
  const tasks = await taskDigest(env, userId, lastDreamAt);
  if (!transcript.some((m) => m.role === 'user') && !tasks && profile) {
    await store.setUserValue(userId, LAST_DREAM_AT_KEY, startedAt);
    return { ran: false, reason: 'nothing new', ...empty };
  }

  const plan = await completeJSON<DreamPlan>(brain, lang === 'en' ? `${DREAM_SYSTEM.replace(' (奶蛙)', '')}\n\n${languageRule(lang)}` : DREAM_SYSTEM, buildDreamInput(profile, memories, transcript, tasks));
  const byId = new Map(memories.map((m) => [m.id, m]));
  const log: Array<Record<string, unknown>> = [];
  let updated = 0;
  let deleted = 0;
  let created = 0;

  for (const op of plan.operations ?? []) {
    if (op.op === 'update' && byId.has(op.id)) {
      const before = byId.get(op.id)!;
      const after = await store.updateMemory(userId, op.id, {
        title: op.title,
        content: op.content,
        kind: KINDS.includes(op.kind as MemoryKind) ? (op.kind as MemoryKind) : undefined,
      });
      if (after) {
        updated++;
        log.push({ op: 'update', id: op.id, before: { title: before.title, content: before.content }, after: { title: after.title, content: after.content } });
      }
    } else if (op.op === 'delete' && byId.has(op.id) && deleted < MAX_DELETES) {
      const before = byId.get(op.id)!;
      if (await store.deleteMemory(userId, op.id)) {
        deleted++;
        byId.delete(op.id);
        log.push({ op: 'delete', id: op.id, reason: op.reason ?? '', before });
      }
    } else if (op.op === 'create' && op.title?.trim() && op.content?.trim() && created < MAX_CREATES) {
      const mem = await store.addMemory(userId, {
        kind: KINDS.includes(op.kind as MemoryKind) ? (op.kind as MemoryKind) : 'note',
        title: op.title,
        content: op.content,
      });
      created++;
      log.push({ op: 'create', id: mem.id, after: { title: mem.title, content: mem.content } });
    }
  }

  const nextProfile = (plan.profile ?? '').trim().slice(0, PROFILE_MAX_CHARS);
  if (nextProfile) await store.setUserValue(userId, MEMORY_PROFILE_KEY, nextProfile);
  const summary = (plan.summary ?? '').trim().slice(0, 300);
  // The last run's changes, with what was there before, so a bad dream can be undone by hand.
  await store.setUserValue(
    userId,
    DREAM_LOG_KEY,
    JSON.stringify({ at: startedAt, model: brain.model, summary, previousProfile: profile, operations: log }),
  );
  await store.setUserValue(userId, LAST_DREAM_AT_KEY, startedAt);

  return { ran: true, summary, updated, deleted, created, profileChars: nextProfile.length };
}

const DREAM_SYSTEM = `You maintain the long-term memory of Naiwa (奶蛙), a personal assistant, for one user. You run offline, between conversations.

During chats, memories get written on the spot, judged by what seemed important in the moment. Some turn out wrong, duplicated, or out of date. Your job is to make memory correct and useful for future conversations, using the transcript of recent chats as the ground truth.

Do:
- Check entries against the transcript. Fix ones the user corrected or that turned out wrong; update ones that changed (moved city, new job, changed plans).
- Merge duplicates and near-duplicates: update one entry to hold the combined content, delete the rest.
- Add things from the transcript clearly worth knowing next time that were never saved (stable preferences, people, places, facts, ongoing plans). Skip one-off chatter and anything only relevant to a single finished task.
- Background tasks (listed after the transcript) show what the user had Naiwa work on, what they added or answered mid-task, and what came back. Learn about the user from them: their interests, constraints, preferences and decisions (e.g. "comparing iPhone 17 vs Pixel 10, cares most about battery"; "budget for the Tokyo trip is 10k"). Don't store the researched facts themselves, unless the user will clearly need them again (a booking, a chosen product, a decided plan).
- Delete entries that are obsolete (past one-off plans, superseded facts). Keep everything else; when unsure, keep it.
- Never put document or account numbers (passport, ID card, driver's license, frequent-flyer, bank card), full addresses or phone numbers into entries or the profile: those live in a separate encrypted store. If an existing entry holds one, rewrite it without the number ("has a Chinese passport") or delete it.
- Keep each entry self-contained and concrete: a short title (3-8 words) and the content in the user's language.

Then write the profile: a short note (under 600 characters, in the user's language) injected at the top of every future conversation. Only what is worth having in mind every time: who they are, standing preferences, current goals or projects. It is an overview, not a copy of every entry — details stay in the entries. Leave out health, religion, politics and sexuality unless the user explicitly asked to have them remembered.

Reply with JSON only:
{
  "operations": [
    {"op": "update", "id": "<existing id>", "title": "...", "content": "...", "kind": "preference|fact|person|place|habit|note"},
    {"op": "delete", "id": "<existing id>", "reason": "duplicate of <id> | obsolete | wrong"},
    {"op": "create", "title": "...", "content": "...", "kind": "..."}
  ],
  "profile": "...",
  "summary": "one line on what changed"
}
Use only ids that appear in the memory list. An empty operations list is fine when memory is already right.`;

/** Background tasks that ended since the last dream, as text for the dream (null if none). */
async function taskDigest(env: WorkerEnv, userId: string, since: string | null): Promise<string | null> {
  const store = new TaskStore(env.DB);
  const tasks = await store.listFinishedSince(userId, since, 15).catch(() => []);
  if (!tasks.length) return null;
  const blocks = await Promise.all(
    tasks.map(async (t) => {
      const steers = await store.listSteers(t.id).catch(() => []);
      return [
        `- [${(t.finishedAt ?? t.createdAt).slice(0, 16).replace('T', ' ')}] ${t.origin === 'routine' ? 'routine' : 'task'} 「${t.title}」 (${t.status})`,
        // A routine's brief ends with run instructions for the worker; the dream only needs the ask.
        `  asked: ${t.brief.split(ROUTINE_NOTE.zh)[0].split(ROUTINE_NOTE.en)[0].replace(/\s+/g, ' ').slice(0, 600)}`,
        ...steers.map((x) => `  user added: ${x.replace(/\s+/g, ' ').slice(0, 300)}`),
        t.resultSummary ? `  result: ${t.resultSummary}` : t.error ? `  error: ${t.error.slice(0, 200)}` : '',
      ]
        .filter(Boolean)
        .join('\n');
    }),
  );
  return blocks.join('\n');
}

function buildDreamInput(
  profile: string | null,
  memories: MemoryCard[],
  transcript: Array<{ role: string; content: string; createdAt: string; toolEvents: Array<{ label: string; detail: string }>; reactions?: string[] }>,
  tasks: string | null,
): string {
  const memoryLines = memories
    .slice(0, 200)
    .map((m) => `- id=${m.id} [${m.kind}${m.pinned ? ', pinned' : ''}] updated ${m.updatedAt.slice(0, 10)} | ${m.title}: ${m.content}`)
    .join('\n');

  let budget = 40_000;
  const lines: string[] = [];
  for (const m of [...transcript].reverse()) {
    const tools = m.toolEvents.length ? ` (tools: ${m.toolEvents.map((t) => `${t.label}: ${t.detail}`).join('; ')})` : '';
    // The user's emoji on a reply is feedback on its style or content (e.g. 👍 / 😢).
    const reaction = m.role === 'assistant' && m.reactions?.length ? ` (user reacted ${m.reactions.join(' ')})` : '';
    const line = `[${m.createdAt.slice(0, 16).replace('T', ' ')}] ${m.role}: ${m.content.slice(0, 800)}${tools}${reaction}`;
    budget -= line.length;
    if (budget < 0) break;
    lines.unshift(line);
  }

  return `## Current profile
${profile?.trim() || '(none yet)'}

## Memory entries (${memories.length})
${memoryLines || '(none)'}

## Transcript since the last dream
${lines.join('\n') || '(no new messages)'}

## Background tasks since the last dream
${tasks ?? '(none)'}`;
}

/** One non-streaming completion that must come back as a JSON object. */
async function completeJSON<T>(brain: ResolvedBrain, system: string, user: string): Promise<T> {
  let text = '';
  if (brain.provider === 'gemini') {
    const base = brain.baseUrl.replace(/\/+$/, '');
    const res = await fetch(`${base}/models/${encodeURIComponent(brain.model)}:generateContent`, {
      method: 'POST',
      headers: { 'Content-Type': 'application/json', 'x-goog-api-key': brain.apiKey },
      body: JSON.stringify({
        systemInstruction: { parts: [{ text: system }] },
        contents: [{ role: 'user', parts: [{ text: user }] }],
        generationConfig: { responseMimeType: 'application/json' },
      }),
    });
    if (!res.ok) throw new Error(`Gemini ${res.status}: ${(await res.text()).slice(0, 300)}`);
    const json = (await res.json()) as { candidates?: Array<{ content?: { parts?: Array<{ text?: string; thought?: boolean }> } }> };
    text = (json.candidates?.[0]?.content?.parts ?? []).filter((p) => !p.thought).map((p) => p.text ?? '').join('');
  } else if (brain.provider === 'anthropic') {
    const base = (brain.baseUrl || 'https://api.anthropic.com').replace(/\/+$/, '');
    const res = await fetch(base.endsWith('/v1') ? `${base}/messages` : `${base}/v1/messages`, {
      method: 'POST',
      headers: { 'Content-Type': 'application/json', 'x-api-key': brain.apiKey, 'anthropic-version': '2023-06-01' },
      body: JSON.stringify({ model: brain.model, max_tokens: 8192, system, messages: [{ role: 'user', content: user }] }),
    });
    if (!res.ok) throw new Error(`Anthropic ${res.status}: ${(await res.text()).slice(0, 300)}`);
    const json = (await res.json()) as { content?: Array<{ type: string; text?: string }> };
    text = (json.content ?? []).filter((b) => b.type === 'text').map((b) => b.text ?? '').join('');
  } else {
    const base = brain.baseUrl.replace(/\/+$/, '');
    const res = await fetch(`${base}/chat/completions`, {
      method: 'POST',
      headers: { 'Content-Type': 'application/json', Authorization: `Bearer ${brain.apiKey}` },
      body: JSON.stringify({
        model: brain.model,
        messages: [{ role: 'system', content: system }, { role: 'user', content: user }],
        response_format: { type: 'json_object' },
      }),
    });
    if (!res.ok) throw new Error(`OpenAI ${res.status}: ${(await res.text()).slice(0, 300)}`);
    const json = (await res.json()) as { choices?: Array<{ message?: { content?: string } }> };
    text = json.choices?.[0]?.message?.content ?? '';
  }
  const start = text.indexOf('{');
  const end = text.lastIndexOf('}');
  if (start < 0 || end <= start) throw new Error(`Dream reply was not JSON: ${text.slice(0, 200)}`);
  return JSON.parse(text.slice(start, end + 1)) as T;
}

function localHour(date: Date, timeZone: string): number {
  try {
    return Number(new Intl.DateTimeFormat('en-US', { timeZone, hour: 'numeric', hourCycle: 'h23' }).format(date));
  } catch {
    return date.getUTCHours();
  }
}
