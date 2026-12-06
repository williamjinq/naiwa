import { Sandbox as E2B, type SandboxInfo } from "e2b";

/**
 * Each user's computer: an E2B Cloud microVM from the `naiwa-desktop` template (template.ts: the AIO Sandbox image,
 * Chrome + noVNC + shell on :8080, on an Xfce desktop). One per user, paused between tasks and resumed for the next,
 * so cookies, sign-ins and open Chrome carry over. Unused for a week, it goes.
 *
 * On E2B Cloud every sandbox port has its own public host
 * (`8080-<id>.e2b.app`, HTTPS) instead of a header-routed proxy, and a Hobby plan caps one run at an hour (each resume
 * starts a new hour), so a run asks for less than that and pauses itself when it runs out.
 *
 * Reads E2B_API_KEY (the SDK), SANDBOX_API_KEY (the AIO image's own API key, baked into the template), COMPUTER_APP
 * and COMPUTER_TEMPLATE.
 */

export type Sandbox = {
  id: string;
  /** Its API, CDP and noVNC, over HTTPS. */
  base: string;
  headers: Record<string, string>;
  /** Paused, not killed: the user's next task picks up where this one left off. */
  release: () => Promise<void>;
};

const TEMPLATE = process.env.COMPUTER_TEMPLATE ?? "naiwa-desktop";
/** The AIO Sandbox's port: its API, CDP and noVNC. */
const PORT = 8080;
/** Under the Hobby plan's one-hour cap. A sandbox a dead worker left behind pauses itself after it. */
const TIMEOUT_MS = Number(process.env.COMPUTER_TIMEOUT_MS ?? 55 * 60_000);
/** Tags this deployment's sandboxes, so other apps on the same E2B account are left alone. */
const MINE = { app: process.env.COMPUTER_APP ?? "naiwa" };

const keyHeaders = (): Record<string, string> => {
  const key = process.env.SANDBOX_API_KEY;
  return key ? { "X-AIO-API-Key": key } : {};
};

export async function provision(userId: string, taskId = "manual"): Promise<Sandbox> {
  const sbx =
    (await resume(userId)) ??
    (await E2B.create(TEMPLATE, { metadata: { ...MINE, userId, taskId }, timeoutMs: TIMEOUT_MS, lifecycle: { onTimeout: "pause" } }));
  const base = `https://${sbx.getHost(PORT)}`;
  // E2B Cloud secures sandbox ports by default: every request needs the sandbox's traffic token as well.
  const headers = { ...keyHeaders(), ...(sbx.trafficAccessToken ? { "e2b-traffic-access-token": sbx.trafficAccessToken } : {}) };
  const release = async () => void (await sbx.pause().catch(() => sbx.kill().catch(() => {})));
  try {
    await ready(base, headers);
    return { id: sbx.sandboxId, base, headers, release };
  } catch (error) {
    await sbx.kill().catch(() => {});
    throw error;
  }
}

/** The user's paused sandbox, running again; null when they have none. Extra ones (a race) are dropped, newest kept. */
async function resume(userId: string) {
  const [newest, ...older] = (await all({ ...MINE, userId })).sort((a, b) => b.startedAt.getTime() - a.startedAt.getTime());
  for (const info of older) await E2B.kill(info.sandboxId).catch(() => {});
  if (!newest) return null;
  const connect = () => E2B.connect(newest.sandboxId, { timeoutMs: TIMEOUT_MS });
  const sbx = await connect().catch(connect).catch(() => null);
  if (!sbx) await E2B.kill(newest.sandboxId).catch(() => {});
  return sbx;
}

/** Paused sandboxes with this metadata. */
async function all(metadata: Record<string, string>) {
  const pages = E2B.list({ query: { metadata, state: ["paused"] } });
  const found: SandboxInfo[] = [];
  while (pages.hasNext) found.push(...(await pages.nextItems()));
  return found;
}

/** The sandbox's Chrome DevTools URL, reachable from outside (wss on its public host). */
export async function cdpUrl(base: string, headers: Record<string, string>) {
  for (const path of ["/v1/browser/info", "/v1/browser/get_info"]) {
    const res = await fetch(`${base}${path}`, { headers }).catch(() => null);
    if (!res?.ok) continue;
    const json = (await res.json()) as { data?: { cdp_url?: string }; cdp_url?: string };
    const url = json.data?.cdp_url ?? json.cdp_url;
    if (!url) continue;
    // It names the address the sandbox thinks it's on; reach it the way the API was reached.
    const cdp = new URL(url);
    const outside = new URL(base);
    cdp.protocol = outside.protocol === "https:" ? "wss:" : "ws:";
    cdp.host = outside.host;
    return cdp.href;
  }
  throw new Error(`No CDP URL from ${base}`);
}

/** Where the user watches or takes over: the image's noVNC page. */
export const screenUrl = (base: string) => `${base}/vnc/index.html?autoconnect=true&resize=scale`;

/** Chrome is up in the template's snapshot, so this is quick; a resumed sandbox can take a few seconds. */
async function ready(base: string, headers: Record<string, string>) {
  const until = Date.now() + 90_000;
  while (Date.now() < until) {
    if (await cdpUrl(base, headers).then(() => true, () => false)) return;
    await sleep(1000);
  }
  throw new Error("Sandbox didn't start");
}

/** Sandboxes nobody has resumed for a week: deleted, with whatever sites remembered. */
export async function prune(maxAgeDays = 7) {
  const cutoff = Date.now() - maxAgeDays * 86_400_000;
  for (const info of await all(MINE)) if (info.startedAt.getTime() < cutoff) await E2B.kill(info.sandboxId).catch(() => {});
}

export const sleep = (ms: number) => new Promise((resolve) => setTimeout(resolve, ms));
