import { spawn, type ChildProcess } from 'node:child_process';
import { existsSync, readdirSync, readFileSync, writeFileSync } from 'node:fs';
import type { Server } from 'node:http';
import { join } from 'node:path';
import { createBridge } from './bridge.ts';
import { Browser } from './browser.ts';
import { expand, HOME, loadConfig, paths, readEnv, writePrivate, type Config } from './config.ts';
import { createGateway } from './gateway.ts';

export const VERSION = (JSON.parse(readFileSync(new URL('../package.json', import.meta.url), 'utf8')) as { version: string }).version;

const WRANGLER = join(paths.worker, 'node_modules/.bin/wrangler');
const WRANGLER_CONFIG = join(paths.worker, 'wrangler.mac.toml');
/** The backend runs in workerd, Cloudflare's open-source runtime, entirely on this Mac: no account, nothing uploaded. */
const wranglerEnv = () => ({ ...process.env, WRANGLER_SEND_METRICS: 'false', X_LOCAL_EXPLORER: 'false', WRANGLER_HIDE_BANNER: 'true', CI: '1', NO_COLOR: '1' });

/** Naiwa on this Mac: bridge (shell, files, Chrome) + backend + gateway, kept running until stopped. */
export async function start(): Promise<void> {
  const config = loadConfig();
  await migrate();

  const browser = new Browser({ profile: paths.chrome, loginsFile: paths.logins, headless: config.headless });
  const bridge = createBridge({
    key: config.hostKey,
    policy: { workspace: expand(config.workspace), readable: config.readable.map(expand), naiwaHome: HOME },
    browser,
  });
  const gateway = createGateway(config, browser, VERSION);
  await listen(bridge, config.bridgePort, '127.0.0.1');
  await listen(gateway, config.port, '0.0.0.0');

  let stopping = false;
  let failures = 0;
  let worker: ChildProcess;
  const launch = () => {
    const began = Date.now();
    worker = startWorker(config);
    worker.on('exit', (code) => {
      if (stopping) return;
      failures = Date.now() - began > 60_000 ? 0 : failures + 1;
      const wait = Math.min(60, 2 ** failures);
      console.error(`backend stopped (${code}); starting it again in ${wait}s`);
      setTimeout(launch, wait * 1000);
    });
  };
  launch();

  // Keep the Mac awake while Naiwa runs (the display may still sleep).
  const awake = spawn('/usr/bin/caffeinate', ['-i', '-s', '-w', String(process.pid)], { stdio: 'ignore' });
  awake.on('error', () => {});

  // The backend's every-minute job (routines, cleanup); Cloudflare's cron does this in the cloud.
  const tick = setInterval(() => {
    fetch(`http://127.0.0.1:${config.workerPort}/internal/tick`, { method: 'POST', headers: { 'X-Naiwa-Key': config.hostKey }, signal: AbortSignal.timeout(30_000) })
      .then((r) => (r.ok ? r.body?.cancel() : Promise.reject(new Error(`HTTP ${r.status}`))))
      .catch((err: Error) => console.error(`every-minute job failed: ${err.message}`));
  }, Number(process.env.NAIWA_TICK_MS) || 60_000);

  const stop = async () => {
    if (stopping) return;
    stopping = true;
    clearInterval(tick);
    gateway.close();
    bridge.close();
    worker.kill('SIGTERM');
    await browser.close();
    setTimeout(() => process.exit(0), 500);
  };
  process.on('SIGINT', () => void stop());
  process.on('SIGTERM', () => void stop());

  if (await healthy(config.workerPort, 60_000)) console.log(`Naiwa ${VERSION} is awake on port ${config.port}`);
  else console.error(`The backend hasn't answered yet; see ${paths.logs}`);
}

function listen(server: Server, port: number, host: string): Promise<void> {
  return new Promise((ok, fail) => {
    server.once('error', (err: NodeJS.ErrnoException) =>
      fail(err.code === 'EADDRINUSE' ? new Error(`Port ${port} is taken (is Naiwa already running?). Change "port" in ${paths.config}.`) : err),
    );
    server.listen(port, host, ok);
  });
}

function startWorker(config: Config): ChildProcess {
  const env = readEnv();
  const file = join(HOME, 'run.env');
  const all: Record<string, string> = {
    LLM_PROVIDER: 'demo',
    TASK_THINKING_LEVEL: 'high',
    AGENT_NAME: 'Naiwa',
    TZ: Intl.DateTimeFormat().resolvedOptions().timeZone,
    ...env,
    MAC_BRIDGE_URL: `http://127.0.0.1:${config.bridgePort}`,
    MAC_WORKSPACE: expand(config.workspace),
    NAIWA_HOST_KEY: config.hostKey,
    // Encrypts saved connector tokens and documents: made once per Mac.
    CONNECTOR_SECRET: env.CONNECTOR_SECRET || config.hostKey,
  };
  writePrivate(file, `${Object.entries(all).map(([k, v]) => `${k}=${JSON.stringify(v)}`).join('\n')}\n`);
  return spawn(
    WRANGLER,
    ['dev', '-c', WRANGLER_CONFIG, '--ip', '127.0.0.1', '--port', String(config.workerPort), '--inspector-ip', '127.0.0.1',
      '--persist-to', paths.data, '--env-file', file, '--log-level', 'warn', '--show-interactive-dev-session=false'],
    { cwd: paths.worker, env: wranglerEnv(), stdio: ['ignore', 'inherit', 'inherit'] },
  );
}

/** Creates the database, or applies the migrations it hasn't seen. */
async function migrate(): Promise<void> {
  const dir = join(paths.worker, 'migrations');
  const files = readdirSync(dir).filter((f) => /^\d+_.*\.sql$/.test(f)).sort();
  const latest = files.at(-1) ?? '';
  const seen = existsSync(paths.schema) ? readFileSync(paths.schema, 'utf8').trim() : null;
  if (seen === null) await sql(join(paths.worker, 'schema.sql'));
  else {
    for (const f of files.filter((x) => x > seen)) {
      await sql(join(dir, f));
      writeFileSync(paths.schema, f);
    }
  }
  if (seen !== latest) writeFileSync(paths.schema, latest);
}

function sql(file: string): Promise<void> {
  return new Promise((ok, fail) => {
    const child = spawn(WRANGLER, ['d1', 'execute', 'DB', '--local', '-y', '-c', WRANGLER_CONFIG, '--persist-to', paths.data, `--file=${file}`], {
      cwd: paths.worker, env: wranglerEnv(), stdio: ['ignore', 'pipe', 'pipe'],
    });
    let out = '';
    child.stdout.on('data', (b: Buffer) => (out += b));
    child.stderr.on('data', (b: Buffer) => (out += b));
    child.on('error', fail);
    child.on('exit', (code) => (code === 0 ? ok() : fail(new Error(`Applying ${file} failed:\n${out.slice(-1500)}`))));
  });
}

export async function healthy(port: number, ms: number): Promise<boolean> {
  const until = Date.now() + ms;
  do {
    const ok = await fetch(`http://127.0.0.1:${port}/health`, { signal: AbortSignal.timeout(2000) }).then((r) => r.ok, () => false);
    if (ok) return true;
    await new Promise((r) => setTimeout(r, 500));
  } while (Date.now() < until);
  return false;
}
