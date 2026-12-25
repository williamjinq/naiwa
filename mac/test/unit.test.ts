import assert from 'node:assert/strict';
import { mkdtempSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { after, test } from 'node:test';

const home = mkdtempSync(join(tmpdir(), 'naiwa-unit-'));
process.env.NAIWA_HOME = home;
after(() => rmSync(home, { recursive: true, force: true }));
const { createCode, pairLink, redeemCode } = await import('../src/pairing.ts');
const { privateHost } = await import('../src/browser.ts');

test('a pairing code works once, in any case, with or without the dash', () => {
  const code = createCode();
  assert.equal(redeemCode(`${code.slice(0, 4)}-${code.slice(4)}`.toLowerCase()).ok, true);
  const again = redeemCode(code);
  assert.equal(!again.ok && again.status, 410);
});
test('a code expires, and dies after five wrong tries', () => {
  const late = redeemCode(createCode(Date.now() - 11 * 60_000));
  assert.equal(!late.ok && late.status, 410);
  const code = createCode();
  const tries = Array.from({ length: 5 }, () => redeemCode('WRONGONE'));
  assert.deepEqual(tries.map((t) => !t.ok && t.status), [401, 401, 401, 401, 429]);
  assert.equal(redeemCode(code).ok, false);
});
test('the pairing link carries every address', () => {
  const u = new URL(pairLink('ABCD2345', 'Qiu 的 Mac', ['http://a.local:8787', 'http://100.64.0.1:8787']));
  assert.equal(u.searchParams.get('name'), 'Qiu 的 Mac');
  assert.deepEqual(u.searchParams.getAll('u'), ['http://a.local:8787', 'http://100.64.0.1:8787']);
});
test('the browser stays off this Mac and the home network', () => {
  for (const h of ['localhost', '127.0.0.1', '192.168.1.1', '10.0.0.2', '172.16.0.1', '100.100.1.1', '[::1]', '[::ffff:7f00:1]', 'nas.local', 'router', '0.0.0.0']) assert.equal(privateHost(h), true, h);
  for (const h of ['example.com', '8.8.8.8', '172.32.0.1', '100.1.1.1', '[2606:4700::1111]']) assert.equal(privateHost(h), false, h);
});
