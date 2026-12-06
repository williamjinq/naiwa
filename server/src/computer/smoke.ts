import { chromium } from "playwright-core";
import { cdpUrl, provision, screenUrl } from "./sandbox.js";

/**
 * End-to-end check of a user's computer on E2B Cloud: start (or resume) it, set a cookie in its Chrome, pause it,
 * resume it, and see the cookie is still there and noVNC answers.
 *
 *   npm run computer:smoke
 */

const USER = process.env.SMOKE_USER ?? "smoke-user";
const mark = `naiwa${Date.now()}`;

async function withChrome<T>(base: string, headers: Record<string, string>, fn: (page: import("playwright-core").Page) => Promise<T>) {
  const browser = await chromium.connectOverCDP(await cdpUrl(base, headers), { headers });
  try {
    const context = browser.contexts()[0] ?? (await browser.newContext());
    const page = await context.newPage();
    const out = await fn(page);
    await page.close();
    return out;
  } finally {
    await browser.close().catch(() => {});
  }
}

let t = Date.now();
const lap = (label: string) => {
  console.log(`${label} (${((Date.now() - t) / 1000).toFixed(1)}s)`);
  t = Date.now();
};

const first = await provision(USER, "smoke-1");
lap(`up: ${first.id} at ${first.base}`);
await withChrome(first.base, first.headers, async (page) => {
  await page.goto(`https://httpbin.org/cookies/set?mark=${mark}`, { timeout: 45_000 });
});
lap("cookie set");
await first.release();
lap("paused");

const second = await provision(USER, "smoke-2");
lap(`resumed: ${second.id}${second.id === first.id ? " (same sandbox)" : " (NEW sandbox!)"}`);
const cookies = await withChrome(second.base, second.headers, async (page) => {
  await page.goto("https://httpbin.org/cookies", { timeout: 45_000 });
  return page.textContent("body");
});
const kept = cookies?.includes(mark) ?? false;
lap(`cookie after resume: ${kept ? "kept" : "LOST"}`);

const vnc = await fetch(screenUrl(second.base), { headers: second.headers });
lap(`noVNC: ${vnc.status}`);
await second.release();
lap("paused again");

if (!kept || second.id !== first.id || !vnc.ok) process.exit(1);
console.log("OK");
