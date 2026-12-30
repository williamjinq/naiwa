import { spawn } from 'node:child_process';
import { lookup } from 'node:dns/promises';
import { mkdtempSync, readFileSync, realpathSync, rmSync, statSync, writeFileSync } from 'node:fs';
import { request } from 'node:https';
import { BlockList, isIP, isIPv4 } from 'node:net';
import { homedir, tmpdir } from 'node:os';
import { join } from 'node:path';

/**
 * Pictures from the web, fetched for the backend. The address may have been picked by a page a stranger wrote, and
 * this Mac sits on a home network, so: https on the usual port only, never a private address (checked on what the
 * name resolves to, at every redirect, and the connection goes to the address that was checked), and limits on
 * size and time. The file is then redrawn small by macOS itself, inside a sandbox: that is what gets kept, so
 * nothing hidden in the original (where a photo was taken, a script) survives.
 */
export const MAX_IMAGE_BYTES = 15 * 1024 * 1024;
const FETCH_MS = 20_000;
const MAX_HOPS = 4;
const MAX_PIXELS = 120_000_000;

const PRIVATE = new BlockList();
for (const [net, bits] of [['0.0.0.0', 8], ['10.0.0.0', 8], ['100.64.0.0', 10], ['127.0.0.0', 8], ['169.254.0.0', 16], ['172.16.0.0', 12], ['192.0.0.0', 24], ['192.168.0.0', 16], ['224.0.0.0', 4], ['240.0.0.0', 4]] as const) PRIVATE.addSubnet(net, bits, 'ipv4');
// Ordinary public IPv6 is 2000::/3; what is outside it is local, reserved, or an IPv4 address in disguise.
const PUBLIC6 = new BlockList();
PUBLIC6.addSubnet('2000::', 3, 'ipv6');
for (const [net, bits] of [['2001::', 23], ['2002::', 16], ['2001:db8::', 32]] as const) PRIVATE.addSubnet(net, bits, 'ipv6');

/**
 * 198.18.0.0/15 is let through on purpose: proxy apps on a Mac answer every name with an address in it and look the
 * real one up themselves. A server at home still can't be reached that way, since it has no certificate for the name.
 */
export function privateAddress(ip: string): boolean {
  if (isIPv4(ip)) return PRIVATE.check(ip, 'ipv4');
  return !isIP(ip) || !PUBLIC6.check(ip, 'ipv6') || PRIVATE.check(ip, 'ipv6');
}

export interface Net {
  resolve(host: string): Promise<string[]>;
  /** Tests only: where to really connect, and whom to trust. */
  dial?: { host: string; port: number; ca: string };
}
const REAL: Net = { resolve: async (host) => (await lookup(host, { all: true })).map((a) => a.address) };

export async function fetchImage(raw: string, net: Net = REAL): Promise<{ bytes: Buffer; url: string }> {
  const signal = AbortSignal.timeout(FETCH_MS);
  let url = new URL(raw);
  for (let hop = 0; hop <= MAX_HOPS; hop++) {
    const host = url.hostname.replace(/\.$/, '');
    if (url.protocol !== 'https:' || (url.port && url.port !== '443') || url.username || url.password) throw new Error('Only ordinary https addresses can be fetched.');
    if (isIP(host.replace(/^\[|\]$/g, '')) || !host.includes('.')) throw new Error('Only public web addresses can be fetched.');
    const addresses = await net.resolve(host);
    if (!addresses.length || addresses.some(privateAddress)) throw new Error('That address is on a private network.');
    const got = await get(url, addresses[0], signal, net.dial);
    if (!got.location) return { bytes: got.bytes, url: url.href };
    url = new URL(got.location, url);
  }
  throw new Error('Too many redirects.');
}

function get(url: URL, address: string, signal: AbortSignal, dial?: Net['dial']): Promise<{ bytes: Buffer; location?: string }> {
  return new Promise((ok, fail) => {
    const req = request(
      {
        host: dial?.host ?? address, port: dial?.port ?? 443, servername: url.hostname, ca: dial?.ca, agent: false, signal,
        path: url.pathname + url.search, headers: { Host: url.host, 'User-Agent': 'NaiwaAgent/1.0', Accept: 'image/jpeg,image/png,image/webp,image/*;q=0.8' },
      },
      (res) => {
        const status = res.statusCode ?? 0;
        if (status >= 300 && status < 400 && res.headers.location) {
          res.destroy();
          return ok({ bytes: Buffer.alloc(0), location: res.headers.location });
        }
        if (status !== 200) return void (res.destroy(), fail(new Error(`The picture's site answered ${status}.`)));
        const chunks: Buffer[] = [];
        let size = 0;
        res.on('data', (c: Buffer) => {
          size += c.length;
          if (size > MAX_IMAGE_BYTES) return void (res.destroy(), fail(new Error('That picture is too big.')));
          chunks.push(c);
        });
        res.on('end', () => ok({ bytes: Buffer.concat(chunks) }));
        res.on('error', fail);
      },
    );
    req.on('error', (err) => fail(signal.aborted ? new Error('The picture took too long.') : err));
    req.end();
  });
}

/** What the file really is, by its first bytes. Pictures made of pixels only: an SVG is a program. */
export function rasterType(b: Uint8Array): string | null {
  const text = (from: number, to: number) => String.fromCharCode(...b.subarray(from, to));
  if (b[0] === 0xff && b[1] === 0xd8 && b[2] === 0xff) return 'image/jpeg';
  if (text(1, 4) === 'PNG' && b[0] === 0x89) return 'image/png';
  if (/^GIF8[79]a$/.test(text(0, 6))) return 'image/gif';
  if (text(0, 4) === 'RIFF' && text(8, 12) === 'WEBP') return 'image/webp';
  if (text(4, 8) === 'ftyp' && /^(heic|heix|hevc|mif1|msf1|avif)$/.test(text(8, 12))) return 'image/heic';
  return null;
}

// ImageIO through macOS's own script runner, so there's no image library to install.
const REDRAW = `function run([input, output, edge, alphaEdge, maxPixels]) {
  ObjC.import('ImageIO'); ObjC.import('CoreGraphics'); ObjC.import('Foundation');
  const bad = JSON.stringify({ error: 'That file is not a picture that can be read.' });
  const src = $.CGImageSourceCreateWithURL($.NSURL.fileURLWithPath(input), $());
  if (!src || $.CGImageSourceGetCount(src) < 1) return bad;
  const p = ObjC.deepUnwrap(ObjC.castRefToObject($.CGImageSourceCopyPropertiesAtIndex(src, 0, $()))) || {};
  const w = p.PixelWidth, h = p.PixelHeight;
  if (!(w > 0 && h > 0)) return bad;
  if (w * h > Number(maxPixels)) return JSON.stringify({ error: 'That picture is too big.' });
  const alpha = !!p.HasAlpha;
  const image = $.CGImageSourceCreateThumbnailAtIndex(src, 0, $({
    kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
    kCGImageSourceThumbnailMaxPixelSize: Math.min(Math.max(w, h), Number(alpha ? alphaEdge : edge)) }));
  if (!image) return bad;
  const dest = $.CGImageDestinationCreateWithURL($.NSURL.fileURLWithPath(output), $(alpha ? 'public.png' : 'public.jpeg'), 1, $());
  $.CGImageDestinationAddImage(dest, image, $({ kCGImageDestinationLossyCompressionQuality: 0.65 }));
  if (!$.CGImageDestinationFinalize(dest)) return bad;
  return JSON.stringify({ width: Number($.CGImageGetWidth(image)), height: Number($.CGImageGetHeight(image)), mime: alpha ? 'image/png' : 'image/jpeg' });
}`;

export interface CleanImage {
  bytes: Buffer;
  width: number;
  height: number;
  mime: string;
}

/** Redraws a picture at most `edge` pixels long (cut-outs, which stay see-through PNGs, a bit smaller). */
export async function cleanImage(bytes: Uint8Array, edge = 1600): Promise<CleanImage> {
  if (bytes.length > MAX_IMAGE_BYTES) throw new Error('That picture is too big.');
  if (!rasterType(bytes)) throw new Error('That file is not a JPEG, PNG, WebP, GIF or HEIC picture.');
  const max = Math.min(2400, Math.max(64, Math.round(edge) || 1600));
  const dir = realpathSync(mkdtempSync(join(tmpdir(), 'naiwa-image-')));
  try {
    const [input, output] = [join(dir, 'in'), join(dir, 'out')];
    writeFileSync(input, bytes, { mode: 0o600 });
    const profile = '(version 1)(allow default)(deny network*)(deny file-write*)(allow file-write* (subpath (param "DIR")))(deny file-read-data (subpath (param "HOME")))';
    const args = ['-D', `DIR=${dir}`, '-D', `HOME=${homedir()}`, '-p', profile, '/usr/bin/osascript', '-l', 'JavaScript', '-e', REDRAW, input, output, String(max), String(Math.min(max, 900)), String(MAX_PIXELS)];
    const said = JSON.parse(await output1('/usr/bin/sandbox-exec', args)) as { error?: string; width: number; height: number; mime: string };
    if (said.error) throw new Error(said.error);
    if (statSync(output).size > MAX_IMAGE_BYTES) throw new Error('That picture is too big.');
    return { bytes: readFileSync(output), width: said.width, height: said.height, mime: said.mime };
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
}

function output1(command: string, args: string[]): Promise<string> {
  return new Promise((ok, fail) => {
    const child = spawn(command, args, { stdio: ['ignore', 'pipe', 'ignore'], timeout: 20_000, killSignal: 'SIGKILL', env: { PATH: '/usr/bin:/bin' } });
    let out = '';
    child.stdout.on('data', (b: Buffer) => (out += b));
    child.on('error', fail);
    child.on('close', (code) => (code === 0 && out.trim() ? ok(out.trim()) : fail(new Error('That picture could not be read.'))));
  });
}
