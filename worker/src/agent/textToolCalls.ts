import type { ToolCall } from './model';

/**
 * Some OpenAI-compatible models (DeepSeek in particular) sometimes write a tool call as plain text
 * in their own chat-template markup instead of returning a structured tool_call, e.g.
 *
 *   <｜｜DSML｜｜ calls>
 *   <｜｜DSML｜｜ invoke name="save_memory">
 *   <｜｜DSML｜｜ parameter name="title" string="true">…</｜｜DSML｜｜ parameter>
 *   </｜｜DSML｜｜ invoke>
 *   </｜｜DSML｜｜ calls>
 *
 * (also `<｜DSML｜function_calls>`, the older `<｜tool▁calls▁begin｜>…<｜tool▁calls▁end｜>`, and
 * `<tool_call>{json}</tool_call>`). This module parses such markup into real calls, strips it from
 * the visible text, and filters a token stream so the markup never reaches the client.
 */

/** A bar: ASCII `|` or the full-width `｜` DeepSeek uses in its special tokens. */
const BAR = '[｜|]';
/** `<｜｜DSML｜｜ ` / `</｜DSML｜` …: the prefix of every DSML tag (bars and spaces vary between samples). */
const DSML = `<\\s*(/?)\\s*${BAR}+\\s*DSML\\s*${BAR}+\\s*`;

const DSML_INVOKE = new RegExp(`${DSML}invoke\\s+name\\s*=\\s*"([^"]*)"\\s*>([\\s\\S]*?)(?:${DSML}invoke\\s*>|$)`, 'g');
const DSML_PARAM = new RegExp(
  `${DSML}parameter\\s+name\\s*=\\s*"([^"]*)"((?:\\s+[\\w-]+\\s*=\\s*"[^"]*")*)\\s*>([\\s\\S]*?)(?:${DSML}parameter\\s*>|(?=${DSML})|$)`,
  'g',
);
/** Any DSML tag, open or close. */
const DSML_TAG = new RegExp(`${DSML}[\\w-]*[^>]*>`, 'g');

/** DeepSeek V3 template: <｜tool▁call▁begin｜>function<｜tool▁sep｜>name\n```json\n{…}\n```<｜tool▁call▁end｜> */
const V3_CALL = new RegExp(`<${BAR}tool[▁_]call[▁_]begin${BAR}>(?:\\s*function)?\\s*<${BAR}tool[▁_]sep${BAR}>\\s*([\\w.-]+)\\s*([\\s\\S]*?)(?:<${BAR}tool[▁_]call[▁_]end${BAR}>|$)`, 'g');
const V3_TAG = new RegExp(`<${BAR}tool[▁_][\\w▁]*${BAR}>`, 'g');

/** Hermes / Qwen style: <tool_call>{"name": …, "arguments": {…}}</tool_call> */
const XML_CALL = /<(tool_call|function_call)>([\s\S]*?)(?:<\/\1>|$)/g;

/** Plain XML (no DSML bars): <invoke name="get_weather"><parameter name="city">上海</parameter></invoke>, maybe in <function_calls>. */
const PLAIN_INVOKE = /<invoke\s+name\s*=\s*"([^"]*)"\s*>([\s\S]*?)(?:<\/invoke>|$)/g;
const PLAIN_PARAM = /<parameter\s+name\s*=\s*"([^"]*)"[^>]*>([\s\S]*?)<\/parameter>/g;
const PLAIN_WRAP = /<\/?function_calls\s*>/g;

/** Where a markup block begins (used to cut everything after an unterminated block). */
const ANY_START = new RegExp(`<\\s*/?\\s*${BAR}+\\s*(?:DSML|tool)|<\\/?(?:tool_call|function_call)>`, 'i');

export interface ExtractedToolCalls {
  /** The text with all markup removed. */
  text: string;
  /** Calls parsed from the markup (may be empty even when markup was found, if it was unparseable). */
  calls: ToolCall[];
  /** Whether any tool-call markup was present. */
  found: boolean;
}

export function hasToolCallMarkup(text: string, knownTools?: string[]): boolean {
  return (
    new RegExp(DSML).test(text) ||
    new RegExp(`<${BAR}tool[▁_]`).test(text) ||
    /<(tool_call|function_call)>|<invoke\s+name\s*=|<function_calls\s*>/.test(text) ||
    Boolean(knownTools?.some((n) => new RegExp(`<${n}[\\s/>]`).test(text)))
  );
}

/** `<react_to_message emoji="👍"/>` or `<get_weather city="上海">…</get_weather>`: a known tool written as a tag. */
function tagArgs(attrs: string, body: string): Record<string, unknown> {
  const args: Record<string, unknown> = {};
  for (const a of attrs.matchAll(/([\w-]+)\s*=\s*"([^"]*)"/g)) args[a[1]] = parseValue(a[2]);
  for (const p of body.matchAll(PLAIN_PARAM)) args[p[1]] = parseValue(p[2].trim());
  for (const p of body.matchAll(/<([\w-]+)>([\s\S]*?)<\/\1>/g)) if (!(p[1] in args) && p[1] !== 'parameter') args[p[1]] = parseValue(p[2].trim());
  const json = body.trim();
  if (!Object.keys(args).length && json.startsWith('{')) Object.assign(args, toArgs(json));
  return args;
}

/** Parses textual tool-call markup out of a model reply and returns the cleaned text. */
export function extractTextualToolCalls(text: string, knownTools?: string[]): ExtractedToolCalls {
  if (!text || !hasToolCallMarkup(text, knownTools)) return { text, calls: [], found: false };
  const calls: ToolCall[] = [];
  const add = (name: string, args: Record<string, unknown>) => {
    name = name.trim();
    if (!name) return;
    if (knownTools && !knownTools.includes(name)) return;
    calls.push({ id: `call_txt_${calls.length}_${crypto.randomUUID().slice(0, 6)}`, name, args });
  };

  let out = text;

  // DSML.
  out = out.replace(DSML_INVOKE, (m: string, _slash, name: string, body: string) => {
    // A block cut off before its closing tag has partial arguments: strip it, don't run it.
    if (!new RegExp(`${DSML}invoke\\s*>\\s*$`).test(m)) return '';
    const args: Record<string, unknown> = {};
    for (const p of body.matchAll(DSML_PARAM)) {
      const key = p[2];
      const attrs = p[3] ?? '';
      const raw = (p[4] ?? '').trim();
      args[key] = /string\s*=\s*"true"/i.test(attrs) ? raw : parseValue(raw);
    }
    add(name, args);
    return '';
  });
  out = out.replace(DSML_TAG, '');

  // DeepSeek V3 template.
  out = out.replace(V3_CALL, (m: string, name: string, body: string) => {
    if (!new RegExp(`<${BAR}tool[▁_]call[▁_]end${BAR}>$`).test(m)) return '';
    const json = body.replace(/^\s*```(?:json)?\s*/i, '').replace(/\s*```\s*$/, '').trim();
    add(name, toArgs(parseValue(json || '{}')));
    return '';
  });
  out = out.replace(V3_TAG, '');

  // <tool_call>{…}</tool_call>
  out = out.replace(XML_CALL, (m: string, tag: string, body: string) => {
    if (!m.endsWith(`</${tag}>`)) return '';
    const v = parseValue(body.trim());
    if (v && typeof v === 'object' && !Array.isArray(v)) {
      const o = v as Record<string, unknown>;
      const fn = (o.function as Record<string, unknown> | undefined) ?? o;
      const name = typeof fn.name === 'string' ? fn.name : '';
      add(name, toArgs(fn.arguments ?? fn.parameters ?? fn.args ?? {}));
    }
    return '';
  });

  // Plain XML invoke blocks.
  out = out.replace(PLAIN_INVOKE, (m: string, name: string, body: string) => {
    if (!m.endsWith('</invoke>')) return '';
    add(name, tagArgs('', body));
    return '';
  });
  out = out.replace(PLAIN_WRAP, '');

  // A known tool written as its own tag.
  for (const name of knownTools ?? []) {
    out = out.replace(new RegExp(`<${name}((?:\\s+[\\w-]+\\s*=\\s*"[^"]*")*)\\s*/>`, 'g'), (_m: string, attrs: string) => {
      add(name, tagArgs(attrs, ''));
      return '';
    });
    out = out.replace(new RegExp(`<${name}((?:\\s+[\\w-]+\\s*=\\s*"[^"]*")*)\\s*>([\\s\\S]*?)(?:</${name}>|$)`, 'g'), (m: string, attrs: string, body: string) => {
      if (!m.endsWith(`</${name}>`)) return '';
      add(name, tagArgs(attrs, body));
      return '';
    });
  }

  // Anything left that still looks like the start of markup (e.g. a block cut off mid-tag): drop it and what follows.
  const cut = out.search(ANY_START);
  if (cut >= 0) out = out.slice(0, cut);

  return { text: out.replace(/\n{3,}/g, '\n\n').trim(), calls, found: true };
}

function parseValue(raw: string): unknown {
  try {
    return JSON.parse(raw);
  } catch {
    return raw;
  }
}

function toArgs(v: unknown): Record<string, unknown> {
  if (typeof v === 'string') v = parseValue(v);
  return v && typeof v === 'object' && !Array.isArray(v) ? (v as Record<string, unknown>) : {};
}

// Streaming --------------------------------------------------------------------

/**
 * Markup openers, compared against a held buffer normalised by `normalise` (no whitespace, lower case,
 * every run of `|`/`｜` folded to one `|`). Seeing one in full confirms markup; a buffer that is still a
 * prefix of one is held back.
 */
const OPENERS = ['<|dsml|', '</|dsml|', '<|tool', '<tool_call>', '</tool_call>', '<function_call>', '</function_call>', '<function_calls>', '<invokename='];
const normalise = (s: string) => s.replace(/\s+/g, '').replace(/[｜|]+/g, '|').toLowerCase();
/** A markup block is over (resume streaming after it). */
const BLOCK_END = new RegExp(
  `<\\s*/\\s*${BAR}+\\s*DSML\\s*${BAR}+\\s*(?:invoke|calls|function_calls|tool_calls)\\s*>` +
    `|<${BAR}tool[▁_]calls?[▁_]end${BAR}>` +
    `|</(?:tool_call|function_call|function_calls)>` +
    `|</invoke>(?!\\s*<invoke)(?:\\s*</function_calls>)?`,
);

/**
 * Wraps a token callback so textual tool-call markup is never emitted: text is held back as soon as
 * a `<` could start markup, released if it turns out to be ordinary text, and dropped if it is markup.
 * Call `flush()` when the stream ends.
 */
export function createMarkupStreamFilter(emit: (chunk: string) => void): { push(chunk: string): void; flush(): void } {
  let buf = '';
  let inMarkup = false;
  /** Right after a block: drop the newlines that separated it, so no blank delta goes out. */
  let skipWs = false;

  const pump = () => {
    while (buf) {
      if (skipWs) {
        buf = buf.replace(/^\s+/, '');
        if (!buf) return;
        skipWs = false;
      }
      if (inMarkup) {
        const end = BLOCK_END.exec(buf);
        if (!end) return; // still inside the block
        buf = buf.slice(end.index + end[0].length);
        inMarkup = false;
        skipWs = true;
        continue;
      }
      const lt = buf.indexOf('<');
      if (lt < 0) {
        emit(buf);
        buf = '';
        return;
      }
      if (lt > 0) {
        emit(buf.slice(0, lt));
        buf = buf.slice(lt);
      }
      // buf starts with '<'.
      const head = normalise(buf.slice(0, 40));
      if (OPENERS.some((o) => head.startsWith(o))) {
        inMarkup = true;
        continue;
      }
      if (OPENERS.some((o) => o.startsWith(head))) return; // could still become markup: wait for more
      // Ordinary '<': release it and keep scanning.
      emit('<');
      buf = buf.slice(1);
    }
  };

  return {
    push(chunk: string) {
      buf += chunk;
      pump();
    },
    flush() {
      // A held '<…' that never became markup is ordinary text; an unterminated block is dropped.
      if (!inMarkup && buf) emit(buf);
      buf = '';
    },
  };
}
