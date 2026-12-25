import type { WorkerEnv } from '../types';

/**
 * The Mac this backend runs on, through the bridge next to it (../../mac): a sandboxed shell, files, and a Chrome
 * of its own where each task has its window. The bridge listens on loopback only and wants the host key.
 */

export interface ExecResult {
  output: string;
  exitCode: number | null;
}

export class Computer {
  constructor(
    private readonly env: WorkerEnv,
    /** Whose window and tabs: the task's id. */
    readonly taskId: string,
  ) {}

  fetch(path: string, init: RequestInit = {}): Promise<Response> {
    if (!this.env.MAC_BRIDGE_URL) throw new Error('Naiwa is not running on a Mac.');
    return fetch(`${this.env.MAC_BRIDGE_URL}${path}`, {
      ...init,
      headers: { ...((init.headers as Record<string, string>) ?? {}), 'X-Naiwa-Key': this.env.NAIWA_HOST_KEY ?? '', 'X-Naiwa-Task': this.taskId },
    });
  }

  async call<T = Record<string, unknown>>(method: string, path: string, body?: unknown, timeoutMs = 110_000): Promise<T> {
    const res = await this.fetch(path, {
      method,
      ...(body === undefined ? {} : { body: JSON.stringify(body), headers: { 'Content-Type': 'application/json' } }),
      signal: AbortSignal.timeout(timeoutMs),
    });
    const json = (await res.json().catch(() => ({}))) as T & { error?: string };
    if (!res.ok) throw new Error(json.error || `The Mac answered ${res.status} to ${path}`);
    return json;
  }

  /** Runs a shell command in the workspace. `full` leaves the sandbox: only for commands the user approved. */
  async exec(command: string, timeoutS = 60, full = false): Promise<ExecResult> {
    const r = await this.call<ExecResult>('POST', '/exec', { command, timeout: timeoutS, full }, (timeoutS + 15) * 1000);
    return { output: stripAnsi(r.output ?? ''), exitCode: r.exitCode ?? null };
  }

  async readFile(path: string): Promise<string> {
    return (await this.call<{ content: string }>('POST', '/file/read', { path })).content;
  }

  async writeFile(path: string, content: string): Promise<void> {
    await this.call('POST', '/file/write', { path, content });
  }

  /** open, snapshot or act; failures come back as { ok: false, error }. */
  browser(command: 'open' | 'snapshot' | 'act', args: Record<string, unknown> = {}): Promise<Record<string, unknown>> {
    return this.call('POST', `/browser/${command}`, args);
  }
}

function stripAnsi(s: string): string {
  // eslint-disable-next-line no-control-regex
  return s.replace(/\x1b\[[0-9;?]*[ -/]*[@-~]/g, '').replace(/\r/g, '');
}
