/**
 * Notion REST calls made through Composio's proxy (Composio attaches the user's Notion token).
 * Pages are flattened to markdown-ish text for the model, and markdown-ish text is turned back into
 * blocks when writing. Only what Naiwa needs: search, read, query a database, create, append.
 */
import { proxyFetch, type ProxyAuth } from './composio';

const API = 'https://api.notion.com/v1';
const VERSION = '2022-06-28';
const MAX_BLOCKS_READ = 300;
const MAX_TEXT = 1900; // Notion caps one rich_text item at 2000 chars

type Json = Record<string, unknown>;

async function notion<T = Json>(auth: ProxyAuth, method: string, path: string, body?: unknown): Promise<T> {
  const { status, data } = await proxyFetch(auth, `${API}${path}`, {
    method,
    headers: { 'Notion-Version': VERSION },
    body: body === undefined ? undefined : JSON.stringify(body),
  });
  if (status >= 400) {
    const d = (data || {}) as { message?: string; code?: string };
    throw new Error(`Notion ${status}: ${d.message || d.code || JSON.stringify(data ?? '').slice(0, 200)}`);
  }
  return (data ?? {}) as T;
}

/** Accepts a raw id, a dashed UUID or a notion.so URL. */
export function notionId(input: unknown): string {
  // notion.so/Title-<id>?v=<view id>: the page/database id is the last 32-hex run before the query.
  const s = String(input || '').trim().split(/[?#]/)[0].replace(/\/+$/, '').replace(/-/g, '');
  const hex = s.match(/[0-9a-f]{32}$/i)?.[0];
  if (!hex) throw new Error('Not a Notion page or database id');
  return hex.toLowerCase();
}

// Reading ---------------------------------------------------------------------

function plain(rich: unknown): string {
  return Array.isArray(rich) ? rich.map((r) => String((r as { plain_text?: string }).plain_text ?? '')).join('') : '';
}

function titleOf(obj: Json): string {
  if (obj.object === 'database') return plain(obj.title) || 'Untitled';
  for (const p of Object.values((obj.properties || {}) as Record<string, Json>)) {
    if (p?.type === 'title') return plain(p.title) || 'Untitled';
  }
  return 'Untitled';
}

function parentOf(obj: Json): string | undefined {
  const p = (obj.parent || {}) as Json;
  if (p.type === 'workspace') return 'workspace';
  const id = p.page_id || p.database_id || p.block_id;
  return id ? `${String(p.type).replace('_id', '')}:${String(id)}` : undefined;
}

/** One property value as short text (for database rows). */
function propText(p: Json): unknown {
  switch (p.type) {
    case 'title':
    case 'rich_text':
      return plain(p[p.type as string]);
    case 'number':
    case 'checkbox':
    case 'url':
    case 'email':
    case 'phone_number':
    case 'created_time':
    case 'last_edited_time':
      return p[p.type as string];
    case 'select':
    case 'status':
      return (p[p.type as string] as { name?: string } | null)?.name ?? null;
    case 'multi_select':
      return ((p.multi_select as Array<{ name: string }>) || []).map((o) => o.name);
    case 'date': {
      const d = p.date as { start?: string; end?: string | null } | null;
      return d ? (d.end ? `${d.start} → ${d.end}` : d.start) : null;
    }
    case 'people':
      return ((p.people as Array<{ name?: string }>) || []).map((o) => o.name).filter(Boolean);
    case 'relation':
      return ((p.relation as Array<{ id: string }>) || []).map((o) => o.id);
    case 'formula': {
      const f = (p.formula || {}) as Json;
      return f[f.type as string] ?? null;
    }
    default:
      return undefined;
  }
}

function summarize(obj: Json, withProps = false): Json {
  const out: Json = {
    id: obj.id,
    type: obj.object,
    title: titleOf(obj),
    url: obj.url,
    lastEdited: obj.last_edited_time,
    parent: parentOf(obj),
  };
  if (withProps) {
    const props: Json = {};
    for (const [name, p] of Object.entries((obj.properties || {}) as Record<string, Json>)) {
      const v = propText(p);
      if (v !== undefined && v !== null && v !== '' && !(Array.isArray(v) && v.length === 0)) props[name] = v;
    }
    out.properties = props;
  }
  return out;
}

export async function notionSearch(auth: ProxyAuth, query: string, kind: 'page' | 'database' | undefined, max: number) {
  const res = await notion<{ results?: Json[] }>(auth, 'POST', '/search', {
    query,
    page_size: max,
    sort: { direction: 'descending', timestamp: 'last_edited_time' },
    ...(kind ? { filter: { property: 'object', value: kind } } : {}),
  });
  return (res.results || []).map((r) => summarize(r));
}

function blockLine(b: Json, depth: number): string {
  const type = String(b.type);
  const v = (b[type] || {}) as Json;
  const text = plain(v.rich_text);
  const pad = '  '.repeat(depth);
  switch (type) {
    case 'heading_1':
      return `# ${text}`;
    case 'heading_2':
      return `## ${text}`;
    case 'heading_3':
      return `### ${text}`;
    case 'bulleted_list_item':
      return `${pad}- ${text}`;
    case 'numbered_list_item':
      return `${pad}1. ${text}`;
    case 'to_do':
      return `${pad}- [${v.checked ? 'x' : ' '}] ${text}`;
    case 'toggle':
      return `${pad}▸ ${text}`;
    case 'quote':
      return `> ${text}`;
    case 'callout':
      return `> ${text}`;
    case 'code':
      return '```' + String(v.language || '') + '\n' + text + '\n```';
    case 'divider':
      return '---';
    case 'child_page':
      return `[page] ${String(v.title || '')} (id ${String(b.id)})`;
    case 'child_database':
      return `[database] ${String(v.title || '')} (id ${String(b.id)})`;
    case 'bookmark':
    case 'embed':
    case 'link_preview':
      return String(v.url || '');
    case 'image':
    case 'file':
    case 'pdf':
    case 'video':
      return `[${type}] ${plain(v.caption)}`.trim();
    case 'table_row':
      return `| ${((v.cells as unknown[]) || []).map(plain).join(' | ')} |`;
    default:
      return text ? `${pad}${text}` : '';
  }
}

/** Page properties plus its content as text (top level, one level of nesting for lists/toggles). */
export async function notionReadPage(auth: ProxyAuth, id: string): Promise<Json & { title: string; content: string }> {
  const page = await notion<Json>(auth, 'GET', `/pages/${id}`);
  const lines: string[] = [];
  let count = 0;
  let truncated = false;

  const walk = async (blockId: string, depth: number): Promise<void> => {
    let cursor: string | undefined;
    do {
      const res = await notion<{ results?: Json[]; has_more?: boolean; next_cursor?: string | null }>(
        auth,
        'GET',
        `/blocks/${blockId}/children?page_size=100${cursor ? `&start_cursor=${encodeURIComponent(cursor)}` : ''}`,
      );
      for (const b of res.results || []) {
        if (++count > MAX_BLOCKS_READ) {
          truncated = true;
          return;
        }
        const line = blockLine(b, depth);
        if (line) lines.push(line);
        const nestable = ['bulleted_list_item', 'numbered_list_item', 'to_do', 'toggle', 'table'].includes(String(b.type));
        if (b.has_children && nestable && depth < 2) await walk(String(b.id), depth + 1);
      }
      cursor = res.has_more ? res.next_cursor || undefined : undefined;
    } while (cursor);
  };
  await walk(id, 0);

  const content = lines.join('\n');
  return { ...summarize(page, true), title: titleOf(page), content: content.slice(0, 12000), ...(truncated || content.length > 12000 ? { truncated: true } : {}) };
}

export async function notionQueryDatabase(auth: ProxyAuth, id: string, max: number, filter?: unknown) {
  const res = await notion<{ results?: Json[]; has_more?: boolean }>(auth, 'POST', `/databases/${id}/query`, {
    page_size: max,
    sorts: [{ timestamp: 'last_edited_time', direction: 'descending' }],
    ...(filter ? { filter } : {}),
  });
  return { rows: (res.results || []).map((r) => summarize(r, true)), hasMore: Boolean(res.has_more) };
}

/** Property names and types of a database, so the model can build a filter. */
export async function notionDatabaseSchema(auth: ProxyAuth, id: string) {
  const db = await notion<Json>(auth, 'GET', `/databases/${id}`);
  const props: Json = {};
  for (const [name, p] of Object.entries((db.properties || {}) as Record<string, Json>)) {
    const opts = ((p[p.type as string] as { options?: Array<{ name: string }> } | undefined)?.options || []).map((o) => o.name);
    props[name] = opts.length ? { type: p.type, options: opts.slice(0, 30) } : p.type;
  }
  return { id: db.id, title: titleOf(db), url: db.url, properties: props };
}

// Writing ---------------------------------------------------------------------

function richText(text: string): Json[] {
  const chunks: Json[] = [];
  for (let i = 0; i < text.length; i += MAX_TEXT) chunks.push({ type: 'text', text: { content: text.slice(i, i + MAX_TEXT) } });
  return chunks.length ? chunks : [{ type: 'text', text: { content: '' } }];
}

const block = (type: string, text: string, extra: Json = {}): Json => ({ object: 'block', type, [type]: { rich_text: richText(text), ...extra } });

// Notion rejects code languages outside its enum; map common fence tags, fall back to plain text.
const LANG_ALIASES: Record<string, string> = { js: 'javascript', ts: 'typescript', py: 'python', sh: 'shell', bash: 'bash', zsh: 'shell', yml: 'yaml', md: 'markdown', rb: 'ruby', kt: 'kotlin', cs: 'c#', cpp: 'c++', objc: 'objective-c', txt: 'plain text' };
const LANGS = new Set(['javascript', 'typescript', 'python', 'shell', 'bash', 'yaml', 'json', 'markdown', 'ruby', 'kotlin', 'c#', 'c++', 'c', 'objective-c', 'swift', 'go', 'rust', 'java', 'sql', 'html', 'css', 'scss', 'php', 'dart', 'lua', 'r', 'scala', 'xml', 'toml', 'docker', 'graphql', 'mermaid', 'latex', 'diff', 'plain text']);
function codeLanguage(tag: string): string {
  const l = LANG_ALIASES[tag.toLowerCase()] ?? tag.toLowerCase();
  return LANGS.has(l) ? l : 'plain text';
}

/** Markdown-ish text → Notion blocks (headings, lists, to-dos, quotes, code, dividers, paragraphs). */
export function textToBlocks(text: string): Json[] {
  const out: Json[] = [];
  const lines = text.replace(/\r\n/g, '\n').split('\n');
  for (let i = 0; i < lines.length; i++) {
    const line = lines[i];
    if (line.trim().startsWith('```')) {
      const lang = codeLanguage(line.trim().slice(3).trim());
      const body: string[] = [];
      while (++i < lines.length && !lines[i].trim().startsWith('```')) body.push(lines[i]);
      out.push(block('code', body.join('\n'), { language: lang }));
      continue;
    }
    const t = line.trim();
    if (!t) continue;
    let m: RegExpMatchArray | null;
    if ((m = t.match(/^(#{1,3})\s+(.*)$/))) out.push(block(`heading_${m[1].length}`, m[2]));
    else if ((m = t.match(/^[-*]\s+\[([ xX])\]\s*(.*)$/))) out.push(block('to_do', m[2], { checked: m[1].toLowerCase() === 'x' }));
    else if ((m = t.match(/^[-*•]\s+(.*)$/))) out.push(block('bulleted_list_item', m[1]));
    else if ((m = t.match(/^\d+[.)]\s+(.*)$/))) out.push(block('numbered_list_item', m[1]));
    else if ((m = t.match(/^>\s?(.*)$/))) out.push(block('quote', m[1]));
    else if (/^(-{3,}|\*{3,})$/.test(t)) out.push({ object: 'block', type: 'divider', divider: {} });
    else out.push(block('paragraph', t));
  }
  return out;
}

async function appendBlocks(auth: ProxyAuth, id: string, blocks: Json[]): Promise<void> {
  for (let i = 0; i < blocks.length; i += 100) {
    await notion(auth, 'PATCH', `/blocks/${id}/children`, { children: blocks.slice(i, i + 100) });
  }
}

/** Creates a page under a page or as a row in a database. */
export async function notionCreatePage(
  auth: ProxyAuth,
  input: { parentId: string; parentType: 'page' | 'database'; title: string; content?: string },
) {
  const blocks = input.content ? textToBlocks(input.content) : [];
  let parent: Json;
  let properties: Json;
  if (input.parentType === 'database') {
    const db = await notion<Json>(auth, 'GET', `/databases/${input.parentId}`);
    const titleProp = Object.entries((db.properties || {}) as Record<string, Json>).find(([, p]) => p.type === 'title')?.[0] || 'Name';
    parent = { database_id: input.parentId };
    properties = { [titleProp]: { title: richText(input.title) } };
  } else {
    parent = { page_id: input.parentId };
    properties = { title: { title: richText(input.title) } };
  }
  const page = await notion<Json>(auth, 'POST', '/pages', { parent, properties, children: blocks.slice(0, 100) });
  if (blocks.length > 100) await appendBlocks(auth, String(page.id), blocks.slice(100));
  return { id: page.id, url: page.url, title: input.title };
}

export async function notionAppend(auth: ProxyAuth, pageId: string, content: string) {
  const blocks = textToBlocks(content);
  if (!blocks.length) throw new Error('content is empty');
  await appendBlocks(auth, pageId, blocks);
  return { appendedBlocks: blocks.length };
}

/** Workspace name for the connector label (best effort). */
export async function notionWorkspaceLabel(auth: ProxyAuth): Promise<string | null> {
  const me = await notion<{ name?: string; bot?: { workspace_name?: string; owner?: { user?: { person?: { email?: string } } } } }>(auth, 'GET', '/users/me');
  return me.bot?.workspace_name || me.bot?.owner?.user?.person?.email || null;
}
