import crypto from 'node:crypto';
import type { AgentStore } from './db.js';
import type { CloudEventBus } from './events.js';
import type { MemoryKind, StickerColor, ToolEvent } from './types.js';

export interface ToolSpec {
  name: string;
  description: string;
  parameters: Record<string, unknown>;
}

export const AGENT_TOOLS: ToolSpec[] = [
  {
    name: 'web_search',
    description:
      'Search the live web for up-to-date answers, places, products, news, or facts. Use this whenever the user asks a general question that benefits from live info.',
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
    description: 'Fetch a public URL and extract its title and main readable text.',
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
      'Save a durable personal fact, preference, habit, person, or place into long-term memory so Naiwa remembers it across future sessions.',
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
    name: 'search_memory',
    description: 'Search the user\'s saved memories by keyword.',
    parameters: {
      type: 'object',
      properties: {
        query: { type: 'string' },
      },
      required: ['query'],
    },
  },
  {
    name: 'create_routine',
    description: 'Create an always-on cloud routine that runs automatically in the background on a schedule.',
    parameters: {
      type: 'object',
      properties: {
        name: { type: 'string' },
        prompt: { type: 'string', description: 'What Naiwa should do each time this routine runs' },
        intervalMinutes: { type: 'number', description: 'Interval in minutes (e.g. 60, 720, 1440)' },
        scheduleLabel: { type: 'string', description: 'Human-friendly schedule label like Daily · 08:30' },
        emoji: { type: 'string' },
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
    description: 'List all cloud routines and their next scheduled run times.',
    parameters: {
      type: 'object',
      properties: {},
    },
  },
  {
    name: 'get_current_time',
    description: 'Return the current cloud server time in the user timezone.',
    parameters: {
      type: 'object',
      properties: {},
    },
  },
];

export interface ToolExecutionResult {
  event: ToolEvent;
  output: unknown;
}

export async function executeTool(
  userId: string,
  name: string,
  args: Record<string, unknown>,
  store: AgentStore,
  bus: CloudEventBus,
): Promise<ToolExecutionResult> {
  const id = `tool_${crypto.randomUUID().slice(0, 8)}`;

  try {
    switch (name) {
      case 'web_search': {
        const query = String(args.query || '').trim();
        if (!query) throw new Error('query is required');
        const results = await runDuckDuckGoSearch(query);
        return {
          event: {
            id,
            name,
            label: 'Searched the Web',
            status: 'done',
            detail: `${results.length} results for "${query.slice(0, 28)}"`,
            color: 'sky',
          },
          output: { query, results },
        };
      }

      case 'save_memory': {
        const mem = store.addMemory(userId, {
          kind: (args.kind as MemoryKind) || 'note',
          title: String(args.title || 'New memory'),
          content: String(args.content || ''),
          color: (args.color as StickerColor) || 'butter',
          pinned: Boolean(args.pinned),
        });
        bus.emit(userId, 'memory_added', mem);
        return {
          event: {
            id,
            name,
            label: 'Saved to Memory',
            status: 'done',
            detail: mem.title,
            color: mem.color,
          },
          output: mem,
        };
      }

      case 'search_memory': {
        const q = String(args.query || '');
        const hits = store.searchMemories(userId, q);
        return {
          event: {
            id,
            name,
            label: 'Searched Memory',
            status: 'done',
            detail: `${hits.length} match${hits.length === 1 ? '' : 'es'} for "${q}"`,
            color: 'sky',
          },
          output: hits,
        };
      }


      case 'create_routine': {
        const routine = store.addRoutine(userId, {
          name: String(args.name || 'Cloud Routine'),
          prompt: String(args.prompt || ''),
          intervalMinutes: typeof args.intervalMinutes === 'number' ? args.intervalMinutes : 1440,
          scheduleLabel: args.scheduleLabel ? String(args.scheduleLabel) : undefined,
          emoji: args.emoji ? String(args.emoji) : '🐸',
          color: (args.color as StickerColor) || 'mint',
        });
        bus.emit(userId, 'routine_updated', routine);
        return {
          event: {
            id,
            name,
            label: 'Scheduled Cloud Routine',
            status: 'done',
            detail: `${routine.emoji} ${routine.name} (${routine.scheduleLabel})`,
            color: routine.color,
          },
          output: routine,
        };
      }

      case 'list_routines': {
        const routines = store.listRoutines(userId);
        return {
          event: {
            id,
            name,
            label: 'Checked Cloud Routines',
            status: 'done',
            detail: `${routines.length} routines active`,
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
        const controller = new AbortController();
        const timer = setTimeout(() => controller.abort(), 8000);
        try {
          const res = await fetch(url, {
            signal: controller.signal,
            headers: { 'User-Agent': 'NaiwaCloudAgent/0.2 (+https://github.com/naiwa-agent)' },
          });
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
              label: 'Fetched Web Link',
              status: 'done',
              detail: title,
              color: 'sky',
            },
            output: { url, title, excerpt: text },
          };
        } finally {
          clearTimeout(timer);
        }
      }

      case 'get_current_time': {
        const settings = store.getSettings(userId);
        const now = new Date();
        const formatted = new Intl.DateTimeFormat('zh-CN', {
          timeZone: settings.timezone,
          dateStyle: 'full',
          timeStyle: 'short',
        }).format(now);
        return {
          event: {
            id,
            name,
            label: 'Checked Clock',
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
        label: `Tool failed: ${name}`,
        status: 'error',
        detail: message,
        color: 'blush',
      },
      output: { error: message },
    };
  }
}

async function runDuckDuckGoSearch(query: string): Promise<Array<{ title: string; url: string; snippet: string }>> {
  const controller = new AbortController();
  const timer = setTimeout(() => controller.abort(), 8000);
  try {
    const res = await fetch(`https://html.duckduckgo.com/html/?q=${encodeURIComponent(query)}`, {
      signal: controller.signal,
      headers: { 'User-Agent': 'Mozilla/5.0 (compatible; NaiwaCloudAgent/0.2)' },
    });
    const html = await res.text();
    const results: Array<{ title: string; url: string; snippet: string }> = [];
    const blockRe = /<a[^>]+class="result__a"[^>]+href="([^"]+)"[^>]*>([\s\S]*?)<\/a>[\s\S]*?<a[^>]+class="result__snippet"[^>]*>([\s\S]*?)<\/a>/gi;
    let m: RegExpExecArray | null;
    while ((m = blockRe.exec(html)) && results.length < 5) {
      const rawUrl = decodeEntities(m[1]);
      const title = decodeEntities(m[2].replace(/<[^>]+>/g, '').trim());
      const snippet = decodeEntities(m[3].replace(/<[^>]+>/g, '').trim());
      if (title) {
        results.push({ title, url: rawUrl, snippet });
      }
    }
    return results;
  } catch {
    return [];
  } finally {
    clearTimeout(timer);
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
