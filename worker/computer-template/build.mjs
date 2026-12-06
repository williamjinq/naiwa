import { fileURLToPath } from 'node:url';
import { defaultBuildLogger, Template, waitForPort } from 'e2b';

/**
 * Builds the `naiwa-computer` E2B template every task's cloud computer starts from: `naiwa-desktop`
 * (server/src/computer/template.ts — the AIO Sandbox image with Chrome + CDP, an Xfce desktop on its screen,
 * CJK fonts, and an HTTP API for shell, files, screenshots and input on :8080), plus nb.py, the browser
 * helper the Worker used to run over the shell API (still the fallback), and live.py, the always-on browser bridge
 * on :8090 (phone mode, live view, the user's touches, the agent's browser commands). Snapshotted with Chrome up, so a computer is ready in seconds.
 *
 *   cd worker/computer-template && npm install
 *   E2B_API_KEY=… SANDBOX_API_KEY=… npm run build
 *
 * SANDBOX_API_KEY must match the Worker secret of the same name.
 */

const IPHONE_UA =
  'Mozilla/5.0 (iPhone; CPU iPhone OS 18_5 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.5 Mobile/15E148 Safari/604.1';
const BASE = process.env.COMPUTER_BASE_TEMPLATE ?? 'naiwa-desktop';
const key = process.env.SANDBOX_API_KEY;
if (!key) throw new Error('SANDBOX_API_KEY is not set');

const template = Template({ fileContextPath: fileURLToPath(new URL('.', import.meta.url)) })
  .fromTemplate(BASE)
  .setUser('root')
  .copy(['setup.sh', 'nb.py', 'live.py', 'naiwa-live.conf'], '/opt/naiwa/', { mode: 0o755 })
  .runCmd('/opt/naiwa/setup.sh')
  // E2B's own user has uid 1000 in every template; the image's `gem` user takes the next one.
  .setEnvs({
    SANDBOX_API_KEY: key,
    USER_UID: '1001',
    USER_GID: '1001',
    TZ: 'Asia/Shanghai',
    // A phone browser: live.py puts every tab in iPhone mode; this covers a new tab's very first request.
    BROWSER_USER_AGENT: IPHONE_UA,
  })
  // Ready once the bridge is up (it waits for Chrome): the snapshot has both running.
  .setStartCmd('/opt/gem/run.sh', waitForPort(8090));

const info = await Template.build(template, process.env.COMPUTER_TEMPLATE ?? 'naiwa-computer', {
  cpuCount: 2,
  memoryMB: 4096,
  onBuildLogs: defaultBuildLogger(),
});
console.log(`built ${info.name ?? info.templateId}`);
