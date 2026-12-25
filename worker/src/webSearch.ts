// Keyless web search. No engine here is reliable alone: DuckDuckGo's lite and html pages intermittently
// return a 202 "anomaly" page instead of results, and Brave 429s under a burst. So: both DuckDuckGo pages at
// once, then Brave (one retry), then Yahoo Japan (its index is fine for Chinese and English, and it answers
// from mainland China, where the others don't). Not Bing: to scripts it serves unrelated results.

export interface WebResult {
  title: string;
  url: string;
  snippet: string;
}

/** ok: results; empty: the engines answered with nothing; failed: no engine answered (blocked or down). */
export interface WebSearchOutcome {
  status: 'ok' | 'empty' | 'failed';
  results: WebResult[];
  provider?: string;
}

const UA = 'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36';
const MAX = 6;
const TIMEOUT_MS = 7_000;

class Blocked extends Error {}

function decode(input: string): string {
  return input
    .replace(/<[^>]+>/g, '')
    .replace(/&amp;/g, '&')
    .replace(/&lt;/g, '<')
    .replace(/&gt;/g, '>')
    .replace(/&quot;/g, '"')
    .replace(/&#x27;|&#39;/g, "'")
    .replace(/&nbsp;/g, ' ')
    .replace(/\s+/g, ' ')
    .trim();
}

/** DuckDuckGo wraps result links in //duckduckgo.com/l/?uddg=<target>. */
function ddgTarget(href: string): string {
  const raw = decode(href);
  const m = raw.match(/[?&]uddg=([^&]+)/);
  if (m) {
    try {
      return decodeURIComponent(m[1]);
    } catch {}
  }
  return raw.startsWith('//') ? `https:${raw}` : raw;
}

async function page(url: string): Promise<string> {
  const res = await fetch(url, {
    headers: { 'User-Agent': UA, 'Accept-Language': 'zh-CN,zh;q=0.9,en;q=0.8', Accept: 'text/html' },
    signal: AbortSignal.timeout(TIMEOUT_MS),
  });
  const html = await res.text();
  // DuckDuckGo's bot check comes back as 202 with an "anomaly" form instead of results.
  if (!res.ok || res.status === 202 || (url.includes('duckduckgo') && /anomaly-modal/.test(html))) throw new Blocked(`${new URL(url).host} ${res.status}`);
  return html;
}

async function ddgLite(q: string): Promise<WebResult[]> {
  const html = await page(`https://lite.duckduckgo.com/lite/?q=${encodeURIComponent(q)}`);
  const links = [...html.matchAll(/<a[^>]+href="([^"]+)"[^>]*class=['"]result-link['"][^>]*>([\s\S]*?)<\/a>/g)];
  const snippets = [...html.matchAll(/class=['"]result-snippet['"][^>]*>([\s\S]*?)<\/td>/g)].map((m) => decode(m[1]));
  return links.map((m, i) => ({ title: decode(m[2]), url: ddgTarget(m[1]), snippet: snippets[i] ?? '' })).filter((r) => r.title);
}

async function ddgHtml(q: string): Promise<WebResult[]> {
  const html = await page(`https://html.duckduckgo.com/html/?q=${encodeURIComponent(q)}`);
  const out: WebResult[] = [];
  const re = /<a[^>]+class="result__a"[^>]+href="([^"]+)"[^>]*>([\s\S]*?)<\/a>[\s\S]*?class="result__snippet"[^>]*>([\s\S]*?)<\/a>/g;
  for (const m of html.matchAll(re)) out.push({ title: decode(m[2]), url: ddgTarget(m[1]), snippet: decode(m[3]) });
  return out.filter((r) => r.title);
}

async function brave(q: string): Promise<WebResult[]> {
  const html = await page(`https://search.brave.com/search?q=${encodeURIComponent(q)}&source=web`);
  const out: WebResult[] = [];
  for (const block of html.split(/<div class="snippet [^"]*" data-pos="\d+" data-type="web"/).slice(1)) {
    const title = block.match(/search-snippet-title[^"]*" title="([^"]*)"/)?.[1];
    if (!title) continue;
    const cite = decode(block.match(/<cite[^>]*>([\s\S]*?)<\/cite>/)?.[1] ?? '').replace(/\s*›\s*/g, '/').replace(/\s+/g, '');
    const snippet = decode(block.match(/class="content [^"]*"[^>]*>([\s\S]*?)<\/div>/)?.[1] ?? '');
    out.push({ title: decode(title), url: cite, snippet });
  }
  return out;
}

/** Brave answers 429 now and then under a burst: one quick second try. */
async function braveRetry(q: string): Promise<WebResult[]> {
  try {
    return await brave(q);
  } catch (e) {
    if (!(e instanceof Blocked)) throw e;
    await new Promise((r) => setTimeout(r, 700));
    return brave(q);
  }
}

async function yahooJapan(q: string): Promise<WebResult[]> {
  const html = await page(`https://search.yahoo.co.jp/search?p=${encodeURIComponent(q)}`);
  const out: WebResult[] = [];
  for (const block of html.split(/<div class="sw-Card Algo(?: [^"]*)?"/).slice(1)) {
    const link = block.match(/<a href="(https?:\/\/[^"]+)" class="sw-Card__titleInner"/)?.[1];
    const title = block.match(/<h3[^>]*>([\s\S]*?)<\/h3>/)?.[1];
    if (!link || !title) continue;
    const snippet = decode(block.match(/<p class="sw-Card__summary">([\s\S]*?)<\/p>/)?.[1] ?? '');
    out.push({ title: decode(title), url: decode(link), snippet });
  }
  return out;
}

const ENGINES: Array<[string, (q: string) => Promise<WebResult[]>]> = [
  ['ddg-lite', ddgLite],
  ['ddg-html', ddgHtml],
];

export async function keylessWebSearch(query: string): Promise<WebSearchOutcome> {
  const started = Date.now();
  let answered = false;
  const run = async ([name, fn]: [string, (q: string) => Promise<WebResult[]>]) => {
    const results = await fn(query);
    answered = true;
    if (!results.length) throw new Error(`${name}: no results`);
    return { name, results };
  };
  const log: string[] = [];
  try {
    const hit = await Promise.any(ENGINES.map(run));
    console.log(`web_search "${query}": ${hit.name} ${hit.results.length} in ${Date.now() - started}ms`);
    return { status: 'ok', results: hit.results.slice(0, MAX), provider: hit.name };
  } catch (e) {
    for (const err of e instanceof AggregateError ? e.errors : [e]) log.push(err instanceof Error ? err.message : String(err));
  }
  for (const engine of [['brave', braveRetry], ['yahoo-jp', yahooJapan]] as Array<[string, (q: string) => Promise<WebResult[]>]>) {
    try {
      const hit = await run(engine);
      console.log(`web_search "${query}": ${hit.name} ${hit.results.length} in ${Date.now() - started}ms (${log.join('; ')})`);
      return { status: 'ok', results: hit.results.slice(0, MAX), provider: hit.name };
    } catch (e) {
      log.push(e instanceof Error ? e.message : String(e));
    }
  }
  console.warn(`web_search "${query}": nothing after ${Date.now() - started}ms (${log.join('; ')})`);
  return { status: answered ? 'empty' : 'failed', results: [] };
}
