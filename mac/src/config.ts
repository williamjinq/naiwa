import { randomBytes } from 'node:crypto';
import { chmodSync, existsSync, mkdirSync, readFileSync, writeFileSync } from 'node:fs';
import { homedir } from 'node:os';
import { dirname, join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';

/** Everything Naiwa keeps on this Mac: secrets, the database, its Chrome profile, logs. Owner-only. */
export const HOME = process.env.NAIWA_HOME ? resolve(process.env.NAIWA_HOME) : join(homedir(), '.naiwa');
export const REPO = resolve(dirname(fileURLToPath(import.meta.url)), '../..');
export const paths = {
  config: join(HOME, 'config.json'),
  env: join(HOME, '.env'),
  data: join(HOME, 'data'),
  schema: join(HOME, 'schema-version'),
  chrome: join(HOME, 'chrome'),
  logins: join(HOME, 'logins.json'),
  pair: join(HOME, 'pair.json'),
  logs: join(HOME, 'logs'),
  worker: join(REPO, 'worker'),
};

export interface Config {
  /** The port the iPhone connects to. */
  port: number;
  /** Loopback-only ports: the agent backend and the bridge to this Mac. */
  workerPort: number;
  bridgePort: number;
  /** Shared by the parts of the host; never leaves this Mac. */
  hostKey: string;
  /** Where the agent works and leaves files. The only folder its commands may write to. */
  workspace: string;
  /** More folders its commands may read (not write). */
  readable: string[];
  /** Extra base URL to offer when pairing, e.g. your own HTTPS tunnel. */
  publicUrl: string;
  /** Hide Naiwa's Chrome windows. */
  headless: boolean;
}

export function expand(p: string): string {
  return resolve(p.replace(/^~(?=\/|$)/, homedir()));
}

export function writePrivate(file: string, text: string): void {
  writeFileSync(file, text, { mode: 0o600 });
  chmodSync(file, 0o600);
}

export function loadConfig(): Config {
  mkdirSync(HOME, { recursive: true, mode: 0o700 });
  chmodSync(HOME, 0o700);
  for (const dir of [paths.data, paths.chrome, paths.logs]) mkdirSync(dir, { recursive: true, mode: 0o700 });
  const saved = existsSync(paths.config) ? (JSON.parse(readFileSync(paths.config, 'utf8')) as Partial<Config>) : {};
  const port = saved.port ?? 8787;
  const config: Config = {
    port,
    workerPort: saved.workerPort ?? port + 1,
    bridgePort: saved.bridgePort ?? port + 2,
    hostKey: saved.hostKey ?? randomBytes(32).toString('hex'),
    workspace: saved.workspace ?? '~/Naiwa',
    readable: saved.readable ?? [],
    publicUrl: saved.publicUrl ?? '',
    headless: saved.headless ?? false,
  };
  if (JSON.stringify(saved) !== JSON.stringify(config)) writePrivate(paths.config, `${JSON.stringify(config, null, 2)}\n`);
  mkdirSync(expand(config.workspace), { recursive: true });
  return config;
}

/** ~/.naiwa/.env: model and connector keys, one NAME=value per line. */
export function readEnv(): Record<string, string> {
  if (!existsSync(paths.env)) return {};
  const out: Record<string, string> = {};
  for (const line of readFileSync(paths.env, 'utf8').split('\n')) {
    const m = line.match(/^\s*([A-Z][A-Z0-9_]*)\s*=\s*(.*?)\s*$/);
    if (m) out[m[1]] = m[2].replace(/^(['"])(.*)\1$/, '$2');
  }
  return out;
}

export function writeEnv(values: Record<string, string>): void {
  const merged = { ...readEnv(), ...values };
  writePrivate(paths.env, `${Object.entries(merged).map(([k, v]) => `${k}=${JSON.stringify(v)}`).join('\n')}\n`);
}
