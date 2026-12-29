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
const { isAtStake, quietTopics, topicKey, verdict } = await import('../../worker/src/notices/attention.ts');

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

const now = Date.parse('2026-12-20T04:00:00Z');
const ago = (days: number) => new Date(now - days * 86_400_000).toISOString();
/** A card raised that many days ago, dismissed unless told otherwise. */
const card = (days: number, more: object = {}) => ({ topic: '日程冲突', status: 'dismissed', createdAt: ago(days), seenAt: null, actedAt: null, atStake: false, ...more });
const level = (cards: Array<ReturnType<typeof card>>) => quietTopics(cards, now)[0]?.level ?? null;

test('heads-up: a topic ignored three times in a row goes quiet, five times is held back', () => {
  assert.equal(level([card(1), card(2)]), null);
  assert.deepEqual(quietTopics([card(1), card(2), card(3)], now), [{ topic: '日程冲突', level: 'quiet', ignored: 3 }]);
  assert.equal(level([1, 2, 3, 4, 5].map((d) => card(d))), 'held');
  assert.equal(level([card(1), card(1), card(1)]), null, 'one clear-out is one time');
  assert.equal(level([card(70), card(71), card(72)]), null, 'old cards fade');
  const open = (days: number, seen: number | null) => card(days, { status: 'open', seenAt: seen === null ? null : ago(seen) });
  assert.equal(level([open(4, 4), open(5, 4), open(6, 6)]), 'quiet', 'left alone after being shown');
  assert.equal(level([open(4, null), open(5, null), open(6, null)]), null, 'never shown');
  assert.equal(level([open(4, 1), open(5, 1), open(6, 1)]), null, 'only just shown');
});
test('heads-up: acting on a topic brings it back; an automatic close says nothing', () => {
  const three = [card(2), card(3), card(4)];
  assert.equal(level([card(1, { status: 'done', actedAt: ago(0.5) }), ...three]), null);
  assert.equal(level([...three, card(9, { status: 'open', actedAt: ago(0.5) })]), null, 'its button was used');
  assert.equal(level([card(1, { status: 'done' }), ...three]), 'quiet');
  assert.equal(level([card(1), card(2, { status: 'done' }), card(3)]), null);
  assert.equal(level([card(1), card(2), card(3), card(9, { status: 'done', actedAt: ago(8) })]), 'quiet');
  assert.equal(level(three.map((c) => ({ ...c, atStake: true }))), null);
});
test('heads-up: small differences in wording are the same topic', () => {
  for (const [a, b] of [['信用卡账单', '信用卡的账单提醒'], ['Calendar conflicts', 'calendar conflict'], ['待回 邮件', '「待回邮件」']]) assert.equal(topicKey(a), topicKey(b));
  assert.notEqual(topicKey('信用卡账单'), topicKey('水电账单'));
  assert.equal(topicKey('提醒'), '提醒');
  assert.equal(level([card(1), card(2, { topic: '日程 冲突' }), card(3, { topic: '日程冲突提醒' })]), 'quiet');
});
test('heads-up: what costs the user something is never quieted', () => {
  const at = (title: string, more: object = {}) => isAtStake({ key: 'k', title, ...more }, now);
  for (const t of ['信用卡自动扣款失败', '水费已逾期', '检测到异地登录', 'Your payment was declined', 'Security alert from your bank']) assert.ok(at(t), t);
  assert.ok(at('交房租', { dueAt: ago(-2) }) && at('护照', { risk: 'deadline' }));
  assert.ok(!at('周会撞了') && !at('Linda 问周六看房', { dueAt: ago(-10), risk: 'none' }) && !at('提醒过期了：浇花', { key: 'reminder:x', dueAt: ago(1) }));
  const [urgent, fyi, later] = [{ weight: 'urgent', atStake: false }, { weight: 'fyi', atStake: false }, { weight: 'fyi', atStake: false, dueAt: ago(-10) }];
  assert.equal(verdict('held', { weight: 'urgent', atStake: true }, false, now), 'normal');
  assert.deepEqual([urgent, fyi, later].map((c) => verdict('quiet', c, false, now)), ['quiet', 'hold', 'quiet']);
  assert.deepEqual([urgent, fyi, later].map((c) => verdict('held', c, false, now)), ['hold', 'hold', 'quiet']);
  assert.equal(verdict('held', fyi, true, now), 'quiet', 'work the user set up');
});
