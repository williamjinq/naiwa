import Foundation

/// Sample spaces for `-naiwaDemo`: no Mac needed. They run on the real runtime: Resources/SpaceDemo is written by
/// worker/scripts/space-demo/export.mts from what the Mac renders, with the trip and wardrobe pages the agent works from.
enum SpaceDemo {
    private static let chinese = SpaceExample.chinese

    private struct Bundled: Decodable {
        struct Two<T: Decodable>: Decodable { let zh, en: T }
        /// The page with places for its body, data and colours.
        let page: Two<String>
        let tint: [String: [String]]
        let bodies: [String: String]
        let data: Two<[String: JSONValue]>
    }

    private static let bundled: Bundled? = Bundle.main.url(forResource: "SpaceDemo", withExtension: "json")
        .flatMap { try? Data(contentsOf: $0) }.flatMap { try? JSONDecoder().decode(Bundled.self, from: $0) }

    static var spaces: [Space] {
        let data = chinese ? bundled?.data.zh : bundled?.data.en
        return [
            data?["trip"].map { make("demo_kyoto", chinese ? "京都 5 天" : "Kyoto, 5 days", "building.columns", .sky, chinese ? "12 月 23 日到 27 日" : "Dec 23 to 27", -120, data: $0) },
            data?["wardrobe"].map { make("demo_wardrobe", chinese ? "我的衣橱" : "My wardrobe", "tshirt", .peach, chinese ? "12 件" : "12 pieces", -300, data: $0) },
        ].compactMap { $0 } + (chinese ? chineseSpaces : englishSpaces)
    }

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
        guard let bundled, let body = body(space.id) else { return "" }
        let tint = bundled.tint[space.color.rawValue] ?? ["#1f9d68", "#7fd9b0"]
        return (chinese ? bundled.page.zh : bundled.page.en).replacingOccurrences(of: "@@LIGHT@@", with: tint[0]).replacingOccurrences(of: "@@DARK@@", with: tint[1])
            .replacingOccurrences(of: "@@TITLE@@", with: chinese ? "空间" : "Space")
            .replacingOccurrences(of: "@@DATA@@", with: space.data.json.replacingOccurrences(of: "<", with: "\\u003c"))
            .replacingOccurrences(of: "@@BODY@@", with: body)
    }

    private static func body(_ id: String) -> String? {
        switch id {
        case "demo_kyoto": return bundled?.bodies["trip"]
        case "demo_wardrobe": return bundled?.bodies["wardrobe"]
        default: return pages[id].map { chinese ? $0 : inEnglish($0) }
        }
    }

    private static func inEnglish(_ html: String) -> String {
        english.reduce(html) { $0.replacingOccurrences(of: $1.0, with: $1.1) }
    }

    private static func make(_ id: String, _ title: String, _ symbol: String, _ color: StickerColorToken, _ summary: String, _ ago: TimeInterval, data: String) -> Space {
        make(id, title, symbol, color, summary, ago, data: (try? JSONDecoder().decode(JSONValue.self, from: Data(data.utf8))) ?? .object([:]))
    }

    private static func make(_ id: String, _ title: String, _ symbol: String, _ color: StickerColorToken, _ summary: String, _ ago: TimeInterval, data: JSONValue) -> Space {
        let at = ISO8601DateFormatter().string(from: Date().addingTimeInterval(ago))
        return Space(id: id, title: title, symbol: symbol, color: color, summary: summary,
                     data: data, createdAt: at, updatedAt: at)
    }

    private static let pages: [String: String] = [
        "demo_pack": #"""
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
"""#,
        "demo_money": #"""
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
"""#,
        "demo_gym": #"""
<div class="card"><div class="muted small">本周</div><div class="row"><span class="num" id="n"></span><span class="grow muted" id="t"></span></div><div class="grid" style="grid-template-columns:repeat(7,1fr);gap:6px" id="week"></div></div>
<h2>今天练什么</h2><div class="grid" id="kinds"></div><script>
const d = naiwa.data, $ = (id) => document.getElementById(id), days = ['一','二','三','四','五','六','日'], kinds = ['跑步','力量','瑜伽','游泳'], today = (new Date().getDay() + 6) % 7;
naiwa.render(() => { const n = Object.keys(d.week).length; $('n').textContent = n + '/' + d.goal; $('t').textContent = n >= d.goal ? '这周达标了' : '再练 ' + (d.goal - n) + ' 次就达标';
  $('week').innerHTML = days.map((x, i) => '<div style="text-align:center"><div class="muted small">' + x + '</div><div class="chip' + (d.week[i] ? ' on' : '') + '" style="width:100%;height:40px;padding:0;justify-content:center;font-size:13px">' + (d.week[i] || '') + '</div></div>').join('');
  $('kinds').innerHTML = kinds.map((k) => '<button data-act="log" data-k="' + k + '" class="' + (d.week[today] === k ? 'primary' : '') + '">' + k + '</button>').join('');
  naiwa.summary('本周 ' + n + '/' + d.goal + ' 次'); });
naiwa.on('log', (el) => { if (d.week[today] === el.dataset.k) delete d.week[today]; else d.week[today] = el.dataset.k; naiwa.haptic('success'); naiwa.save(); });
</script>
"""#,
        "demo_aa": #"""
<div class="card list" id="who"></div><h2>怎么结清</h2><div class="card list" id="pay"></div><script>
const d = naiwa.data, $ = (id) => document.getElementById(id);
naiwa.render(() => { const all = d.people.reduce((s, p) => s + p.paid, 0), each = all / d.people.length;
  $('who').innerHTML = d.people.map((p) => '<div class="row"><span class="grow">' + naiwa.esc(p.name) + '</span><input inputmode="decimal" style="width:110px" id="p-' + p.id + '" data-act="paid" data-id="' + p.id + '" value="' + p.paid + '"></div>').join('') + '<div class="row"><span class="grow muted">人均</span><b>¥' + each.toFixed(0) + '</b></div>';
  const owe = d.people.map((p) => ({ n: p.name, v: p.paid - each })), out = []; for (const a of owe) for (const b of owe) if (a.v < -0.5 && b.v > 0.5) { const m = Math.min(-a.v, b.v); a.v += m; b.v -= m; out.push([a.n, b.n, m]); }
  $('pay').innerHTML = out.map(([a, b, m]) => '<div class="row"><span class="grow">' + naiwa.esc(a) + ' 给 ' + naiwa.esc(b) + '</span><b>¥' + m.toFixed(0) + '</b></div>').join('') || '<div class="empty">已经两清</div>';
  naiwa.summary('人均 ¥' + each.toFixed(0)); });
naiwa.on('paid', (el) => { d.people.find((p) => p.id === el.dataset.id).paid = parseFloat(el.value) || 0; naiwa.save(); });
</script>
"""#,
    ]
}
