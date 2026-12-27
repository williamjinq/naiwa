import Foundation
import Network
import Observation
import UIKit

/// What a pairing QR code (or `naiwa://pair` link) carries: a one-time code and where the Mac can be reached.
struct PairInvite: Identifiable, Equatable {
    var code: String
    var name: String?
    /// Base URLs, best first.
    var urls: [String]
    var id: String { code + urls.joined() }

    init?(code: String, name: String? = nil, urls: [String]) {
        let clean = code.uppercased().filter { $0.isLetter || $0.isNumber }
        var seen = Set<String>()
        let usable = urls.compactMap(MacAddress.normalize).filter { seen.insert($0).inserted }
        guard !clean.isEmpty, !usable.isEmpty else { return nil }
        self.code = clean
        self.name = name.flatMap { $0.isEmpty ? nil : String($0.prefix(60)) }
        self.urls = Array(usable.prefix(8))
    }

    /// `naiwa://pair?code=…&name=…&u=…&u=…`
    init?(link: URL) {
        guard link.scheme?.lowercased() == "naiwa", link.host()?.lowercased() == "pair",
              let items = URLComponents(url: link, resolvingAgainstBaseURL: false)?.queryItems,
              let code = items.first(where: { $0.name == "code" })?.value
        else { return nil }
        self.init(code: code, name: items.first { $0.name == "name" }?.value, urls: items.filter { $0.name == "u" }.compactMap(\.value))
    }

    init?(text: String) {
        guard let url = URL(string: text.trimmingCharacters(in: .whitespacesAndNewlines)) else { return nil }
        self.init(link: url)
    }
}

/// Addresses of a Mac running Naiwa.
enum MacAddress {
    static let port = 8787

    /// A base URL we're willing to talk to: https anywhere, plain http only on private networks.
    static func normalize(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard let c = URLComponents(string: trimmed), let scheme = c.scheme?.lowercased(), let host = c.host?.lowercased(), !host.isEmpty,
              c.user == nil, c.password == nil,
              scheme == "https" || (scheme == "http" && isPrivate(host))
        else { return nil }
        return "\(scheme)://\(host)" + (c.port.map { ":\($0)" } ?? "")
    }

    /// What someone may type: "macmini.local", "100.88.1.2", "mac.tail1234.ts.net", or a full URL.
    static func candidates(typed raw: String) -> [String] {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return [] }
        if text.contains("://") { return [normalize(text)].compactMap { $0 } }
        guard let c = URLComponents(string: "http://" + text), var host = c.host?.lowercased(), !host.isEmpty else { return [] }
        if !host.contains("."), !host.contains(":") { host += ".local" }
        let port = c.port ?? Self.port
        if host.hasSuffix(".ts.net") {
            return ["https://\(host)" + (c.port.map { ":\($0)" } ?? ""), "http://\(host):\(port)"]
        }
        if isPrivate(host) { return ["http://\(host):\(port)"] }
        return ["https://\(host)" + (c.port.map { ":\($0)" } ?? "")]
    }

    static func isPrivate(_ host: String) -> Bool {
        if host == "localhost" || host.hasSuffix(".local") || host.hasSuffix(".ts.net") { return true }
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        let parts = labels.compactMap { UInt8($0) }
        guard parts.count == 4, labels.count == 4 else { return false }
        switch (parts[0], parts[1]) {
        case (10, _), (127, _), (192, 168), (169, 254): return true
        case (172, 16...31): return true
        case (100, 64...127): return true // Tailscale
        default: return false
        }
    }

    /// "192.168.1.4:8787" with how it gets there, for the My Mac page.
    static func describe(_ address: String) -> (host: String, route: String) {
        let url = URL(string: address)
        let host = url?.host() ?? address
        let shown = host + (url?.port.map { ":\($0)" } ?? "")
        let first = host.split(separator: ".").first.flatMap { Int($0) }
        if host.hasSuffix(".ts.net") || (first == 100 && isPrivate(host)) { return (shown, "Tailscale") }
        if isPrivate(host) { return (shown, String(localized: "同一网络")) }
        return (shown, String(localized: "公网地址"))
    }
}

/// GET /api/host. Everything is optional so a newer or older Mac still decodes.
struct MacHostInfo: Decodable, Equatable {
    struct Host: Decodable, Equatable {
        var kind: String?
        var name: String?
        var model: String?
        var os: String?
        var version: String?
        var uptimeSeconds: Double?
        var freeDiskGB: Double?
        var workspace: String?
    }
    struct Browser: Decodable, Equatable { var installed: Bool?; var ready: Bool? }
    struct Brain: Decodable, Equatable { var ready: Bool?; var provider: String?; var model: String? }

    var host: Host
    var browser: Browser?
    var addresses: [String]?
    var llm: Brain?
}

struct PairError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

/// The phone's link to the Mac Naiwa runs on: its saved addresses, whether it answers, and what it reports
/// about itself. Moves to another saved address (home Wi-Fi ⇄ Tailscale) when the current one stops answering.
@MainActor @Observable
final class MacLink {
    static let shared = MacLink()

    struct Pairing: Codable, Equatable {
        var name: String
        var addresses: [String]
        var current: String
    }

    enum Reach { case unknown, online, offline }

    private static let key = "naiwa.mac.pairing"

    private(set) var pairing: Pairing? {
        didSet {
            guard !isDemo else { return }
            UserDefaults.standard.set(pairing.flatMap { try? JSONEncoder().encode($0) }, forKey: Self.key)
        }
    }
    private(set) var reach: Reach = .unknown
    private(set) var info: MacHostInfo?
    /// The signed-in server is an old cloud one: no /api/host.
    private(set) var isLegacyCloud = false
    private(set) var isPairing = false
    /// Moving from one signed-in server to another: ContentView shows the splash instead of the welcome screen.
    private(set) var isSwitching = false
    private(set) var isChecking = false

    @ObservationIgnored private var isDemo = false
    @ObservationIgnored private var monitor: NWPathMonitor?
    @ObservationIgnored private let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.waitsForConnectivity = false
        config.httpShouldSetCookies = false
        return URLSession(configuration: config)
    }()

    var isPaired: Bool { pairing != nil }
    var name: String { info?.host.name ?? pairing?.name ?? String(localized: "我的 Mac") }

    private init() {
        if let data = UserDefaults.standard.data(forKey: Self.key) {
            pairing = try? JSONDecoder().decode(Pairing.self, from: data)
        }
    }

    // MARK: Pairing

    /// Trades the one-time code for a session and signs in to that Mac (leaving the current server, if any).
    func pair(_ invite: PairInvite, store: AgentStore) async throws {
        guard !isPairing else { return }
        isPairing = true
        defer { isPairing = false; isSwitching = false }

        var working: String?
        // The first request to the local network raises iOS's permission prompt and fails until it's answered.
        for round in 0..<4 where working == nil {
            if round > 0 { try await Task.sleep(for: .seconds(1.5)) }
            working = await firstAnswering(invite.urls, timeout: 4)
        }
        guard let base = working else {
            throw PairError(message: String(localized: "没找到这台 Mac。确认它没有睡眠、奶蛙正在运行，并且手机和它在同一 Wi-Fi，或者都开着 Tailscale。第一次连接时要允许奶蛙访问本地网络。"))
        }

        struct Reply: Decodable {
            struct Host: Decodable { var name: String? }
            let token: String
            let user: UserProfile
            var host: Host?
        }
        struct Failure: Decodable { let error: String }

        var request = URLRequest(url: URL(string: base + "/api/pair")!, timeoutInterval: 15)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(["code": invite.code, "device": UIDevice.current.name])
        let data: Data, response: URLResponse
        do { (data, response) = try await session.data(for: request) } catch {
            throw PairError(message: String(localized: "连接中断了，再试一次。如果提示配对码失效，在 Mac 上重新生成一个。"))
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200...299).contains(status) else {
            if status == 404 { throw PairError(message: String(localized: "这个地址上的奶蛙不支持扫码配对，先在 Mac 上更新它。")) }
            let reason = (try? JSONDecoder().decode(Failure.self, from: data))?.error
            throw PairError(message: reason ?? String(localized: "配对没有成功（\(status)），在 Mac 上重新生成一个配对码再试。"))
        }
        guard let reply = try? JSONDecoder().decode(Reply.self, from: data) else {
            throw PairError(message: String(localized: "Mac 的回复读不懂，两边的奶蛙版本可能不一致。"))
        }

        if store.isDemo {
            isSwitching = true
            await leaveDemo(store)
        } else if let previous = store.currentUser?.id {
            isSwitching = true
            // Favorites and spaces live on the phone per account: bring them along.
            LifeStore.carryOver(from: previous, to: reply.user.id)
            await signOut(store)
        }
        info = nil
        isLegacyCloud = false
        pairing = Pairing(name: reply.host?.name ?? invite.name ?? String(localized: "我的 Mac"), addresses: invite.urls, current: base)
        reach = .online
        await store.adoptPairedSession(serverURL: base, token: reply.token, user: reply.user)
        Task { await refreshInfo(store) }
    }

    /// Signs this phone out of the Mac and forgets it.
    func disconnect(_ store: AgentStore) async {
        if store.isDemo { return await leaveDemo(store) }
        await signOut(store)
        forget()
    }

    func forget() {
        pairing = nil
        info = nil
        isLegacyCloud = false
        reach = .unknown
    }

    /// Telling the server is a courtesy: when it doesn't answer, sign out here anyway after a moment.
    private func signOut(_ store: AgentStore) async {
        let work = Task { await store.signOut() }
        let limit = Task { try? await Task.sleep(for: .seconds(reach == .offline ? 0.3 : 3)); work.cancel() }
        await work.value
        limit.cancel()
    }

    // MARK: Reachability

    /// Checks the address in use and moves to another saved one if it doesn't answer.
    func ensureReachable(_ store: AgentStore) async {
        guard var p = pairing, !isDemo, !isPairing, !isChecking else { return }
        isChecking = true
        defer { isChecking = false }
        let order = [p.current] + p.addresses.filter { $0 != p.current }
        let found = await firstAnswering(order, timeout: 2.5)
        // Re-paired or disconnected meanwhile.
        guard pairing == p, !isPairing else { return }
        guard let found else { reach = .offline; return }
        if found != p.current {
            p.current = found
            pairing = p
            store.disconnectLiveEvents()
        }
        if store.serverURL != found { store.serverURL = found }
        reach = .online
    }

    /// Reloads what the Mac says about itself (and any addresses it gained since pairing).
    func refreshInfo(_ store: AgentStore) async {
        guard store.isAuthenticated, !isDemo, !store.isDemo else { return }
        let base = store.serverURL
        guard let url = URL(string: base.trimmingCharacters(in: CharacterSet(charactersIn: "/")) + "/api/host") else { return }
        var request = URLRequest(url: url, timeoutInterval: 8)
        request.setValue("Bearer \(store.sessionToken)", forHTTPHeaderField: "Authorization")
        guard let (data, response) = try? await session.data(for: request) else {
            if !isPaired { reach = .offline }
            return
        }
        guard base == store.serverURL else { return }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status == 404 {
            isLegacyCloud = true
            reach = .online
            return
        }
        guard status == 200, let fresh = try? JSONDecoder().decode(MacHostInfo.self, from: data) else { return }
        reach = .online
        info = fresh
        isLegacyCloud = fresh.host.kind == "cloud"
        guard var p = pairing else { return }
        if let name = fresh.host.name, !name.isEmpty { p.name = name }
        var seen = Set<String>()
        p.addresses = Array(((fresh.addresses ?? []).compactMap(MacAddress.normalize) + p.addresses)
            .filter { seen.insert($0).inserted }.prefix(10))
        if p != pairing { pairing = p }
    }

    /// Back in front, or on another network: find the Mac again, then catch up.
    func recheck(_ store: AgentStore) async {
        await ensureReachable(store)
        await store.resumeFromBackground()
        await refreshInfo(store)
    }

    /// Rechecks when the phone changes networks while the app is open.
    func watchNetwork(_ store: AgentStore) {
        guard monitor == nil else { return }
        let monitor = NWPathMonitor()
        self.monitor = monitor
        var first = true
        monitor.pathUpdateHandler = { [weak self, weak store] path in
            let usable = path.status == .satisfied
            MainActor.assumeIsolated {
                if first { first = false; return }
                guard let self, let store, self.isPaired, store.isAuthenticated,
                      UIApplication.shared.applicationState == .active else { return }
                guard usable else { self.reach = .offline; return }
                Task { await self.recheck(store) }
            }
        }
        monitor.start(queue: .main)
    }

    /// Asks every address at once; the winner is the earliest in the list that answers as Naiwa.
    private func firstAnswering(_ urls: [String], timeout: TimeInterval) async -> String? {
        let session = session
        let probes = urls.map { base in
            Task { await Self.answers(base, session: session, timeout: timeout) }
        }
        defer { probes.forEach { $0.cancel() } }
        for (base, probe) in zip(urls, probes) where await probe.value { return base }
        return nil
    }

    private nonisolated static func answers(_ base: String, session: URLSession, timeout: TimeInterval) async -> Bool {
        struct Health: Decodable { let ok: Bool; let service: String? }
        guard let url = URL(string: base + "/health") else { return false }
        var request = URLRequest(url: url, timeoutInterval: timeout)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        guard let (data, response) = try? await session.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let health = try? JSONDecoder().decode(Health.self, from: data) else { return false }
        return health.ok && (health.service ?? "").hasPrefix("naiwa")
    }

    /// The demo from the welcome screen: a canned Mac and canned data, gone at the next launch.
    func startDemo(_ store: AgentStore) {
        loadDemo()
        store.authError = nil
        store.loadDemo("tour")
    }

    func leaveDemo(_ store: AgentStore) async {
        await store.signOut()
        isDemo = false
        forget()
    }

    /// Canned Mac, for the demo and for screenshots (`-naiwaMacOffline 1` for the offline state).
    func loadDemo() {
        isDemo = true
        pairing = Pairing(name: "Mac mini", addresses: ["http://mac-mini.local:8787", "http://100.101.102.103:8787"], current: "http://mac-mini.local:8787")
        reach = UserDefaults.standard.bool(forKey: "naiwaMacOffline") ? .offline : .online
        info = MacHostInfo(
            host: .init(kind: "mac", name: "Mac mini", model: "Mac mini (M1, 2020)", os: "macOS 27.2", version: "0.5.0",
                        uptimeSeconds: 6 * 86400 + 5 * 3600, freeDiskGB: 182, workspace: "~/Naiwa"),
            browser: .init(installed: true, ready: true),
            addresses: nil,
            llm: .init(ready: true, provider: "anthropic", model: "claude-opus-5-6")
        )
    }
}
