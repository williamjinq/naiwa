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

    var isUrgent: Bool { weight == "urgent" }
}

/// The patrol: Naiwa's quiet look through calendar, mail, reminders and spaces.
struct NoticeScan: Codable, Hashable {
    enum Every: String, Codable, CaseIterable {
        case daily, fourHours = "4h", off

        var title: String {
            switch self {
            case .daily: return "每天一次"
            case .fourHours: return "每 4 小时一次"
            case .off: return "关闭"
            }
        }
    }

    var every: Every
    var running: Bool
    var lastAt: String?
    var error: String?
}

/// 留意's notices for the signed-in account: loaded from the Mac, kept live over the chat's WebSocket, and cached
/// so they're there offline. Approvals and waiting tasks aren't here; they live in AgentStore.
@MainActor @Observable
final class NoticeStore {
    static let shared = NoticeStore()

    private(set) var scan: NoticeScan?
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

    /// Urgent first, then what's due soonest, then newest.
    var open: [Notice] {
        shown.filter { $0.status == .open }.sorted { a, b in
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
            #if DEBUG
            if store.isDemo { return loadDemo() }
            #endif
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
        struct Payload: Decodable { let notices: [Notice]; let handled: [Notice]; let scan: NoticeScan }
        do {
            let payload: Payload = try await agent.client.send(try agent.client.makeRequest(path: "/api/notices"))
            guard run == generation else { return true }
            loadError = nil
            unsupported = false
            loaded = true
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

    /// Asks for a patrol now; it runs on the Mac and its cards arrive live.
    func scanNow() async -> String? {
        guard let agent, !isScanning else { return nil }
        isScanning = true
        defer { isScanning = false }
        #if DEBUG
        if agent.isDemo {
            try? await Task.sleep(for: .seconds(1.5))
            scan?.lastAt = ISO8601DateFormatter().string(from: Date())
            return nil
        }
        #endif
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

    #if DEBUG
    private func loadDemo() {
        loaded = true
        func at(_ hours: Double) -> String { ISO8601DateFormatter().string(from: Date().addingTimeInterval(hours * 3600)) }
        scan = NoticeScan(every: .daily, running: false, lastAt: at(-1.2), error: nil)
        guard UserDefaults.standard.string(forKey: "naiwaDemo") != "empty" else { return }
        let list = [
            Notice(id: "n1", title: "护照 1 月 20 日到期，早于你的东京行程",
                   body: "日本要求入境时护照有效。加急换发大约 7 个工作日，这周约上还来得及。",
                   weight: "urgent", topic: "证件到期", source: "证件夹 · 日历",
                   action: .init(label: "让奶蛙帮我约", kind: "chat", value: "帮我查一下最近能约到的护照换发时间，要赶在东京行程之前拿到。"),
                   dueAt: at(24 * 9), taskId: nil, status: .open, createdAt: at(-1.2), decidedAt: nil),
            Notice(id: "n2", title: "周四 14:30 有两个会撞了",
                   body: "「产品评审」和「和 Lisa 1:1」都在 14:30。Lisa 那场是你发起的，挪起来容易些。",
                   weight: "fyi", topic: "日程冲突", source: "Google 日历",
                   action: .init(label: "挪一下 1:1", kind: "chat", value: "把周四和 Lisa 的 1:1 挪到 15:30。"),
                   dueAt: nil, taskId: nil, status: .open, createdAt: at(-1.2), decidedAt: nil),
            Notice(id: "n3", title: "「比价 AirPods」没做成",
                   body: "商家页面打不开，换个说法再试试。",
                   weight: "fyi", topic: "任务失败", source: "后台任务",
                   action: .init(label: "看看怎么回事", kind: "task", value: "t_fail"),
                   dueAt: nil, taskId: "t_fail", status: .open, createdAt: at(-24), decidedAt: nil),
            Notice(id: "n4", title: "房东问 12 月房租什么时候转", body: "邮件是周二发来的，还没有回。",
                   weight: "fyi", topic: "邮件待回", source: "Gmail", action: nil,
                   dueAt: nil, taskId: nil, status: .done, createdAt: at(-60), decidedAt: at(-40)),
        ]
        all = Dictionary(uniqueKeysWithValues: list.map { ($0.id, $0) })
    }
    #endif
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
        if minutes < 1 { return "刚刚" }
        if minutes < 60 { return "\(minutes) 分钟前" }
        if Calendar.current.isDateInToday(date) { return "\(minutes / 60) 小时前" }
        return ISO8601Parser.dayTime(ISO8601DateFormatter().string(from: date))
    }

    /// "今天 08:30" / "昨天 18:00" / "12月20日 18:00".
    static func moment(_ raw: String?) -> String? {
        guard let raw, let date = date(raw) else { return nil }
        return (Calendar.current.isDateInToday(date) ? "今天 " : "") + ISO8601Parser.dayTime(raw)
    }

    static func due(_ raw: String?) -> (text: String, late: Bool)? {
        guard let raw, let date = date(raw) else { return nil }
        let calendar = Calendar.current
        let plainDay = raw.count == 10
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: Date()), to: calendar.startOfDay(for: date)).day ?? 0
        let late = plainDay ? days < 0 : date < Date()
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "M月d日"
        var text = switch days {
        case 0: "今天"
        case 1: "明天"
        case 2: "后天"
        case -1: "昨天"
        default: f.string(from: date)
        }
        f.dateFormat = "HH:mm"
        let time = f.string(from: date)
        if !plainDay, time != "00:00" { text += " " + time }
        return (late ? "\(text) 已过期" : "\(text) 截止", late)
    }
}
