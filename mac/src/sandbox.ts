import { spawn } from 'node:child_process';
import { mkdirSync, realpathSync } from 'node:fs';
import { homedir } from 'node:os';
import { basename, dirname, isAbsolute, join, resolve, sep } from 'node:path';

/**
 * What the agent's commands may touch. This is your real Mac, and the agent reads web pages and mail that
 * strangers wrote, so by default its shell runs under macOS's own sandbox (seatbelt):
 *  - writes only inside the workspace folder;
 *  - nothing in your home folder is readable except the workspace and folders you list in config.json;
 *  - it can't open apps, script them, start background jobs, read the keychain or clipboard, take
 *    screenshots, or talk to services on this Mac (Naiwa's own database included).
 * The internet works. Anything beyond that needs `mac_run`, which you approve command by command on your phone.
 */
const PROFILE = (readable: number) => `(version 1)
(allow default)
(deny file-write*)
(allow file-write* (subpath (param "WORK")) (literal "/dev/null") (literal "/dev/zero") (regex #"^/dev/(tty|fd/)"))
(deny file-read-data (subpath (param "HOME")) (subpath "/Volumes") (subpath "/private/tmp") (subpath "/private/var/folders"))
(allow file-read-data (subpath (param "WORK"))${Array.from({ length: readable }, (_, i) => ` (subpath (param "READ${i}"))`).join('')})
(deny file-read-data (subpath (param "NAIWA")))
(deny appleevent-send)
(deny lsopen)
(deny job-creation)
(deny mach-lookup
  (global-name-prefix "com.apple.coreservices.launchservicesd") (global-name-prefix "com.apple.lsd")
  (global-name-prefix "com.apple.securityd") (global-name "com.apple.SecurityServer")
  (global-name-prefix "com.apple.pasteboard") (global-name-prefix "com.apple.windowserver")
  (global-name-prefix "com.apple.screencapture") (global-name-prefix "com.apple.replayd"))
(deny network-outbound (remote ip "localhost:*"))
(deny network-outbound (remote unix-socket))
(allow network-outbound (literal "/private/var/run/mDNSResponder"))
`;

export interface Policy {
  workspace: string;
  readable: string[];
  /** ~/.naiwa: never readable, even if a parent folder was listed. */
  naiwaHome: string;
}

const PATH = ['/opt/homebrew/bin', '/opt/homebrew/sbin', '/usr/local/bin', '/usr/bin', '/bin', '/usr/sbin', '/sbin'].join(':');
const MAX_OUTPUT = 200_000;

export interface ExecResult {
  output: string;
  exitCode: number | null;
  timedOut: boolean;
}

/** Runs a bash command in the workspace; `full` skips the sandbox (only for commands the user approved). */
export function run(policy: Policy, command: string, timeoutS: number, full = false): Promise<ExecResult> {
  const work = realpathSync(policy.workspace);
  const tmp = join(work, '.tmp');
  mkdirSync(tmp, { recursive: true });
  const readable = policy.readable.map((p) => real(p));
  // Commands never see Naiwa's keys: the environment is built from scratch.
  const env: Record<string, string> = {
    PATH,
    LANG: 'en_US.UTF-8',
    USER: process.env.USER ?? '',
    TERM: 'dumb',
    // Tools keep their dotfiles and caches in the workspace, since the real home is off limits.
    HOME: full ? homedir() : work,
    TMPDIR: full ? '/tmp' : tmp,
  };
  const args = full
    ? ['/bin/bash', '-c', command]
    : [
        '/usr/bin/sandbox-exec',
        '-p',
        PROFILE(readable.length),
        '-D', `WORK=${work}`,
        '-D', `HOME=${homedir()}`,
        '-D', `NAIWA=${real(policy.naiwaHome)}`,
        ...readable.flatMap((p, i) => ['-D', `READ${i}=${p}`]),
        '/bin/bash', '-c', command,
      ];
  return new Promise((done, fail) => {
    // Its own process group, so a timeout takes the command's children with it.
    const child = spawn(args[0], args.slice(1), { cwd: work, env, detached: true, stdio: ['ignore', 'pipe', 'pipe'] });
    let output = '';
    let timedOut = false;
    const add = (b: Buffer) => {
      output = (output + b.toString('utf8')).slice(-MAX_OUTPUT);
    };
    child.stdout.on('data', add);
    child.stderr.on('data', add);
    const kill = (sig: NodeJS.Signals) => {
      try {
        process.kill(-child.pid!, sig);
      } catch {
        // Already gone.
      }
    };
    let hard: NodeJS.Timeout | undefined;
    const timer = setTimeout(() => {
      timedOut = true;
      kill('SIGTERM');
      hard = setTimeout(() => kill('SIGKILL'), 3000);
    }, timeoutS * 1000);
    child.on('error', (err) => {
      clearTimeout(timer);
      fail(err);
    });
    // 'exit', not 'close': something left in the background can hold the pipes open.
    child.on('exit', (code) => {
      clearTimeout(timer);
      if (hard) clearTimeout(hard);
      kill('SIGKILL');
      setTimeout(() => done({ output, exitCode: timedOut ? 124 : code, timedOut }), 50);
    });
  });
}

/** The real path of something that may not exist yet (symlinks resolved, so one can't lead out of the workspace). */
function real(path: string): string {
  try {
    return realpathSync(path);
  } catch {
    const parent = dirname(path);
    return parent === path ? path : join(real(parent), basename(path));
  }
}

const inside = (path: string, dir: string) => path === dir || path.startsWith(dir + sep);

/** Resolves a path for the file tools, under the same rules as the sandboxed shell. */
export function allowedPath(policy: Policy, raw: string, mode: 'read' | 'write'): string {
  const work = real(policy.workspace);
  const wanted = raw.replace(/^~(?=\/|$)/, work);
  const path = real(isAbsolute(wanted) ? resolve(wanted) : resolve(work, wanted));
  const ok = [work, ...(mode === 'read' ? policy.readable.map(real) : [])].some((d) => inside(path, d));
  if (!ok || inside(path, real(policy.naiwaHome))) {
    throw new Error(`${raw} is outside the workspace (${work}). Use mac_run if you need it; the user approves each command.`);
  }
  return path;
}
