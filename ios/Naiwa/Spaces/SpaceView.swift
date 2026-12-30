import SwiftUI

/// One space: its page, and a way to have 奶蛙 change it.
struct SpaceView: View {
    let id: String
    @Environment(AgentStore.self) private var store
    @Environment(LifeStore.self) private var life
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme
    @Environment(\.scenePhase) private var phase
    @State private var spaces = SpaceStore.shared
    @State private var page: SpacePageController
    @State private var changing = false
    @State private var renaming = false
    @State private var deleting = false
    @State private var openTask: TaskSheetTarget?
    @State private var error: String?

    init(id: String) {
        self.id = id
        _page = State(initialValue: SpacePageController(spaceID: id))
    }

    private var headed: Bool { page.header != .none && page.failure == nil }

    private var adding: some View {
        VStack {
            Spacer()
            Label { Text("正在放进来…") } icon: { ProgressView().controlSize(.small) }
                .font(.subheadline.weight(.medium))
                .padding(.horizontal, 16).padding(.vertical, 11)
                .background(.regularMaterial, in: .capsule)
                .padding(.bottom, 14)
        }
        .transition(.opacity)
        .accessibilityElement(children: .combine)
    }

    private var build: SpaceStore.Build? { spaces.builds.first { $0.spaceID == id } }

    var body: some View {
        let palette = NaiwaPalette(scheme)
        Group {
            if let space = spaces.space(id) {
                VStack(spacing: 0) {
                    banner
                    ZStack {
                        if let failure = page.failure {
                            ContentUnavailableView {
                                Label("还没打开过这个空间", systemImage: "wifi.slash")
                            } description: { Text(failure) } actions: {
                                Button("再试一次") { Task { await page.start() } }.buttonStyle(.bordered)
                            }
                        } else {
                            // Edge to edge: the page pads itself for the tab bar, and for the bar on top when it has its own header.
                            SpaceWebView(controller: page).ignoresSafeArea(.container, edges: headed ? [.top, .bottom] : .bottom)
                                .opacity(page.ready ? 1 : 0)
                            if !page.ready { ProgressView() }
                            if page.addingPhotos > 0 { adding }
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                .navigationTitle(space.title)
                .toolbar { toolbar(space) }
                .toolbarBackground(headed ? .hidden : .automatic, for: .navigationBar)
                .sheet(isPresented: $changing) { SpaceChangeSheet(space: space) }
                .spaceActions(space, renaming: $renaming, deleting: $deleting) { dismiss() }
            } else {
                ContentUnavailableView("这个空间已经删了", systemImage: "square.grid.2x2")
            }
        }
        .background(palette.canvas.ignoresSafeArea())
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $openTask) { TaskDetailSheet(store: store, taskID: $0.id) }
        .alert("没办成", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {} message: { Text(error ?? "") }
        .alert("照片没放进来", isPresented: Binding(get: { page.photoError != nil }, set: { if !$0 { page.photoError = nil } })) {} message: { Text(page.photoError ?? "") }
        .task {
            page.onAsk = { life.discuss($0) }
            page.onOpenSpace = { life.openSpace($0) }
            await page.start()
        }
        .onChange(of: spaces.outsideEdits[id]) { _, _ in page.syncData() }
        .onChange(of: spaces.pageChecks[id]) { _, _ in Task { await page.checkPage() } }
        .onChange(of: phase) { _, new in if new != .active { flush() } }
        .onDisappear { flush() }
    }

    private func flush() {
        Task {
            await page.flush()
            spaces.flush()
        }
    }

    @ToolbarContentBuilder private func toolbar(_ space: Space) -> some ToolbarContent {
        // The page's own header says the name: the bar stays clear, one button, the rest under a long press.
        if headed {
            ToolbarItem(placement: .principal) { Text(verbatim: "").accessibilityHidden(true) }
            ToolbarItem(placement: .topBarTrailing) {
                Menu { more } label: { Text("改一改") } primaryAction: { changing = true }
                    .disabled(build?.task.isActive == true)
            }
        } else {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button("改一改") { changing = true }
                    .disabled(build?.task.isActive == true)
                Menu { more } label: { Image(systemName: "ellipsis") }
                    .accessibilityLabel("更多")
            }
        }
    }

    @ViewBuilder private var more: some View {
        Button { renaming = true } label: { Label("改名", systemImage: "pencil") }
        Button(role: .destructive) { deleting = true } label: { Label("删除空间", systemImage: "trash") }
    }

    @ViewBuilder private var banner: some View {
        if let build, build.task.isActive {
            strip(store.needsYou(build.task) ? "hand.raised.fill" : nil,
                  store.needsYou(build.task) ? build.task.statusText : String(localized: "奶蛙在改"), detail: build.task.oneLiner, button: nil) {
                openTask = TaskSheetTarget(id: build.id)
            }
        } else if let build {
            strip("exclamationmark.circle", String(localized: "这次没改成"), detail: build.task.oneLiner, button: String(localized: "重试")) {
                run { try await spaces.retry(build) }
            }
        } else if let message = page.pageError {
            strip("wrench.and.screwdriver", String(localized: "这个空间出错了"), detail: nil, button: String(localized: "让奶蛙修")) {
                run {
                    try await spaces.build(String(localized: "这个空间的页面出错了，修好它，里面的数据别动。错误信息：") + "\n" + message, spaceID: id)
                    page.pageError = nil
                }
            }
        }
    }

    /// One quiet line above the page. Without `button` the whole strip is the tap target.
    private func strip(_ icon: String?, _ title: String, detail: String?, button: String?, action: @escaping () -> Void) -> some View {
        let palette = NaiwaPalette(scheme)
        return Button(action: action) {
            HStack(spacing: 10) {
                if let icon { Image(systemName: icon) } else { ProgressView().controlSize(.small) }
                Text(title).font(.subheadline.weight(.semibold))
                if let detail { Text(detail).font(.footnote).foregroundStyle(palette.softInk).lineLimit(1) }
                Spacer(minLength: 4)
                if let button {
                    Text(button).font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 12).padding(.vertical, 6)
                        .background(palette.subtleFill, in: .capsule)
                } else {
                    Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(palette.softInk)
                }
            }
            .foregroundStyle(palette.ink)
            .padding(.horizontal, 14)
            .frame(maxWidth: .infinity, minHeight: 48)
            .background(palette.card, in: .rect(cornerRadius: 16, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 16).padding(.vertical, 6)
    }

    private func run(_ work: @escaping () async throws -> Void) {
        Task {
            do { try await work() } catch { self.error = FriendlyError.message(for: error) }
        }
    }
}

/// 改名 and 删除, shared by the open space and its tile.
private struct SpaceActions: ViewModifier {
    let space: Space
    @Binding var renaming: Bool
    @Binding var deleting: Bool
    var onDeleted: () -> Void
    @State private var name = ""
    @State private var error: String?

    func body(content: Content) -> some View {
        content
            .onChange(of: renaming) { _, on in if on { name = space.title } }
            .alert("改名", isPresented: $renaming) {
                TextField("名称", text: $name)
                Button("取消", role: .cancel) {}
                Button("保存") {
                    let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !clean.isEmpty, clean != space.title { SpaceStore.shared.edit(space.id, title: String(clean.prefix(40))) }
                }
            }
            .confirmationDialog("删除「\(space.title)」？里面的内容也会一起删掉。", isPresented: $deleting, titleVisibility: .visible) {
                Button("删除", role: .destructive) {
                    Task {
                        do {
                            try await SpaceStore.shared.delete(space.id)
                            onDeleted()
                        } catch { self.error = FriendlyError.message(for: error) }
                    }
                }
            }
            .alert("没删掉", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {} message: { Text(error ?? "") }
    }
}

extension View {
    func spaceActions(_ space: Space, renaming: Binding<Bool>, deleting: Binding<Bool>, onDeleted: @escaping () -> Void = {}) -> some View {
        modifier(SpaceActions(space: space, renaming: renaming, deleting: deleting, onDeleted: onDeleted))
    }
}

/// 让奶蛙改: say what should be different.
struct SpaceChangeSheet: View {
    let space: Space
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme
    @State private var text = ""
    @State private var busy = false
    @State private var error = ""
    @FocusState private var focused: Bool

    var body: some View {
        let palette = NaiwaPalette(scheme)
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        NavigationStack {
            VStack(alignment: .leading, spacing: 14) {
                TextField("比如：加一个按类别的合计", text: $text, axis: .vertical)
                    .lineLimit(3 ... 8)
                    .focused($focused)
                    .padding(14)
                    .background(palette.card, in: .rect(cornerRadius: 16, style: .continuous))
                Text(error.isEmpty ? String(localized: "里面的内容会保留，改好后自动换上。") : error)
                    .font(.footnote).foregroundStyle(error.isEmpty ? palette.softInk : .red)
                Spacer(minLength: 0)
                Button {
                    busy = true; error = ""
                    Task {
                        defer { busy = false }
                        do {
                            try await SpaceStore.shared.build(clean, spaceID: space.id)
                            Haptics.success()
                            dismiss()
                        } catch { self.error = FriendlyError.message(for: error) }
                    }
                } label: { if busy { ProgressView() } else { Text("让奶蛙改") } }
                    .buttonStyle(NaiwaPrimaryButton())
                    .disabled(clean.isEmpty || busy)
            }
            .padding(18)
            .background(palette.canvas.ignoresSafeArea())
            .navigationTitle("想怎么改「\(space.title)」")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } } }
        }
        .presentationDetents([.medium, .large])
        .onAppear { focused = true }
    }
}
