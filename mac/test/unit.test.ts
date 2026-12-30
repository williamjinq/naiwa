import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import { mkdtempSync, readdirSync, readFileSync, rmSync } from 'node:fs';
import { createServer } from 'node:https';
import type { AddressInfo } from 'node:net';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { after, test } from 'node:test';
import { crc32, deflateSync } from 'node:zlib';

const home = mkdtempSync(join(tmpdir(), 'naiwa-unit-'));
process.env.NAIWA_HOME = home;
after(() => rmSync(home, { recursive: true, force: true }));
const { createCode, pairLink, redeemCode } = await import('../src/pairing.ts');
const { privateHost } = await import('../src/browser.ts');
const { cleanImage, fetchImage, privateAddress, rasterType } = await import('../src/images.ts');
const { photoName } = await import('../../worker/src/wikimedia.ts');
const { stripImage } = await import('../../worker/src/imageBytes.ts');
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

/** A plain PNG of that size; see-through when asked, with a text chunk where metadata would be. */
function png(width: number, height: number, alpha = false): Buffer {
  const chunk = (type: string, data: Buffer) => {
    const body = Buffer.concat([Buffer.from(type), data]);
    const [len, crc] = [Buffer.alloc(4), Buffer.alloc(4)];
    len.writeUInt32BE(data.length);
    crc.writeUInt32BE(crc32(body));
    return Buffer.concat([len, body, crc]);
  };
  const head = Buffer.alloc(13);
  head.writeUInt32BE(width, 0);
  head.writeUInt32BE(height, 4);
  head.set([8, alpha ? 6 : 2], 8);
  const rows = Buffer.alloc((width * (alpha ? 4 : 3) + 1) * height, 0x55);
  for (let y = 0; y < height; y++) rows[y * (width * (alpha ? 4 : 3) + 1)] = 0;
  return Buffer.concat([Buffer.from('89504e470d0a1a0a', 'hex'), chunk('IHDR', head), chunk('tEXt', Buffer.from('GPS\0SECRET-PLACE')), chunk('IDAT', deflateSync(rows)), chunk('IEND', Buffer.alloc(0))]);
}

test('pictures: only public addresses count as public', () => {
  for (const ip of ['127.0.0.1', '10.1.2.3', '192.168.1.1', '172.20.0.1', '169.254.169.254', '100.64.0.1', '0.0.0.0', '224.0.0.1', '255.255.255.255', '::1', '::', 'fe80::1', 'fd00::1', '::ffff:192.168.1.1', '::ffff:8.8.8.8', '64:ff9b::a00:1', '2002:c0a8:101::1', 'nonsense']) assert.equal(privateAddress(ip), true, ip);
  for (const ip of ['93.184.216.34', '172.32.0.1', '2606:4700::1111']) assert.equal(privateAddress(ip), false, ip);
});

test('pictures: a fetch never reaches a private address, not by name, by redirect or by port', { timeout: 60_000 }, async (t) => {
  const [keyFile, certFile] = [join(home, 'k.pem'), join(home, 'c.pem')];
  const names = ['pics.example.com', 'evil.example.com', 'router.example.com'].map((n) => `DNS:${n}`).join();
  execFileSync('/usr/bin/openssl', ['req', '-x509', '-newkey', 'rsa:2048', '-nodes', '-keyout', keyFile, '-out', certFile, '-days', '2', '-subj', '/CN=pics.example.com', '-addext', `subjectAltName=${names}`], { stdio: 'ignore' });
  const ca = readFileSync(certFile, 'utf8');
  const hits: string[] = [];
  const server = createServer({ key: readFileSync(keyFile), cert: ca }, (req, res) => {
    hits.push(`${req.headers.host}${req.url}`);
    const to: Record<string, string> = { '/home': 'https://router.example.com/admin', '/ip': 'https://127.0.0.1/x', '/http': 'http://pics.example.com/ok', '/port': 'https://pics.example.com:8443/', '/loop': '/loop', '/moved': 'https://pics.example.com/ok' };
    if (to[req.url!]) return void res.writeHead(302, { Location: to[req.url!] }).end();
    if (req.url === '/huge') {
      res.writeHead(200);
      const more = () => { while (!res.destroyed && res.write(Buffer.alloc(1 << 20))); };
      res.on('drain', more).on('error', () => {});
      return more();
    }
    res.writeHead(req.url === '/none' ? 404 : 200, { 'Content-Type': 'image/png' }).end(png(20, 10));
  });
  await new Promise<void>((r) => server.listen(0, '127.0.0.1', r));
  t.after(() => { server.closeAllConnections(); server.close(); });
  const net = {
    resolve: async (host: string) => ({ 'pics.example.com': ['93.184.216.34'], 'evil.example.com': ['93.184.216.34', '10.0.0.5'], 'router.example.com': ['192.168.1.1'] })[host] ?? [],
    dial: { host: '127.0.0.1', port: (server.address() as AddressInfo).port, ca },
  };
  assert.equal(rasterType((await fetchImage('https://pics.example.com/moved', net)).bytes), 'image/png');
  hits.splice(0);
  for (const [url, why] of [
    ['http://pics.example.com/ok', /https/], ['https://pics.example.com:8443/ok', /https/], ['https://u:p@pics.example.com/ok', /https/], ['file:///etc/passwd', /https/],
    ['https://127.0.0.1/ok', /public/], ['https://[::1]/ok', /public/], ['https://2130706433/ok', /public/], ['https://localhost/ok', /public/],
    ['https://router.example.com/ok', /private/], ['https://evil.example.com/ok', /private/], ['https://unknown.example.com/ok', /private/],
  ] as const) await assert.rejects(fetchImage(url, net), why, url);
  assert.equal(hits.length, 0, 'refused before connecting');
  for (const [path, why] of [['/home', /private/], ['/ip', /public/], ['/http', /https/], ['/port', /https/], ['/loop', /redirects/], ['/none', /404/], ['/huge', /too big/]] as const) await assert.rejects(fetchImage(`https://pics.example.com${path}`, net), why, path);
  assert.ok(!hits.some((h) => h.startsWith('router')), hits.join());
  // Whoever answers must hold the name's certificate.
  await assert.rejects(fetchImage('https://pics.example.com/ok', { ...net, dial: { ...net.dial, ca: '' } }), /certificate|self-signed/i);
});

test('pictures: redrawn small, metadata gone, and only real pictures', { timeout: 60_000 }, async () => {
  const photo = await cleanImage(png(900, 300), 300);
  assert.deepEqual([photo.mime, photo.width, photo.height], ['image/jpeg', 300, 100]);
  const cut = await cleanImage(png(1200, 1200, true));
  assert.deepEqual([cut.mime, cut.width], ['image/png', 900]);
  // The same photo as a phone would send it: turned on its side, with where it was taken.
  const tiff = Buffer.from('49492a0008000000' + '0100' + '1201' + '0300' + '01000000' + '06000000' + '00000000', 'hex');
  const app1 = Buffer.concat([Buffer.from('Exif\0\0'), tiff, Buffer.from('SECRET-PLACE')]);
  const phone = Buffer.concat([photo.bytes.subarray(0, 2), Buffer.from([0xff, 0xe1, 0, app1.length + 2]), app1, photo.bytes.subarray(2), Buffer.from('SECRET-PLACE')]);
  const upright = await cleanImage(phone);
  assert.deepEqual([upright.width, upright.height], [100, 300]);
  const here = stripImage(phone)!;
  assert.deepEqual([here.mime, here.width, here.height], ['image/jpeg', 300, 100]);
  const plain = stripImage(png(40, 30))!;
  assert.deepEqual([plain.mime, plain.width, plain.height], ['image/png', 40, 30]);
  for (const out of [photo, cut, upright, here, plain]) assert.ok(!Buffer.from(out.bytes).includes('SECRET-PLACE'));
  assert.equal(rasterType(plain.bytes), 'image/png');
  for (const bad of ['<svg xmlns="http://www.w3.org/2000/svg"/>', '<html></html>', '', '\x89PNG broken']) {
    await assert.rejects(cleanImage(Buffer.from(bad, 'latin1')));
    assert.equal(stripImage(Buffer.from(bad, 'latin1')), null);
  }
  await assert.rejects(cleanImage(photo.bytes.subarray(0, 40)), /read/);
});

test('pictures: a locator map or a logo is not a photo of a place', () => {
  for (const f of ['Kyoto_map.jpg', 'Locator map of Sakyo.png', 'Museum_logo.svg', '法然院 地図.jpg', 'Kiyomizu (OpenStreetMap).jpg', 'Flag of Japan.jpg']) assert.equal(photoName(f), undefined, f);
  for (const f of ['Kiyomizu-dera.jpg', 'Maple_leaves.JPG', 'Kyoto Station.jpeg']) assert.ok(photoName(f), f);
});

test('spaces: the demo in the app is what the runtime renders today', async () => {
  // By address: the worker's own files are checked by its own tsconfig.
  const { demoFile, OUT } = (await import(new URL('../../worker/scripts/space-demo/export.mts', import.meta.url).href)) as { demoFile(): Promise<string>; OUT: string };
  assert.ok((await demoFile()) === readFileSync(join(OUT, 'SpaceDemo.json'), 'utf8'), 'run node worker/scripts/space-demo/export.mts');
  const demo = JSON.parse(await demoFile()) as { page: { en: string } };
  assert.doesNotMatch(demo.page.en, /[\u3000-\u303f\u3400-\u9fff]/);
  const credits = JSON.parse(readFileSync(join(OUT, 'SpaceDemoCredits.json'), 'utf8')) as Record<string, { author: string; licence: string; page: string }>;
  for (const file of readdirSync(OUT).filter((f) => f.endsWith('.jpg'))) {
    const c = credits[file.slice(0, -4)];
    assert.ok(c?.author && /^(CC0|CC BY(-SA)? \d)/.test(c.licence) && c.page.startsWith('https://commons.wikimedia.org/'), file);
  }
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
