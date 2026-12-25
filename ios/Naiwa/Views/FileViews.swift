import QuickLook
import SwiftUI
import UIKit
import WebKit

// MARK: - Opening a workspace file

/// Downloads a workspace file and shows it: web pages (HTML, SVG) in an in-app browser where scripts
/// run, everything else in Quick Look. Both can share or save the file.
private struct WorkspaceFileOpener: ViewModifier {
    @Bindable var store: AgentStore
    @Binding var file: WorkspaceFile?
    @Binding var loading: Bool
    @State private var quickLookURL: URL?
    @State private var webPage: WebPageTarget?

    func body(content: Content) -> some View {
        content
            .quickLookPreview($quickLookURL)
            .fullScreenCover(item: $webPage) { target in
                HTMLFileViewer(url: target.url, title: target.title)
            }
            .onChange(of: file) { _, new in
                guard let new else { return }
                open(new)
            }
    }

    private func open(_ target: WorkspaceFile) {
        #if DEBUG
        if store.isDemo {
            file = nil
            return
        }
        #endif
        loading = true
        Haptics.tap()
        Task {
            defer {
                loading = false
                file = nil
            }
            do {
                let url = try await store.client.downloadWorkspaceFile(target)
                if target.isWebPage {
                    webPage = WebPageTarget(url: url, title: target.name)
                } else {
                    quickLookURL = url
                }
            } catch {
                store.bannerNotice = "文件没打开：\(error.localizedDescription)"
            }
        }
    }
}

private struct WebPageTarget: Identifiable {
    let url: URL
    let title: String
    var id: URL { url }
}

extension View {
    /// Set `file` to open it; `loading` is true while it downloads.
    func workspaceFileOpener(store: AgentStore, file: Binding<WorkspaceFile?>, loading: Binding<Bool> = .constant(false)) -> some View {
        modifier(WorkspaceFileOpener(store: store, file: file, loading: loading))
    }
}

/// A downloaded HTML (or SVG) file, full screen, scripts on. Links to other sites open in Safari.
struct HTMLFileViewer: View {
    let url: URL
    let title: String
    @Environment(\.dismiss) private var dismiss
    @State private var progress: Double = 0

    var body: some View {
        NavigationStack {
            LocalWebView(url: url, progress: $progress)
                .ignoresSafeArea(edges: .bottom)
                .overlay(alignment: .top) {
                    if progress < 1 {
                        ProgressView(value: progress)
                            .progressViewStyle(.linear)
                            .tint(StickerTheme.naiwaYellow)
                    }
                }
                .navigationTitle(title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("完成") { dismiss() }
                    }
                    ToolbarItem(placement: .primaryAction) {
                        ShareLink(item: url) {
                            Image(systemName: "square.and.arrow.up")
                        }
                    }
                }
        }
    }
}

private struct LocalWebView: UIViewRepresentable {
    let url: URL
    @Binding var progress: Double

    func makeCoordinator() -> Coordinator { Coordinator(progress: $progress) }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.allowsInlineMediaPlayback = true
        let view = WKWebView(frame: .zero, configuration: config)
        view.navigationDelegate = context.coordinator
        view.allowsBackForwardNavigationGestures = true
        context.coordinator.observe(view)
        view.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
        return view
    }

    func updateUIView(_ view: WKWebView, context: Context) {}

    final class Coordinator: NSObject, WKNavigationDelegate {
        private var progress: Binding<Double>
        private var observation: NSKeyValueObservation?

        init(progress: Binding<Double>) { self.progress = progress }

        func observe(_ view: WKWebView) {
            observation = view.observe(\.estimatedProgress, options: [.new]) { [weak self] view, _ in
                let value = view.estimatedProgress
                DispatchQueue.main.async { self?.progress.wrappedValue = value }
            }
        }

        /// The page itself (and anything it loads in frames) stays here; tapping a link to the web opens Safari.
        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            if action.navigationType == .linkActivated, let url = action.request.url, let scheme = url.scheme, ["http", "https", "mailto", "tel"].contains(scheme) {
                UIApplication.shared.open(url)
                decisionHandler(.cancel)
                return
            }
            decisionHandler(.allow)
        }
    }
}

// MARK: - Attachments on a chat message

/// The files a reply carries (made in chat, or delivered with a task's result).
struct AttachmentCards: View {
    @Bindable var store: AgentStore
    let message: ChatMessage

    private var files: [WorkspaceFile] {
        var seen = Set<String>()
        return message.toolEvents.compactMap { event in
            guard event.status == "done", let ref = event.file, seen.insert(ref.path).inserted else { return nil }
            return WorkspaceFile(ref, messageId: message.id)
        }
    }

    var body: some View {
        let files = files
        if !files.isEmpty {
            VStack(spacing: 8) {
                ForEach(files) { file in
                    AttachmentCard(store: store, file: file)
                }
            }
        }
    }
}

private struct AttachmentCard: View {
    @Bindable var store: AgentStore
    let file: WorkspaceFile
    @State private var opening: WorkspaceFile?
    @State private var loading = false
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let palette = NaiwaPalette(colorScheme)
        Button { opening = file } label: {
            HStack(spacing: 12) {
                Image(systemName: file.symbol)
                    .font(.system(size: 17, weight: .medium))
                    .foregroundStyle(palette.ink)
                    .frame(width: 40, height: 40)
                    .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(palette.accent.opacity(0.4)))
                VStack(alignment: .leading, spacing: 3) {
                    Text(file.name)
                        .font(.system(size: 14.5, weight: .semibold))
                        .foregroundStyle(palette.ink)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text("\(file.kindText) · \(file.sizeText)")
                        .font(.system(size: 12))
                        .foregroundStyle(palette.softInk)
                }
                Spacer(minLength: 4)
                if loading {
                    ProgressView().controlSize(.small)
                } else {
                    Text(file.isWebPage ? "打开" : "查看")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(palette.ink)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(Capsule().fill(palette.subtleFill))
                }
            }
            .padding(10)
            .background(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(palette.card)
                    .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(palette.stroke, lineWidth: 0.5))
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(loading)
        .accessibilityLabel("打开文件 \(file.name)")
        .workspaceFileOpener(store: store, file: $opening, loading: $loading)
    }
}

// MARK: - Profile: every file Naiwa made

/// 任务 → 文件: everything in the workspace, newest first. Tap to open; the arrow jumps back to the
/// chat message that delivered it (or the task that made it).
struct FilesHistorySection: View {
    @Bindable var store: AgentStore
    /// Go to the message in chat (the sheet closes).
    let onJumpToMessage: (String) -> Void
    let onOpenTask: (String) -> Void
    /// Last list seen, so switching back to 文件 draws at once instead of empty → fetch → fill.
    @MainActor private static var cached: [WorkspaceFile]?
    @MainActor private static var cachedAt = Date.distantPast
    @State private var files: [WorkspaceFile] = FilesHistorySection.cached ?? []
    @State private var loaded = FilesHistorySection.cached != nil
    @State private var opening: WorkspaceFile?
    @State private var openingPath: String?
    @State private var loading = false
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let palette = NaiwaPalette(colorScheme)
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 6) {
                Text("\(store.agentName) 做的文件")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(palette.ink)
                if !files.isEmpty {
                    Text("\(files.count)")
                        .font(.system(size: 13, weight: .medium).monospacedDigit())
                        .foregroundStyle(palette.softInk)
                }
            }
            .padding(.leading, 4)

            if files.isEmpty && loaded {
                VStack(alignment: .leading, spacing: 4) {
                    Text("还没有文件")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(palette.ink)
                    Text("让 \(store.agentName) 做个网页、行程单或表格，做好的都在这")
                        .font(.system(size: 13))
                        .foregroundStyle(palette.softInk)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(16)
                .background(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(palette.dashed, style: StrokeStyle(lineWidth: 1, dash: [5, 4])))
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(files.enumerated()), id: \.element.id) { index, file in
                        if index > 0 { Divider().padding(.leading, 58) }
                        row(file, palette)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 4)
                .background(
                    RoundedRectangle(cornerRadius: 20, style: .continuous)
                        .fill(palette.card)
                        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).stroke(palette.stroke, lineWidth: 0.5))
                )
            }
        }
        .animation(.snappy, value: files)
        .workspaceFileOpener(store: store, file: $opening, loading: $loading)
        .onChange(of: loading) { _, now in if !now { openingPath = nil } }
        .task { await load() }
    }

    private func row(_ file: WorkspaceFile, _ palette: NaiwaPalette) -> some View {
        HStack(spacing: 12) {
            Button {
                openingPath = file.path
                opening = file
            } label: {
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
                        Text(subtitle(file))
                            .font(.system(size: 12))
                            .foregroundStyle(palette.softInk)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 4)
                    if loading && openingPath == file.path { ProgressView().controlSize(.small) }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(loading)

            if let target = jumpTarget(file) {
                Button {
                    Haptics.tap()
                    switch target {
                    case .message(let id): onJumpToMessage(id)
                    case .task(let id): onOpenTask(id)
                    }
                } label: {
                    Image(systemName: target.isMessage ? "bubble.left.and.text.bubble.right" : "list.bullet.clipboard")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(palette.softInk)
                        .frame(width: 34, height: 34)
                        .background(Circle().fill(palette.subtleFill))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(target.isMessage ? "在对话中查看" : "查看任务")
            }
        }
        .padding(.vertical, 8)
        .contextMenu {
            if let target = jumpTarget(file) {
                Button {
                    switch target {
                    case .message(let id): onJumpToMessage(id)
                    case .task(let id): onOpenTask(id)
                    }
                } label: {
                    Label(target.isMessage ? "在对话中查看" : "查看任务", systemImage: target.isMessage ? "bubble.left" : "list.bullet.clipboard")
                }
            }
            Button(role: .destructive) { delete(file) } label: { Label("删除文件", systemImage: "trash") }
        }
    }

    private enum JumpTarget {
        case message(String), task(String)
        var isMessage: Bool { if case .message = self { return true } else { return false } }
    }

    /// The chat message if it's loaded in the feed; otherwise the task that made it.
    private func jumpTarget(_ file: WorkspaceFile) -> JumpTarget? {
        if let id = file.messageId, store.messages.contains(where: { $0.id == id }) { return .message(id) }
        if let taskID = file.taskId, store.task(taskID) != nil { return .task(taskID) }
        return nil
    }

    private func subtitle(_ file: WorkspaceFile) -> String {
        var parts = [ISO8601Parser.shortTime(file.updatedAt), file.sizeText]
        if let taskID = file.taskId, let task = store.task(taskID) {
            parts.append("任务「\(task.title)」")
        } else if file.messageId != nil {
            parts.append("对话里")
        }
        return parts.joined(separator: " · ")
    }

    private func load() async {
        #if DEBUG
        if store.isDemo {
            files = AgentStore.demoFiles
            loaded = true
            return
        }
        #endif
        guard store.isAuthenticated else { return }
        // Fresh enough: don't refetch on every sub-tab switch.
        if Self.cached != nil, Date().timeIntervalSince(Self.cachedAt) < 30 { return }
        files = (try? await store.client.workspaceFiles()) ?? files
        loaded = true
        Self.cached = files
        Self.cachedAt = Date()
    }

    private func delete(_ file: WorkspaceFile) {
        Haptics.thud()
        files.removeAll { $0.path == file.path }
        Task { try? await store.client.deleteWorkspaceFile(file) }
    }
}
