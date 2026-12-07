/**
 * After `npm run eval`: writes the run's grades to Langfuse as scores. The traces (and the
 * experiment they form) were sent during the run: harness/provider.ts registers each case as an
 * item of the `naiwa-router` dataset and tags its trace with the experiment attributes, so all
 * this adds is one score per assertion (style, voice, check, …) plus `pass`, with the grader's
 * reason, on each item's root observation.
 *
 *   node --env-file=.env --import tsx harness/push.ts [.promptfoo/latest.json]
 *
 * Does nothing (exit 0) without LANGFUSE_PUBLIC_KEY / LANGFUSE_SECRET_KEY.
 */
import { readFileSync } from 'node:fs';
import { langfuseConfigured, lfApi } from './langfuse';

interface Component {
  pass?: boolean;
  score?: number;
  reason?: string;
  assertion?: { type?: string; metric?: string; value?: unknown };
}

interface Result {
  testCase?: { description?: string; metadata?: Record<string, unknown> };
  provider?: { id?: string; label?: string };
  response?: { metadata?: { traceId?: string; traceRootId?: string; run?: string } };
  success?: boolean;
  error?: string;
  gradingResult?: { reason?: string; componentResults?: Component[] };
}

if (!langfuseConfigured()) {
  console.log('Langfuse: no LANGFUSE_PUBLIC_KEY / LANGFUSE_SECRET_KEY in eval/.env, skipping push.');
  process.exit(0);
}

/** metric if set; for `file://asserts.ts:check` style asserts, the function name; else the type. */
function scoreName(c: Component): string {
  if (c.assertion?.metric) return c.assertion.metric;
  const v = typeof c.assertion?.value === 'string' ? c.assertion.value : '';
  const fn = /:([A-Za-z_]\w*)$/.exec(v)?.[1];
  return fn ?? c.assertion?.type ?? 'assert';
}

const file = process.argv[2] ?? '.promptfoo/latest.json';
const data = JSON.parse(readFileSync(file, 'utf8')) as { results?: { results?: Result[] } };
const traced = (data.results?.results ?? []).filter((r) => r.response?.metadata?.traceId);
if (!traced.length) {
  console.log(`Langfuse: no traced results in ${file} (were the keys set during the run?).`);
  process.exit(0);
}

let scores = 0;
let failed = 0;
const runs = new Set<string>();
async function score(body: Record<string, unknown>): Promise<void> {
  const res = await lfApi('POST', 'scores', { environment: 'eval', source: 'API', ...body });
  if (res.status >= 300) {
    failed++;
    if (failed <= 3) console.error(`Langfuse score failed: ${res.status} ${JSON.stringify(res.data).slice(0, 200)}`);
  } else scores++;
}

for (const r of traced) {
  const { traceId, traceRootId, run } = r.response!.metadata!;
  if (run) runs.add(run);
  const at = { traceId, ...(traceRootId ? { observationId: traceRootId } : {}) };

  // Several asserts can share a name: keep the worst.
  const named = new Map<string, Component>();
  const value = (c: Component) => (typeof c.score === 'number' ? c.score : c.pass ? 1 : 0);
  for (const c of r.gradingResult?.componentResults ?? []) {
    const name = scoreName(c);
    const prev = named.get(name);
    if (!prev || value(c) < value(prev)) named.set(name, c);
  }
  const writes = [...named].map(([name, c]) =>
    score({ ...at, name, value: value(c), dataType: 'NUMERIC', comment: (c.reason ?? '').slice(0, 2000) || undefined }),
  );
  writes.push(
    score({ ...at, name: 'pass', value: r.success ? 1 : 0, dataType: 'BOOLEAN', comment: (r.error ?? r.gradingResult?.reason ?? '').slice(0, 2000) || undefined }),
  );
  await Promise.all(writes);
}

console.log(`Langfuse: ${traced.length} cases, ${scores} scores${failed ? `, ${failed} failed` : ''}; experiments: ${[...runs].join(', ')}`);
if (failed) process.exitCode = 1;
