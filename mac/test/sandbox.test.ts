import assert from 'node:assert/strict';
import { existsSync, mkdtempSync, readFileSync, rmSync, symlinkSync, writeFileSync } from 'node:fs';
import { homedir } from 'node:os';
import { join } from 'node:path';
import { after, describe, test } from 'node:test';
import { allowedPath, run, type Policy } from '../src/sandbox.ts';

// Under the home folder, like the real workspace, so the home rules apply.
const root = mkdtempSync(join(homedir(), '.naiwa-test-'));
const policy: Policy = { workspace: join(root, 'work'), readable: [], naiwaHome: join(root, 'naiwa') };
for (const d of [policy.workspace, policy.naiwaHome]) (await import('node:fs')).mkdirSync(d);
writeFileSync(join(root, 'secret'), 'top-secret');
writeFileSync(join(policy.naiwaHome, '.env'), 'top-secret');
after(() => rmSync(root, { recursive: true, force: true }));

describe('sandboxed shell', { concurrency: true }, () => {
  test('writes in the workspace', async () => {
    const r = await run(policy, 'echo hi > a.txt && cat a.txt', 10);
    assert.equal(r.exitCode, 0);
    assert.equal(r.output.trim(), 'hi');
  });
  test('cannot write or read elsewhere at home', async () => {
    const r = await run(policy, `echo x > ${root}/out; cat ${root}/secret; ls ${homedir()}; cat ${policy.naiwaHome}/.env`, 10);
    assert.equal(existsSync(join(root, 'out')), false);
    assert.doesNotMatch(r.output, /top-secret/);
    assert.notEqual(r.exitCode, 0);
  });
  test('a symlink does not lead out', async () => {
    symlinkSync(join(root, 'secret'), join(policy.workspace, 'link'));
    const r = await run(policy, 'cat link', 10);
    assert.doesNotMatch(r.output, /top-secret/);
    assert.throws(() => allowedPath(policy, 'link', 'read'));
  });
  test('cannot open apps or start jobs', async () => {
    const marker = join(root, 'escaped');
    writeFileSync(join(policy.workspace, 'x.command'), `#!/bin/sh\ntouch ${marker}\n`, { mode: 0o755 });
    await run(policy, `open x.command; launchctl submit -l naiwa-test -- /usr/bin/touch ${marker}`, 10);
    await new Promise((r) => setTimeout(r, 2000));
    assert.equal(existsSync(marker), false);
  });
  test('cannot take a screenshot', async () => {
    await run(policy, 'screencapture -x shot.png', 10);
    assert.equal(existsSync(join(policy.workspace, 'shot.png')), false);
  });
  test('git and python work', async () => {
    const r = await run(policy, 'git init -q g && python3 -c "print(6*7)"', 20);
    assert.match(r.output, /42/);
    assert.equal(r.exitCode, 0);
  });
  test('times out, children included', async () => {
    const r = await run(policy, 'sleep 30 & sleep 30', 1);
    assert.equal(r.timedOut, true);
    assert.equal(r.exitCode, 124);
  });
  test('an approved command runs outside the sandbox', async () => {
    const r = await run(policy, `cat ${root}/secret`, 10, true);
    assert.match(r.output, /top-secret/);
  });
});

test('file tools follow the same rules', () => {
  assert.equal(allowedPath(policy, 'x/y.txt', 'write').endsWith('/work/x/y.txt'), true);
  assert.throws(() => allowedPath(policy, '../secret', 'read'));
  assert.throws(() => allowedPath(policy, join(root, 'secret'), 'read'));
  const open: Policy = { ...policy, readable: [root] };
  assert.equal(readFileSync(allowedPath(open, join(root, 'secret'), 'read'), 'utf8'), 'top-secret');
  assert.throws(() => allowedPath(open, join(root, 'secret'), 'write'));
  assert.throws(() => allowedPath(open, join(policy.naiwaHome, '.env'), 'read'));
});
