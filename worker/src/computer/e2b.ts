import type { WorkerEnv } from '../types';

/**
 * E2B cloud sandboxes over plain fetch (the SDK doesn't run on Workers). Each sandbox is a Firecracker
 * microVM from the `naiwa-computer` template (computer-template/): the AIO Sandbox image — Chrome with
 * CDP, a VNC desktop, and an HTTP API for shell, files, screenshots and input — all on port 8080.
 *
 * Sandboxes are created private (allowPublicTraffic: false): reaching port 8080 takes the sandbox's
 * traffic token, and the AIO API additionally wants SANDBOX_API_KEY (baked into the template).
 */

const API = 'https://api.e2b.app';
const PORT = 8080;
/** The browser bridge (computer-template/live.py): phone-mode Chrome, the live view, the user's touches. */
const LIVE_PORT = 8090;
/** Idle seconds before E2B pauses a sandbox on its own (memory kept). Every use pushes it out again. */
export const IDLE_TIMEOUT_S = 600;

export interface SandboxHandle {
  sandboxId: string;
  domain: string;
  trafficToken: string | null;
}

export class E2BError extends Error {
  constructor(
    message: string,
    readonly status: number,
  ) {
    super(message);
  }
}

async function call<T>(env: WorkerEnv, method: string, path: string, body?: unknown): Promise<T | null> {
  if (!env.E2B_API_KEY) throw new E2BError('E2B_API_KEY is not set', 500);
  const res = await fetch(`${API}${path}`, {
    method,
    headers: { 'X-API-Key': env.E2B_API_KEY, ...(body ? { 'Content-Type': 'application/json' } : {}) },
    body: body ? JSON.stringify(body) : undefined,
  });
  if (!res.ok) {
    const text = await res.text().catch(() => '');
    throw new E2BError(`E2B ${method} ${path.split('?')[0]} → ${res.status}: ${text.slice(0, 300)}`, res.status);
  }
  if (res.status === 204) return null;
  const text = await res.text();
  return text ? (JSON.parse(text) as T) : null;
}

interface CreatedSandbox {
  sandboxID: string;
  domain?: string | null;
  trafficAccessToken?: string | null;
}

export async function createSandbox(env: WorkerEnv, metadata: Record<string, string>): Promise<SandboxHandle> {
  const created = await call<CreatedSandbox>(env, 'POST', '/v2/sandboxes', {
    templateID: env.COMPUTER_TEMPLATE || 'naiwa-computer',
    timeout: IDLE_TIMEOUT_S,
    autoPause: true,
    // A paused one nobody released (a lost worker) is gone after a day anyway.
    pausedRetentionSeconds: 86_400,
    metadata: { app: 'naiwa', ...metadata },
    network: { allowPublicTraffic: false },
  });
  if (!created?.sandboxID) throw new E2BError('E2B returned no sandbox id', 502);
  return { sandboxId: created.sandboxID, domain: created.domain || 'e2b.app', trafficToken: created.trafficAccessToken ?? null };
}

/** Resumes a paused sandbox (or just extends a running one's idle timeout). */
export async function connectSandbox(env: WorkerEnv, sandboxId: string): Promise<void> {
  await call(env, 'POST', `/v2/sandboxes/${encodeURIComponent(sandboxId)}/connect`, { timeout: IDLE_TIMEOUT_S });
}

export async function killSandbox(env: WorkerEnv, sandboxId: string): Promise<void> {
  try {
    await call(env, 'DELETE', `/sandboxes/${encodeURIComponent(sandboxId)}`);
  } catch (err) {
    if (!(err instanceof E2BError && err.status === 404)) throw err;
  }
}

/** Naiwa's sandboxes on E2B, running or paused (for the sweep that kills orphans). */
export async function listSandboxes(env: WorkerEnv): Promise<Array<{ sandboxID: string; metadata?: Record<string, string>; startedAt?: string; state?: string }>> {
  const list = await call<Array<{ sandboxID: string; metadata?: Record<string, string>; startedAt?: string; state?: string }>>(
    env,
    'GET',
    `/v2/sandboxes?metadata=${encodeURIComponent('app=naiwa')}&state=running,paused&limit=100`,
  );
  return list ?? [];
}

// AIO Sandbox API (port 8080 inside the sandbox) ----------------------------------------------------

export class Computer {
  constructor(
    private readonly env: WorkerEnv,
    readonly handle: SandboxHandle,
  ) {}

  private get base() {
    return `https://${PORT}-${this.handle.sandboxId}.${this.handle.domain}`;
  }

  private get liveBase() {
    return `https://${LIVE_PORT}-${this.handle.sandboxId}.${this.handle.domain}`;
  }

  private headers(extra: Record<string, string> = {}): Record<string, string> {
    return {
      ...(this.handle.trafficToken ? { 'e2b-traffic-access-token': this.handle.trafficToken } : {}),
      ...(this.env.SANDBOX_API_KEY ? { 'X-AIO-API-Key': this.env.SANDBOX_API_KEY } : {}),
      ...extra,
    };
  }

  /** A raw request to the AIO API (screenshots are streamed straight through to the app). */
  fetch(path: string, init: RequestInit = {}): Promise<Response> {
    return fetch(`${this.base}${path}`, { ...init, headers: this.headers((init.headers as Record<string, string>) ?? {}) });
  }

  /** A request to the browser bridge (same auth as the AIO API). */
  live(path: string, init: RequestInit = {}): Promise<Response> {
    return fetch(`${this.liveBase}${path}`, { ...init, headers: this.headers((init.headers as Record<string, string>) ?? {}) });
  }

  private async post<T>(path: string, body: unknown): Promise<T> {
    const res = await this.fetch(path, { method: 'POST', body: JSON.stringify(body), headers: { 'Content-Type': 'application/json' } });
    const text = await res.text();
    if (!res.ok) throw new Error(`computer ${path} → ${res.status}: ${text.slice(0, 300)}`);
    const json = JSON.parse(text) as { success?: boolean; message?: string; data?: T };
    if (json.success === false) throw new Error(json.message || `computer ${path} failed`);
    return (json.data ?? (json as unknown)) as T;
  }

  /** Runs a shell command (bounded by `timeout`, so a hung one can't hold the tool step). */
  async exec(command: string, timeoutS = 60): Promise<{ output: string; exitCode: number | null }> {
    const wrapped = `timeout -k 5 ${Math.max(1, Math.round(timeoutS))} bash -lc ${shellQuote(command)}`;
    const data = await this.post<{ output?: string; exit_code?: number | null }>('/v1/shell/exec', { command: wrapped });
    return { output: stripAnsi(data.output ?? ''), exitCode: data.exit_code ?? null };
  }

  async readFile(path: string): Promise<string> {
    const data = await this.post<{ content?: string }>('/v1/file/read', { file: path });
    return data.content ?? '';
  }

  async writeFile(path: string, content: string, encoding: 'utf-8' | 'base64' = 'utf-8'): Promise<void> {
    await this.post('/v1/file/write', { file: path, content, encoding });
  }

  /** A browser command (open, snapshot, act, state_export, state_import); returns its JSON result. Goes to the
   *  always-on bridge; a computer from an older template without one runs nb.py over the shell instead. */
  async browser(command: string, args: Record<string, unknown> = {}): Promise<Record<string, unknown>> {
    const res = await this.live(`/nb/${command}`, {
      method: 'POST',
      body: JSON.stringify(args),
      headers: { 'Content-Type': 'application/json' },
      signal: AbortSignal.timeout(110_000),
    }).catch(() => null);
    if (res?.ok) return (await res.json()) as Record<string, unknown>;
    await res?.body?.cancel();
    return this.browserOverShell(command, args);
  }

  private async browserOverShell(command: string, args: Record<string, unknown>): Promise<Record<string, unknown>> {
    const json = JSON.stringify(args);
    let arg: string;
    if (json.length > 6000) {
      // Too long for a command line (logins can be large): hand it over as a file.
      arg = `@/tmp/nb-${crypto.randomUUID().slice(0, 8)}.json`;
      await this.writeFile(arg.slice(1), json);
    } else {
      arg = bytesToBase64(new TextEncoder().encode(json));
    }
    const { output } = await this.exec(`python3 /opt/naiwa/nb.py ${command} ${arg}`, 90);
    const m = output.match(/<<NB>>([\s\S]*?)<<NB>>/);
    if (!m) throw new Error(`browser helper gave no result: ${output.slice(-400)}`);
    return JSON.parse(m[1]) as Record<string, unknown>;
  }

  /** Coordinate input on the screen (the takeover view): AIO's browser actions. */
  async input(action: Record<string, unknown>): Promise<void> {
    await this.post('/v1/browser/actions', action);
  }
}

export function bytesToBase64(bytes: Uint8Array): string {
  let bin = '';
  for (let i = 0; i < bytes.length; i += 0x8000) bin += String.fromCharCode(...bytes.subarray(i, i + 0x8000));
  return btoa(bin);
}

function shellQuote(s: string): string {
  return `'${s.replace(/'/g, `'\\''`)}'`;
}

function stripAnsi(s: string): string {
  // eslint-disable-next-line no-control-regex
  return s.replace(/\x1b\[[0-9;?]*[ -/]*[@-~]/g, '').replace(/\r/g, '');
}
