import { fileURLToPath } from "node:url";
import { defaultBuildLogger, Template, waitForPort } from "e2b";

/**
 * Builds the `naiwa-desktop` E2B template that every Naiwa computer starts from (sandbox.ts): the AIO Sandbox image
 * (Chrome, noVNC, shell API on :8080) with an Xfce desktop on its screen (desktop/), booted once and snapshotted with
 * Chrome already up. Built on E2B Cloud.
 * Run again after changing the image or desktop/:
 *
 *   npm run computer:template      (reads E2B_API_KEY and SANDBOX_API_KEY from server/.env)
 */

const IMAGE = process.env.COMPUTER_IMAGE ?? "ghcr.io/agent-infra/sandbox:1.11.0";
const key = process.env.SANDBOX_API_KEY;
if (!key) throw new Error("SANDBOX_API_KEY is not set");

const template = Template({ fileContextPath: fileURLToPath(new URL("./desktop", import.meta.url)) })
  .fromImage(IMAGE)
  .setUser("root")
  .copy(["setup.sh", "session.sh", "settings.sh", "focus.sh"], "/opt/naiwa/", { mode: 0o755 })
  .runCmd("/opt/naiwa/setup.sh")
  // E2B's own user has uid 1000 in every template; the image's `gem` user takes the next one.
  .setEnvs({ SANDBOX_API_KEY: key, USER_UID: "1001", USER_GID: "1001" })
  .setStartCmd("/opt/gem/run.sh", waitForPort(8080));

const name = process.env.COMPUTER_TEMPLATE ?? "naiwa-desktop";
const info = await Template.build(template, name, { cpuCount: 2, memoryMB: 4096, onBuildLogs: defaultBuildLogger() });
console.log(`built ${info.name ?? info.templateId}`);
