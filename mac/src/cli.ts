#!/usr/bin/env node
import { spawnSync } from 'node:child_process';
import { existsSync, mkdirSync, rmSync, writeFileSync } from 'node:fs';
import { homedir } from 'node:os';
import { join } from 'node:path';
import { createInterface } from 'node:readline/promises';
import { fileURLToPath } from 'node:url';
import qrcode from 'qrcode-terminal';
import { chromeInstalled } from './browser.ts';
import { HOME, loadConfig, paths, readEnv, REPO, writeEnv } from './config.ts';
import { healthy, start, VERSION } from './host.ts';
import { addresses, createCode, macName, pairLink } from './pairing.ts';

const LABEL = 'com.naiwa.host';
const PLIST = join(homedir(), 'Library/LaunchAgents', `${LABEL}.plist`);
const DOMAIN = `gui/${process.getuid!()}`;
const LOG = join(paths.logs, 'naiwa.log');
const launchctl = (...args: string[]) => spawnSync('/bin/launchctl', args, { encoding: 'utf8' });

const HELP = `naiwa ${VERSION} — your personal agent, on your own Mac

  naiwa setup       Choose a model and paste its API key
  naiwa up          Run in the background, now and at every login
  naiwa pair        Show a QR code to connect your iPhone
  naiwa status      What's running, and where your phone can reach it
  naiwa logs        Follow the log
  naiwa restart     Restart (after an update or a settings change)
  naiwa down        Stop, and don't start at login
  naiwa start       Run in this terminal instead

Settings, database and logins live in ${HOME.replace(homedir(), '~')}; files Naiwa makes go to ~/Naiwa.`;

const PRESETS = [
  { name: 'DeepSeek', provider: 'openai', base: 'https://api.deepseek.com/v1' },
  { name: 'OpenAI', provider: 'openai', base: 'https://api.openai.com/v1' },
  { name: 'Anthropic', provider: 'anthropic', base: 'https://api.anthropic.com' },
  { name: 'Google Gemini', provider: 'gemini', base: 'https://generativelanguage.googleapis.com/v1beta' },
  { name: 'Other (OpenAI-compatible, e.g. Ollama)', provider: 'openai', base: '' },
];

async function setup(): Promise<void> {
  const rl = createInterface({ input: process.stdin, output: process.stdout });
  try {
    console.log('Which model should Naiwa think with?\n');
    PRESETS.forEach((p, i) => console.log(`  ${i + 1}. ${p.name}`));
    const preset = PRESETS[Number(await rl.question('\nNumber [1]: ')) - 1] ?? PRESETS[0];
    const base = preset.base || (await rl.question('Base URL (e.g. http://127.0.0.1:11434/v1): ')).trim();
    const model = (await rl.question('Model name (as in your provider\'s docs): ')).trim();
    const key = (await rl.question('API key: ')).trim();
    if (!base || !model) throw new Error('A base URL and a model name are needed.');
    writeEnv({ LLM_PROVIDER: preset.provider, LLM_BASE_URL: base, LLM_MODEL: model, LLM_API_KEY: key || 'none' });
    console.log(`\nSaved to ${paths.env} (readable only by you).`);
    if (!chromeInstalled()) console.log('Google Chrome isn\'t installed; Naiwa needs it to use websites: https://google.com/chrome');
    console.log('Next: naiwa up, then naiwa pair.');
  } finally {
    rl.close();
  }
}

const xml = (s: string) => s.replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;');

async function up(): Promise<void> {
  const config = loadConfig();
  const args = [process.execPath, fileURLToPath(import.meta.url), 'start'];
  mkdirSync(join(homedir(), 'Library/LaunchAgents'), { recursive: true });
  writeFileSync(
    PLIST,
    `<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>Label</key><string>${LABEL}</string>
  <key>ProgramArguments</key><array>${args.map((a) => `<string>${xml(a)}</string>`).join('')}</array>
  <key>WorkingDirectory</key><string>${xml(REPO)}</string>
  <key>EnvironmentVariables</key><dict>
    <key>PATH</key><string>/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin</string>
    <key>NAIWA_HOME</key><string>${xml(HOME)}</string>
  </dict>
  <key>RunAtLoad</key><true/>
  <key>KeepAlive</key><true/>
  <key>ThrottleInterval</key><integer>10</integer>
  <key>StandardOutPath</key><string>${xml(LOG)}</string>
  <key>StandardErrorPath</key><string>${xml(LOG)}</string>
</dict></plist>
`,
  );
  await unload();
  const r = launchctl('bootstrap', DOMAIN, PLIST);
  if (r.status !== 0) throw new Error(`launchd refused: ${r.stderr.trim()}`);
  process.stdout.write('Starting…');
  const ok = await healthy(config.workerPort, 90_000);
  console.log(ok ? ' Naiwa is running, and will start whenever you log in.\nNext: naiwa pair' : `\nIt hasn't answered yet. See: naiwa logs`);
  if (!ok) process.exitCode = 1;
}

/** bootout returns before the job is gone, and bootstrap fails while it's still there. */
async function unload(): Promise<void> {
  launchctl('bootout', `${DOMAIN}/${LABEL}`);
  for (let i = 0; i < 50 && launchctl('print', `${DOMAIN}/${LABEL}`).status === 0; i++) await new Promise((r) => setTimeout(r, 200));
}

async function pair(): Promise<void> {
  const config = loadConfig();
  if (!(await healthy(config.workerPort, 3000))) throw new Error('Naiwa isn\'t running. Start it first: naiwa up');
  const urls = addresses(config);
  const code = createCode();
  const link = pairLink(code, macName(), urls);
  qrcode.generate(link, { small: true });
  console.log(`Scan it in the Naiwa app (or with the Camera). Valid for 10 minutes, for one phone.

By hand:  ${urls[0] ?? `http://<this Mac's IP>:${config.port}`}
Code:     ${code.slice(0, 4)}-${code.slice(4)}`);
  if (process.argv.includes('--link')) console.log(`Link:     ${link}`);
  if (!urls.some((u) => /\/\/100\./.test(u) || u === config.publicUrl)) {
    console.log('\nThis works on your home Wi-Fi. To reach your Mac from anywhere, install Tailscale on both and pair again.');
  }
}

async function status(): Promise<void> {
  const config = loadConfig();
  const env = readEnv();
  const row = (k: string, v: string) => console.log(`${k.padEnd(12)}${v}`);
  row('Naiwa', (await healthy(config.workerPort, 1500)) ? 'running' : 'not running');
  row('At login', existsSync(PLIST) ? 'starts' : 'off');
  row('Model', env.LLM_API_KEY ? `${env.LLM_MODEL} (${env.LLM_PROVIDER})` : 'not set: naiwa setup');
  row('Chrome', chromeInstalled() ? 'installed' : 'missing: https://google.com/chrome');
  row('Workspace', config.workspace);
  row('Addresses', addresses(config).join('  ') || 'none found');
}

const commands: Record<string, () => Promise<void> | void> = {
  setup,
  up,
  restart: up,
  start,
  pair,
  status,
  logs: () => void spawnSync('/usr/bin/tail', ['-n', '80', '-f', LOG], { stdio: 'inherit' }),
  down: async () => {
    await unload();
    rmSync(PLIST, { force: true });
    console.log('Stopped. Your data is still in place; naiwa up brings it back.');
  },
  help: () => console.log(HELP),
};

const run = commands[process.argv[2] ?? 'help'];
if (!run) {
  console.error(HELP);
  process.exit(1);
}
try {
  await run();
} catch (err) {
  console.error(err instanceof Error ? err.message : err);
  process.exit(1);
}
