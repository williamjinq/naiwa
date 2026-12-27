import { createHash, randomInt } from 'node:crypto';
import { execFileSync } from 'node:child_process';
import { existsSync, readFileSync, rmSync } from 'node:fs';
import { networkInterfaces } from 'node:os';
import { sameKey } from './bridge.ts';
import { paths, writePrivate, type Config } from './config.ts';

/**
 * Pairing is how a phone gets in: there are no accounts to sign up for. `naiwa pair` writes a one-time code
 * (hashed, 10 minutes, 5 tries); the first phone to present it gets a session for this Mac's owner.
 */

// No 0/O, 1/I/L: the code may be typed by hand.
const ALPHABET = '23456789ABCDEFGHJKMNPQRSTUVWXYZ';
const TTL_MS = 10 * 60_000;
const MAX_TRIES = 5;

interface Pending {
  hash: string;
  expiresAt: number;
  tries: number;
}

const hash = (code: string) => createHash('sha256').update(code.toUpperCase().replace(/[^A-Z0-9]/g, '')).digest('hex');

export function createCode(now = Date.now()): string {
  const code = Array.from({ length: 8 }, () => ALPHABET[randomInt(ALPHABET.length)]).join('');
  writePrivate(paths.pair, JSON.stringify({ hash: hash(code), expiresAt: now + TTL_MS, tries: 0 } satisfies Pending));
  return code;
}

/** What the phone asked for: the app says so on every request, a browser in Accept-Language. */
export type Lang = 'zh' | 'en';
export function requestLang(headers: Record<string, string | string[] | undefined>): Lang {
  return String(headers['x-naiwa-language'] || headers['accept-language'] || '').trim().toLowerCase().startsWith('zh') ? 'zh' : 'en';
}

export type Redeemed = { ok: true } | { ok: false; status: 401 | 410 | 429; error: string };

/** Checks a code and uses it up. Synchronous on purpose: two phones can't both redeem one. */
export function redeemCode(code: string, now = Date.now(), lang: Lang = 'en'): Redeemed {
  const say = (zh: string, en: string) => (lang === 'zh' ? zh : en);
  if (!existsSync(paths.pair)) return { ok: false, status: 410, error: say('没有可用的配对码。在 Mac 上运行 naiwa pair 生成一个。', 'There is no pairing code to use. Run naiwa pair on the Mac to get one.') };
  const p = JSON.parse(readFileSync(paths.pair, 'utf8')) as Pending;
  if (now > p.expiresAt) {
    rmSync(paths.pair, { force: true });
    return { ok: false, status: 410, error: say('配对码过期了。在 Mac 上运行 naiwa pair 再生成一个。', 'That pairing code has expired. Run naiwa pair on the Mac for a new one.') };
  }
  if (!sameKey(hash(code), p.hash)) {
    p.tries += 1;
    if (p.tries >= MAX_TRIES) {
      rmSync(paths.pair, { force: true });
      return { ok: false, status: 429, error: say('试错次数太多，这个配对码作废了。在 Mac 上运行 naiwa pair 再生成一个。', 'Too many wrong tries, so that code no longer works. Run naiwa pair on the Mac for a new one.') };
    }
    writePrivate(paths.pair, JSON.stringify(p));
    return { ok: false, status: 401, error: say('配对码不对，再核对一下。', 'That pairing code is wrong. Check it and try again.') };
  }
  rmSync(paths.pair, { force: true });
  return { ok: true };
}

export function command(file: string, args: string[]): string {
  try {
    return execFileSync(file, args, { encoding: 'utf8', timeout: 4000, stdio: ['ignore', 'pipe', 'ignore'] }).trim();
  } catch {
    return '';
  }
}

export const macName = () => command('/usr/sbin/scutil', ['--get', 'ComputerName']) || 'Mac';

/** Base URLs a phone can reach this Mac at, best first: home Wi-Fi by name (survives a new IP), then Tailscale. */
export function addresses(config: Config): string[] {
  const out: string[] = [];
  if (config.publicUrl) out.push(config.publicUrl.replace(/\/+$/, ''));
  const local = command('/usr/sbin/scutil', ['--get', 'LocalHostName']);
  if (local) out.push(`http://${local}.local:${config.port}`);
  // Tailscale's addresses are 100.64.0.0/10.
  for (const list of Object.values(networkInterfaces())) {
    for (const a of list ?? []) {
      const m = a.family === 'IPv4' && !a.internal ? a.address.match(/^100\.(\d+)\./) : null;
      if (m && Number(m[1]) >= 64 && Number(m[1]) < 128) out.push(`http://${a.address}:${config.port}`);
    }
  }
  return [...new Set(out)];
}

export function pairLink(code: string, name: string, urls: string[]): string {
  const q = [`code=${code}`, `name=${encodeURIComponent(name)}`, ...urls.map((u) => `u=${encodeURIComponent(u)}`)];
  return `naiwa://pair?${q.join('&')}`;
}
