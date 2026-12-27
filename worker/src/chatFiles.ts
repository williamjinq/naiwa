import { tr, type Lang } from './i18n';
import type { ChatFile, ChatMessage, WorkerEnv } from './types';

/**
 * Documents in chat (PDF / txt / md / csv / json). The app extracts the text on the phone and sends
 * `files: [{ name, mime, text }]`; each file's text goes to R2 under chat-files/<userId>/<messageId>-<n>.txt
 * (name and mime in the object's metadata) so a retried turn can read it again, and the user message keeps
 * metadata only: `files: [{ name, mime, chars }]`. The text reaches the model on the turn that answers it;
 * later turns see 「[用户发了文件：菜单.pdf]」.
 */

export const MAX_CHAT_FILES = 3;
export const MAX_CHAT_FILE_NAME = 120;
/** Per file: longer text is cut to this many characters (code points), not rejected. */
export const MAX_CHAT_FILE_CHARS = 20_000;
const MAX_MIME = 100;
/** Characters of each file kept in a Langfuse trace; the rest becomes 「[… N 字]」. */
const TRACE_FILE_CHARS = 300;

/** A file as sent (text already cut to MAX_CHAT_FILE_CHARS). */
export interface ChatFileUpload {
  name: string;
  mime: string;
  text: string;
  /** Characters in the text as sent, before cutting. */
  originalChars: number;
}

/** A file's text as the model gets it on the turn that answers it. */
export interface TurnFile {
  name: string;
  mime: string;
  text: string;
  truncated: boolean;
}

/**
 * Checks the request's `files` field. Absent or null: no files. Otherwise 1–3 objects with a non-empty
 * `name` (≤ 120 chars), a string `mime` and a string `text` (may be empty: a scanned PDF); anything else is
 * an error (the route answers 400). Text longer than MAX_CHAT_FILE_CHARS is cut, not rejected.
 */
export function parseChatFiles(raw: unknown): { files: ChatFileUpload[] } | { error: string } {
  if (raw === undefined || raw === null) return { files: [] };
  if (!Array.isArray(raw)) return { error: 'files must be an array of { name, mime, text }' };
  if (raw.length > MAX_CHAT_FILES) return { error: `at most ${MAX_CHAT_FILES} files per message` };
  const files: ChatFileUpload[] = [];
  for (const item of raw) {
    if (!item || typeof item !== 'object' || Array.isArray(item)) return { error: 'each file must be an object { name, mime, text }' };
    const { name, mime, text } = item as Record<string, unknown>;
    if (typeof name !== 'string' || !name.trim()) return { error: 'each file needs a name' };
    if ([...name.trim()].length > MAX_CHAT_FILE_NAME) return { error: `a file name must be at most ${MAX_CHAT_FILE_NAME} characters` };
    if (typeof mime !== 'string') return { error: 'each file needs a mime string' };
    if (typeof text !== 'string') return { error: 'each file needs a text string (empty when it has no readable text)' };
    // eslint-disable-next-line no-control-regex
    const clean = text.replace(/\u0000/g, '').replace(/\r\n?/g, '\n');
    const chars = [...clean];
    files.push({
      name: name.trim().replace(/[\r\n\t]+/g, ' '),
      mime: mime.trim().slice(0, MAX_MIME) || 'text/plain',
      text: chars.length > MAX_CHAT_FILE_CHARS ? chars.slice(0, MAX_CHAT_FILE_CHARS).join('') : clean,
      originalChars: chars.length,
    });
  }
  return { files };
}

function r2Key(userId: string, messageId: string, n: number): string {
  return `chat-files/${userId}/${messageId}-${n}.txt`;
}

/** Characters (code points), as `chars` counts them. */
export function charCount(text: string): number {
  return [...text].length;
}

/** Stores a message's files' text; returns the metadata the message keeps, in order. */
export async function storeChatFiles(env: WorkerEnv, userId: string, messageId: string, files: ChatFileUpload[]): Promise<ChatFile[]> {
  if (!files.length) return [];
  if (!env.WORKSPACE) throw new Error('chat files need the WORKSPACE R2 bucket');
  const bucket = env.WORKSPACE;
  await Promise.all(
    files.map((f, i) =>
      bucket.put(r2Key(userId, messageId, i + 1), f.text, {
        httpMetadata: { contentType: 'text/plain; charset=utf-8' },
        // Metadata travels as headers: the name is URI-encoded.
        customMetadata: { name: encodeURIComponent(f.name), mime: f.mime, originalChars: String(f.originalChars) },
      }),
    ),
  );
  return files.map((f) => ({ name: f.name, mime: f.mime, chars: charCount(f.text) }));
}

/** Removes files stored for a message that ended up not being saved (a raced duplicate). */
export async function deleteChatFiles(env: WorkerEnv, userId: string, messageId: string, count: number): Promise<void> {
  if (!count || !env.WORKSPACE) return;
  await env.WORKSPACE.delete(Array.from({ length: count }, (_, i) => r2Key(userId, messageId, i + 1))).catch(() => {});
}

/** Clearing the chat: every file the user sent goes too. */
export async function deleteAllChatFiles(env: WorkerEnv, userId: string): Promise<void> {
  const bucket = env.WORKSPACE;
  if (!bucket) return;
  let cursor: string | undefined;
  do {
    const page = await bucket.list({ prefix: `chat-files/${userId}/`, cursor });
    if (page.objects.length) await bucket.delete(page.objects.map((o) => o.key));
    cursor = page.truncated ? page.cursor : undefined;
  } while (cursor);
}

/** The text of the files on these messages, in order, for the model. A missing object is skipped. */
export async function loadChatFiles(env: WorkerEnv, userId: string, messages: ChatMessage[]): Promise<TurnFile[]> {
  const bucket = env.WORKSPACE;
  if (!bucket) return [];
  const wanted = messages.flatMap((m) => (m.files ?? []).map((meta, i) => ({ meta, key: r2Key(userId, m.id, i + 1) })));
  const loaded = await Promise.all(
    wanted.map(async ({ meta, key }): Promise<TurnFile | null> => {
      const obj = await bucket.get(key).catch(() => null);
      if (!obj) {
        console.warn(`chat file missing: ${key}`);
        return null;
      }
      const text = await obj.text();
      const original = Number(obj.customMetadata?.originalChars ?? '');
      return { name: meta.name, mime: meta.mime, text, truncated: Number.isFinite(original) && original > charCount(text) };
    }),
  );
  return loaded.filter((f): f is TurnFile => !!f);
}

/**
 * One file as the model reads it on this turn:
 * <file name="菜单.pdf" mime="application/pdf">…text…</file>, with a note when it was cut or has no text.
 */
export function fileBlock(f: TurnFile, lang?: Lang): string {
  const attr = (s: string) => s.replace(/["<>]/g, '');
  const body = f.text.trim()
    ? `${f.truncated ? tr(lang, `（文件太长，这里只有前 ${MAX_CHAT_FILE_CHARS} 字，后面的没收到）\n`, `(The file is too long: only its first ${MAX_CHAT_FILE_CHARS} characters are here.)\n`) : ''}${f.text.replace(/<\/file>/gi, '</ file>')}`
    : tr(lang, '这个文件没有可读的文字（可能是扫描件）', 'This file has no readable text (it may be a scan).');
  return `<file name="${attr(f.name)}" mime="${attr(f.mime)}">\n${body}\n</file>`;
}

/** The note an earlier message's files leave in history: 「[用户发了文件：菜单.pdf、价目表.txt]」. */
export function filesNote(files: ChatFile[], attachedThisTurn = false, lang?: Lang): string {
  const names = files.map((f) => f.name);
  return tr(
    lang,
    `[用户发了文件：${names.join('、')}${attachedThisTurn ? '，内容附在这一轮里' : ''}]`,
    `[User sent files: ${names.join(', ')}${attachedThisTurn ? '; their text is attached to this turn' : ''}]`,
  );
}

const FILE_BLOCK = /(<file name="[^"\n]*" mime="[^"\n]*">\n)([\s\S]*?)(\n<\/file>)/g;

/** A traced string with each file's text cut to its first ~300 characters: the rest becomes 「[… N 字]」. */
export function redactFileBlocks(s: string): string {
  if (!s.includes('<file ')) return s;
  return s.replace(FILE_BLOCK, (_, open: string, body: string, close: string) => {
    const chars = [...body];
    return chars.length <= TRACE_FILE_CHARS ? `${open}${body}${close}` : `${open}${chars.slice(0, TRACE_FILE_CHARS).join('')}[… ${chars.length - TRACE_FILE_CHARS} 字]${close}`;
  });
}
