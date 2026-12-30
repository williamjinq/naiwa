import CryptoKit
import SwiftUI

/// The account's spaces. The Mac holds them; this keeps a copy on disk so they open (and take edits) offline:
/// edits apply here at once, wait in a queue, and go to the Mac in order.
@MainActor @Observable
final class SpaceStore {
    static let shared = SpaceStore()

    /// A background task making a space, or changing one (`spaceID`). Started here or from chat.
    struct Build: Identifiable {
        let task: AgentTask
        let spaceID: String?
        var id: String { task.id }

        /// The task's brief opens with `[build_space]` or `[build_space:<spaceId>]`.
        init?(_ task: AgentTask) {
            let mark = task.brief.prefix { $0 != "\n" }.trimmingCharacters(in: .whitespaces)
            guard mark.hasPrefix("[build_space"), mark.hasSuffix("]") else { return nil }
            self.task = task
            let id = mark.dropFirst("[build_space".count).dropLast()
            spaceID = id.hasPrefix(":") ? String(id.dropFirst()) : nil
        }
    }

    struct Queued: Codable, Hashable { var spaceID: String; var patch: SpacePatch }

    private struct Disk: Codable {
        var spaces: [Space] = []
        var queue: [Queued] = []
        /// What was asked for, by task id: a failed one is tried again with the same words.
        var prompts: [String: String] = [:]
        /// Failed builds the user put away.
        var dismissed: Set<String> = []
    }

    private(set) var spaces: [Space] = []
    /// False until the disk copy or the Mac's list is in.
    private(set) var loaded = false
    /// Why the last refresh failed; nil when it worked.
    private(set) var offline: String?
    /// A space to show as soon as the 空间 tab is up; the tab clears it.
    var requested: String?
    /// Bumped per space when its data changed somewhere other than its open page.
    private(set) var outsideEdits: [String: Int] = [:]
    /// Bumped per space when its page (not just its data) may have changed.
    private(set) var pageChecks: [String: Int] = [:]

    private var dismissed: Set<String> = []
    @ObservationIgnored private var prompts: [String: String] = [:]
    @ObservationIgnored private var queue: [Queued] = []
    @ObservationIgnored private weak var agent: AgentStore?
    @ObservationIgnored private var account: String?
    @ObservationIgnored private var folder: URL?
    @ObservationIgnored private var draining = false
    @ObservationIgnored private var inFlight: String?
    /// The Mac's news about a space whose own patch is on the way: settled when the answer is in.
    @ObservationIgnored private var deferred: [String: Space] = [:]
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    @ObservationIgnored private var retryTask: Task<Void, Never>?
    @ObservationIgnored private var migrating = false

    func open(id: String) { requested = id }

    func space(_ id: String) -> Space? { spaces.first { $0.id == id } }

    // MARK: Account

    /// Points the store at the signed-in account. Cheap to call again.
    func activate(_ store: AgentStore) {
        agent = store
        let user = store.isDemo ? "demo" : store.currentUser?.id
        guard user != account else { return }
        flush()
        retryTask?.cancel()
        account = user
        spaces = []; prompts = [:]; dismissed = []; queue = []; deferred = [:]
        loaded = false; offline = nil
        folder = nil
        SpacePhotos.shared.folder = nil
        SpacePhotos.shared.isDemo = store.isDemo
        SpacePhotos.shared.client = { [weak store] in store?.client }
        guard let user else { return }
        if store.isDemo { spaces = SpaceDemo.spaces; loaded = true; return }
        let key = SHA256.hash(data: Data(user.utf8)).map { String(format: "%02x", $0) }.joined()
        let dir = URL.applicationSupportDirectory.appendingPathComponent("Spaces/" + key)
        try? FileManager.default.createDirectory(at: dir.appendingPathComponent("pages"), withIntermediateDirectories: true)
        folder = dir
        SpacePhotos.shared.folder = dir.appendingPathComponent("photos")
        if let data = try? Data(contentsOf: dir.appendingPathComponent("spaces.json")), let disk = try? JSONDecoder().decode(Disk.self, from: data) {
            spaces = disk.spaces; queue = disk.queue; prompts = disk.prompts; dismissed = disk.dismissed
            loaded = !spaces.isEmpty
        }
    }

    private var isDemo: Bool { agent?.isDemo ?? false }

    func refresh() async {
        guard let agent, agent.isAuthenticated, !isDemo, let user = account else { return }
        await drain()
        do {
            let list = try await agent.client.fetchSpaces()
            guard user == account else { return }
            offline = nil
            loaded = true
            let ids = Set(list.map(\.id))
            for gone in spaces where !ids.contains(gone.id) { removePage(gone.id) }
            for space in list { merge(space) }
            spaces.removeAll { !ids.contains($0.id) }
            sort()
            save()
            prunePhotos()
        } catch {
            guard user == account, !(error is CancellationError), (error as? URLError)?.code != .cancelled else { return }
            offline = FriendlyError.message(for: error)
        }
    }

    /// A `space` / `space_deleted` event from the Mac.
    func handle(_ data: Data) {
        struct Event: Decodable { let type: String; let space: Space?; let id: String? }
        guard account != nil, let event = try? JSONDecoder().decode(Event.self, from: data) else { return }
        if event.type == "space_deleted", let id = event.id {
            forget(id)
        } else if let space = event.space {
            merge(space)
            sort()
            save()
        }
    }

    /// Takes the Mac's copy, keeping edits it hasn't seen yet on top.
    private func merge(_ incoming: Space) {
        if inFlight == incoming.id {
            if incoming.rev >= deferred[incoming.id]?.rev ?? 0 { deferred[incoming.id] = incoming }
            return
        }
        guard let i = spaces.firstIndex(where: { $0.id == incoming.id }) else {
            spaces.insert(incoming, at: 0)
            return
        }
        let old = spaces[i]
        guard incoming.rev >= old.rev else { return }
        var next = incoming
        for waiting in queue where waiting.spaceID == next.id { Self.apply(waiting.patch, to: &next) }
        spaces[i] = next
        if next.data != old.data { outsideEdits[next.id, default: 0] += 1 }
        if incoming.rev > old.rev { pageChecks[next.id, default: 0] += 1 }
    }

    private static func apply(_ patch: SpacePatch, to space: inout Space) {
        if let title = patch.title { space.title = title }
        if let summary = patch.summary { space.summary = summary }
        for op in patch.ops ?? [] { space.data = op.applied(to: space.data) }
    }

    private func sort() { spaces.sort { $0.updatedAt > $1.updatedAt } }

    // MARK: Edits

    /// Applies a change now and sends it when the Mac is there.
    func edit(_ id: String, ops: [SpaceOp]? = nil, title: String? = nil, summary: String? = nil) {
        guard let i = spaces.firstIndex(where: { $0.id == id }) else { return }
        let summary = summary == spaces[i].summary ? nil : summary
        guard ops?.isEmpty == false || title != nil || summary != nil else { return }
        let patch = SpacePatch(title: title, summary: summary, ops: ops)
        Self.apply(patch, to: &spaces[i])
        guard !isDemo else { return }
        queue.append(Queued(spaceID: id, patch: patch))
        save()
        Task { await drain() }
    }

    /// Sends waiting edits, oldest first, one at a time.
    private func drain() async {
        guard !draining, let agent, agent.isAuthenticated, !isDemo else { return }
        draining = true
        defer { draining = false; inFlight = nil }
        let user = account
        while let next = queue.first {
            inFlight = next.spaceID
            do {
                let answer = try await agent.client.patchSpace(next.spaceID, next.patch)
                guard user == account else { return }
                finishFirst(with: answer)
                offline = nil
            } catch {
                guard user == account else { return }
                if case CloudClientError.httpError(let code, _) = error, (400..<500).contains(code), code != 408, code != 429 {
                    // The Mac won't ever take this one (the space is gone, or it no longer fits): go back to its copy.
                    let id = next.spaceID
                    finishFirst(with: nil)
                    if let fresh = try? await agent.client.fetchSpace(id), user == account {
                        if let i = spaces.firstIndex(where: { $0.id == id }) { spaces[i].rev = 0 }
                        merge(fresh.space)
                    }
                    continue
                }
                retryLater()
                return
            }
        }
    }

    private func finishFirst(with answer: Space?) {
        let id = queue.removeFirst().spaceID
        inFlight = nil
        let news = [answer, deferred.removeValue(forKey: id)].compactMap { $0 }.max { $0.rev < $1.rev }
        // Our own patch: only its data and rev move, so an open page isn't asked to look for a new layout.
        if let news {
            let checks = pageChecks[id]
            merge(news)
            if news.rev == answer?.rev { pageChecks[id] = checks }
        }
        save()
    }

    private func retryLater() {
        retryTask?.cancel()
        retryTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(8))
            guard !Task.isCancelled else { return }
            await self?.drain()
        }
    }

    // MARK: Making, changing, deleting (these need the Mac)

    /// Hands the job to a background task. Throws a message for people.
    func build(_ prompt: String, spaceID: String? = nil) async throws {
        guard let agent, !isDemo else { throw CloudClientError.httpError(0, String(localized: "演示模式里不能新建")) }
        let task = try await agent.client.buildSpace(prompt: prompt, spaceID: spaceID)
        agent.upsertTask(task)
        if let spaceID { builds.filter { $0.spaceID == spaceID && !$0.task.isActive }.forEach { dismissed.insert($0.id) } }
        prompts[task.id] = prompt
        save()
    }

    /// Being made now, or failed in the last three days and not put away.
    var builds: [Build] {
        (agent?.tasks ?? []).compactMap { task in
            guard let build = Build(agent?.display(task) ?? task) else { return nil }
            // Its space is already here; the task is only writing its report.
            if spaces.contains(where: { $0.taskId == task.id }) { return nil }
            if task.isActive { return build }
            guard task.status == "failed", !dismissed.contains(task.id),
                  let ended = ISO8601Parser.parse(task.finishedAt ?? task.createdAt), Date().timeIntervalSince(ended) < 3 * 86400 else { return nil }
            return build
        }
    }

    func retry(_ build: Build) async throws {
        try await self.build(prompts[build.id] ?? build.task.title, spaceID: build.spaceID)
        dismiss(build)
    }

    func dismiss(_ build: Build) {
        dismissed.insert(build.id)
        prompts[build.id] = nil
        save()
    }

    func createChecklist(title: String, symbol: String = "checklist", color: StickerColorToken = .mint, items: [JSONValue],
                         clientId: String = UUID().uuidString) async throws -> Space {
        guard let agent, !isDemo else { throw CloudClientError.httpError(0, String(localized: "演示模式里不能新建")) }
        let made = try await agent.client.createChecklist(title: title, symbol: symbol, color: color, items: items, clientId: clientId)
        merge(made.space)
        sort()
        keep(page: SpacePage(html: made.page, data: made.space.data), for: made.space.id)
        save()
        return made.space
    }

    func delete(_ id: String) async throws {
        if !isDemo, let agent {
            do { try await agent.client.deleteSpace(id) } catch CloudClientError.httpError(404, _) {}
        }
        forget(id)
    }

    private func forget(_ id: String) {
        spaces.removeAll { $0.id == id }
        queue.removeAll { $0.spaceID == id && inFlight != id }
        removePage(id)
        save()
    }

    // MARK: Pages

    func cachedPage(_ id: String) -> SpacePage? {
        if isDemo { return space(id).map { SpacePage(html: SpaceDemo.page(for: $0), data: $0.data) } }
        guard let file = pageFile(id), let data = try? Data(contentsOf: file) else { return nil }
        return try? JSONDecoder().decode(SpacePage.self, from: data)
    }

    /// The page as the Mac has it now.
    func fetchPage(_ id: String) async throws -> SpacePage {
        if isDemo, let page = cachedPage(id) { return page }
        guard let agent else { throw CloudClientError.invalidURL }
        let got = try await agent.client.fetchSpace(id)
        merge(got.space)
        let page = SpacePage(html: got.page, data: got.space.data)
        keep(page: page, for: id)
        save()
        return page
    }

    /// A photo lives as long as some space's data, page or unsent edit mentions it.
    private func prunePhotos() {
        let waiting = (try? JSONEncoder().encode(queue)).flatMap { String(data: $0, encoding: .utf8) } ?? ""
        let text = spaces.map { $0.data.json + (cachedPage($0.id)?.html ?? "") }.joined(separator: " ") + waiting
        SpacePhotos.shared.prune(keeping: Set(SpacePhotos.ids(in: text)))
    }

    private func pageFile(_ id: String) -> URL? {
        guard let folder, id.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" || $0 == "-" }) else { return nil }
        return folder.appendingPathComponent("pages/\(id).json")
    }

    private func keep(page: SpacePage, for id: String) {
        guard let file = pageFile(id), let data = try? JSONEncoder().encode(page) else { return }
        try? data.write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    private func removePage(_ id: String) {
        if let file = pageFile(id) { try? FileManager.default.removeItem(at: file) }
    }

    // MARK: Disk

    private func save() {
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(200))
            guard !Task.isCancelled else { return }
            self?.flush()
        }
    }

    /// Writes now (also when the app leaves the screen).
    func flush() {
        saveTask?.cancel()
        guard let folder, let data = try? JSONEncoder().encode(Disk(spaces: spaces, queue: queue, prompts: prompts, dismissed: dismissed)) else { return }
        try? data.write(to: folder.appendingPathComponent("spaces.json"), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    // MARK: Spaces from before they lived on the Mac

    /// Moves the phone-only rooms over, one by one; each leaves the phone only once the Mac has it.
    func migrate(_ life: LifeStore) async {
        guard !migrating, let agent, agent.isAuthenticated, !isDemo, !life.data.rooms.isEmpty else { return }
        migrating = true
        defer { migrating = false }
        let user = account
        for room in life.data.rooms.reversed() {
            do {
                _ = try await createChecklist(title: room.name.isEmpty ? room.kind : room.name, symbol: room.image, color: room.tint,
                                              items: room.steps.map(\.checklistItem), clientId: room.id.uuidString)
            } catch { return }
            guard user == account else { return }
            life.data.rooms.removeAll { $0.id == room.id }
        }
    }
}

extension Room {
    var tint: StickerColorToken {
        switch kind {
        case "行程": return .sky
        case "学习": return .lilac
        case "心愿": return .blush
        default: return .mint
        }
    }
}

extension StepItem {
    var checklistItem: JSONValue {
        let note = [notes, pick.note, pick.source ?? ""].filter { !$0.isEmpty }.joined(separator: "\n")
        return .object(["id": .string(id.uuidString), "title": .string(pick.title), "note": .string(note),
                        "place": .string(pick.place ?? ""), "done": .bool(done)])
    }
}
