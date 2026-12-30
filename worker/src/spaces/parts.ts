import { tr, type Lang } from '../i18n';

/**
 * Ready parts for space pages (`naiwa.ui`): the agent puts them together and brings the data; how they look and what a
 * tap does is settled here. Every class starts with nw-, so pages from before (and the agent's own styles) never clash.
 * The code runs inside runtime.ts's closure and uses its data, draw, acts and post.
 */

export const partStrings = (lang: Lang) => ({
  week: tr(lang, '周日,周一,周二,周三,周四,周五,周六', 'Sun,Mon,Tue,Wed,Thu,Fri,Sat').split(','),
  cats: tr(lang, '外套,上衣,下装,裙子,鞋,包,配饰', 'Outerwear,Tops,Bottoms,Dresses,Shoes,Bags,Accessories').split(','),
  all: tr(lang, '全部', 'All'),
  add: tr(lang, '加衣服', 'Add clothes'),
  naming: tr(lang, '认一下…', 'Naming it…'),
  unnamed: tr(lang, '没起名', 'No name yet'),
  directions: tr(lang, '怎么去', 'Directions'),
  onMap: tr(lang, '在地图里看', 'See on the map'),
  trip: tr(lang, '看这天的行程', 'See the trip'),
  name: tr(lang, '叫什么', 'Name'),
  category: tr(lang, '归到哪类', 'Category'),
  colour: tr(lang, '颜色', 'Colour'),
  remove: tr(lang, '删掉', 'Delete'),
  sure: tr(lang, '删掉这一件？', 'Delete this one?'),
  close: tr(lang, '关闭', 'Close'),
  credits: tr(lang, '照片来源', 'Photo credits'),
});

export const PARTS_CSS = `
:root{--nw-well:#efeff1;--nw-land:#e8eee2;--nw-road:#fff;--nw-water:#b8d8e6;--nw-pin:#fff}
@media(prefers-color-scheme:dark){:root{--nw-well:#3b3b40;--nw-land:#202823;--nw-road:#313b35;--nw-water:#24485a;--nw-pin:#e9e9ec}}
.nw-pic{position:relative;overflow:hidden;flex:none;display:flex;align-items:center;justify-content:center;background:var(--nw-well);color:var(--soft);font-weight:600}
.nw-pic>img{position:absolute;inset:0;width:100%;height:100%;object-fit:cover}
.nw-pic:has(>img){color:transparent}
.nw-pic.nw-fit>img{object-fit:contain;padding:5%}
.nw-cover{position:relative;display:flex;flex-direction:column;justify-content:flex-end;height:calc(env(safe-area-inset-top) + 150px);min-height:210px;margin:-12px -16px 16px;padding:0 20px 14px;border-radius:0 0 26px 26px;overflow:hidden;background:var(--accent);color:#fff}
.nw-cover>.nw-pic{position:absolute;inset:0;background:none}
.nw-cover:after{content:"";position:absolute;inset:0;background:linear-gradient(rgba(10,16,30,.38),rgba(10,16,30,0) 38%,rgba(10,16,30,.08) 55%,rgba(10,16,30,.62))}
.nw-cover>h1,.nw-cover>p{position:relative;z-index:1;text-shadow:0 1px 12px rgba(0,0,0,.25)}
.nw-cover>h1{font-size:30px;letter-spacing:.5px}.nw-cover>p{margin-top:6px;font-size:14px;opacity:.9}
.nw-title{display:flex;align-items:flex-end;gap:12px;padding:calc(env(safe-area-inset-top) + 8px) 4px 0;margin:0 0 20px}
.nw-title>div{flex:1;min-width:0}.nw-title p{margin-top:6px;font-size:14.5px;color:var(--soft)}
.nw-title>button{flex:none}
.nw-x{display:flex;gap:8px;overflow-x:auto;margin:0 -16px;padding:0 16px;scrollbar-width:none;-webkit-overflow-scrolling:touch}.nw-x::-webkit-scrollbar{display:none}
.nw-days>button{flex:1 0 60px;display:flex;flex-direction:column;align-items:center;justify-content:center;height:62px;padding:0;border-radius:16px;background:var(--card);font-size:19px;line-height:1.25;font-variant-numeric:tabular-nums}
.nw-days small{margin-bottom:2px;font-size:13px;font-weight:400;color:var(--soft)}
.nw-days>.on,.nw-chips>.on{background:var(--ink);color:var(--bg)}.nw-days>.on small,.nw-chips>.on small{color:inherit;opacity:.65}
.nw-map{position:relative;margin:0 0 14px;border-radius:20px;overflow:hidden;background:var(--nw-land)}
.nw-map>svg{position:absolute;inset:0;width:100%;height:100%}
.nw-pin{position:absolute;width:46px;height:46px;min-height:0;margin:-23px 0 0 -23px;padding:3px;border-radius:50%;background:var(--nw-pin);box-shadow:0 3px 10px rgba(0,0,0,.18)}
.nw-pin>.nw-pic{width:40px;height:40px;border-radius:50%}
.nw-pin>b{position:absolute;left:-5px;top:-5px;min-width:20px;height:20px;border:2px solid var(--nw-pin);border-radius:10px;background:#1c1b1f;color:#fff;font-size:11px;line-height:16px;text-align:center}
.nw-stop{display:flex;align-items:center;gap:12px;width:100%;margin:0 0 8px;padding:10px;border-radius:20px;background:var(--card);font-weight:400;text-align:left}
.nw-stop>.nw-pic{flex:none;width:56px;height:56px;border-radius:13px;font-size:20px}
.nw-stop>span:not(.nw-pic){flex:1;min-width:0}.nw-stop strong{display:block;font-size:16.5px;font-weight:600}.nw-stop span>small{display:block;margin-top:2px;font-size:13.5px;color:var(--soft)}
.nw-stop>time{flex:none;padding-right:4px;color:var(--soft);font-variant-numeric:tabular-nums}
.nw-outfits{gap:10px;margin-bottom:20px;scroll-snap-type:x proximity;scroll-padding:16px}
.nw-outfits>button{flex:0 0 196px;min-width:0;scroll-snap-align:start;padding:10px;border-radius:20px;background:var(--card);text-align:left;font-weight:400}
.nw-outfits strong{display:block;margin:10px 0 0;font-size:16px;font-weight:600}.nw-outfits small{display:block;min-height:20px;font-size:13px;color:var(--soft);overflow:hidden;text-overflow:ellipsis;white-space:nowrap}
.nw-four{display:grid;grid-template-columns:repeat(2,minmax(0,1fr));grid-template-rows:repeat(2,minmax(0,1fr));gap:6px;aspect-ratio:1}
.nw-four>.nw-pic{min-width:0;min-height:0;border-radius:12px;font-size:13px}.nw-four.nw-3>:first-child,.nw-four.nw-2>*{grid-row:span 2}.nw-four.nw-1>*{grid-area:1/1/3/3}
.nw-chips{margin-bottom:14px}
.nw-chips>button{flex:none;display:inline-flex;align-items:baseline;gap:5px;min-height:38px;padding:8px 15px;border-radius:19px;background:var(--card);font-size:15.5px;line-height:22px}
.nw-chips small{font-size:12.5px;font-weight:500;color:var(--soft);font-variant-numeric:tabular-nums}
.nw-tiles{display:grid;grid-template-columns:repeat(3,minmax(0,1fr));gap:10px;margin:0 0 12px}.nw-tiles.nw-two{grid-template-columns:repeat(2,minmax(0,1fr))}
.nw-tiles>button{display:block;padding:6px 6px 10px;border-radius:18px;background:var(--card);text-align:left}
.nw-tiles .nw-pic{aspect-ratio:1;border-radius:13px;font-size:22px}
.nw-tiles span:not(.nw-pic){display:block;margin:8px 4px 0;font-size:14px;line-height:1.35;font-weight:500;overflow:hidden;text-overflow:ellipsis;white-space:nowrap}.nw-tiles small{display:block;margin:1px 4px 0;font-size:12px;font-weight:400;color:var(--soft);overflow:hidden;text-overflow:ellipsis;white-space:nowrap}
.nw-add{display:inline-flex;align-items:center;justify-content:center;min-height:38px;padding:8px 15px;border-radius:19px;background:var(--card);font-size:15px}
.nw-sheet{position:fixed;inset:0;z-index:50;display:flex;flex-direction:column;justify-content:flex-end;background:rgba(0,0,0,.4);animation:nw-fade .18s}
.nw-sheet>div{position:relative;max-height:82%;overflow-y:auto;padding:16px 16px calc(20px + env(safe-area-inset-bottom));border-radius:26px 26px 0 0;background:var(--bg);animation:nw-up .24s cubic-bezier(.2,.8,.2,1)}
.nw-sheet.nw-still,.nw-sheet.nw-still>div{animation:none}
.nw-sheet .nw-wide{aspect-ratio:16/10;margin:0 0 14px;border-radius:18px;font-size:34px}.nw-sheet .nw-big{aspect-ratio:1;width:56%;margin:0 auto 14px;border-radius:20px;font-size:34px}
.nw-sheet h2{margin:0 0 4px;font-size:22px}.nw-sheet p{margin:0 0 10px;color:var(--soft);white-space:pre-line}.nw-sheet p.nw-ink{color:var(--ink)}
.nw-sheet label{display:block;margin:12px 0 6px;font-size:13px;color:var(--soft)}
.nw-go{display:flex;gap:10px;margin-top:16px}.nw-go>button{flex:1}.nw-go>.primary{background:var(--ink);color:var(--bg)}
.nw-shut{position:sticky;float:right;top:0;z-index:2;width:34px;height:34px;min-height:0;margin:0 0 -34px;padding:0;border-radius:50%;background:var(--card);display:flex;align-items:center;justify-content:center;transform:translate(-8px,8px)}
.nw-credits{margin:24px 4px 0;font-size:12px;color:var(--soft)}.nw-credits summary{display:inline-block;padding:8px 0;list-style:none;text-decoration:underline;text-underline-offset:3px}.nw-credits summary::-webkit-details-marker{display:none}.nw-credits a{color:inherit}.nw-credits li{margin:0 0 6px}
@keyframes nw-fade{from{background:transparent}}@keyframes nw-up{from{transform:translateY(60%)}}
@media(prefers-reduced-motion:reduce){.nw-sheet,.nw-sheet>div{animation:none}}
`;

/** Plain ES2020, inside runtime.ts's closure. T is partStrings. */
export const PARTS_JS = String.raw`
  const esc = (s) => window.naiwa.esc(s), list = (v) => (Array.isArray(v) ? v.filter(isObj) : []), view = {};
  const at = (path) => String(path).split('.').reduce((o, k) => (o == null ? undefined : o[k]), data);
  const same = (id) => (x) => String(x.id) === String(id);
  const img = (id) => (/^img_[a-z0-9]{10}$/.test(id) ? (window.__naiwaPhotos || {})[id] || 'naiwa-image://i/' + id : '');
  // The first letter shows until the photo does, or when there is none.
  const pic = (id, name, cls) => '<span class="nw-pic ' + (cls || '') + '">' + esc([...String(name || '').trim()][0] || '') + (img(id) ? '<img alt="" src="' + img(id) + '">' : '') + '</span>';
  const act = (name, more) => ' type="button" data-act="' + name + '"' + Object.entries(more || {}).map(([k, v]) => (v == null ? '' : ' data-' + k + '="' + esc(v) + '"')).join('');
  const day = (s) => { const m = /^(\d{4})-(\d\d?)-(\d\d?)/.exec(s || ''); return m ? new Date(+m[1], m[2] - 1, +m[3]) : null; };
  const iso = (d) => d.getFullYear() + '-' + String(d.getMonth() + 1).padStart(2, '0') + '-' + String(d.getDate()).padStart(2, '0');
  const minutes = (s) => { const m = /^(\d\d?):(\d\d)/.exec(s || ''); return m ? m[1] * 60 + +m[2] : NaN; };
  /** By time, once every stop has one. */
  const ordered = (stops) => { stops = list(stops); return stops.every((s) => minutes(s.time) >= 0) ? [...stops].sort((a, b) => minutes(a.time) - minutes(b.time)) : stops; };
  const num = (v) => (v === '' || v == null || !Number.isFinite(+v) ? null : +v);
  const placed = (s) => num(s.lat) !== null && num(s.lng) !== null && Math.abs(s.lat) <= 85 && Math.abs(s.lng) <= 180;
  const mapsUrl = (s, go) => {
    const where = placed(s) ? +s.lat + ',' + +s.lng : [s.title || s.name, s.address].filter(Boolean).join(' ');
    return 'https://maps.apple.com/?' + (go ? 'daddr=' : placed(s) ? 'll=' : 'address=') + encodeURIComponent(where) + '&q=' + encodeURIComponent(s.title || s.name || where);
  };

  /** Coordinates onto the card: north up, one scale both ways, sideways stretched a little when the day runs north to south. */
  function mapHtml(stops, opts) {
    const all = ordered(stops), here = all.filter(placed);
    if (!here.length) return '';
    const W = 370, k = Math.cos((here[0].lat * Math.PI) / 180), xy = (lat, lng) => [lng * k, -lat];
    const pts = here.map((s) => xy(+s.lat, +s.lng)), xs = pts.map((p) => p[0]), ys = pts.map((p) => p[1]);
    const mid = [(Math.min(...xs) + Math.max(...xs)) / 2, (Math.min(...ys) + Math.max(...ys)) / 2];
    const w = Math.max(Math.max(...xs) - Math.min(...xs), 0.004), h = Math.max(Math.max(...ys) - Math.min(...ys), 0.002);
    const H = Math.round(Math.min(212, Math.max(178, (W - 110) * (h / w) * 0.6 + 80)));
    const sy = Math.min((H - 80) / h, (W - 110) / w), sx = Math.min((W - 110) / w, sy * 2.2);
    const put = ([x, y]) => [W / 2 + (x - mid[0]) * sx, H / 2 + 4 + (y - mid[1]) * sy];
    const pins = pts.map(put);
    // Neighbours a few streets apart: nudged until both can be seen and tapped.
    for (let n = 0; n < 60; n++) for (let i = 0; i < pins.length; i++) for (let j = i + 1; j < pins.length; j++) {
      let dx = pins[j][0] - pins[i][0], dy = pins[j][1] - pins[i][1]; const d = Math.hypot(dx, dy);
      if (d >= 54) continue;
      if (d < 0.5) { dx = 1; dy = 0.3; }
      const push = (54 - d) / 2 / Math.hypot(dx, dy);
      pins[i][0] -= dx * push; pins[i][1] -= dy * push; pins[j][0] += dx * push; pins[j][1] += dy * push;
      for (const p of [pins[i], pins[j]]) { p[0] = Math.max(32, Math.min(W - 28, p[0])); p[1] = Math.max(32, Math.min(H - 28, p[1])); }
    }
    const f = (v) => v.toFixed(1);
    // The streets are only a pattern; it slides with the place so two days don't look alike.
    const slide = (v) => ((v * 97) % 1 + 1) % 1, ox = slide(mid[0]) * 74, oy = slide(mid[1]) * 58;
    let roads = '';
    for (let x = ox - 74; x < W + 74; x += 74) roads += 'M' + f(x) + ' -4L' + f(x + H * 0.07) + ' ' + (H + 4);
    for (let y = oy - 58; y < H + 58; y += 58) roads += 'M-4 ' + f(y + 7) + 'L' + (W + 4) + ' ' + f(y - 7);
    const water = (Array.isArray(opts.water) ? opts.water : []).map((line) => (Array.isArray(line) ? line : []).filter((p) => Array.isArray(p) && num(p[0]) !== null && num(p[1]) !== null).map((p) => put(xy(+p[0], +p[1])))).filter((l) => l.length > 1)
      .map((l) => 'M' + l.map((p, i) => { if (!i) return f(p[0]) + ' ' + f(p[1]); const q = l[i + 1] || p; return 'Q' + f(p[0]) + ' ' + f(p[1]) + ' ' + f((p[0] + q[0]) / 2) + ' ' + f((p[1] + q[1]) / 2); }).join('')).join('');
    const route = pins.slice(1).map((b, i) => { const a = pins[i], bow = (i % 2 ? 1 : -1) * 0.12; return 'M' + f(a[0]) + ' ' + f(a[1]) + 'Q' + f((a[0] + b[0]) / 2 - (b[1] - a[1]) * bow) + ' ' + f((a[1] + b[1]) / 2 + (b[0] - a[0]) * bow) + ' ' + f(b[0]) + ' ' + f(b[1]); }).join('');
    const line = (d, colour, width, more) => '<path d="' + d + '" fill="none" stroke-linecap="round" stroke-linejoin="round" style="stroke:var(' + colour + ')" stroke-width="' + width + '"' + (more || '') + '/>';
    return '<div class="nw-map" style="aspect-ratio:' + W + '/' + H + '"><svg viewBox="0 0 ' + W + ' ' + H + '" aria-hidden="true">' + (water ? line(water, '--nw-water', 21) : '') + line(roads, '--nw-road', 5.5) + line(route, '--ink', 3.4, ' stroke-dasharray="0 8.5"') + '</svg>'
      + here.map((s, i) => '<button class="nw-pin" style="left:' + f((pins[i][0] / W) * 100) + '%;top:' + f((pins[i][1] / H) * 100) + '%" aria-label="' + esc(s.title || s.name) + '"' + act('nw-map', { url: mapsUrl(s) }) + '>' + pic(s.photo, s.title || s.name) + '<b>' + (all.indexOf(s) + 1) + '</b></button>').join('') + '</div>';
  }

  // One sheet at a time, drawn again with everything else, so an edit from chat shows in it too.
  let sheet = null;
  function paintSheet(fresh) {
    let box = document.querySelector('.nw-sheet');
    let html = '';
    if (sheet) try { html = sheet() || ''; } catch (e) { report(e); }
    if (!html) { sheet = null; if (box) box.remove(); document.documentElement.style.overflow = ''; return; }
    if (!box) { box = document.createElement('div'); box.className = 'nw-sheet'; box.dataset.act = 'nw-shut'; document.body.append(box); }
    const top = fresh || !box.firstChild ? 0 : box.firstChild.scrollTop;
    box.classList.toggle('nw-still', !fresh);
    box.innerHTML = '<div role="dialog" aria-modal="true"><button class="nw-shut" aria-label="' + esc(T.close) + '"' + act('nw-shut') + '><svg width="13" height="13" viewBox="0 0 13 13" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round"><path d="M1.5 1.5l10 10M11.5 1.5l-10 10"/></svg></button>' + html + '</div>';
    box.firstChild.scrollTop = top;
    document.documentElement.style.overflow = 'hidden';
  }
  const open = (fn) => { sheet = fn; paintSheet(true); };

  const stopsShown = new Map(), outfitsShown = new Map();
  const naming = new Set();
  const nameOf = (x) => x.name || x.title || (naming.has(String(x.id)) ? T.naming : T.unnamed);
  const wearing = (o, items) => (Array.isArray(o.items) ? o.items : []).map((id) => list(items).find(same(id))).filter(Boolean);
  const groups = (items, by) => { const has = [...new Set(items.map((x) => x[by]).filter(Boolean).map(String))]; return [...T.cats.filter((c) => has.includes(c)), ...has.filter((c) => !T.cats.includes(c))]; };
  const weekday = (s) => { const d = day(s); return d ? T.week[d.getDay()] : ''; };

  acts['nw-shut'] = (el, e) => { if (!el.classList.contains('nw-sheet') || e.target === el) open(null); };
  acts['nw-pick'] = (el) => { view[el.dataset.key] = el.dataset.id; window.naiwa.haptic('light'); draw(); };
  acts['nw-map'] = (el) => window.naiwa.open(el.dataset.url);
  acts['nw-ask'] = (el) => window.naiwa.ask(el.dataset.text);
  acts['nw-trip'] = (el) => window.naiwa.openSpace(el.dataset.id);
  acts['nw-stop'] = (el) => {
    const id = el.dataset.id;
    open(() => { const s = stopsShown.get(id); return s && pic(s.photo, s.title, 'nw-wide') + '<h2>' + esc(s.title) + '</h2><p>' + esc([s.time, s.note].filter(Boolean).join(' · ')) + '</p>' + (s.detail ? '<p class="nw-ink">' + esc(s.detail) + '</p>' : '') + (s.address ? '<p>' + esc(s.address) + '</p>' : '')
      + '<div class="nw-go"><button' + act('nw-map', { url: mapsUrl(s) }) + '>' + esc(T.onMap) + '</button><button class="primary"' + act('nw-map', { url: mapsUrl(s, true) }) + '>' + esc(T.directions) + '</button></div>'; });
  };
  acts['nw-outfit'] = (el) => {
    const { id, trip } = el.dataset;
    open(() => { const [o, items] = outfitsShown.get(id) || []; return o && '<h2>' + esc(o.title || weekday(o.date)) + '</h2><p>' + esc(o.note) + '</p><div class="nw-tiles">' + wearing(o, items).map((x) => '<button type="button" disabled style="opacity:1">' + pic(x.photo, x.name, 'nw-fit') + '<span>' + esc(nameOf(x)) + '</span></button>').join('') + '</div>'
      + (trip ? '<div class="nw-go"><button' + act('nw-trip', { id: trip }) + '>' + esc(T.trip) + '</button></div>' : ''); });
  };
  acts['nw-item'] = (el) => {
    const { from, id } = el.dataset;
    open(() => {
      const items = list(at(from)), x = items.find(same(id)); if (!x) return '';
      const cats = [...new Set([...groups(items, 'category'), ...T.cats])];
      return pic(x.photo, x.name, 'nw-big nw-fit') + '<label for="nw-name">' + esc(T.name) + '</label><input id="nw-name" autocomplete="off"' + act('nw-set', { from, id, field: 'name' }).replace(' type="button"', '') + ' value="' + esc(x.name) + '">'
        + '<label>' + esc(T.category) + '</label><div class="chips">' + cats.map((c) => '<button class="chip' + (c === x.category ? ' on' : '') + '"' + act('nw-set', { from, id, field: 'category', value: c }) + '>' + esc(c) + '</button>').join('') + '</div>'
        + '<label for="nw-color">' + esc(T.colour) + '</label><input id="nw-color" autocomplete="off"' + act('nw-set', { from, id, field: 'color' }).replace(' type="button"', '') + ' value="' + esc(x.color) + '">'
        + '<div class="nw-go"><button class="bad"' + act('nw-delete', { from, id }) + '>' + esc(T.remove) + '</button></div>';
    });
  };
  acts['nw-set'] = (el) => { const { from, id, field, value } = el.dataset, x = list(at(from)).find(same(id)); if (!x) return; x[field] = value === undefined ? el.value.trim() : value; window.naiwa.save(); };
  acts['nw-delete'] = (el) => {
    const { from, id } = el.dataset, items = at(from), i = Array.isArray(items) ? items.findIndex(same(id)) : -1;
    if (i < 0 || !confirm(T.sure)) return;
    items.splice(i, 1);
    // It leaves the outfits it was in as well.
    for (const v of Object.values(data)) for (const o of list(v)) if (Array.isArray(o.items) && v !== items) o.items = o.items.filter((x) => String(x) !== id);
    open(null); window.naiwa.save();
  };
  acts['nw-add'] = (el) => {
    const { to, plain, cats } = el.dataset, items = at(to); if (!Array.isArray(items)) return;
    window.naiwa.photos({ cutout: !plain, name: !plain, categories: cats ? cats.split('|') : [...new Set([...groups(list(items), 'category'), ...T.cats])] }, (got) => {
      const now = at(to), x = list(now).find(same(got.key));
      if (got.photo && !x) { if (!plain) naming.add(got.key); now.push({ id: got.key, name: '', photo: got.photo, category: '', color: '' }); }
      else if (x) { naming.delete(got.key); for (const f of ['name', 'category', 'color']) if (got[f] && !x[f]) x[f] = String(got[f]); }
      window.naiwa.save();
    });
  };

  const jobs = {};
  Object.assign(window.naiwa, {
    view, img, sheet: open,
    pick(key, items) { items = list(items); return items.find(same(view[key])) || items.find(same(data[key])) || items.find((x) => x.date === iso(new Date())) || items[0] || {}; },
    only(key, items, by) { items = list(items); const some = view[key] ? items.filter((x) => String(x[by]) === view[key]) : items; return some.length ? some : items; },
    photos(opts, on) { opts = opts || {}; const token = 'p' + Math.random().toString(36).slice(2, 10); jobs[token] = on; post({ type: 'photos', token, max: Math.min(20, opts.max || 9), cutout: !!opts.cutout, name: !!opts.name, categories: (opts.categories || []).map(String).slice(0, 20) }); },
    openSpace(id) { post({ type: 'space', id: String(id) }); },
    ui: {
      cover: (o) => '<header class="nw-cover">' + pic(o.photo, '') + '<h1>' + esc(o.title) + '</h1>' + (o.note ? '<p>' + esc(o.note) + '</p>' : '') + '</header>',
      title: (o) => '<header class="nw-title"><div><h1>' + esc(o.title) + '</h1>' + (o.note ? '<p>' + esc(o.note) + '</p>' : '') + '</div>' + (o.action || '') + '</header>',
      days(key, days) { const on = naiwa.pick(key, days); return '<nav class="nw-x nw-days">' + list(days).map((x, i) => { const d = day(x.date); return '<button class="' + (x === on ? 'on' : '') + '"' + (x === on ? ' aria-current="date"' : '') + act('nw-pick', { key, id: x.id }) + '><small>' + esc(x.label || (d ? T.week[d.getDay()] : '')) + '</small>' + (d ? d.getDate() : i + 1) + '</button>'; }).join('') + '</nav>'; },
      map: (stops, o) => mapHtml(stops, o || {}),
      stops: (stops) => ordered(stops).map((s) => { stopsShown.set(String(s.id), s); return '<button class="nw-stop"' + act('nw-stop', { id: s.id }) + '>' + pic(s.photo, s.title) + '<span><strong>' + esc(s.title) + '</strong>' + (s.note ? '<small>' + esc(s.note) + '</small>' : '') + '</span>' + (s.time ? '<time>' + esc(s.time) + '</time>' : '') + '</button>'; }).join(''),
      outfits: (outfits, items, o) => '<div class="nw-x nw-outfits">' + list(outfits).map((x) => { const on = wearing(x, items).slice(0, 4); outfitsShown.set(String(x.id), [x, items]); return '<button' + act('nw-outfit', { id: x.id, trip: x.trip || (o && o.trip) }) + '><span class="nw-four nw-' + on.length + '">' + on.map((i) => pic(i.photo, i.name, 'nw-fit')).join('') + '</span><strong>' + esc(x.title || weekday(x.date)) + '</strong><small>' + esc(x.note) + '</small></button>'; }).join('') + '</div>',
      chips(key, items, by) {
        items = list(items);
        const all = by ? [{ id: '', label: T.all, count: items.length }, ...groups(items, by).map((c) => ({ id: c, label: c, count: items.filter((x) => String(x[by]) === c).length }))] : items;
        const now = all.some(same(view[key])) ? String(view[key]) : String((all[0] || {}).id);
        return '<nav class="nw-x nw-chips">' + all.map((c) => '<button class="' + (String(c.id) === now ? 'on' : '') + '"' + act('nw-pick', { key, id: c.id }) + '>' + esc(c.label) + (c.count == null ? '' : ' <small>' + esc(c.count) + '</small>') + '</button>').join('') + '</nav>';
      },
      tiles: (items, o) => { o = o || {}; return '<div class="nw-tiles' + (o.columns === 2 ? ' nw-two' : '') + '">' + list(items).map((x) => '<button' + (o.act ? act(o.act, { id: x.id }) : o.edit ? act('nw-item', { from: o.edit, id: x.id }) : ' type="button"') + '>' + pic(x.photo, x.name || x.title, o.edit || o.fit === 'contain' ? 'nw-fit' : '') + '<span>' + esc(nameOf(x)) + '</span>' + (x.note ? '<small>' + esc(x.note) + '</small>' : '') + '</button>').join('') + '</div>'; },
      add: (to, o) => { o = o || {}; return '<button class="nw-add"' + act('nw-add', { to, plain: o.clothes === false ? 1 : null, cats: o.categories && o.categories.join('|') }) + '>' + esc(o.label || T.add) + '</button>'; },
      ask: (label, text) => '<button class="nw-add"' + act('nw-ask', { text }) + '>' + esc(label) + '</button>',
    },
  });

  /** After every draw: the sheet, and whether the page has a header of its own (the app then hides its title bar). */
  let headed = '';
  function settle() {
    paintSheet(false);
    const kind = document.querySelector('.nw-cover') ? 'cover' : document.querySelector('.nw-title') ? 'title' : 'none';
    if (kind !== headed) post({ type: 'header', kind });
    headed = kind;
  }
  /** Drawing replaces elements: photos already on screen are put back rather than loaded again, and rows stay scrolled. */
  function keepParts() {
    const had = new Map(), across = [...document.querySelectorAll('.nw-x')].map((x) => x.scrollLeft);
    for (const i of document.querySelectorAll('.nw-pic>img')) if (i.complete && i.naturalWidth) had.set(i.src, [...(had.get(i.src) || []), i]);
    return () => {
      for (const i of document.querySelectorAll('.nw-pic>img')) { const old = had.get(i.src); if (old && old.length && !old.includes(i)) i.replaceWith(old.shift()); }
      document.querySelectorAll('.nw-x').forEach((x, n) => { if (across[n]) x.scrollLeft = across[n]; });
    };
  }
  // A photo that can't be loaded leaves its letter.
  document.addEventListener('error', (e) => { if (e.target.tagName === 'IMG' && e.target.closest('.nw-pic')) e.target.remove(); }, true);
  function credits(all) {
    let box = document.querySelector('.nw-credits');
    if (!all.length) { if (box) box.remove(); return; }
    if (!box) { box = document.createElement('details'); box.className = 'nw-credits'; }
    const link = (url, text) => (url ? '<a href="' + esc(url) + '">' + esc(text) + '</a>' : esc(text));
    box.innerHTML = '<summary>' + esc(T.credits) + '</summary><ul>' + all.map((c) => '<li>' + [link(c.page, c.title || ''), esc(c.author || ''), link(c.licenceUrl, c.licence || '')].filter(Boolean).join(' · ') + '</li>').join('') + '</ul>';
    document.body.append(box);
  }
`;
