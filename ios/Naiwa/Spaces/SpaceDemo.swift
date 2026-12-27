import Foundation

/// Sample spaces for `-naiwaDemo`: no Mac needed. The page around them is a copy of what worker/src/spaces/runtime.ts renders.
enum SpaceDemo {
    private static let chinese = SpaceExample.chinese

    static var spaces: [Space] { chinese ? chineseSpaces : englishSpaces }

    private static var chineseSpaces: [Space] {
        [
        make("demo_pack", "京都行李清单", "suitcase", .sky, "3/8 已完成", -600, data: #"""
{"items":[{"id":"a","title":"护照","done":true,"note":"","place":""},{"id":"b","title":"日元现金","done":true,"note":"取 5 万，地铁和小店用","place":""},{"id":"c","title":"充电宝","done":true,"note":"","place":""},{"id":"d","title":"转换插头","done":false,"note":"","place":""},{"id":"e","title":"厚外套","done":false,"note":"早晚只有 2 度","place":""},{"id":"f","title":"雨伞","done":false,"note":"","place":""},{"id":"g","title":"常用药","done":false,"note":"","place":""},{"id":"h","title":"机票和酒店订单","done":false,"note":"","place":""}]}
"""#),
        make("demo_money", "本月记账", "yensign.circle", .butter, "本月已花 ¥2,846", -7200, data: #"""
{"budget":5000,"items":[{"id":"1","amount":1280,"cat":"购物","note":"羽绒服","day":"上周五"},{"id":"2","amount":326,"cat":"吃饭","note":"火锅","day":"周一"},{"id":"3","amount":1180,"cat":"娱乐","note":"演唱会门票","day":"周二"},{"id":"4","amount":60,"cat":"交通","note":"打车","day":"昨天"}]}
"""#),
        make("demo_gym", "健身打卡", "figure.run", .mint, "本周 2/3 次", -90000, data: #"""
{"goal":3,"week":{"0":"跑步","2":"力量"}}
"""#),
        make("demo_aa", "周六聚餐 AA", "fork.knife", .blush, "人均 ¥168", -260000, data: #"""
{"people":[{"id":"x","name":"小林","paid":672},{"id":"y","name":"阿哲","paid":0},{"id":"z","name":"我","paid":0},{"id":"w","name":"可可","paid":0}]}
"""#),
        ]
    }

    private static var englishSpaces: [Space] {
        [
        make("demo_pack", "Kyoto packing list", "suitcase", .sky, "3/8 done", -600, data: #"""
{"items":[{"id":"a","title":"Passport","done":true,"note":"","place":""},{"id":"b","title":"Yen in cash","done":true,"note":"¥50,000 for the subway and small shops","place":""},{"id":"c","title":"Power bank","done":true,"note":"","place":""},{"id":"d","title":"Plug adapter","done":false,"note":"","place":""},{"id":"e","title":"Warm coat","done":false,"note":"Mornings and evenings are around 36°F","place":""},{"id":"f","title":"Umbrella","done":false,"note":"","place":""},{"id":"g","title":"Medication","done":false,"note":"","place":""},{"id":"h","title":"Flight and hotel bookings","done":false,"note":"","place":""}]}
"""#),
        make("demo_money", "Monthly spending", "dollarsign.circle", .butter, "$846 this month", -7200, data: #"""
{"budget":1500,"items":[{"id":"1","amount":380,"cat":"Shopping","note":"Down jacket","day":"Last Fri"},{"id":"2","amount":96,"cat":"Food","note":"Hot pot","day":"Mon"},{"id":"3","amount":340,"cat":"Fun","note":"Concert tickets","day":"Tue"},{"id":"4","amount":30,"cat":"Transport","note":"Cab","day":"Yesterday"}]}
"""#),
        make("demo_gym", "Workout log", "figure.run", .mint, "2 of 3 this week", -90000, data: #"""
{"goal":3,"week":{"0":"Run","2":"Lift"}}
"""#),
        make("demo_aa", "Saturday dinner split", "fork.knife", .blush, "$42 each", -260000, data: #"""
{"people":[{"id":"x","name":"Sam","paid":168},{"id":"y","name":"Alex","paid":0},{"id":"z","name":"Me","paid":0},{"id":"w","name":"Kim","paid":0}]}
"""#),
        ]
    }

    /// The pages are written in Chinese; these turn one into English, in order.
    private static let english: [(String, String)] = [
        ("lang=\"zh-CN\"", "lang=\"en\""), ("<title>空间</title>", "<title>Space</title>"),
        // Packing list
        ("添加一项", "Add an item"), (">添加<", ">Add<"), ("清掉已完成的", "Clear completed"),
        ("还没有内容", "Nothing here yet"), ("都完成了", "All done"), ("'还剩 ' + (all - done) + ' 项'", "(all - done) + ' left'"),
        ("aria-label=\"删除\"", "aria-label=\"Delete\""), (">删除<", ">Delete<"), ("' 已完成'", "' done'"), ("空清单", "Empty list"),
        // Spending
        ("这个月花了", "Spent this month"), ("金额", "Amount"), ("记一笔", "Add"), (">最近<", ">Recent<"),
        ("['吃饭','交通','购物','娱乐']; let pick = '吃饭'", "['Food','Transport','Shopping','Fun']; let pick = 'Food'"),
        ("'预算 ' + yuan(d.budget) + '，还能花 ' + yuan(d.budget - all)", "yuan(d.budget - all) + ' left of ' + yuan(d.budget)"),
        ("'本月已花 ' + yuan(all)", "yuan(all) + ' this month'"), ("'今天'", "'Today'"),
        // Workouts
        (">本周<", ">This week<"), ("今天练什么", "What are you doing today?"),
        ("['一','二','三','四','五','六','日']", "['M','T','W','T','F','S','S']"), ("['跑步','力量','瑜伽','游泳']", "['Run','Lift','Yoga','Swim']"),
        ("这周达标了", "Goal reached this week"), ("'再练 ' + (d.goal - n) + ' 次就达标'", "(d.goal - n) + ' more to reach your goal'"),
        ("'本周 ' + n + '/' + d.goal + ' 次'", "n + ' of ' + d.goal + ' this week'"),
        // Dinner split
        ("怎么结清", "How to settle up"), (">人均<", ">Each<"), ("' 给 '", "' pays '"), ("已经两清", "All settled"),
        ("'人均 ¥' + each.toFixed(0)", "'$' + each.toFixed(0) + ' each'"), ("¥", "$"),
    ]

    static func page(for space: Space) -> String {
        guard let page = pages[space.id] else { return "" }
        let accent = page.accent
        let (shell, body) = chinese ? (Self.shell, page.body) : (inEnglish(Self.shell), inEnglish(page.body))
        return shell.replacingOccurrences(of: "A__", with: accent)
            .replacingOccurrences(of: "D__", with: space.data.json.replacingOccurrences(of: "<", with: "\\u003c"))
            .replacingOccurrences(of: "B__", with: body)
    }

    private static func inEnglish(_ html: String) -> String {
        english.reduce(html) { $0.replacingOccurrences(of: $1.0, with: $1.1) }
    }

    private static func make(_ id: String, _ title: String, _ symbol: String, _ color: StickerColorToken, _ summary: String, _ ago: TimeInterval, data: String) -> Space {
        let at = ISO8601DateFormatter().string(from: Date().addingTimeInterval(ago))
        return Space(id: id, title: title, symbol: symbol, color: color, summary: summary,
                     data: (try? JSONDecoder().decode(JSONValue.self, from: Data(data.utf8))) ?? .object([:]), createdAt: at, updatedAt: at)
    }

    private static let pages: [String: (accent: String, body: String)] = [
        "demo_pack": (#"""
:root{--accent:#2f74d0}@media(prefers-color-scheme:dark){:root{--accent:#9cc8ff}}
"""#, #"""
<div class="card"><div class="row"><span class="num" id="count"></span><span class="grow muted" id="left"></span></div><div class="bar"><i id="bar"></i></div></div>
<div class="card list" id="list"></div>
<form class="row" data-act="add"><input class="grow" id="new" placeholder="添加一项" autocomplete="off" enterkeyhint="done"><button class="primary">添加</button></form>
<div class="row"><button class="plain" data-act="clear" id="clear">清掉已完成的</button></div>
<script>
const d = naiwa.data; if (!Array.isArray(d.items)) d.items = [];
const $ = (id) => document.getElementById(id);
naiwa.render(() => {
  const done = d.items.filter((x) => x.done).length, all = d.items.length;
  $('count').textContent = done + '/' + all;
  $('left').textContent = !all ? '还没有内容' : done === all ? '都完成了' : '还剩 ' + (all - done) + ' 项';
  $('bar').style.width = (all ? (done / all) * 100 : 0) + '%';
  $('clear').hidden = !done;
  $('list').hidden = !all;
  $('list').innerHTML = d.items.map((x) => '<div class="row"><input type="checkbox" aria-label="' + naiwa.esc(x.title) + '" data-act="toggle" data-id="' + naiwa.esc(x.id) + '"' + (x.done ? ' checked' : '') + '><div class="grow"><div class="' + (x.done ? 'done' : '') + '">' + naiwa.esc(x.title) + '</div>' + [x.note, x.place].filter(Boolean).map((t) => '<div class="muted small">' + naiwa.esc(t) + '</div>').join('') + '</div><button class="plain" aria-label="删除" data-act="remove" data-id="' + naiwa.esc(x.id) + '">删除</button></div>').join('');
  naiwa.summary(all ? done + '/' + all + ' 已完成' : '空清单');
});
naiwa.on('toggle', (el) => { const x = d.items.find((i) => String(i.id) === el.dataset.id); if (!x) return; x.done = el.checked; naiwa.haptic(d.items.every((i) => i.done) ? 'success' : 'light'); naiwa.save(); });
naiwa.on('remove', (el) => { d.items = d.items.filter((i) => String(i.id) !== el.dataset.id); naiwa.save(); });
naiwa.on('clear', () => { d.items = d.items.filter((i) => !i.done); naiwa.save(); });
naiwa.on('add', () => { const t = $('new').value.trim(); if (!t) return; $('new').value = ''; d.items.push({ id: naiwa.id(), title: t, note: '', place: '', done: false }); naiwa.save(); });
</script>
"""#),
        "demo_money": (#"""
:root{--accent:#f5b700}@media(prefers-color-scheme:dark){:root{--accent:#ffd65a}}
"""#, #"""
<div class="card"><div class="muted small">这个月花了</div><div class="num" id="total"></div><div class="bar" style="margin-top:10px"><i id="bar"></i></div><div class="muted small" id="left" style="margin-top:8px"></div></div>
<form class="card" data-act="add"><div class="row"><input id="amount" inputmode="decimal" placeholder="金额" autocomplete="off"><button class="primary">记一笔</button></div><div class="chips" id="cats" style="margin-top:8px"></div></form>
<div class="card list" id="cat"></div><h2>最近</h2><div class="card list" id="list"></div>
<script>
const d = naiwa.data, $ = (id) => document.getElementById(id), cats = ['吃饭','交通','购物','娱乐']; let pick = '吃饭';
const yuan = (n) => '¥' + Math.round(n).toLocaleString();
naiwa.render(() => {
  const all = d.items.reduce((s, x) => s + x.amount, 0);
  $('total').textContent = yuan(all); $('bar').style.width = Math.min(100, all / d.budget * 100) + '%'; $('left').textContent = '预算 ' + yuan(d.budget) + '，还能花 ' + yuan(d.budget - all);
  $('cats').innerHTML = cats.map((c) => '<button type="button" class="chip' + (c === pick ? ' on' : '') + '" data-act="pick" data-c="' + c + '">' + c + '</button>').join('');
  $('cat').innerHTML = cats.map((c) => [c, d.items.filter((x) => x.cat === c).reduce((s, x) => s + x.amount, 0)]).filter((x) => x[1]).map(([c, n]) => '<div class="row"><span class="grow">' + c + '</span><b>' + yuan(n) + '</b></div>').join('');
  $('list').innerHTML = [...d.items].reverse().map((x) => '<div class="row"><span class="grow">' + naiwa.esc(x.note || x.cat) + '<div class="muted small">' + x.day + '</div></span><b>' + yuan(x.amount) + '</b></div>').join('');
  naiwa.summary('本月已花 ' + yuan(all));
});
naiwa.on('pick', (el) => { pick = el.dataset.c; naiwa.save(); });
naiwa.on('add', () => { const n = parseFloat($('amount').value); if (!(n > 0)) return; $('amount').value = ''; d.items.push({ id: naiwa.id(), amount: n, cat: pick, note: '', day: '今天' }); naiwa.haptic('success'); naiwa.save(); });
</script>
"""#),
        "demo_gym": (#"""
:root{--accent:#1f9d68}@media(prefers-color-scheme:dark){:root{--accent:#7fd9b0}}
"""#, #"""
<div class="card"><div class="muted small">本周</div><div class="row"><span class="num" id="n"></span><span class="grow muted" id="t"></span></div><div class="grid" style="grid-template-columns:repeat(7,1fr);gap:6px" id="week"></div></div>
<h2>今天练什么</h2><div class="grid" id="kinds"></div><script>
const d = naiwa.data, $ = (id) => document.getElementById(id), days = ['一','二','三','四','五','六','日'], kinds = ['跑步','力量','瑜伽','游泳'], today = (new Date().getDay() + 6) % 7;
naiwa.render(() => { const n = Object.keys(d.week).length; $('n').textContent = n + '/' + d.goal; $('t').textContent = n >= d.goal ? '这周达标了' : '再练 ' + (d.goal - n) + ' 次就达标';
  $('week').innerHTML = days.map((x, i) => '<div style="text-align:center"><div class="muted small">' + x + '</div><div class="chip' + (d.week[i] ? ' on' : '') + '" style="width:100%;height:40px;padding:0;justify-content:center;font-size:13px">' + (d.week[i] || '') + '</div></div>').join('');
  $('kinds').innerHTML = kinds.map((k) => '<button data-act="log" data-k="' + k + '" class="' + (d.week[today] === k ? 'primary' : '') + '">' + k + '</button>').join('');
  naiwa.summary('本周 ' + n + '/' + d.goal + ' 次'); });
naiwa.on('log', (el) => { if (d.week[today] === el.dataset.k) delete d.week[today]; else d.week[today] = el.dataset.k; naiwa.haptic('success'); naiwa.save(); });
</script>
"""#),
        "demo_aa": (#"""
:root{--accent:#e0567a}@media(prefers-color-scheme:dark){:root{--accent:#ff9db3}}
"""#, #"""
<div class="card list" id="who"></div><h2>怎么结清</h2><div class="card list" id="pay"></div><script>
const d = naiwa.data, $ = (id) => document.getElementById(id);
naiwa.render(() => { const all = d.people.reduce((s, p) => s + p.paid, 0), each = all / d.people.length;
  $('who').innerHTML = d.people.map((p) => '<div class="row"><span class="grow">' + naiwa.esc(p.name) + '</span><input inputmode="decimal" style="width:110px" id="p-' + p.id + '" data-act="paid" data-id="' + p.id + '" value="' + p.paid + '"></div>').join('') + '<div class="row"><span class="grow muted">人均</span><b>¥' + each.toFixed(0) + '</b></div>';
  const owe = d.people.map((p) => ({ n: p.name, v: p.paid - each })), out = []; for (const a of owe) for (const b of owe) if (a.v < -0.5 && b.v > 0.5) { const m = Math.min(-a.v, b.v); a.v += m; b.v -= m; out.push([a.n, b.n, m]); }
  $('pay').innerHTML = out.map(([a, b, m]) => '<div class="row"><span class="grow">' + naiwa.esc(a) + ' 给 ' + naiwa.esc(b) + '</span><b>¥' + m.toFixed(0) + '</b></div>').join('') || '<div class="empty">已经两清</div>';
  naiwa.summary('人均 ¥' + each.toFixed(0)); });
naiwa.on('paid', (el) => { d.people.find((p) => p.id === el.dataset.id).paid = parseFloat(el.value) || 0; naiwa.save(); });
</script>
"""#),
    ]

    private static let shell = ##"""
<!--ui:demo-->
<!doctype html>
<html lang="zh-CN"><head><meta charset="utf-8">
<meta http-equiv="Content-Security-Policy" content="default-src 'none'; script-src 'unsafe-inline'; style-src 'unsafe-inline'; img-src data: blob:; font-src data:; media-src data: blob:; form-action 'none'; base-uri 'none'">
<meta name="viewport" content="width=device-width,initial-scale=1,maximum-scale=1,viewport-fit=cover">
<meta name="color-scheme" content="light dark">
<title>空间</title>
<style>A__
:root{--bg:#f6f6f7;--card:#fff;--ink:#1c1b1f;--soft:#716b7a;--line:rgba(0,0,0,.08);--fill:rgba(0,0,0,.05);--on-accent:#fff;--good:#1f9d68;--bad:#d6453d}
@media(prefers-color-scheme:dark){:root{--bg:#000;--card:#1b1b1e;--ink:#f4f4f6;--soft:#98989f;--line:rgba(255,255,255,.1);--fill:rgba(255,255,255,.09);--on-accent:#1c1b1f;--good:#5fd39c;--bad:#ff7b72}}
*{box-sizing:border-box;-webkit-tap-highlight-color:transparent}
html{-webkit-text-size-adjust:100%}
body{margin:0;padding:12px 16px calc(32px + env(safe-area-inset-bottom));background:var(--bg);color:var(--ink);font:16px/1.45 -apple-system,system-ui,"PingFang SC",sans-serif;overflow-wrap:anywhere;-webkit-user-select:none;user-select:none}
h1,h2,h3,p,ul,ol{margin:0}ul,ol{padding:0;list-style:none}
h1{font-size:28px;line-height:1.2;font-weight:700}h2{font-size:20px;font-weight:700;margin:20px 0 8px}h3{font-size:16px;font-weight:600}
a{color:var(--accent)}
button,input,select,textarea{font:inherit;color:inherit;margin:0}
button{min-height:44px;padding:10px 16px;border:0;border-radius:14px;background:var(--fill);font-weight:600;touch-action:manipulation}
button:active{opacity:.6}button:disabled{opacity:.35}
button.primary{background:var(--accent);color:var(--on-accent)}
button.plain{background:none;color:var(--soft);padding:10px 8px}
input,select,textarea{width:100%;min-height:44px;padding:10px 12px;border:1px solid var(--line);border-radius:12px;background:var(--card);-webkit-user-select:text;user-select:text;outline:none;-webkit-appearance:none;appearance:none}
input:focus,select:focus,textarea:focus{border-color:var(--accent)}
input[type=checkbox]{flex:none;width:26px;height:26px;min-height:0;padding:0;border:2px solid var(--soft);border-radius:50%;background:none}
input[type=checkbox]:checked{border-color:var(--accent);background:var(--accent) url("data:image/svg+xml,%3Csvg xmlns='http://www.w3.org/2000/svg' viewBox='0 0 24 24' fill='none' stroke='white' stroke-width='3.5' stroke-linecap='round' stroke-linejoin='round'%3E%3Cpath d='M6 12.5l4 4 8-9'/%3E%3C/svg%3E") center/80% no-repeat}
input[type=range]{padding:0;border:0;background:none;-webkit-appearance:auto;appearance:auto;accent-color:var(--accent)}
.card{background:var(--card);border-radius:20px;padding:16px;margin:0 0 12px}
.row{display:flex;align-items:center;gap:12px;min-height:48px;padding:6px 0}
.card>.row+.row,.list>*+*{border-top:1px solid var(--line)}
.row>button{flex:none;white-space:nowrap}
.row>.grow,.grow{flex:1;min-width:0}
.grid{display:grid;grid-template-columns:repeat(2,minmax(0,1fr));gap:12px}
.chips{display:flex;flex-wrap:wrap;gap:8px}
.chip{display:inline-flex;align-items:center;min-height:36px;padding:6px 14px;border-radius:18px;background:var(--fill);font-size:15px;font-weight:500}
.chip.on{background:var(--accent);color:var(--on-accent)}
.muted{color:var(--soft)}.small{font-size:13px}.num{font-size:34px;line-height:1.15;font-weight:700;font-variant-numeric:tabular-nums}
.done{color:var(--soft);text-decoration:line-through}.good{color:var(--good)}.bad{color:var(--bad)}
.bar{height:8px;border-radius:4px;background:var(--fill);overflow:hidden}.bar>i{display:block;height:100%;border-radius:4px;background:var(--accent);transition:width .25s}
.empty{padding:40px 16px;text-align:center;color:var(--soft)}
[hidden]{display:none!important}
</style>
<script type="application/json" id="naiwa-data">D__</script>
<script>(() => {
  const clone = (v) => JSON.parse(JSON.stringify(v));
  const isObj = (v) => v !== null && typeof v === 'object' && !Array.isArray(v);
  const post = (m) => { const h = window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.naiwa; if (h) h.postMessage(m); };
  const data = JSON.parse(document.getElementById('naiwa-data').textContent);
  let synced = clone(data), draws = [], timer = 0, waiting = null, said = '', drawing = false, failed = 0;
  const acts = {};
  const keyed = (a) => a.every((x) => isObj(x) && x.id !== undefined) && new Set(a.map((x) => String(x.id))).size === a.length;

  function diff(a, b, path, out) {
    if (JSON.stringify(a) === JSON.stringify(b)) return;
    if (isObj(a) && isObj(b)) {
      for (const k of Object.keys(a)) if (!(k in b)) out.push({ op: 'remove', path: [...path, k] });
      for (const k of Object.keys(b)) k in a ? diff(a[k], b[k], [...path, k], out) : out.push({ op: 'set', path: [...path, k], value: b[k] });
      return;
    }
    if (path.length && Array.isArray(a) && Array.isArray(b) && keyed(a) && keyed(b)) {
      const now = new Map(b.map((x) => [String(x.id), x])), was = new Map(a.map((x) => [String(x.id), x]));
      const kept = a.map((x) => String(x.id)).filter((id) => now.has(id));
      // Same relative order: item by item. Reordered: the whole list.
      if (kept.join('\n') === b.map((x) => String(x.id)).filter((id) => was.has(id)).join('\n')) {
        for (const id of was.keys()) if (!now.has(id)) out.push({ op: 'remove', path: [...path, { id }] });
        b.forEach((x, index) => { const id = String(x.id); was.has(id) ? diff(was.get(id), x, [...path, { id }], out) : out.push({ op: 'insert', path, value: x, index }); });
        return;
      }
    }
    if (path.length) out.push({ op: 'set', path, value: b });
  }

  function flush() {
    clearTimeout(timer); timer = 0;
    const next = clone(data), ops = [];
    diff(synced, next, [], ops);
    synced = next;
    if (ops.length) post({ type: 'ops', ops });
  }
  function draw() {
    if (drawing) return;
    drawing = true;
    const el = document.activeElement, id = el && el.id, sel = el && 'selectionStart' in el ? [el.selectionStart, el.selectionEnd] : null, value = el && el.value, y = scrollY;
    try { for (const fn of draws) fn(data); } catch (e) { report(e); } finally { drawing = false; }
    // A redraw replaces elements: put the cursor back where it was.
    const again = id && document.getElementById(id);
    if (again && again !== document.activeElement) {
      again.focus({ preventScroll: true });
      if (value !== undefined && again.type !== 'checkbox' && again.type !== 'radio') again.value = value;
      try { if (sel) again.setSelectionRange(sel[0], sel[1]); } catch (e) {}
    }
    if (scrollY !== y) scrollTo(0, y);
  }
  function report(e) { if (failed++ < 3) post({ type: 'error', message: String((e && (e.stack || e.message)) || e).slice(0, 600) }); }
  function take(fresh) {
    for (const k of Object.keys(data)) delete data[k];
    Object.assign(data, clone(fresh));
    synced = clone(fresh);
    draw();
  }
  const typing = () => { const el = document.activeElement; return el && /^(INPUT|TEXTAREA)$/.test(el.tagName) && !/^(checkbox|radio|range|button)$/.test(el.type); };

  window.naiwa = {
    data,
    render(fn) { draws.push(fn); if (document.readyState === 'loading') document.addEventListener('DOMContentLoaded', draw, { once: true }); else draw(); },
    on(name, fn) { acts[name] = fn; },
    save() { clearTimeout(timer); timer = setTimeout(flush, 120); draw(); },
    summary(text) { text = String(text).slice(0, 40); if (text !== said) post({ type: 'summary', text: (said = text) }); },
    ask(text) { post({ type: 'ask', text: String(text).slice(0, 2000) }); },
    open(url) { post({ type: 'open', url: String(url) }); },
    haptic(style) { post({ type: 'haptic', style: style === 'success' ? 'success' : 'light' }); },
    id() { return Math.random().toString(36).slice(2, 10); },
    esc(s) { return String(s == null ? '' : s).replace(/[&<>"']/g, (c) => '&#' + c.charCodeAt(0) + ';'); },
  };
  window.__naiwa = {
    receive(fresh) { flush(); if (typing()) waiting = fresh; else take(fresh); },
    flush,
  };

  const run = (el, e) => { const fn = acts[el.dataset.act]; if (fn) try { const r = fn(el, e); if (r && r.catch) r.catch(report); } catch (err) { report(err); } };
  const field = (el) => /^(INPUT|SELECT|TEXTAREA|FORM)$/.test(el.tagName) && !/^(button|submit)$/.test(el.type);
  document.addEventListener('click', (e) => {
    const link = e.target.closest('a[href]');
    if (link) { e.preventDefault(); if (/^https?:/i.test(link.getAttribute('href'))) naiwa.open(link.href); }
    const el = e.target.closest('[data-act]');
    if (el && !field(el)) run(el, e);
  });
  document.addEventListener('change', (e) => { const el = e.target.closest('[data-act]'); if (el && field(el) && el.tagName !== 'FORM') run(el, e); });
  document.addEventListener('submit', (e) => { e.preventDefault(); if (e.target.dataset.act) run(e.target, e); });
  document.addEventListener('focusout', () => setTimeout(() => { if (waiting && !typing()) { const w = waiting; waiting = null; take(w); } }, 50));
  document.addEventListener('visibilitychange', () => { if (document.hidden) flush(); });
  window.addEventListener('pagehide', flush);
  window.addEventListener('error', (e) => report(e.error || e.message));
  window.addEventListener('unhandledrejection', (e) => report(e.reason));
})();</script></head><body>
B__
</body></html>
"""##
}
