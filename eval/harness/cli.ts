/**
 * Quick single turns from the terminal, no promptfoo:
 *   npm run case -- "Costco 加油要会员卡吗"          an ad-hoc message
 *   npm run case -- cases/tasks.yaml 2                the 2nd case in a file (1-based)
 *   npm run case -- cases/tasks.yaml 2 --system       also print the full system prompt
 */
import { readFileSync } from 'node:fs';
import { parse } from 'yaml';
import { runCase, type EvalCase } from './run';
import { render } from './provider';

const args = process.argv.slice(2);
const showSystem = args.includes('--system');
const [first, second] = args.filter((a) => a !== '--system');
if (!first) {
  console.error('usage: npm run case -- "<message>" | <cases/file.yaml> <n> [--system]');
  process.exit(1);
}

let c: EvalCase;
let title = first;
if (first.endsWith('.yaml')) {
  const tests = parse(readFileSync(first, 'utf8')) as Array<{ description?: string; vars: EvalCase }>;
  const n = Number(second ?? 1);
  const test = tests[n - 1];
  if (!test) throw new Error(`${first} has ${tests.length} cases`);
  c = test.vars;
  title = `${first} #${n}: ${test.description ?? ''}`;
} else {
  c = { message: first };
}

const out = await runCase(c, {}, { provider: 'cli', run: 'cli', description: c.message ?? c.tap });
if (showSystem) console.log(`${out.system}\n\n${'─'.repeat(60)}`);
console.log(`\x1b[2m${title} · ${out.ms}ms\x1b[0m\n`);
console.log(render(out));
for (const call of out.calls) console.log(`\x1b[2m  ${call.name} ${JSON.stringify(call.args)}\x1b[0m`);
