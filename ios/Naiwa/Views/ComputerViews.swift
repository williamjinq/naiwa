import QuickLook
import SwiftUI
import UIKit

// MARK: - Models

/// The Mac's browser as a background task is using it (an old cloud server gives each task a sandbox instead).
struct TaskComputer: Codable, Hashable {
    /// starting | active | takeover | closed
    let status: String
    let takeoverReason: String?

    var isOpen: Bool { status != "closed" }
    var needsYou: Bool { status == "takeover" }
}

struct WorkspaceFile: Codable, Hashable, Identifiable {
    let path: String
    let size: Int
    let updatedAt: String
    let taskId: String?
    /// The chat message it was sent with, once it has been.
    var messageId: String? = nil
    var mime: String? = nil
    var id: String { path }

    init(path: String, size: Int, updatedAt: String, taskId: String?, messageId: String? = nil, mime: String? = nil) {
        self.path = path
        self.size = size
        self.updatedAt = updatedAt
        self.taskId = taskId
        self.messageId = messageId
        self.mime = mime
    }

    init(_ ref: FileRef, messageId: String? = nil) {
        self.init(path: ref.path, size: ref.size, updatedAt: "", taskId: nil, messageId: messageId, mime: ref.mime)
    }

    var ext: String { name.split(separator: ".").count > 1 ? String(name.split(separator: ".").last!).lowercased() : "" }
    /// Opens in the in-app browser (scripts run) rather than Quick Look.
    var isWebPage: Bool { ["html", "htm", "svg"].contains(ext) }

    /// A short kind label for attachment cards.
    var kindText: String {
        switch ext {
        case "html", "htm": return String(localized: "网页")
        case "md", "markdown": return "Markdown"
        case "csv", "tsv", "xlsx", "xls", "numbers": return String(localized: "表格")
        case "pdf": return "PDF"
        case "svg", "png", "jpg", "jpeg", "gif", "webp", "heic": return String(localized: "图片")
        case "ics": return String(localized: "日历")
        case "json": return "JSON"
        case "docx", "doc", "pages": return String(localized: "文档")
        case "": return String(localized: "文件")
        default: return ext.uppercased()
        }
    }

    var name: String { path.split(separator: "/").last.map(String.init) ?? path }

    var sizeText: String {
        ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file)
    }

    var symbol: String {
        switch ext {
        case "pdf": return "doc.richtext"
        case "png", "jpg", "jpeg", "gif", "webp", "heic": return "photo"
        case "csv", "xlsx", "xls", "numbers": return "tablecells"
        case "md", "txt", "docx", "doc", "pages": return "doc.text"
        case "zip", "gz", "tar": return "doc.zipper"
        case "mp3", "m4a", "wav": return "waveform"
        case "mp4", "mov": return "film"
        case "html", "htm": return "globe"
        case "ics": return "calendar"
        case "svg": return "photo"
        case "json", "py", "js", "ts", "sh", "css": return "chevron.left.forwardslash.chevron.right"
        default: return "doc"
        }
    }
}

struct SavedLogin: Codable, Hashable, Identifiable {
    let site: String
    let updatedAt: String
    var id: String { site }
}

private struct ComputerInfoPayload: Decodable {
    let computer: TaskComputer?
    let files: [WorkspaceFile]
}

// MARK: - API

/// The page behind a live frame (from the computer's browser bridge). Coordinates are page (CSS) pixels.
struct LiveFrameMeta: Decodable, Equatable {
    struct Focus: Decodable, Equatable {
        /// text | password | code | tel | email | number | search | multiline
        let kind: String
        let label: String?
        /// x, y, width, height on the page
        let rect: [Double]?
        let filled: Bool?
    }

    let url: String?
    let title: String?
    let focus: Focus?
    /// The page's width and height in CSS pixels.
    let viewport: [Double]?
    let canGoBack: Bool?
    let loading: Bool?

    var host: String? {
        guard let url, let host = URL(string: url)?.host() else { return nil }
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }

    var isSecure: Bool { url?.hasPrefix("https://") ?? false }
}

/// What a screen request came back with.
enum ScreenFrame {
    /// A new picture. `meta` is nil for a computer without the bridge (a whole desktop screenshot).
    case image(UIImage, LiveFrameMeta?, etag: String?)
    /// Same picture as the etag asked about; the page state may still have moved on.
    case unchanged(LiveFrameMeta?)
    /// The computer is gone (the task ended).
    case closed

    var image: UIImage? {
        if case .image(let image, _, _) = self { return image }
        return nil
    }
}

/// A <select> the user tapped: the app shows its own picker (its popup isn't part of the page's pixels).
struct LiveSelect: Decodable, Equatable {
    let options: [String]
    let selected: Int
}

struct ComputerInputResult: Decodable {
    let ok: Bool?
    let select: LiveSelect?
}

extension CloudAgentClient {
    fileprivate func computerInfo(taskID: String) async throws -> ComputerInfoPayload {
        try await send(try makeRequest(path: "/api/tasks/\(taskID)/computer"))
    }

    func screenFrame(taskID: String, etag: String? = nil) async throws -> ScreenFrame {
        var request = try makeRequest(path: "/api/tasks/\(taskID)/computer/screen")
        request.timeoutInterval = 20
        request.cachePolicy = .reloadIgnoringLocalCacheData
        if let etag { request.setValue(etag, forHTTPHeaderField: "If-None-Match") }
        let (data, response) = try await URLSession.shared.data(for: request)
        let http = response as? HTTPURLResponse
        let status = http?.statusCode ?? 0
        if status == 410 || status == 404 { return .closed }
        let meta = http?.value(forHTTPHeaderField: "X-Naiwa-Frame")
            .flatMap { Data(base64Encoded: $0) }
            .flatMap { try? JSONDecoder().decode(LiveFrameMeta.self, from: $0) }
        if status == 304 { return .unchanged(meta) }
        guard (200...299).contains(status), let image = UIImage(data: data) else {
            throw CloudClientError.httpError(status, "screen unavailable")
        }
        return .image(image, meta, etag: http?.value(forHTTPHeaderField: "ETag"))
    }

    @discardableResult
    func computerInput(taskID: String, _ body: [String: Any]) async throws -> ComputerInputResult {
        let data = try JSONSerialization.data(withJSONObject: body)
        var request = try makeRequest(path: "/api/tasks/\(taskID)/computer/input", method: "POST", body: data)
        request.timeoutInterval = 25
        return try await send(request)
    }

    func handBackComputer(taskID: String) async throws {
        struct Payload: Decodable { let ok: Bool? }
        let _: Payload = try await send(try makeRequest(path: "/api/tasks/\(taskID)/computer/handback", method: "POST", body: Data("{}".utf8)))
    }

    func workspaceFiles() async throws -> [WorkspaceFile] {
        struct Payload: Decodable { let files: [WorkspaceFile] }
        let payload: Payload = try await send(try makeRequest(path: "/api/workspace"))
        return payload.files
    }

    /// Downloads a workspace file into a temp folder under its own name (for Quick Look / share).
    func downloadWorkspaceFile(_ file: WorkspaceFile) async throws -> URL {
        var comps = URLComponents()
        comps.queryItems = [URLQueryItem(name: "path", value: file.path)]
        var request = try makeRequest(path: "/api/workspace/file?\(comps.percentEncodedQuery ?? "")")
        request.timeoutInterval = 120
        let (tmp, response) = try await URLSession.shared.download(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200...299).contains(status) else { throw CloudClientError.httpError(status, String(localized: "下载失败")) }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("workspace-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent(file.name)
        try FileManager.default.moveItem(at: tmp, to: url)
        return url
    }

    func deleteWorkspaceFile(_ file: WorkspaceFile) async throws {
        struct OK: Decodable { let ok: Bool? }
        var comps = URLComponents()
        comps.queryItems = [URLQueryItem(name: "path", value: file.path)]
        let _: OK = try await send(try makeRequest(path: "/api/workspace/file?\(comps.percentEncodedQuery ?? "")", method: "DELETE"))
    }

    func savedLogins() async throws -> [SavedLogin] {
        struct Payload: Decodable { let logins: [SavedLogin] }
        let payload: Payload = try await send(try makeRequest(path: "/api/computer/logins"))
        return payload.logins
    }

    func forgetLogin(_ site: String) async throws {
        struct OK: Decodable { let ok: Bool? }
        let encoded = site.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? site
        let _: OK = try await send(try makeRequest(path: "/api/computer/logins/\(encoded)", method: "DELETE"))
    }
}

extension AgentStore {
    /// Files a task saved to the workspace.
    func taskFiles(_ taskID: String) async -> [WorkspaceFile] {
        if isDemo { return Self.demoFiles.filter { $0.taskId == taskID } }
        return (try? await client.computerInfo(taskID: taskID).files) ?? []
    }

    func screenFrame(_ taskID: String, etag: String? = nil) async -> ScreenFrame? {
        if isDemo { return DemoScreen.frame(takeover: task(taskID)?.computer?.needsYou ?? false) }
        return try? await client.screenFrame(taskID: taskID, etag: etag)
    }

    func handBackComputer(_ taskID: String) async -> Bool {
        if isDemo { return true }
        do {
            try await client.handBackComputer(taskID: taskID)
            await loadTask(taskID)
            return true
        } catch {
            bannerNotice = error.localizedDescription
            return false
        }
    }

    static let demoFiles: [WorkspaceFile] = [
        WorkspaceFile(path: String(localized: "reports/湾区周末展览.xlsx"), size: 48_213, updatedAt: ISO8601DateFormatter().string(from: Date().addingTimeInterval(-600)), taskId: "t_run2"),
        WorkspaceFile(path: String(localized: "SFMOMA-门票说明.pdf"), size: 312_877, updatedAt: ISO8601DateFormatter().string(from: Date().addingTimeInterval(-900)), taskId: "t_run2"),
    ]
}

// MARK: - Live card in the task detail

/// The task's computer screen, live: a thumbnail that refreshes while the detail is open. Tap for full screen.
struct ComputerLiveCard: View {
    @Bindable var store: AgentStore
    let taskID: String
    let computer: TaskComputer
    /// Off when the card sits inside something that already shows the status (the profile's device card).
    var showsHeader = true
    @State private var frame: UIImage?
    @State private var closed = false
    @State private var showScreen = false
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.scenePhase) private var scenePhase

    private var palette: NaiwaPalette { NaiwaPalette(colorScheme) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if showsHeader { header }

            Button {
                showScreen = true
            } label: {
                ZStack {
                    RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Color.black.opacity(colorScheme == .dark ? 0.6 : 0.88))
                    if let frame {
                        // The browser is a phone: its page sits upright in the middle, like a phone on a desk.
                        Image(uiImage: frame)
                            .resizable()
                            .interpolation(.medium)
                            .scaledToFit()
                            .clipShape(RoundedRectangle(cornerRadius: frame.size.height > frame.size.width ? 10 : 0, style: .continuous))
                            .padding(frame.size.height > frame.size.width ? 10 : 0)
                            .transition(.opacity)
                    } else if !closed {
                        VStack(spacing: 8) {
                            ProgressView().tint(.white)
                            Text("正在连上屏幕…").font(.system(size: 12)).foregroundStyle(.white.opacity(0.7))
                        }
                    }
                    if closed {
                        Text("浏览器已关闭")
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 10).padding(.vertical, 5)
                            .background(Capsule().fill(.black.opacity(0.55)))
                    }
                }
                .aspectRatio(4 / 3, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .strokeBorder(computer.needsYou ? palette.accent : palette.stroke, lineWidth: computer.needsYou ? 2.5 : 0.5)
                )
                .overlay(alignment: .bottomTrailing) {
                    Image(systemName: "arrow.up.left.and.arrow.down.right")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 26, height: 26)
                        .background(Circle().fill(.black.opacity(0.45)))
                        .padding(8)
                        .opacity(frame == nil ? 0 : 1)
                }
                .animation(.easeInOut(duration: 0.25), value: frame == nil)
            }
            .buttonStyle(ScreenPressStyle())
            .disabled(closed)
            .accessibilityLabel(computer.needsYou ? "接手 Mac 的浏览器" : "查看 Mac 的浏览器")

            if computer.needsYou, !closed {
                Button {
                    showScreen = true
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "hand.point.up.left.fill")
                        Text(computer.takeoverReason.map { "接手：\($0)" } ?? "接手浏览器")
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                    }
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Color(hex: 0x1C1B1F))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 13)
                    .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(palette.accent))
                }
                .buttonStyle(ScreenPressStyle())
                .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .animation(.spring(response: 0.35, dampingFraction: 0.8), value: computer.needsYou)
        .fullScreenCover(isPresented: $showScreen) {
            ComputerScreenView(store: store, taskID: taskID)
        }
        #if DEBUG
        .task {
            if store.isDemo, UserDefaults.standard.bool(forKey: "naiwaDemoScreen") {
                try? await Task.sleep(for: .seconds(0.8))
                showScreen = true
            }
        }
        #endif
        // A thumbnail only needs a slow refresh; the full screen view polls fast on its own.
        .task(id: "\(scenePhase == .active)-\(showScreen)") {
            guard scenePhase == .active, !showScreen else { return }
            while !Task.isCancelled && !closed {
                switch await store.screenFrame(taskID) {
                case .image(let image, _, _)?:
                    withAnimation(.easeInOut(duration: 0.2)) { frame = image }
                case .closed?:
                    withAnimation { closed = true }
                case .unchanged?, nil:
                    break
                }
                try? await Task.sleep(for: .seconds(2.5))
            }
        }
    }

    private var header: some View {
        HStack(spacing: 6) {
            Text("Mac 的浏览器")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(palette.softInk)
            if !closed && computer.isOpen { LiveDot() }
            Spacer()
            Text(statusText)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(computer.needsYou ? Color(hex: 0xC97D00) : palette.softInk)
                .contentTransition(.opacity)
        }
    }

    private var statusText: String {
        if closed || !computer.isOpen { return String(localized: "已关闭") }
        switch computer.status {
        case "takeover": return String(localized: "等你接手")
        case "starting": return String(localized: "启动中")
        default: return String(localized: "Naiwa 在操作")
        }
    }
}

private struct LiveDot: View {
    @State private var on = false
    var body: some View {
        Circle()
            .fill(Color(hex: 0xFF453A))
            .frame(width: 6, height: 6)
            .opacity(on ? 1 : 0.35)
            .onAppear { withAnimation(.easeInOut(duration: 0.9).repeatForever()) { on = true } }
            .accessibilityHidden(true)
    }
}

private struct ScreenPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.98 : 1)
            .animation(.spring(response: 0.25, dampingFraction: 0.7), value: configuration.isPressed)
    }
}

// MARK: - Files a task produced

struct TaskFilesSection: View {
    @Bindable var store: AgentStore
    let taskID: String
    /// Re-fetch when this changes (the task's status), so files saved mid-task show up.
    let refreshKey: String
    @State private var files: [WorkspaceFile] = []
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Group {
            if !files.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text("产出的文件")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(NaiwaPalette(colorScheme).softInk)
                    ForEach(files) { file in
                        WorkspaceFileRow(store: store, file: file)
                    }
                }
                .transition(.opacity)
            }
        }
        .animation(.snappy, value: files)
        .task(id: refreshKey) { files = await store.taskFiles(taskID) }
    }
}

/// One workspace file: tap to download and preview (Quick Look has share and "Save to Files").
struct WorkspaceFileRow: View {
    @Bindable var store: AgentStore
    let file: WorkspaceFile
    var onDelete: (() -> Void)? = nil
    @State private var opening: WorkspaceFile?
    @State private var loading = false
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let palette = NaiwaPalette(colorScheme)
        Button { opening = file } label: {
            HStack(spacing: 12) {
                Image(systemName: file.symbol)
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(palette.ink)
                    .frame(width: 36, height: 36)
                    .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(palette.accent.opacity(0.35)))
                VStack(alignment: .leading, spacing: 2) {
                    Text(file.name)
                        .font(.system(size: 14.5, weight: .semibold))
                        .foregroundStyle(palette.ink)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text("\(file.sizeText) · \(ISO8601Parser.shortTime(file.updatedAt))")
                        .font(.system(size: 12))
                        .foregroundStyle(palette.softInk)
                }
                Spacer(minLength: 4)
                if loading {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: "arrow.down.circle")
                        .font(.system(size: 17, weight: .regular))
                        .foregroundStyle(palette.softInk)
                }
            }
            .padding(10)
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(palette.subtleFill))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(loading)
        .contextMenu {
            if let onDelete {
                Button(role: .destructive, action: onDelete) { Label("从工作区删除", systemImage: "trash") }
            }
        }
        .workspaceFileOpener(store: store, file: $opening, loading: $loading)
    }
}

// MARK: - Profile: workspace + saved logins

/// Naiwa's devices on the profile: its computer (one identity over the per-task sandboxes, with the
/// shared workspace and saved logins) and its phone (not live yet).
struct AgentDevicesSection: View {
    @Bindable var store: AgentStore
    let onOpenTask: (String) -> Void
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let palette = NaiwaPalette(colorScheme)
        VStack(alignment: .leading, spacing: 12) {
            Text("\(store.agentName) 的设备")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(palette.ink)
                .padding(.leading, 4)
            ComputerDeviceCard(store: store, onOpenTask: onOpenTask)
            PhoneDeviceCard()
        }
    }
}

/// A device card's shell: icon, name, status pill, then content.
private struct DeviceCard<Content: View>: View {
    let symbol: String
    let name: String
    let status: String
    let statusTint: Color?
    var live = false
    @ViewBuilder let content: Content
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let palette = NaiwaPalette(colorScheme)
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Image(systemName: symbol)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(palette.ink)
                    .frame(width: 34, height: 34)
                    .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(palette.subtleFill))
                Text(name)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(palette.ink)
                Spacer()
                HStack(spacing: 5) {
                    if live { LiveDot() }
                    Text(status)
                        .font(.system(size: 12, weight: .semibold))
                        .lineLimit(1)
                }
                .foregroundStyle(statusTint ?? palette.softInk)
                .padding(.horizontal, 9)
                .padding(.vertical, 5)
                .background(Capsule().fill((statusTint ?? palette.softInk).opacity(0.12)))
                .contentTransition(.opacity)
            }
            content
        }
        .padding(14)
        .background(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .fill(palette.card)
                .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).stroke(palette.stroke, lineWidth: 0.5))
        )
    }
}

/// The computer. Each task still gets its own disposable sandbox; this card shows whichever task is
/// using one right now (the one waiting for you first), plus what carries across tasks.
private struct ComputerDeviceCard: View {
    @Bindable var store: AgentStore
    let onOpenTask: (String) -> Void
    @State private var files: [WorkspaceFile] = []
    @State private var logins: [SavedLogin] = []
    @State private var showAllFiles = false
    @State private var expanded = false
    @State private var forgetting: SavedLogin?
    @Environment(\.colorScheme) private var colorScheme

    /// Active tasks with an open computer, the one that needs you first.
    private var busy: [AgentTask] {
        store.activeTasks
            .filter { $0.computer?.isOpen == true }
            .sorted { ($0.computer?.needsYou == true ? 0 : 1) < ($1.computer?.needsYou == true ? 0 : 1) }
    }

    var body: some View {
        let palette = NaiwaPalette(colorScheme)
        let current = busy.first
        DeviceCard(
            symbol: "macmini",
            name: MacLink.shared.isPaired ? MacLink.shared.name : String(localized: "电脑"),
            status: statusText(current),
            statusTint: current?.computer?.needsYou == true ? Color(hex: 0xC97D00) : (current != nil ? Color(hex: 0x2E9E5B) : nil),
            live: current != nil
        ) {
            if let current, let computer = current.computer {
                Button { onOpenTask(current.id) } label: {
                    HStack(spacing: 6) {
                        Text("正在做：\(current.title)")
                            .font(.system(size: 13.5, weight: .medium))
                            .foregroundStyle(palette.ink)
                            .lineLimit(1)
                        Image(systemName: "chevron.right")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(palette.softInk)
                    }
                }
                .buttonStyle(.plain)
                ComputerLiveCard(store: store, taskID: current.id, computer: computer, showsHeader: false)
                    .id(current.id)
                if busy.count > 1 {
                    Text("另外还有 \(busy.count - 1) 个任务同时在用浏览器")
                        .font(.system(size: 12))
                        .foregroundStyle(palette.softInk)
                }
            } else {
                idleScreen(palette)
            }
            assets(palette)
        }
        .animation(.snappy, value: busy.map(\.id))
        .animation(.snappy, value: files)
        .animation(.snappy, value: logins)
        .animation(.snappy, value: expanded)
        .confirmationDialog(
            "忘掉 \(forgetting?.site ?? "") 的登录？",
            isPresented: Binding(get: { forgetting != nil }, set: { if !$0 { forgetting = nil } }),
            titleVisibility: .visible
        ) {
            Button("忘掉这个登录", role: .destructive) {
                if let login = forgetting { forget(login) }
            }
        } message: {
            Text("之后的任务打开这个网站时会是未登录状态。")
        }
        // Reload when a task finishes with the computer: it may have saved files or logins.
        .task(id: busy.map(\.id)) { await load() }
    }

    private func statusText(_ task: AgentTask?) -> String {
        guard let computer = task?.computer else { return String(localized: "空闲") }
        switch computer.status {
        case "takeover": return String(localized: "等你接手")
        case "starting": return String(localized: "启动中")
        default: return String(localized: "工作中")
        }
    }

    private func idleScreen(_ palette: NaiwaPalette) -> some View {
        IdleComputerScreen(agentName: store.agentName)
    }

    @ViewBuilder
    private func assets(_ palette: NaiwaPalette) -> some View {
        Button {
            Haptics.select()
            expanded.toggle()
        } label: {
            HStack(spacing: 14) {
                Label("\(files.count) 个文件", systemImage: "folder")
                Label("\(logins.count) 个已登录网站", systemImage: "key")
                Spacer()
                Image(systemName: "chevron.down")
                    .rotationEffect(.degrees(expanded ? 180 : 0))
            }
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(palette.softInk)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(files.isEmpty && logins.isEmpty)

        if expanded {
            VStack(alignment: .leading, spacing: 10) {
                if !files.isEmpty {
                    Text("工作区")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(palette.softInk)
                    ForEach(showAllFiles ? files : Array(files.prefix(4))) { file in
                        WorkspaceFileRow(store: store, file: file) { delete(file) }
                    }
                    if files.count > 4 {
                        Button(showAllFiles ? "收起" : "查看全部 \(files.count) 个") {
                            withAnimation(.snappy) { showAllFiles.toggle() }
                        }
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(palette.ink)
                    }
                }
                if !logins.isEmpty {
                    Text("已保存的登录")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(palette.softInk)
                        .padding(.top, 2)
                    FlowChips(items: logins.map(\.site)) { site in
                        forgetting = logins.first { $0.site == site }
                    }
                    Text("点一下可以让 \(store.agentName) 忘掉某个登录")
                        .font(.system(size: 11.5))
                        .foregroundStyle(palette.softInk.opacity(0.8))
                }
                Text("文件和登录都存在你的 Mac 上，下个任务接着用。")
                    .font(.system(size: 11.5))
                    .foregroundStyle(palette.softInk.opacity(0.8))
            }
            .transition(.opacity)
        }
    }

    private func load() async {
        if store.isDemo {
            files = AgentStore.demoFiles
            logins = (SpaceExample.chinese ? ["taobao.com", "github.com", "12306.cn"] : ["amazon.com", "github.com", "united.com"]).map { SavedLogin(site: $0, updatedAt: "") }
            return
        }
        guard store.isAuthenticated else { return }
        async let f = try? store.client.workspaceFiles()
        async let l = try? store.client.savedLogins()
        files = await f ?? []
        logins = await l ?? []
    }

    private func delete(_ file: WorkspaceFile) {
        Haptics.thud()
        files.removeAll { $0.path == file.path }
        Task { try? await store.client.deleteWorkspaceFile(file) }
    }

    private func forget(_ login: SavedLogin) {
        Haptics.thud()
        logins.removeAll { $0.site == login.site }
        Task { try? await store.client.forgetLogin(login.site) }
    }
}

/// The phone: not wired up yet.
private struct PhoneDeviceCard: View {
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let palette = NaiwaPalette(colorScheme)
        DeviceCard(symbol: "iphone", name: String(localized: "手机"), status: String(localized: "即将开通"), statusTint: nil) {
            IdlePhoneScreen()
            Text("一台 Android 手机，用来替你操作美团、淘宝、12306 这类只能在手机上登录的 App。")
                .font(.system(size: 13))
                .foregroundStyle(palette.softInk)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// The idle computer, drawn as a quiet little desktop: wallpaper, a hairline menu bar, one browser
/// window with Naiwa waiting inside, and a status pill in the corner.
private struct IdleComputerScreen: View {
    let agentName: String
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let dark = colorScheme == .dark
        IdleDesktop(dark: dark, status: String(localized: "空闲"), symbol: "cup.and.saucer.fill") { size in
            VStack(spacing: 0) {
                IdleMenuBar(agentName: agentName, dark: dark)
                Spacer(minLength: 0)
                IdleBrowserWindow(dark: dark)
                    .frame(width: size.width * 0.6, height: size.height * 0.56)
                Spacer(minLength: 0)
                Spacer(minLength: 0)
            }
        }
        .accessibilityLabel("Mac 空闲中，有任务时自动打开浏览器")
    }
}

/// The idle phone, in the same language: a slim phone on the wallpaper with Naiwa on its screen.
private struct IdlePhoneScreen: View {
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let dark = colorScheme == .dark
        IdleDesktop(dark: dark, status: String(localized: "即将开通"), symbol: "clock") { size in
            let h = size.height * 0.8
            IdlePhone(dark: dark)
                .frame(width: h * 0.49, height: h)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .accessibilityLabel("手机即将开通")
    }
}

/// Shared shell: soft wallpaper, content, and a frosted status pill bottom-right.
private struct IdleDesktop<Content: View>: View {
    let dark: Bool
    let status: String
    let symbol: String
    @ViewBuilder let content: (CGSize) -> Content

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .bottomTrailing) {
                LinearGradient(
                    colors: dark ? [Color(hex: 0x223246), Color(hex: 0x1A2533)] : [Color(hex: 0xBFE0FB), Color(hex: 0xADD6F8)],
                    startPoint: .top, endPoint: .bottom
                )
                content(geo.size)
                HStack(spacing: 5) {
                    Text(status)
                    Image(systemName: symbol).font(.system(size: 10, weight: .semibold))
                }
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 12)
                .frame(height: 28)
                .background(Capsule().fill(Color(hex: 0x4F6478).opacity(dark ? 0.75 : 0.82)))
                .overlay(Capsule().stroke(.white.opacity(0.18), lineWidth: 0.5))
                .padding(10)
            }
        }
        .aspectRatio(4 / 3, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .accessibilityElement(children: .ignore)
    }
}

private struct IdleMenuBar: View {
    let agentName: String
    let dark: Bool

    var body: some View {
        HStack(spacing: 5) {
            Image("NaiwaLogo").resizable().scaledToFit().frame(width: 8, height: 8)
                .clipShape(RoundedRectangle(cornerRadius: 2, style: .continuous))
            Text(agentName).font(.system(size: 6.5, weight: .semibold))
            Spacer()
        }
        .foregroundStyle(dark ? .white.opacity(0.8) : .black.opacity(0.8))
        .padding(.horizontal, 8)
        .frame(height: 13)
        .background(dark ? Color.white.opacity(0.06) : Color.white.opacity(0.35))
    }
}

private struct IdleBrowserWindow: View {
    let dark: Bool

    var body: some View {
        let page = dark ? Color(hex: 0x1E1E21) : .white
        VStack(spacing: 0) {
            HStack(spacing: 3.5) {
                ForEach([0xFF5F57, 0xFEBC2E, 0x28C840], id: \.self) { Circle().fill(Color(hex: UInt32($0))).frame(width: 4, height: 4) }
                UnevenRoundedRectangle(topLeadingRadius: 3, topTrailingRadius: 3)
                    .fill(page)
                    .frame(width: 48, height: 9)
                    .padding(.leading, 4)
                    .frame(maxHeight: .infinity, alignment: .bottom)
                Spacer()
            }
            .padding(.leading, 6)
            .frame(height: 13)
            .background(dark ? Color(hex: 0x2A2A2E) : Color(hex: 0xF1F1F3))

            VStack(spacing: 9) {
                Spacer(minLength: 0)
                Image("NaiwaIdleComputer")
                    .resizable()
                    .scaledToFit()
                    .frame(height: 56)
                Capsule()
                    .fill(dark ? Color.white.opacity(0.07) : Color(hex: 0xF2F2F4))
                    .frame(height: 13)
                    .padding(.horizontal, 22)
                Spacer(minLength: 0)
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity)
            .background(page)
        }
        .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
        .compositingGroup()
        .shadow(color: Color(hex: 0x1B3A5C).opacity(dark ? 0.35 : 0.12), radius: 8, y: 3)
    }
}

private struct IdlePhone: View {
    let dark: Bool

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            ZStack(alignment: .top) {
                RoundedRectangle(cornerRadius: w * 0.17, style: .continuous)
                    .fill(dark ? Color(hex: 0x1E1E21) : .white)
                    .padding(2)
                VStack(spacing: 9) {
                    Capsule().fill(.black).frame(width: w * 0.3, height: 6).padding(.top, 7)
                    Spacer(minLength: 0)
                    Image("NaiwaIdlePhone")
                        .resizable()
                        .scaledToFit()
                        .frame(height: geo.size.height * 0.38)
                    Capsule()
                        .fill(dark ? Color.white.opacity(0.07) : Color(hex: 0xF2F2F4))
                        .frame(height: 11)
                        .padding(.horizontal, w * 0.14)
                    Spacer(minLength: 0)
                    Capsule().fill(dark ? Color.white.opacity(0.35) : Color.black.opacity(0.25))
                        .frame(width: w * 0.32, height: 2.5)
                        .padding(.bottom, 6)
                }
            }
            .background(RoundedRectangle(cornerRadius: w * 0.17, style: .continuous).fill(Color(hex: 0x2B2B2E)))
            .compositingGroup()
            .shadow(color: Color(hex: 0x1B3A5C).opacity(dark ? 0.35 : 0.14), radius: 8, y: 3)
        }
    }
}

/// Wrapping chips (sites).
private struct FlowChips: View {
    let items: [String]
    let onTap: (String) -> Void
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let palette = NaiwaPalette(colorScheme)
        ChipFlowLayout(spacing: 8) {
            ForEach(items, id: \.self) { item in
                Button {
                    onTap(item)
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "key.fill").font(.system(size: 10, weight: .semibold))
                        Text(item).font(.system(size: 13, weight: .medium))
                    }
                    .foregroundStyle(palette.ink)
                    .padding(.horizontal, 11)
                    .padding(.vertical, 7)
                    .background(Capsule().fill(palette.subtleFill))
                }
                .buttonStyle(.plain)
            }
        }
    }
}

private struct ChipFlowLayout: Layout {
    var spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, row: CGFloat = 0
        for s in subviews {
            let size = s.sizeThatFits(.unspecified)
            if x > 0, x + size.width > width { x = 0; y += row + spacing; row = 0 }
            x += size.width + spacing
            row = max(row, size.height)
        }
        return CGSize(width: width == .infinity ? x : width, height: y + row)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, row: CGFloat = 0
        for s in subviews {
            let size = s.sizeThatFits(.unspecified)
            if x > bounds.minX, x + size.width > bounds.maxX { x = bounds.minX; y += row + spacing; row = 0 }
            s.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            row = max(row, size.height)
        }
    }
}

/// A fake phone page for demo screenshots (no network in demo mode).
enum DemoScreen {
    static func frame(takeover: Bool) -> ScreenFrame {
        let meta = LiveFrameMeta(
            url: String(localized: "https://shop.example.com/login"),
            title: String(localized: "登录示例商店"),
            focus: takeover ? .init(kind: "code", label: String(localized: "验证码"), rect: [24, 330, 342, 48], filled: false) : nil,
            viewport: [390, 760],
            canGoBack: true,
            loading: false
        )
        return .image(image(takeover: takeover), meta, etag: nil)
    }

    static func image(takeover: Bool) -> UIImage {
        let size = CGSize(width: 780, height: 1520)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: size, format: format).image { ctx in
            func drawCentered(_ text: String, y: CGFloat, _ attributes: [NSAttributedString.Key: Any]) {
                let width = (text as NSString).size(withAttributes: attributes).width
                (text as NSString).draw(at: CGPoint(x: (size.width - width) / 2, y: y), withAttributes: attributes)
            }
            UIColor.white.setFill()
            ctx.fill(CGRect(origin: .zero, size: size))
            let orange = UIColor(red: 1, green: 0.31, blue: 0, alpha: 1)
            orange.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 780, height: 120))
            let head: [NSAttributedString.Key: Any] = [.font: UIFont.boldSystemFont(ofSize: 40), .foregroundColor: UIColor.white]
            drawCentered(String(localized: "示例商店"), y: 36, head)
            let title: [NSAttributedString.Key: Any] = [.font: UIFont.boldSystemFont(ofSize: 44), .foregroundColor: UIColor.black]
            ((takeover ? String(localized: "短信登录") : String(localized: "搜索结果")) as NSString).draw(at: CGPoint(x: 48, y: 200), withAttributes: title)
            let field: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: 32), .foregroundColor: UIColor.gray]
            UIColor(white: 0.95, alpha: 1).setFill()
            UIBezierPath(roundedRect: CGRect(x: 48, y: 520, width: 684, height: 96), cornerRadius: 48).fill()
            (String(localized: "138 **** 8000") as NSString).draw(at: CGPoint(x: 90, y: 548), withAttributes: field)
            UIColor(white: 0.95, alpha: 1).setFill()
            UIBezierPath(roundedRect: CGRect(x: 48, y: 660, width: 684, height: 96), cornerRadius: 48).fill()
            (String(localized: "请输入验证码") as NSString).draw(at: CGPoint(x: 90, y: 688), withAttributes: field)
            orange.setFill()
            UIBezierPath(roundedRect: CGRect(x: 48, y: 820, width: 684, height: 96), cornerRadius: 48).fill()
            let button: [NSAttributedString.Key: Any] = [.font: UIFont.boldSystemFont(ofSize: 34), .foregroundColor: UIColor.white]
            drawCentered(String(localized: "登录"), y: 846, button)
        }
    }
}
