import CryptoKit
import Foundation
import Observation

/// Something Naiwa noticed that needs the user (worker/src/notices/store.ts).
struct Notice: Identifiable, Codable, Hashable {
    struct Action: Codable, Hashable {
        let label: String
        /// chat: `value` goes into the composer; url: opens it; space / task: opens that id.
        let kind: String
        let value: String
    }

    enum Status: String, Codable { case open, done, dismissed, muted }

    /// In the user's own picture store on the server (`/api/images/:id`).
    struct Picture: Codable, Hashable {
        let id: String
        let width: Int
        let height: Int
        /// Who took it, for the demo's photo.
        var credit: String?

        /// The demo's pictures come with the app.
        var asset: String? { id.hasPrefix("demo:") ? String(id.dropFirst(5)) : nil }
    }

    /// The routine whose run raised it.
    struct Origin: Codable, Hashable {
        let name: String
        let intervalMinutes: Int
        /// What the user is waiting for; nil for a briefing.
        let watch: String?
    }

    /// One recorded run of that routine (worker/src/notices/checks.ts).
    struct Check: Codable, Hashable {
        let at: String
        /// hit | miss | failed
        let outcome: String
        let result: String
    }

    let id: String
    let title: String
    let body: String
    let weight: String
    let topic: String
    let source: String
    let action: Action?
    let dueAt: String?
    let taskId: String?
    var status: Status
    let createdAt: String
    var decidedAt: String?
    // Missing on a server from before these.
    var image: Picture?
    var routine: Origin?
    var checks: [Check]?

    var isUrgent: Bool { weight == "urgent" }
    /// A routine found what the user is waiting for, and it was still there at the last look.
    var isHere: Bool { routine?.watch != nil && checks?.last?.outcome == "hit" }

    /// What 问奶蛙 puts in the composer: the card, then room for the question.
    var question: String {
        var lines = [String(localized: "想问问这条留意：「\(title)」")]
        if !body.isEmpty { lines.append(body) }
        if let action, action.kind == "url" { lines.append(action.value) }
        return lines.joined(separator: "\n") + "\n\n"
    }
}

/// The patrol: Naiwa's quiet look through calendar, mail, reminders and spaces.
struct NoticeScan: Codable, Hashable {
    enum Every: String, Codable, CaseIterable {
        case daily, fourHours = "4h", off

        var title: String {
            switch self {
            case .daily: return String(localized: "每天一次")
            case .fourHours: return String(localized: "每 4 小时一次")
            case .off: return String(localized: "不自动巡查")
            }
        }
    }

    var every: Every
    var running: Bool
    var lastAt: String?
    var error: String?
}

/// A topic that comes up less: the user kept ignoring it, or muted it.
struct QuietTopic: Codable, Hashable, Identifiable {
    /// quiet: fewer cards; held: none; muted: the user said so.
    let level: String
    let topic: String
    let ignored: Int

    var id: String { topic }
    var reason: String {
        switch level {
        case "muted": return String(localized: "你说过少提这类")
        case "held": return String(localized: "最近 \(ignored) 次都没理，先不提了")
        default: return String(localized: "最近 \(ignored) 次都没理，先少提")
        }
    }
}

/// 留意's notices for the signed-in account: loaded from the Mac, kept live over the chat's WebSocket, and cached
/// so they're there offline. Approvals and waiting tasks aren't here; they live in AgentStore.
@MainActor @Observable
final class NoticeStore {
    static let shared = NoticeStore()

    private(set) var scan: NoticeScan?
    private(set) var quiet: [QuietTopic] = []
    private(set) var isLoading = false
    /// Why the last load failed. The cached list stays up.
    private(set) var loadError: String?
    /// The first answer (or the cache) is in, so an empty list means nothing to do.
    private(set) var loaded = false
    /// A backend from before 留意 (the old cloud): no notices and no patrol.
    private(set) var unsupported = false
    private(set) var isScanning = false

    private var all: [String: Notice] = [:]
    /// Taps on their way to the server, shown as done already.
    private var overlay: [String: Notice.Status] = [:]
    /// Sends for one notice go out in the order they were tapped (dismiss, then undo).
    @ObservationIgnored private var sends: [String: Task<String?, Never>] = [:]
    @ObservationIgnored private weak var agent: AgentStore?
    @ObservationIgnored private var userID: String?
    @ObservationIgnored private var generation = 0
    /// Bumped by live events and answers, so a list that was already on its way doesn't undo them.
    @ObservationIgnored private var edits = 0

    private var shown: [Notice] {
        all.values.map { notice in
            guard let status = overlay[notice.id] else { return notice }
            var copy = notice
            copy.status = status
            if status != .open { copy.decidedAt = copy.decidedAt ?? ISO8601DateFormatter().string(from: Date()) }
            return copy
        }
    }

    /// What the user was waiting for and is there now, then urgent, then what's due soonest, then newest.
    var open: [Notice] {
        shown.filter { $0.status == .open }.sorted { a, b in
            if a.isHere != b.isHere { return a.isHere }
            if a.isUrgent != b.isUrgent { return a.isUrgent }
            let (x, y) = (NoticeTime.date(a.dueAt), NoticeTime.date(b.dueAt))
            if x != y { return (x ?? .distantFuture) < (y ?? .distantFuture) }
            return a.createdAt == b.createdAt ? a.id < b.id : a.createdAt > b.createdAt
        }
    }

    /// Latest decision first.
    var handled: [Notice] {
        shown.filter { $0.status != .open }.sorted { ($0.decidedAt ?? $0.createdAt, $0.id) > ($1.decidedAt ?? $1.createdAt, $1.id) }
    }

    /// Tasks that stopped to ask the user something. One waiting on an approval shows as that approval.
    static func waitingTasks(_ store: AgentStore) -> [AgentTask] {
        store.tasks.filter { $0.status == "waiting_input" }
    }

    /// The tab's badge: each thing that needs the user, once.
    func badge(_ store: AgentStore) -> Int {
        store.pendingApprovals.count + Self.waitingTasks(store).count + open.count
    }

    // MARK: Loading

    func attach(_ store: AgentStore) async {
        guard store.isAuthenticated, let user = store.currentUser?.id else { return }
        agent = store
        if user != userID {
            reset()
            userID = user
            if store.isDemo { return loadDemo() }
            readCache()
        }
        await load()
    }

    /// `false` when the Mac didn't answer.
    @discardableResult
    func load() async -> Bool {
        guard let agent, !agent.isDemo, agent.isAuthenticated else { return true }
        let (run, editsBefore) = (generation, edits)
        isLoading = true
        defer { if run == generation { isLoading = false } }
        struct Payload: Decodable { let notices: [Notice]; let handled: [Notice]; let scan: NoticeScan; let quiet: [QuietTopic]? }
        do {
            let payload: Payload = try await agent.client.send(try agent.client.makeRequest(path: "/api/notices?seen=1"))
            guard run == generation else { return true }
            loadError = nil
            unsupported = false
            loaded = true
            quiet = payload.quiet ?? []
            let fresh = Dictionary((payload.handled + payload.notices).map { ($0.id, $0) }, uniquingKeysWith: { _, b in b })
            // Something changed while this was loading: what's here is newer than the list.
            all = edits == editsBefore ? fresh : fresh.merging(all) { _, mine in mine }
            if edits == editsBefore || scan == nil { scan = payload.scan }
            writeCache()
            return true
        } catch {
            guard run == generation, !(error is CancellationError), (error as? URLError)?.code != .cancelled else { return true }
            if case CloudClientError.httpError(404, _) = error {
                unsupported = true
                loaded = true
                loadError = nil
                return true
            }
            loadError = FriendlyError.message(for: error)
            return false
        }
    }

    /// `notice` and `notice_scan` events from the router's WebSocket.
    func handle(_ data: Data) {
        struct Event: Decodable { let type: String; let notice: Notice?; let scan: NoticeScan? }
        guard let event = try? JSONDecoder().decode(Event.self, from: data) else { return }
        edits += 1
        if let notice = event.notice { all[notice.id] = notice }
        if let scan = event.scan { self.scan = scan }
        writeCache()
    }

    // MARK: Changes

    /// Shows the outcome right away, and takes it back if the Mac didn't get it. Returns nil when it went through.
    func decide(_ notice: Notice, _ outcome: Notice.Status) async -> String? {
        guard let agent else { return FriendlyError.unreachable }
        let id = notice.id
        overlay[id] = outcome
        if agent.isDemo {
            #if DEBUG
            if NetSim.offline {
                try? await Task.sleep(for: .milliseconds(400))
                overlay[id] = nil
                return FriendlyError.offline
            }
            #endif
            all[id]?.status = outcome
            overlay[id] = nil
            return nil
        }
        let run = generation
        let before = sends[id]
        let send = Task { () -> String? in
            _ = await before?.value
            struct Body: Encodable { let outcome: String }
            struct Reply: Decodable { let notice: Notice }
            do {
                let reply: Reply = try await agent.client.send(try agent.client.makeRequest(
                    path: "/api/notices/\(id)", method: "POST", body: try JSONEncoder().encode(Body(outcome: outcome.rawValue))))
                guard run == self.generation else { return nil }
                self.edits += 1
                self.all[id] = reply.notice
                return nil
            } catch {
                return FriendlyError.message(for: error)
            }
        }
        sends[id] = send
        let failure = await send.value
        // A newer tap on the same card owns the overlay now.
        guard run == generation, sends[id] == send else { return nil }
        sends[id] = nil
        overlay[id] = nil
        writeCache()
        return failure
    }

    /// Pressing a card's button keeps its topic from going quiet. Best effort: the card still opens without it.
    func used(_ notice: Notice) {
        guard let agent, !agent.isDemo else { return }
        struct Reply: Decodable {}
        Task {
            let _: Reply? = try? await agent.client.send(try agent.client.makeRequest(path: "/api/notices/\(notice.id)/used", method: "POST"))
        }
    }

    /// Brings a quieted topic back.
    func welcome(_ topic: QuietTopic) async -> String? {
        guard let agent else { return FriendlyError.unreachable }
        if !agent.isDemo {
            let run = generation
            struct Reply: Decodable { let quiet: [QuietTopic] }
            do {
                let _: Reply = try await agent.client.send(try agent.client.makeRequest(
                    path: "/api/notices/topics", method: "POST", body: try JSONEncoder().encode(["topic": topic.topic])))
            } catch {
                return FriendlyError.message(for: error)
            }
            guard run == generation else { return nil }
        }
        quiet.removeAll { $0 == topic }
        return nil
    }

    /// Asks for a patrol now; it runs on the Mac and its cards arrive live.
    func scanNow() async -> String? {
        guard let agent, !isScanning else { return nil }
        isScanning = true
        defer { isScanning = false }
        if agent.isDemo {
            try? await Task.sleep(for: .seconds(1.5))
            scan?.lastAt = ISO8601DateFormatter().string(from: Date())
            return nil
        }
        return await changeScan(path: "/api/notices/scan", method: "POST", body: nil)
    }

    func setEvery(_ every: NoticeScan.Every) async -> String? {
        guard let old = scan, old.every != every else { return nil }
        scan?.every = every
        if agent?.isDemo == true { return nil }
        let failure = await changeScan(path: "/api/notices/settings", method: "PUT", body: try? JSONEncoder().encode(["every": every.rawValue]))
        if failure != nil { scan?.every = old.every }
        return failure
    }

    private func changeScan(path: String, method: String, body: Data?) async -> String? {
        guard let agent else { return FriendlyError.unreachable }
        struct Reply: Decodable { let scan: NoticeScan }
        let (run, editsBefore) = (generation, edits)
        do {
            let reply: Reply = try await agent.client.send(try agent.client.makeRequest(path: path, method: method, body: body))
            // A quick patrol may already have reported its end over the socket.
            if run == generation, edits == editsBefore { scan = reply.scan }
            writeCache()
            return nil
        } catch {
            return FriendlyError.message(for: error)
        }
    }

    // MARK: Account & cache

    func signOut() {
        if let file { try? FileManager.default.removeItem(at: file) }
        reset()
        userID = nil
        agent = nil
    }

    private func reset() {
        generation += 1
        all = [:]
        overlay = [:]
        sends = [:]
        scan = nil
        quiet = []
        loaded = false
        isLoading = false
        loadError = nil
        unsupported = false
    }

    private struct Cache: Codable { var notices: [Notice]; var scan: NoticeScan? }

    private var file: URL? {
        guard let userID else { return nil }
        let key = SHA256.hash(data: Data(userID.utf8)).prefix(12).map { String(format: "%02x", $0) }.joined()
        return URL.applicationSupportDirectory.appendingPathComponent("notices-\(key).json")
    }

    private func readCache() {
        guard let file, let data = try? Data(contentsOf: file), let cache = try? JSONDecoder().decode(Cache.self, from: data) else { return }
        all = Dictionary(cache.notices.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        scan = cache.scan
        scan?.running = false
        loaded = true
    }

    private func writeCache() {
        guard let file, agent?.isDemo == false else { return }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(Cache(notices: Array(all.values), scan: scan))
            .write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    private func loadDemo() {
        loaded = true
        // The last look, which is when its cards went up too: 10:00 today, or a little while ago before that.
        let ten = Calendar.current.date(bySettingHour: 10, minute: 0, second: 0, of: Date()) ?? Date()
        let look = ten < Date() ? ten : Date().addingTimeInterval(-4320)
        func at(_ hours: Double) -> String { ISO8601DateFormatter().string(from: look.addingTimeInterval(hours * 3600)) }
        scan = NoticeScan(every: .daily, running: false, lastAt: at(0), error: nil)
        guard UserDefaults.standard.string(forKey: "naiwaDemo") != "empty" else { return }
        quiet = [QuietTopic(level: "quiet", topic: String(localized: "订阅续费"), ignored: 3)]
        var list = [
            Notice(id: "n0", title: String(localized: "任天堂博物馆周六有余票了"),
                   body: String(localized: "官网今早放出一批退票，16:00 场还剩 4 张。那天你在宇治，坐 JR 一站就到。"),
                   weight: "fyi", topic: String(localized: "余票"), source: String(localized: "定时任务"),
                   action: .init(label: String(localized: "去买票"), kind: "url", value: "https://museum-tickets.nintendo.com/"),
                   dueAt: nil, taskId: nil, status: .open, createdAt: at(0), decidedAt: nil,
                   image: .init(id: "demo:NoticeMuseum", width: 960, height: 570, credit: "Nagomijirap · CC BY-SA 4.0"),
                   routine: .init(name: String(localized: "看任天堂博物馆余票"), intervalMinutes: 1440, watch: String(localized: "任天堂博物馆有余票")),
                   checks: [.init(at: at(-48), outcome: "miss", result: String(localized: "没有余票")),
                            .init(at: at(-24), outcome: "miss", result: String(localized: "没有余票")),
                            .init(at: at(0), outcome: "hit", result: String(localized: "余 4 张"))]),
            Notice(id: "n1", title: String(localized: "护照下个月到期，早于你的东京行程"),
                   body: String(localized: "日本要求入境时护照有效。加急换发大约 7 个工作日，这周约上还来得及。"),
                   weight: "urgent", topic: String(localized: "证件到期"), source: String(localized: "证件夹 · 日历"),
                   action: .init(label: String(localized: "让奶蛙帮我约"), kind: "chat", value: String(localized: "帮我查一下最近能约到的护照换发时间，要赶在东京行程之前拿到。")),
                   dueAt: at(24 * 27), taskId: nil, status: .open, createdAt: at(0), decidedAt: nil),
            Notice(id: "n2", title: String(localized: "周四 14:30 有两个会撞了"),
                   body: String(localized: "「产品评审」和「和 Lisa 1:1」都在 14:30。Lisa 那场是你发起的，挪起来容易些。"),
                   weight: "fyi", topic: String(localized: "日程冲突"), source: String(localized: "Google 日历"),
                   action: .init(label: String(localized: "挪一下 1:1"), kind: "chat", value: String(localized: "把周四和 Lisa 的 1:1 挪到 15:30。")),
                   dueAt: nil, taskId: nil, status: .open, createdAt: at(0), decidedAt: nil),
            Notice(id: "n3", title: String(localized: "「比价 AirPods」没做成"),
                   body: String(localized: "商家页面打不开，换个说法再试试。"),
                   weight: "fyi", topic: String(localized: "任务失败"), source: String(localized: "后台任务"),
                   action: .init(label: String(localized: "看看怎么回事"), kind: "task", value: "t_fail"),
                   dueAt: nil, taskId: "t_fail", status: .open, createdAt: at(-24), decidedAt: nil),
            Notice(id: "n4", title: String(localized: "房东问这个月房租什么时候转"), body: String(localized: "邮件是周二发来的，还没有回。"),
                   weight: "fyi", topic: String(localized: "邮件待回"), source: "Gmail", action: nil,
                   dueAt: nil, taskId: nil, status: .done, createdAt: at(-60), decidedAt: at(-40)),
        ]
        // `-naiwaDemoNotice n1` starts the stack at that card; `plain` shows the first one without its picture, with a failed check.
        switch UserDefaults.standard.string(forKey: "naiwaDemoNotice") {
        case "plain":
            list[0].image = nil
            list[0].checks?[1] = .init(at: at(-24), outcome: "failed", result: String(localized: "官网打不开"))
        case let id?: list = Array(list.drop { $0.id != id })
        case nil: break
        }
        all = Dictionary(uniqueKeysWithValues: list.map { ($0.id, $0) })
    }
}

/// Dates on 留意's cards. A due date may be a plain day.
enum NoticeTime {
    static func date(_ raw: String?) -> Date? {
        guard let raw else { return nil }
        return ISO8601Parser.parse(raw) ?? day(raw)
    }

    private static func day(_ raw: String) -> Date? {
        guard raw.count == 10 else { return nil }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f.date(from: raw)
    }

    static func ago(_ raw: String?) -> String {
        guard let date = date(raw) else { return "" }
        let minutes = Int(Date().timeIntervalSince(date) / 60)
        if minutes < 1 { return String(localized: "刚刚") }
        if minutes < 60 { return String(localized: "\(minutes) 分钟前") }
        if Calendar.current.isDateInToday(date) { return String(localized: "\(minutes / 60) 小时前") }
        return ISO8601Parser.dayTime(ISO8601DateFormatter().string(from: date))
    }

    /// When a card went up: "今天 10:00".
    static func moment(_ raw: String) -> String { date(raw).map(ISO8601Parser.dayAndTime) ?? "" }

    /// 今天, 昨天, 周三, or 12月20日 from a week ago on.
    static func dayName(_ date: Date) -> String {
        let calendar = Calendar.current
        if calendar.isDateInToday(date) { return String(localized: "今天") }
        if calendar.isDateInYesterday(date) { return String(localized: "昨天") }
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: calendar.startOfDay(for: Date())).day ?? 0
        return (2 ..< 7).contains(days) ? date.formatted(.dateTime.weekday(.abbreviated)) : monthDay(date)
    }

    /// A label per check: its day, or its time when several share a day.
    static func labels(_ checks: [Notice.Check]) -> [String] {
        let days = checks.map { date($0.at).map(dayName) ?? "" }
        return zip(checks, days).map { check, day in
            guard days.filter({ $0 == day }).count > 1, let date = date(check.at) else { return day }
            return Calendar.current.isDateInToday(date) ? clock(date) : "\(day) \(clock(date))"
        }
    }

    /// 你让我每天看一次
    static func asked(_ routine: Notice.Origin) -> String {
        guard routine.watch != nil else { return String(localized: "定时任务「\(routine.name)」") }
        let minutes = routine.intervalMinutes
        switch minutes {
        case 60: return String(localized: "你让我每小时看一次")
        case 1440: return String(localized: "你让我每天看一次")
        case 10080: return String(localized: "你让我每周看一次")
        case let m where m % 1440 == 0: return String(localized: "你让我每 \(m / 1440) 天看一次")
        case let m where m % 60 == 0: return String(localized: "你让我每 \(m / 60) 小时看一次")
        default: return String(localized: "你让我每 \(minutes) 分钟看一次")
        }
    }

    /// When the last patrol was: "奶蛙 今天 08:30 看过一遍" / "奶蛙 12月20日 18:00 看过一遍".
    static func checked(_ raw: String?) -> String? {
        guard let date = date(raw) else { return nil }
        let time = clock(date)
        if Calendar.current.isDateInToday(date) { return String(localized: "奶蛙 今天 \(time) 看过一遍") }
        if Calendar.current.isDateInYesterday(date) { return String(localized: "奶蛙 昨天 \(time) 看过一遍") }
        return String(localized: "奶蛙 \(monthDay(date)) \(time) 看过一遍")
    }

    private static func clock(_ date: Date) -> String { date.formatted(date: .omitted, time: .shortened) }
    private static func monthDay(_ date: Date) -> String { date.formatted(.dateTime.month().day()) }

    static func due(_ raw: String?) -> (text: String, late: Bool)? {
        guard let raw, let date = date(raw) else { return nil }
        let calendar = Calendar.current
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: Date()), to: calendar.startOfDay(for: date)).day ?? 0
        // A plain day, or midnight, has no time worth showing.
        let plainDay = raw.count == 10
        let late = plainDay ? days < 0 : date < Date()
        let parts = calendar.dateComponents([.hour, .minute], from: date)
        if plainDay || (parts.hour == 0 && parts.minute == 0) {
            let text = switch (days, late) {
            case (0, false): String(localized: "今天 截止")
            case (1, _): String(localized: "明天 截止")
            case (2, _): String(localized: "后天 截止")
            case (0, true): String(localized: "今天 已过期")
            case (-1, _): String(localized: "昨天 已过期")
            case (_, false): String(localized: "\(monthDay(date)) 截止")
            case (_, true): String(localized: "\(monthDay(date)) 已过期")
            }
            return (text, late)
        }
        let time = clock(date)
        let text = switch (days, late) {
        case (0, false): String(localized: "今天 \(time) 截止")
        case (1, _): String(localized: "明天 \(time) 截止")
        case (2, _): String(localized: "后天 \(time) 截止")
        case (0, true): String(localized: "今天 \(time) 已过期")
        case (-1, _): String(localized: "昨天 \(time) 已过期")
        case (_, false): String(localized: "\(monthDay(date)) \(time) 截止")
        case (_, true): String(localized: "\(monthDay(date)) \(time) 已过期")
        }
        return (text, late)
    }
}
