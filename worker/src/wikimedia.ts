/**
 * Real photos of places and things, free to use with credit: the lead photo of the Wikipedia article, or a match on
 * Wikimedia Commons. The article also says where a place is. Nothing here is guessed: no article, no photo.
 */
export interface Wanted {
  /** As its Wikipedia article is called, in that language. */
  name: string;
  lang: string;
}

export interface Found {
  name: string;
  /** The article or file it came from, for whoever asked to judge. */
  shows?: string;
  about?: string;
  /** The article of exactly that name, rather than the best search hit. */
  exact: boolean;
  lat?: number;
  lng?: number;
  file?: { url: string; title: string; author: string; licence: string; licenceUrl?: string; page: string };
}

type Json = Record<string, any>;
const OPEN = /^(cc0|cc by(-sa)?[ -]\d|cc by(-sa)?$|public domain|pd\b|no restrictions)/i;

async function api(host: string, params: Record<string, string>): Promise<Json> {
  for (let attempt = 0; ; attempt++) {
    const res = await fetch(`https://${host}/w/api.php?${new URLSearchParams({ format: 'json', formatversion: '2', ...params })}`, { headers: { 'User-Agent': 'NaiwaAgent/1.0' }, signal: AbortSignal.timeout(12_000) });
    const text = await res.text();
    try {
      if (res.ok) return JSON.parse(text) as Json;
    } catch {}
    // Too many at once: they ask scripts to slow down.
    if (attempt >= 2) throw new Error(`${host} answered ${res.status}`);
    await new Promise((r) => setTimeout(r, 1200 * (attempt + 1)));
  }
}

const plain = (html: unknown) => String(html ?? '').replace(/<[^>]+>/g, ' ').replace(/&amp;/g, '&').replace(/&quot;/g, '"').replace(/&#0?39;/g, "'").replace(/&lt;/g, '<').replace(/&gt;/g, '>').replace(/&nbsp;/g, ' ').replace(/\s+/g, ' ').trim();
/** A photo, going by its name: articles without one often lead with a locator map, a logo or a crest. */
export const photoName = (v: unknown) => (typeof v === 'string' && /\.(jpe?g|webp)$/i.test(v) && !/(^|[^a-z])(maps?|locat(or|ion)|logo|flag|crest|emblem|diagram|floor ?plan|osm|openstreetmap)([^a-z]|$)|地図|地图|地圖|位置図|案内図/i.test(v.replace(/_/g, ' ')) ? v.replace(/_/g, ' ') : undefined);
const PAGE = { prop: 'pageimages|coordinates|pageprops|description', piprop: 'name', pilicense: 'free', pilimit: '50', colimit: '50', ppprop: 'wikibase_item|disambiguation', redirects: '1' };

export async function lookUp(wanted: Wanted[]): Promise<Found[]> {
  const found = wanted.map((w): Found & { image?: string; item?: string; lang: string } => ({ name: w.name, exact: false, lang: /^[a-z]{2,3}$/.test(w.lang) ? w.lang : 'en' }));
  const take = (f: (typeof found)[number], page: Json | undefined, exact: boolean) => {
    if (!page || page.missing || page.invalid || page.pageprops?.disambiguation !== undefined) return;
    f.shows = page.title;
    f.about = page.description;
    f.exact = exact;
    f.image = photoName(page.pageimage);
    f.item = page.pageprops?.wikibase_item;
    const c = page.coordinates?.[0];
    if (c) [f.lat, f.lng] = [c.lat, c.lon];
  };

  // Articles by name, all of one language at once.
  for (const lang of new Set(found.map((f) => f.lang))) {
    const mine = found.filter((f) => f.lang === lang);
    const q = (await api(`${lang}.wikipedia.org`, { action: 'query', titles: [...new Set(mine.map((f) => f.name.replaceAll('|', ' ')))].join('|'), converttitles: '1', ...PAGE }).catch(() => null))?.query;
    if (!q) continue;
    const next = new Map<string, string>([...(q.normalized ?? []), ...(q.converted ?? []), ...(q.redirects ?? [])].map((x: Json) => [x.from, x.to]));
    for (const f of mine) {
      let title = f.name;
      for (let i = 0; i < 5 && next.has(title); i++) title = next.get(title)!;
      take(f, (q.pages as Json[] | undefined)?.find((p) => p.title === title), true);
    }
  }
  // No article of that name: the best search hit, then Commons itself.
  for (const f of found.filter((x) => !x.shows)) {
    const q = (await api(`${f.lang}.wikipedia.org`, { action: 'query', generator: 'search', gsrsearch: f.name, gsrlimit: '1', ...PAGE }).catch(() => null))?.query;
    take(f, q?.pages?.[0], false);
  }
  for (const f of found.filter((x) => !x.image)) {
    const q = (await api('commons.wikimedia.org', { action: 'query', list: 'search', srsearch: `filetype:bitmap ${f.name}`, srnamespace: '6', srlimit: '5' }).catch(() => null))?.query;
    const title = ((q?.search ?? []) as Json[]).map((x) => String(x.title).replace(/^File:/, '')).find(photoName);
    f.image = photoName(title);
    if (title && f.image) [f.shows, f.exact] = [title, false];
  }

  // Who made each photo and under what licence; anything not clearly open is left out.
  const names = [...new Set(found.map((f) => f.image).filter((x): x is string => !!x))];
  if (names.length) {
    const q = (await api('commons.wikimedia.org', { action: 'query', titles: names.map((n) => `File:${n}`).join('|'), prop: 'imageinfo', iiprop: 'url|size|extmetadata', iiurlwidth: '1280', iiextmetadatafilter: 'LicenseShortName|LicenseUrl|Artist|Restrictions' }).catch(() => null))?.query;
    for (const page of (q?.pages ?? []) as Json[]) {
      const info = page.imageinfo?.[0];
      const meta = info?.extmetadata ?? {};
      const licence = plain(meta.LicenseShortName?.value);
      const title = String(page.title).replace(/^File:/, '');
      if (!info || !OPEN.test(licence) || info.width < 500) continue;
      const file = { url: info.width > 1280 ? info.thumburl : info.url, title: title.replace(/\.\w+$/, ''), author: plain(meta.Artist?.value) || 'Wikimedia Commons', licence, licenceUrl: meta.LicenseUrl?.value, page: info.descriptionurl };
      for (const f of found) if (f.image === title) f.file = file;
    }
  }
  // Where it is, when the article itself doesn't say.
  const items = [...new Set(found.filter((f) => f.lat === undefined && f.item).map((f) => f.item!))];
  if (items.length) {
    const e = (await api('www.wikidata.org', { action: 'wbgetentities', ids: items.join('|'), props: 'claims' }).catch(() => null))?.entities;
    for (const f of found) {
      const at = f.lat === undefined && f.item && e?.[f.item]?.claims?.P625?.[0]?.mainsnak?.datavalue?.value;
      if (at) [f.lat, f.lng] = [at.latitude, at.longitude];
    }
  }
  return found.map(({ image: _, item: __, lang: ___, ...f }) => f);
}
