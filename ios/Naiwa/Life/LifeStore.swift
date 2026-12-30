import SwiftUI
import CryptoKit

/// Something worth keeping or reading: a saved note or link, an RSS article, or a routine's report.
struct Pick: Identifiable, Codable, Hashable {
    var id: String
    var title: String
    var note: String
    var topic: String
    var minutes = 30
    var date = Date()
    var source: String?
    var photo: String?
    var sourceFeed: String?
    var place: String?
    var intent: String?
    var emoji: String?

    var link: URL? { URL(web: source) }

    var isReport: Bool { id.hasPrefix("run:") }
    var shareText: String { [title, note, source].compactMap { $0 }.joined(separator: "\n") }

    /// First few lines of the body with Markdown markers stripped, for cards and rows.
    var preview: String {
        note.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !$0.hasPrefix("```") && !$0.allSatisfy { $0 == "-" || $0 == "*" } }
            .map {
                $0.replacingOccurrences(of: "^(#+|[-*•]|[0-9]+[.、])\\s*", with: "", options: .regularExpression)
                    .replacingOccurrences(of: "**", with: "")
                    .replacingOccurrences(of: "\\[([^\\]]+)\\]\\([^)]+\\)", with: "$1", options: .regularExpression)
            }
            .prefix(4)
            .joined(separator: " ")
    }
}

extension URL {
    /// An http(s) address, or nil for anything else.
    init?(web address: String?) {
        guard let address, let url = URL(string: address), ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { return nil }
        self = url
    }
}

struct StepItem: Identifiable, Codable, Hashable {
    var id = UUID()
    var pick: Pick
    var done = false
    var notes = ""
}

struct Room: Identifiable, Codable, Hashable {
    var id = UUID()
    var name: String
    var kind: String
    var steps: [StepItem]
    var date = Date()
    var complete: Int { steps.filter(\.done).count }
    var image: String { Self.types.first { $0.0 == kind }?.1 ?? "checklist" }
    static let types = [
        ("清单", "checklist"),
        ("行程", "map"),
        ("学习", "pencil.and.scribble"),
        ("心愿", "heart"),
    ]
}

struct LifeData: Codable {
    var saved: [Pick] = []
    var rooms: [Room] = []
    var feeds: [String] = []
    var articles: [Pick] = []
    /// Discover items the user dismissed, with when.
    var hidden: [String: Date] = [:]
    /// Discover items the user liked (swiped right), with when. Optional so older files still decode.
    var liked: [String: Date]?
    var lastRead = Date.distantPast
}

/// Favorites, spaces and RSS for one account, kept on this device. The Mac gets a copy of the favorites (`syncSaved`).
@MainActor @Observable final class LifeStore {
    var data: LifeData { didSet { persist() } }
    @ObservationIgnored private let cache = NSCache<NSString, UIImage>()
    @ObservationIgnored private var writable = true
    var tab = 0
    var notice: String?
    /// Text handed to the chat composer from elsewhere in the app.
    var draft = ""
    var importPick: Pick?
    let folder: URL
    private var file: URL { folder.appendingPathComponent("life.json") }

    private static func folder(for account: String) -> URL {
        let key = SHA256.hash(data: Data(account.utf8)).map { String(format: "%02x", $0) }.joined()
        return URL.applicationSupportDirectory.appendingPathComponent("Life/" + key)
    }

    /// Moving to another server gives the user a new account id: copy their things there, unless it already has some.
    static func carryOver(from old: String, to new: String) {
        let files = FileManager.default
        let source = folder(for: old), target = folder(for: new)
        guard old != new, files.fileExists(atPath: source.appendingPathComponent("life.json").path),
              !files.fileExists(atPath: target.appendingPathComponent("life.json").path) else { return }
        try? files.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? files.removeItem(at: target) // an empty folder from an earlier launch
        try? files.copyItem(at: source, to: target)
    }

    init(account: String) {
        folder = Self.folder(for: account)
        let file = folder.appendingPathComponent("life.json")
        data = LifeData()
        cache.totalCostLimit = 32 * 1024 * 1024
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            if FileManager.default.fileExists(atPath: file.path) {
                data = try JSONDecoder().decode(LifeData.self, from: Data(contentsOf: file))
            }
        } catch {
            writable = false
            notice = String(localized: "暂时无法读取本机内容，已保留原文件。本次修改不会保存。")
        }
    }

    private func persist() {
        guard writable else { return }
        do {
            try JSONEncoder().encode(data).write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        } catch { notice = String(localized: "保存失败，\(error.localizedDescription)") }
    }

    func photo(_ image: UIImage) throws -> String {
        let path = UUID().uuidString + ".jpg"
        let scale = min(1, 1500 / max(image.size.width, image.size.height))
        let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let jpeg = UIGraphicsImageRenderer(size: size, format: format)
            .jpegData(withCompressionQuality: 0.82) { _ in image.draw(in: CGRect(origin: .zero, size: size)) }
        try jpeg.write(to: folder.appendingPathComponent(path), options: .completeFileProtectionUntilFirstUserAuthentication)
        return path
    }

    func image(_ path: String?) -> UIImage? {
        guard let path, !path.contains("/") else { return nil }
        if let image = cache.object(forKey: path as NSString) { return image }
        // Saved photos live in the account folder; demo covers are bundled assets.
        guard let image = UIImage(contentsOfFile: folder.appendingPathComponent(path).path) ?? UIImage(named: path) else { return nil }
        cache.setObject(image, forKey: path as NSString, cost: Int(image.size.width * image.size.height) * 4)
        return image
    }

    func saved(_ p: Pick) -> Bool { data.saved.contains { $0.id == p.id } }

    func save(_ p: Pick) {
        var copy = p
        copy.date = Date()
        var updated = data
        updated.saved.removeAll { $0.id == p.id }
        updated.saved.insert(copy, at: 0)
        data = updated
    }

    func toggleSaved(_ p: Pick) {
        if saved(p) { data.saved.removeAll { $0.id == p.id } } else { save(p) }
    }

    /// Sends the favorites to the Mac, so Naiwa can suggest from them. This phone's copy is the real one: nothing comes
    /// back. Keeps trying while the Mac is away; one that doesn't know about favorites (older) is left alone.
    func syncSaved(_ store: AgentStore) async {
        // An unreadable file looks like an empty list, which would wipe the Mac's copy.
        guard writable, store.isAuthenticated, !store.isDemo, MacLink.shared.isPaired else { return }
        try? await Task.sleep(for: .seconds(1)) // several quick changes go as one
        while !Task.isCancelled {
            do { return try await store.client.putSaved(data.saved) } catch CloudClientError.httpError(let code, _) where (400..<500).contains(code) {
                return
            } catch CloudClientError.unauthorized { return } catch {}
            try? await Task.sleep(for: .seconds(60))
        }
    }

    func hide(_ p: Pick) { data.hidden[p.id] = Date() }

    func liked(_ p: Pick) -> Bool { data.liked?[p.id] != nil }

    func setLiked(_ p: Pick, _ on: Bool) {
        var likes = data.liked ?? [:]
        likes[p.id] = on ? Date() : nil
        data.liked = likes
    }

    /// Switches to the 空间 tab with this space open.
    func openSpace(_ id: String) {
        SpaceStore.shared.open(id: id)
        tab = 1
    }

    /// Hands text to the chat composer and switches to the chat tab.
    func discuss(_ text: String) {
        draft = text
        tab = 0
    }

    /// What a routine answers when there's nothing new, in either language (see RoutineEditor's preset).
    private static let quiet: Set = ["暂无变化", "No changes", "No changes."]

    /// Reports from recurring routines in the last two weeks. One-time reminders stay in chat.
    func reports(_ runs: [RoutineRun], routines: [Routine]) -> [Pick] {
        let reminders = Set(routines.filter(\.isOneTime).map(\.id))
        return runs.compactMap { run -> Pick? in
            let output = run.output.trimmingCharacters(in: .whitespacesAndNewlines)
            // A routine that waits for something has nothing to report until it's there.
            if let check = run.check, check.outcome != "hit" { return nil }
            guard run.status == "completed", !reminders.contains(run.routineId), !output.isEmpty, !Self.quiet.contains(output),
                  let started = ISO8601Parser.parse(run.startedAt),
                  Date().timeIntervalSince(started) < 14 * 86400 else { return nil }
            let id = "run:" + run.id
            guard data.hidden[id] == nil else { return nil }
            return Pick(id: id, title: run.routineName, note: output, topic: "订阅", minutes: 5, date: started,
                        emoji: run.emoji.isEmpty ? nil : run.emoji)
        }
        .sorted { $0.date > $1.date }
    }

    /// RSS articles from the last 30 days, newest first.
    var freshArticles: [Pick] {
        data.articles
            .filter { Date().timeIntervalSince($0.date) < 30 * 86400 && data.hidden[$0.id] == nil }
            .sorted { $0.date > $1.date }
    }
}
