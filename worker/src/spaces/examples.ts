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
const d = naiwa.data, ui = naiwa.ui, t = d.text;
naiwa.render(() => {
  const shown = naiwa.only('cat', d.items, 'category');
  document.getElementById('page').innerHTML = ui.title({ title: t.title, note: d.items.length + t.count + t.from, action: ui.add('items') })
    + (d.outfits.length ? '<h2>' + naiwa.esc(t.outfits) + '</h2>' + ui.outfits(d.outfits, d.items, { trip: d.trip }) : '')
    + (d.items.length ? ui.chips('cat', d.items, 'category') + ui.tiles(shown, { edit: 'items' }) + ui.ask(t.ask, t.askText) : '<div class="empty">' + naiwa.esc(t.empty) + '</div>');
  naiwa.summary(d.items.length + t.count);
});
</script>`;
