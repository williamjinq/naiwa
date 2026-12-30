import { tr, type Lang } from '../i18n';

/**
 * Two whole pages made of ready parts. The agent sees them as examples (tools.ts) and the app's demo runs them
 * (scripts/export-space-demo.mts), so what is shown and what is taught can't drift apart. All text comes from the data.
 */
export const TRIP_PAGE = `<div id="page"></div>
<script>
const d = naiwa.data, ui = naiwa.ui;
naiwa.render(() => {
  const day = naiwa.pick('day', d.days);
  document.getElementById('page').innerHTML = ui.cover(d) + ui.days('day', d.days) + '<h2>' + naiwa.esc(day.title) + '</h2>' + ui.map(day.stops, { water: d.water }) + ui.stops(day.stops);
  naiwa.summary(d.note);
});
</script>`;


export const WARDROBE_PAGE = `<div id="page"></div>
<script>
const d = naiwa.data, ui = naiwa.ui, t = d.text, outfits = d.outfits || [];
naiwa.render(() => {
  const shown = naiwa.only('cat', d.items, 'category');
  document.getElementById('page').innerHTML = ui.title({ title: t.title, note: d.items.length + t.count + t.from, action: ui.add('items') })
    + (outfits.length ? '<h2>' + naiwa.esc(t.outfits) + '</h2>' + ui.outfits(outfits, d.items, { trip: d.trip }) : '')
    + (d.items.length ? ui.chips('cat', d.items, 'category') + ui.tiles(shown, { edit: 'items' }) + ui.ask(t.ask, t.askText) : '<div class="empty">' + naiwa.esc(t.empty) + '</div>');
  naiwa.summary(d.items.length + t.count);
});
</script>`;

export type ReadyPage = 'trip' | 'wardrobe';
export const READY_PAGES: Record<ReadyPage, string> = { trip: TRIP_PAGE, wardrobe: WARDROBE_PAGE };
export const isReadyPage = (v: unknown): v is ReadyPage => v === 'trip' || v === 'wardrobe';

/** The data a ready page starts from: what the agent gave, checked, with the page's own words filled in. */
export function readyData(page: ReadyPage, data: Record<string, unknown>, title: string, lang: Lang): Record<string, unknown> {
  const rows = (v: unknown, what: string): Array<Record<string, unknown>> => {
    if (!Array.isArray(v) || v.some((x) => !x || typeof x !== 'object' || typeof x.id !== 'string')) throw new Error(`data.${what} must be a list of objects, each with an id`);
    if (new Set(v.map((x) => x.id)).size !== v.length) throw new Error(`data.${what} has the same id twice`);
    return v;
  };
  if (page === 'trip') {
    const days = rows(data.days, 'days');
    if (!days.length) throw new Error('data.days is empty');
    for (const d of days) for (const s of rows(d.stops, `days/${d.id}/stops`)) if (typeof s.title !== 'string' || !s.title.trim()) throw new Error(`the stop ${s.id} has no title`);
    return { title, note: '', ...data };
  }
  const x = (zh: string, en: string) => tr(lang, zh, en);
  const text = {
    title, count: x(' 件', ' pieces'), from: '', outfits: x('每天穿什么', 'What to wear each day'),
    ask: x('让奶蛙搭几套', 'Pick outfits for me'), askText: x('从我的衣橱里，把接下来几天穿什么搭好', 'Plan what I wear over the next few days from my wardrobe'),
    empty: x('给衣服拍张照，或者从相册里挑几张。', 'Take a photo of each piece, or pick some you have.'),
  };
  return { ...data, text: { ...text, ...(data.text && typeof data.text === 'object' ? data.text : {}) }, items: rows(data.items ?? [], 'items'), outfits: rows(data.outfits ?? [], 'outfits') };
}
