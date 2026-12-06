// Ad-hoc: run shell commands in a fresh computer. npx tsx scripts/computer-explore.mts "<cmd>" ["<cmd>"...]
import { readFileSync } from 'node:fs';
import { Computer, createSandbox, killSandbox } from '../src/computer/e2b';
const vars = Object.fromEntries(readFileSync(new URL('../.dev.vars', import.meta.url), 'utf8').split('\n').filter((l) => l.includes('=')).map((l) => [l.slice(0, l.indexOf('=')), l.slice(l.indexOf('=') + 1)]));
const env = { E2B_API_KEY: vars.E2B_API_KEY, SANDBOX_API_KEY: vars.SANDBOX_API_KEY, COMPUTER_TEMPLATE: process.env.COMPUTER_TEMPLATE ?? 'naiwa-computer' } as never;
const handle = process.env.SBX ? { sandboxId: process.env.SBX, domain: 'e2b.app', trafficToken: process.env.TT || null } : await createSandbox(env, { userId: 'explore', taskId: `explore-${Date.now()}` });
console.log('SBX', handle.sandboxId, 'TT', handle.trafficToken);
const c = new Computer(env, handle);
try {
  for (const pair of (process.env.UPLOAD ?? '').split(',').filter(Boolean)) { const [from, to] = pair.split(':'); await c.writeFile(to, readFileSync(from, 'utf8')); console.log('uploaded', to); }
  for (const cmd of process.argv.slice(2)) { const r = await c.exec(cmd, 120); console.log(`$ ${cmd}\n${r.output}\n[exit ${r.exitCode}]`); }
} finally { if (!process.env.KEEP) await killSandbox(env, handle.sandboxId); }
