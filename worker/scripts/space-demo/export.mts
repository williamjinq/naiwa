import { mkdirSync, readFileSync, writeFileSync } from 'node:fs';
import { registerHooks } from 'node:module';
import { fileURLToPath } from 'node:url';
import { demoData, PHOTOS } from './data.mts';

/**
 * Writes the app's demo spaces (ios/Naiwa/Resources/SpaceDemo) from the real runtime and example pages, so the demo
 * without a Mac is the same thing people get. Run after changing runtime.ts, parts.ts, examples.ts or data.mts:
 *   node worker/scripts/space-demo/export.mts              the pages and data (a unit test checks they are current)
 *   node worker/scripts/space-demo/export.mts --pictures   also the photos, from Wikimedia Commons, and the drawn clothes
 */
// The worker's files import each other without extensions.
registerHooks({ resolve: (name, context, next) => next(/^\.\.?\/(?!.*\.m?ts$)/.test(name) && context.parentURL?.includes('/worker/src/') ? `${name}.ts` : name, context) });
const { renderSpacePage, TINT } = await import('../../src/spaces/runtime.ts');
const { TRIP_PAGE, WARDROBE_PAGE } = await import('../../src/spaces/examples.ts');

export const OUT = fileURLToPath(new URL('../../../ios/Naiwa/Resources/SpaceDemo/', import.meta.url));

export async function demoFile(): Promise<string> {
  const page = async (lang: 'zh' | 'en') => {
    const html = await renderSpacePage({ title: '@@TITLE@@', color: 'mint', html: '@@BODY@@', data: '@@DATA@@' }, lang);
    const [light, dark] = TINT.mint;
    return html.replace(/^<!--ui:[^>]*-->/, '<!--ui:demo-->').replace(`:root{--accent:${light}}`, ':root{--accent:@@LIGHT@@}').replace(`:root{--accent:${dark}}`, ':root{--accent:@@DARK@@}').replace('"@@DATA@@"', '@@DATA@@');
  };
  return `${JSON.stringify({ page: { zh: await page('zh'), en: await page('en') }, tint: TINT, bodies: { trip: TRIP_PAGE, wardrobe: WARDROBE_PAGE }, data: { zh: demoData(0), en: demoData(1) } }, null, 1)}\n`;
}

async function pictures(): Promise<void> {
  const [{ chromium }, { fetchImage }, { GARMENTS }] = await Promise.all([import('../../../mac/node_modules/playwright-core/index.mjs'), import('../../../mac/src/images.ts'), import('./garments.mts')]);
  const browser = await chromium.launch({ channel: 'chrome', headless: true });
  const tab = await browser.newPage();
  /** Smaller, and nothing kept but the pixels. */
  const redraw = async (url: string, edge: number, type: string, quality: number) => {
    const out = (await tab.evaluate(`(async () => { const i = new Image(); i.src = ${JSON.stringify(url)}; await i.decode(); const k = Math.min(1, ${edge} / Math.max(i.naturalWidth, i.naturalHeight)), c = document.createElement('canvas'); c.width = Math.round(i.naturalWidth * k); c.height = Math.round(i.naturalHeight * k); const x = c.getContext('2d'); x.imageSmoothingQuality = 'high'; x.drawImage(i, 0, 0, c.width, c.height); return c.toDataURL('${type}', ${quality}); })()`)) as string;
    return Buffer.from(out.slice(out.indexOf(',') + 1), 'base64');
  };
  for (const [id, svg] of Object.entries(GARMENTS)) writeFileSync(`${OUT}${id}.webp`, await redraw(`data:image/svg+xml,${encodeURIComponent(svg)}`, 480, 'image/webp', 0.86));

  const q = new URLSearchParams({ action: 'query', format: 'json', formatversion: '2', titles: Object.values(PHOTOS).map((f) => `File:${f}`).join('|'), prop: 'imageinfo', iiprop: 'url|extmetadata', iiurlwidth: '1280', iiextmetadatafilter: 'LicenseShortName|LicenseUrl|Artist' });
  const res = await fetch(`https://commons.wikimedia.org/w/api.php?${q}`, { headers: { 'User-Agent': 'NaiwaAgent/1.0' } });
  const { pages } = ((await res.json()) as { query: { pages: Array<{ title: string; imageinfo: Array<{ thumburl: string; descriptionurl: string; extmetadata: Record<string, { value: string } | undefined> }> }> } }).query;
  const plain = (s = '') => s.replace(/<[^>]+>/g, ' ').replace(/&amp;/g, '&').replace(/\s+/g, ' ').trim();
  const credits: Record<string, object> = {};
  for (const [id, file] of Object.entries(PHOTOS)) {
    const info = pages.find((p) => p.title === `File:${file}`)!.imageinfo[0];
    const licence = plain(info.extmetadata.LicenseShortName?.value);
    if (!/^(CC0|CC BY(-SA)? \d|Public domain)/.test(licence)) throw new Error(`${file}: ${licence}`);
    const { bytes } = await fetchImage(info.thumburl);
    writeFileSync(`${OUT}${id}.jpg`, await redraw(`data:image/jpeg;base64,${bytes.toString('base64')}`, id === 'img_demobyodo0' ? 1200 : 640, 'image/jpeg', 0.74));
    credits[id] = { title: file.replace(/\.\w+$/, ''), author: plain(info.extmetadata.Artist?.value), licence, licenceUrl: info.extmetadata.LicenseUrl?.value, page: info.descriptionurl };
    await new Promise((r) => setTimeout(r, 500));
  }
  writeFileSync(`${OUT}SpaceDemoCredits.json`, `${JSON.stringify(credits, null, 1)}\n`);
  await browser.close();
}

if (process.argv[1] === fileURLToPath(import.meta.url)) {
  mkdirSync(OUT, { recursive: true });
  if (process.argv.includes('--pictures')) await pictures();
  writeFileSync(`${OUT}SpaceDemo.json`, await demoFile());
}
