import { shortId } from './auth';
import { VERSION } from './version';
import { keylessWebSearch } from './webSearch';
import type { D1AgentStore } from './d1Store';
import { tr, userLang, type Lang } from './i18n';
import { SEARCH_SAVED, searchSaved } from './saved';
import { normalizeWorkspacePath, writeWorkspaceText } from './computer/sessions';
import type { MemoryKind, StickerColor, ToolEvent, WorkerEnv } from './types';
import {
  cleanFields,
  isPersonalInfoType,
  PERSONAL_INFO_TYPES,
  PersonalInfoStore,
  type PersonalInfoItem,
  personalInfoFieldsSchema,
  typeLabel,
} from './personalInfo';

export interface ToolSpec {
  name: string;
  description: string;
  parameters: Record<string, unknown>;
}

export const AGENT_TOOLS: ToolSpec[] = [
  {
    name: 'web_search',
    description:
      'Search the live web for up-to-date answers, places, products, news, or facts whenever fresh info is helpful.',
    parameters: {
      type: 'object',
      properties: {
        query: { type: 'string', description: 'Concise search query' },
      },
      required: ['query'],
    },
  },
  {
    name: 'fetch_webpage',
    description: 'Fetch a public URL and extract its title, main readable text and, when the page names one, its picture.',
    parameters: {
      type: 'object',
      properties: {
        url: { type: 'string' },
      },
      required: ['url'],
    },
  },
  {
    name: 'save_memory',
    description:
      'Save a durable personal fact, preference, habit, person, or place into long-term memory so Naiwa remembers it across future sessions. Not for document numbers, IDs, addresses or phone numbers: those go in save_personal_info.',
    parameters: {
      type: 'object',
      properties: {
        kind: {
          type: 'string',
          enum: ['preference', 'fact', 'person', 'place', 'habit', 'note'],
        },
        title: { type: 'string', description: 'Short sticker title (3-6 words)' },
        content: { type: 'string', description: 'Concise memory detail' },
        color: {
          type: 'string',
          enum: ['butter', 'blush', 'mint', 'sky', 'lilac', 'peach'],
        },
        pinned: { type: 'boolean' },
      },
      required: ['title', 'content'],
    },
  },
  {
    name: 'update_memory',
    description:
      'Rewrite an existing memory (by its id from the memory index or search_memory) when new information corrects or extends it, instead of saving a near-duplicate.',
    parameters: {
      type: 'object',
      properties: {
        id: { type: 'string' },
        title: { type: 'string' },
        content: { type: 'string', description: 'The full, updated memory text' },
      },
      required: ['id', 'content'],
    },
  },
  {
    name: 'search_memory',
    description: 'Search the user\'s saved memories by keyword (any of the words). Returns full entries with ids.',
    parameters: {
      type: 'object',
      properties: {
        query: { type: 'string' },
      },
      required: ['query'],
    },
  },
  SEARCH_SAVED,
  {
    name: 'read_chat',
    description:
      "Read the user's chat with Naiwa: recent messages (default the last 24 hours), or past ones matching keywords. Use it to see what the user is in the middle of (today's plans, open questions, decisions) before planning or summarizing for them.",
    parameters: {
      type: 'object',
      properties: {
        hours: { type: 'number', description: 'How far back to read, in hours (default 24, max 168). Ignored when query is set.' },
        query: { type: 'string', description: 'Keywords (any of the words) to search the whole history instead.' },
      },
    },
  },
  {
    name: 'get_personal_info',
    description:
      "Read the user's saved personal documents and details (证件夹: passport, ID card, driver's license, frequent-flyer numbers, addresses, contact info) with every field in full, to fill a booking or form. Pass the id from the Personal info list, or a type to get all of that type.",
    parameters: {
      type: 'object',
      properties: {
        id: { type: 'string' },
        type: { type: 'string', enum: [...PERSONAL_INFO_TYPES] },
        purpose: { type: 'string', description: 'What it is for, in a few words (e.g. "填国航订票乘机人"). Shown to the user in the access log.' },
      },
      required: ['purpose'],
    },
  },
  {
    name: 'save_personal_info',
    description:
      "Save or update an entry in the user's 证件夹 (passport, ID card, driver's license, frequent-flyer number, address, contact info). Use this, never save_memory, for document numbers and other identifiers. With an id it updates that entry (only the fields you pass change).",
    parameters: {
      type: 'object',
      properties: {
        id: { type: 'string', description: 'Existing entry to update' },
        type: { type: 'string', enum: [...PERSONAL_INFO_TYPES], description: 'Required for a new entry' },
        label: { type: 'string', description: 'Short name, e.g. 中国护照, 国航知音卡, 家里地址' },
        fields: personalInfoFieldsSchema(),
      },
      required: ['fields'],
    },
  },
  {
    name: 'create_routine',
    description:
      'Schedule a task that runs on their Mac in the background, even when the app is closed. Either one-time (repeat=false: runs once at runAt, e.g. "tomorrow 9:00 check if tickets are on sale") or recurring (every intervalMinutes, first run at runAt, e.g. "every day at 8:30").',
    parameters: {
      type: 'object',
      properties: {
        name: { type: 'string' },
        prompt: { type: 'string', description: 'What Naiwa should do when it runs, written as an instruction to itself' },
        repeat: { type: 'boolean', description: 'false for a one-time task. Default true.' },
        runAt: {
          type: 'string',
          description:
            "When it (first) runs, in the user's local time as 'YYYY-MM-DD HH:mm' (or ISO 8601 with offset). Required for one-time tasks; for recurring ones it pins the time of day.",
        },
        intervalMinutes: { type: 'number', description: 'Recurring only: minutes between runs (60, 720, 1440, 10080)' },
        watch: {
          type: 'string',
          description:
            "Recurring only, when the user is waiting for something to happen (tickets, a price, a restock, a new post): that condition in a few words, in their language, e.g. 任天堂博物馆有余票. Every run then records its result and stays quiet until it's there, when it raises one card in the app's 留意 tab. Leave it out for briefings and jobs that report every time.",
        },
        scheduleLabel: { type: 'string', description: "Short label in the user's language, e.g. 每天 08:30 or 12月12日 09:00" },
        color: {
          type: 'string',
          enum: ['butter', 'blush', 'mint', 'sky', 'lilac', 'peach'],
        },
      },
      required: ['name', 'prompt'],
    },
  },
  {
    name: 'list_routines',
    description: 'List all routines and their next scheduled run times.',
    parameters: {
      type: 'object',
      properties: {},
    },
  },
  {
    name: 'get_current_time',
    description: 'Return the current time in the user timezone.',
    parameters: {
      type: 'object',
      properties: {},
    },
  },
  {
    name: 'create_file',
    description:
      "Make a file and send it to the user: it's attached to your reply (they tap to open it, share it, save it) and kept in their files. Use it when the user asks for something to keep, open or send on — a web page, a one-page itinerary, a table, a document — rather than pasting long content into chat. Text formats only: html (a complete, self-contained, mobile-friendly page; inline CSS/JS, CDN scripts are fine), md, csv, json, svg, txt, ics. After it, say in one line what you made; don't repeat its contents.",
    parameters: {
      type: 'object',
      properties: {
        name: {
          type: 'string',
          description: "File name with extension, in the user's language, e.g. 京都三日行程.html or 预算.csv. Folders allowed: reports/周报.md. Same name overwrites.",
        },
        content: { type: 'string', description: 'The full file content (up to 2 MB).' },
      },
      required: ['name', 'content'],
    },
  },
];

const CREATE_FILE_TYPES = new Set(['html', 'htm', 'md', 'markdown', 'csv', 'tsv', 'json', 'svg', 'txt', 'ics', 'xml', 'yaml', 'yml', 'css', 'js']);

export interface ToolExecutionResult {
  event: ToolEvent;
  output: unknown;
}

export async function executeTool(
  userId: string,
  name: string,
  args: Record<string, unknown>,
  store: D1AgentStore,
  context: { taskId?: string } = {},
): Promise<ToolExecutionResult> {
  const id = shortId('tool');
  const lang = await userLang(store.env.DB, userId);
  const t = (zh: string, en: string) => tr(lang, zh, en);

  try {
    switch (name) {
      case 'create_file': {
        const path = normalizeWorkspacePath(String(args.name || ''));
        const content = typeof args.content === 'string' ? args.content : '';
        const ext = path?.split('.').pop()?.toLowerCase() ?? '';
        if (!path || !path.includes('.')) throw new Error('name needs a file name with an extension, e.g. itinerary.html');
        if (!CREATE_FILE_TYPES.has(ext)) throw new Error(`.${ext} isn't a text format create_file can make; use html, md, csv, json, svg, txt or ics.`);
        if (!content.trim()) throw new Error('content is empty');
        const file = await writeWorkspaceText(store.env, userId, context.taskId ?? null, path, content);
        return {
          event: {
            id,
            name,
            label: t('做了个文件', 'Made a file'),
            status: 'done',
            detail: file.path,
            color: 'mint',
            file: { path: file.path, size: file.size, mime: file.mime },
          },
          output: { created: file.path, size: file.size, note: 'Attached to your reply; the user can open it there.' },
        };
      }

      case 'web_search': {
        const query = String(args.query || '').trim();
        if (!query) throw new Error('query is required');
        const grounded = await runGoogleGroundedSearch(query, store.env);
        if (grounded && (grounded.results.length || grounded.answer)) {
          return {
            event: { id, name, label: t('搜了网页', 'Searched the web'), status: 'done', detail: t(`${grounded.results.length} 条 · ${query.slice(0, 28)}`, `${plural(grounded.results.length, 'result')} · ${query.slice(0, 48)}`), color: 'sky' },
            output: { query, summary: grounded.answer, results: grounded.results },
          };
        }
        const found = await keylessWebSearch(query);
        if (found.status === 'ok') {
          return {
            event: { id, name, label: t('搜了网页', 'Searched the web'), status: 'done', detail: t(`${found.results.length} 条 · ${query.slice(0, 28)}`, `${plural(found.results.length, 'result')} · ${query.slice(0, 48)}`), color: 'sky' },
            output: { query, results: found.results, note: 'Web results (title, link, snippet). Use only what they state; snippets can be stale, so give dates as written.' },
          };
        }
        // Never 「0 条」 for a search that didn't run: that reads as "there is nothing", which isn't known.
        return {
          event: {
            id,
            name,
            label: found.status === 'failed' ? t('网页没搜成', "The web search didn't work") : t('网页没搜到', 'Found nothing online'),
            status: found.status === 'failed' ? 'error' : 'done',
            detail: query.slice(0, lang === 'en' ? 48 : 28),
            color: 'sky',
          },
          output: {
            query,
            results: [],
            ...(found.status === 'failed' ? { error: "The web search didn't answer (nothing is known either way)." } : {}),
            note: "Nothing came back. If you know the answer, give it; otherwise say plainly in one short line that you couldn't find anything on it. ",
          },
        };
      }

      case 'save_memory': {
        const mem = await store.addMemory(userId, {
          kind: (args.kind as MemoryKind) || 'note',
          title: String(args.title || 'New memory'),
          content: String(args.content || ''),
          color: (args.color as StickerColor) || 'butter',
          pinned: Boolean(args.pinned),
        });
        return {
          event: {
            id,
            name,
            label: t('记下了', 'Saved to memory'),
            status: 'done',
            detail: mem.title,
            color: mem.color,
          },
          output: mem,
        };
      }

      case 'update_memory': {
        const mem = await store.updateMemory(userId, String(args.id || ''), {
          title: args.title ? String(args.title) : undefined,
          content: String(args.content || ''),
        });
        if (!mem) throw new Error(`No memory with id ${String(args.id)}`);
        return {
          event: { id, name, label: t('更新了记忆', 'Updated a memory'), status: 'done', detail: mem.title, color: mem.color },
          output: mem,
        };
      }

      case 'search_memory': {
        const q = String(args.query || '');
        const hits = await store.searchMemories(userId, q);
        return {
          event: {
            id,
            name,
            label: t('翻了翻记忆', 'Looked through memory'),
            status: 'done',
            detail: t(`${hits.length} 条 · ${q}`, `${plural(hits.length, 'match', 'matches')} · ${q}`),
            color: 'sky',
          },
          output: hits,
        };
      }

      case 'search_saved':
        return await searchSaved(store.env, userId, args, lang);

      case 'read_chat': {
        const q = String(args.query || '').trim();
        const hours = Math.min(168, Math.max(1, Number(args.hours) || 24));
        const [{ timezone }, messages] = await Promise.all([
          store.getSettings(userId),
          q ? store.searchMessages(userId, q) : store.listMessagesSince(userId, new Date(Date.now() - hours * 3600_000).toISOString(), 40),
        ]);
        // Each message clipped so one long reply can't crowd out the rest.
        const out = messages.map((m) => ({
          at: formatLocal(m.createdAt, timezone, lang),
          from: m.role === 'user' ? 'user' : 'naiwa',
          text: m.content.replace(/\s*<choices>[\s\S]*$/, '').slice(0, 1500),
        }));
        return {
          event: { id, name, label: t('翻了聊天记录', 'Read back in the chat'), status: 'done', detail: q ? t(`${out.length} 条 · ${q.slice(0, 20)}`, `${plural(out.length, 'message')} · ${q.slice(0, 40)}`) : t(`最近 ${hours} 小时 · ${out.length} 条`, `last ${plural(hours, 'hour')} · ${plural(out.length, 'message')}`), color: 'sky' },
          output: out.length ? out : { note: q ? 'No messages match.' : 'No messages in that window.' },
        };
      }

      case 'get_personal_info': {
        const pi = new PersonalInfoStore(store.env.DB, store.env);
        const purpose = String(args.purpose || '').trim() || t('(未说明)', '(not stated)');
        let items: PersonalInfoItem[] = [];
        if (args.id) {
          const one = await pi.get(userId, String(args.id));
          if (one) items.push(one);
        } else if (isPersonalInfoType(args.type)) {
          items = await pi.listByType(userId, args.type);
        } else {
          items = await pi.list(userId);
        }
        await pi.logRead(userId, items, purpose);
        return {
          event: {
            id,
            name,
            label: t('看了证件夹', 'Checked your documents'),
            status: 'done',
            detail: items.length ? items.map((i) => i.label).join(t('、', ', ')) : t('还没有', 'nothing saved yet'),
            color: 'lilac',
          },
          output: items.length
            ? items.map(({ id: itemId, type, label, fields }) => ({ id: itemId, type, label, fields }))
            : { note: 'Nothing on file for that. Ask the user for the details, then save_personal_info.' },
        };
      }

      case 'save_personal_info': {
        const pi = new PersonalInfoStore(store.env.DB, store.env);
        const raw = (args.fields && typeof args.fields === 'object' ? args.fields : {}) as Record<string, unknown>;
        let item;
        if (args.id) {
          item = await pi.update(userId, String(args.id), { label: args.label ? String(args.label) : undefined, fields: raw });
          if (!item) throw new Error(`No personal info entry with id ${String(args.id)}`);
        } else {
          if (!isPersonalInfoType(args.type)) throw new Error(`type is required: one of ${PERSONAL_INFO_TYPES.join(', ')}`);
          const fields = cleanFields(args.type, raw);
          if (!Object.keys(fields).length) throw new Error('fields is empty');
          item = await pi.create(userId, { type: args.type, label: args.label ? String(args.label) : undefined, fields });
        }
        return {
          event: {
            id,
            name,
            label: args.id ? t('更新了证件夹', 'Updated your documents') : t('存进了证件夹', 'Saved to your documents'),
            status: 'done',
            detail: `${typeLabel(item.type, lang)} · ${item.label}`,
            color: 'lilac',
          },
          output: { id: item.id, type: item.type, label: item.label, summary: item.summary, savedFields: Object.keys(item.fields) },
        };
      }

      case 'create_routine': {
        const once = args.repeat === false;
        const intervalMinutes = typeof args.intervalMinutes === 'number' && args.intervalMinutes > 0 ? args.intervalMinutes : 1440;
        const { timezone } = await store.getSettings(userId);
        let nextRunAt: string | undefined;
        if (args.runAt) {
          const at = parseLocalTime(String(args.runAt), timezone);
          if (at === null) throw new Error(`Could not read runAt "${String(args.runAt)}"; use 'YYYY-MM-DD HH:mm'`);
          let t = at;
          if (once && t < Date.now() - 60_000) throw new Error('runAt is in the past');
          // A recurring time of day that already passed today starts at its next occurrence.
          while (!once && t < Date.now()) t += intervalMinutes * 60_000;
          nextRunAt = new Date(t).toISOString();
        } else if (once) {
          throw new Error('runAt is required for a one-time task');
        }
        const routine = await store.addRoutine(userId, {
          name: String(args.name || t('定时任务', 'Routine')),
          prompt: String(args.prompt || ''),
          intervalMinutes,
          runOnce: once,
          watch: once ? null : String(args.watch ?? '').replace(/\s+/g, ' ').trim().slice(0, 80),
          nextRunAt,
          scheduleLabel: args.scheduleLabel ? String(args.scheduleLabel) : undefined,
          emoji: args.emoji ? String(args.emoji) : once ? '⏰' : '🐸',
          color: (args.color as StickerColor) || 'mint',
        });
        return {
          event: {
            id,
            name,
            label: once ? t('定了个一次性任务', 'Scheduled a one-time task') : t('定了个定时任务', 'Set up a routine'),
            status: 'done',
            detail: `${routine.name} (${routine.scheduleLabel})`,
            color: routine.color,
          },
          output: { ...routine, nextRunAtLocal: formatLocal(routine.nextRunAt, timezone, lang) },
        };
      }

      case 'list_routines': {
        const routines = await store.listRoutines(userId);
        return {
          event: {
            id,
            name,
            label: t('看了定时任务', 'Checked your routines'),
            status: 'done',
            detail: t(`${routines.length} 个在跑`, plural(routines.length, 'routine')),
            color: 'lilac',
          },
          output: routines,
        };
      }

      case 'fetch_webpage': {
        const url = String(args.url || '').trim();
        if (!/^https?:\/\//i.test(url)) {
          throw new Error('URL must start with http:// or https://');
        }
        const res = await fetchPublic(url);
        const html = await res.text();
        const titleMatch = html.match(/<title[^>]*>([\s\S]*?)<\/title>/i);
        const title = titleMatch ? decodeEntities(titleMatch[1].trim()) : new URL(url).hostname;
        const text = html
          .replace(/<script[\s\S]*?<\/script>/gi, ' ')
          .replace(/<style[\s\S]*?<\/style>/gi, ' ')
          .replace(/<[^>]+>/g, ' ')
          .replace(/\s+/g, ' ')
          .trim()
          .slice(0, 2200);
        return {
          event: {
            id,
            name,
            label: t('读了网页', 'Read a page'),
            status: 'done',
            detail: title,
            color: 'sky',
          },
          output: { url, title, excerpt: text, ...pageImage(html, res.url || url) },
        };
      }

      case 'get_current_time': {
        const settings = await store.getSettings(userId);
        const now = new Date();
        const formatted = new Intl.DateTimeFormat(t('zh-CN', 'en-US'), {
          timeZone: settings.timezone,
          dateStyle: 'full',
          timeStyle: 'short',
        }).format(now);
        return {
          event: {
            id,
            name,
            label: t('看了时间', 'Checked the time'),
            status: 'done',
            detail: formatted,
            color: 'peach',
          },
          output: { iso: now.toISOString(), timezone: settings.timezone, formatted },
        };
      }

      default:
        throw new Error(`Unknown tool: ${name}`);
    }
  } catch (err) {
    const message = err instanceof Error ? err.message : String(err);
    return {
      event: {
        id,
        name,
        label: t('这步没做成', "That step didn't work"),
        status: 'error',
        detail: message,
        color: 'blush',
      },
      output: { error: message },
    };
  }
}

/**
 * Web search through Gemini's Google Search grounding, on the server's own model key.
 * Without a Gemini key it falls back to keylessWebSearch (webSearch.ts).
 */
async function runGoogleGroundedSearch(
  query: string,
  env: WorkerEnv,
): Promise<{ answer: string; results: Array<{ title: string; url: string; snippet: string }> } | null> {
  if ((env.LLM_PROVIDER || '').toLowerCase() !== 'gemini' || !env.LLM_API_KEY || !env.LLM_BASE_URL) return null;
  const base = env.LLM_BASE_URL.replace(/\/+$/, '');
  const model = env.LLM_MODEL || 'gemini-4-neon';
  const started = Date.now();
  try {
    const request = (lowThinking: boolean) =>
      fetch(`${base}/models/${encodeURIComponent(model)}:generateContent`, {
        signal: AbortSignal.timeout(25_000),
        method: 'POST',
        headers: { 'Content-Type': 'application/json', 'x-goog-api-key': env.LLM_API_KEY! },
        body: JSON.stringify({
          contents: [
            {
              role: 'user',
              parts: [
                {
                  text: `Search the web for: ${query}\nReport the concrete findings (names, dates, places, prices, links) as compact bullet points. Facts only, no chit-chat.`,
                },
              ],
            },
          ],
          tools: [{ googleSearch: {} }],
          // Search is a lookup, not a reasoning task: with default (deep) thinking it ran past 25 s.
          generationConfig: {
            maxOutputTokens: 1500,
            ...(lowThinking ? { thinkingConfig: { thinkingLevel: 'LOW' } } : {}),
          },
        }),
      });
    let res = await request(true);
    if (res.status === 400) {
      console.warn(`grounded search: low thinking rejected (${(await res.text().catch(() => '')).slice(0, 160)}), retrying`);
      res = await request(false);
    }
    if (!res.ok) {
      console.warn(`grounded search ${res.status}: ${(await res.text().catch(() => '')).slice(0, 200)}`);
      return null;
    }
    const json = (await res.json()) as {
      candidates?: Array<{
        content?: { parts?: Array<{ text?: string; thought?: boolean }> };
        groundingMetadata?: { groundingChunks?: Array<{ web?: { uri?: string; title?: string } }> };
      }>;
    };
    const candidate = json.candidates?.[0];
    const answer = (candidate?.content?.parts ?? [])
      .filter((p) => typeof p.text === 'string' && !p.thought)
      .map((p) => p.text)
      .join('')
      .trim();
    const results = (candidate?.groundingMetadata?.groundingChunks ?? [])
      .map((c) => c.web)
      .filter((w): w is { uri: string; title?: string } => Boolean(w?.uri))
      .slice(0, 6)
      .map((w) => ({ title: w.title || w.uri, url: w.uri, snippet: '' }));
    console.log(`grounded search ${Date.now() - started}ms, ${results.length} sources`);
    return { answer, results };
  } catch (err) {
    console.warn(`grounded search failed after ${Date.now() - started}ms`, err);
    return null;
  }
}

/** The picture a page names for itself (og:image), as a full https address. */
function pageImage(html: string, base: string): { image?: string } {
  const tag = html.match(/<meta\b[^>]*(?:property|name)\s*=\s*["'](?:og:image(?::secure_url)?|twitter:image)["'][^>]*>/i)?.[0];
  const raw = tag?.match(/\bcontent\s*=\s*(?:"([^"]+)"|'([^']+)')/i);
  try {
    const url = new URL(decodeEntities((raw?.[1] ?? raw?.[2])!.trim()), base);
    return url.protocol === 'https:' ? { image: url.href.slice(0, 1000) } : {};
  } catch {
    return {};
  }
}

function decodeEntities(input: string): string {
  return input
    .replace(/&amp;/g, '&')
    .replace(/&lt;/g, '<')
    .replace(/&gt;/g, '>')
    .replace(/&quot;/g, '"')
    .replace(/&#39;/g, "'");
}

/** 'YYYY-MM-DD HH:mm' in the user's timezone (or ISO 8601 with an offset) to epoch ms. */
export function parseLocalTime(raw: string, timeZone: string): number | null {
  const text = raw.trim();
  if (/([zZ]|[+-]\d\d:?\d\d)$/.test(text)) {
    const t = Date.parse(text);
    return Number.isNaN(t) ? null : t;
  }
  const m = text.match(/^(\d{4})-(\d{1,2})-(\d{1,2})[ T](\d{1,2}):(\d{2})(?::(\d{2}))?$/);
  if (!m) return null;
  const wall = Date.UTC(+m[1], +m[2] - 1, +m[3], +m[4], +m[5], +(m[6] ?? 0));
  // Shift by the zone's offset at that moment; twice, so a DST change in between settles.
  let t = wall - zoneOffsetMs(wall, timeZone);
  t = wall - zoneOffsetMs(t, timeZone);
  return t;
}

function zoneOffsetMs(at: number, timeZone: string): number {
  try {
    const parts = new Intl.DateTimeFormat('en-US', {
      timeZone,
      hourCycle: 'h23',
      year: 'numeric',
      month: '2-digit',
      day: '2-digit',
      hour: '2-digit',
      minute: '2-digit',
      second: '2-digit',
    }).formatToParts(new Date(at));
    const get = (type: string) => Number(parts.find((p) => p.type === type)?.value);
    const asUTC = Date.UTC(get('year'), get('month') - 1, get('day'), get('hour'), get('minute'), get('second'));
    return asUTC - Math.floor(at / 1000) * 1000;
  } catch {
    return 0;
  }
}

const plural = (n: number, one: string, many = `${one}s`) => `${n} ${n === 1 ? one : many}`;

export function formatLocal(iso: string, timeZone: string, lang: Lang = 'zh'): string {
  try {
    return new Intl.DateTimeFormat(lang === 'en' ? 'en-US' : 'zh-CN', {
      timeZone,
      hourCycle: 'h23',
      year: 'numeric',
      month: '2-digit',
      day: '2-digit',
      hour: '2-digit',
      minute: '2-digit',
      weekday: 'short',
    }).format(new Date(iso));
  } catch {
    return iso;
  }
}

/** Fetches a public page. On the user's Mac, localhost and the home network are in reach (Naiwa's own ports, the
 *  router's admin page), so those are refused, for the URL itself and for wherever it redirects. */
async function fetchPublic(raw: string): Promise<Response> {
  let url = new URL(raw);
  for (let hop = 0; hop < 6; hop++) {
    if (!/^https?:$/.test(url.protocol) || isPrivateHost(url.hostname)) throw new Error('Only public web pages can be fetched.');
    const res = await fetch(url, { redirect: 'manual', headers: { 'User-Agent': `NaiwaAgent/${VERSION}` } });
    const location = res.status >= 300 && res.status < 400 ? res.headers.get('location') : null;
    if (!location) return res;
    await res.body?.cancel();
    url = new URL(location, url);
  }
  throw new Error('Too many redirects.');
}

export function isPrivateHost(host: string): boolean {
  const h = host.toLowerCase().replace(/^\[|\]$/g, '').replace(/\.$/, '');
  if (h === 'localhost' || h.endsWith('.localhost') || h.endsWith('.local') || !/[.:]/.test(h)) return true;
  if (h.includes(':')) return h === '::' || h === '::1' || /^(f[cd]|fe[89ab])/.test(h) || h.startsWith('::ffff:');
  const m = h.match(/^(\d+)\.(\d+)\.\d+\.\d+$/);
  if (!m) return false;
  const a = Number(m[1]);
  const b = Number(m[2]);
  return a === 0 || a === 10 || a === 127 || (a === 100 && b >= 64 && b < 128) || (a === 169 && b === 254) || (a === 172 && b >= 16 && b < 32) || (a === 192 && b === 168);
}
