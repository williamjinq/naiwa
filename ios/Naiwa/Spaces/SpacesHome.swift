import SwiftUI

/// 空间: the small apps 奶蛙 has made for you, and the ones it's making now.
struct SpacesHome: View {
    @Environment(AgentStore.self) private var store
    @Environment(LifeStore.self) private var life
    @Environment(\.colorScheme) private var scheme
    @Environment(\.scenePhase) private var phase
    @State private var spaces = SpaceStore.shared
    @State private var path: [String] = []
    @State private var composer: ComposerRequest?
    @State private var openTask: TaskSheetTarget?
    @State private var changing: Space?
    @State private var error: String?
    /// Wider tiles for accessibility text sizes: two narrow columns would cut every title.
    @Environment(\.dynamicTypeSize) private var typeSize

    private var making: [SpaceStore.Build] { spaces.builds.filter { $0.spaceID == nil } }
    private var columns: [GridItem] {
        Array(repeating: GridItem(.flexible(), spacing: 12), count: typeSize.isAccessibilitySize ? 1 : 2)
    }

    var body: some View {
        let palette = NaiwaPalette(scheme)
        NavigationStack(path: $path) {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if let offline = spaces.offline, !spaces.spaces.isEmpty {
                        Label(String(localized: "\(offline)。改动会先存在手机上。"), systemImage: "wifi.slash")
                            .font(.footnote).foregroundStyle(palette.softInk)
                    }
                    if spaces.spaces.isEmpty, making.isEmpty { empty }
                    LazyVGrid(columns: columns, spacing: 12) {
                        ForEach(making) { build in
                            BuildTile(build: build, needsYou: store.needsYou(build.task)) {
                                openTask = TaskSheetTarget(id: build.id)
                            } onRetry: { retry(build) } onDismiss: { spaces.dismiss(build) }
                        }
                        ForEach(spaces.spaces) { space in
                            SpaceTile(space: space, build: spaces.builds.first { $0.spaceID == space.id },
                                      onOpen: { path = [space.id] }, onChange: { changing = space })
                        }
                    }
                    if !life.data.rooms.isEmpty, !store.isDemo {
                        Text("还有 \(life.data.rooms.count) 个旧空间在这台手机上，连上 Mac 后会自动搬过来。")
                            .font(.footnote).foregroundStyle(palette.softInk)
                    }
                }
                .padding(.horizontal, 16).padding(.top, 8).padding(.bottom, 32)
                .animation(.snappy, value: spaces.spaces.map(\.id))
            }
            .background(palette.canvas.ignoresSafeArea())
            .navigationTitle("空间")
            .toolbar {
                Button { composer = ComposerRequest(text: "") } label: { Image(systemName: "plus") }
                    .accessibilityLabel("新建空间")
            }
            .refreshable { await sync() }
            .navigationDestination(for: String.self) { SpaceView(id: $0) }
        }
        .sheet(item: $composer) { request in
            SpaceComposer(input: request.text) { if case .created(let space) = $0 { path = [space.id] } }
        }
        .sheet(item: $changing) { SpaceChangeSheet(space: $0) }
        .sheet(item: $openTask) { TaskDetailSheet(store: store, taskID: $0.id) }
        .alert("没办成", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {} message: { Text(error ?? "") }
        // Again when the Mac comes back: waiting edits go out and old rooms move over.
        .task(id: "\(store.currentUser?.id ?? "")\(store.isConnected)") { await sync() }
        .onChange(of: phase) { _, new in
            if new == .active { Task { await sync() } } else { spaces.flush() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .spacesPopToRoot)) { _ in path = [] }
        .onChange(of: spaces.requested, initial: true) { _, id in
            guard let id else { return }
            spaces.requested = nil
            spaces.activate(store)
            Task {
                if spaces.space(id) == nil { await spaces.refresh() }
                if spaces.space(id) != nil { path = [id] } else { error = spaces.offline ?? String(localized: "这个空间已经删了") }
            }
        }
        #if DEBUG
        .onAppear {
            // `-naiwaOpenSpace <id>` opens a space, `-naiwaSpaceCompose 1` the new-space sheet.
            guard !Self.launched else { return }
            Self.launched = true
            if let id = UserDefaults.standard.string(forKey: "naiwaOpenSpace") { spaces.open(id: id) }
            if UserDefaults.standard.bool(forKey: "naiwaSpaceCompose") { composer = ComposerRequest(text: "") }
        }
        #endif
    }

    #if DEBUG
    @MainActor private static var launched = false
    #endif

    private struct ComposerRequest: Identifiable { let id = UUID(); let text: String }

    private func sync() async {
        spaces.activate(store)
        await spaces.refresh()
        if spaces.offline == nil { await spaces.migrate(life) }
    }

    private func retry(_ build: SpaceStore.Build) {
        Task {
            do { try await spaces.retry(build) } catch { self.error = FriendlyError.message(for: error) }
        }
    }

    @ViewBuilder private var empty: some View {
        let palette = NaiwaPalette(scheme)
        if !spaces.loaded, spaces.offline == nil {
            ProgressView().frame(maxWidth: .infinity).padding(.top, 120)
        } else if let offline = spaces.offline {
            ContentUnavailableView {
                Label("看不到你的空间", systemImage: "wifi.slash")
            } description: { Text(offline) } actions: {
                Button("再试一次") { Task { await sync() } }.buttonStyle(.bordered)
            }
            .padding(.top, 60)
        } else {
            VStack(alignment: .leading, spacing: 6) {
                Text("说一句，奶蛙给你做个小工具").font(.title3.bold()).foregroundStyle(palette.ink)
                Text("清单、记账、打卡、分账……做好就能用，以后跟它聊天也能改里面的内容。")
                    .font(.subheadline).foregroundStyle(palette.softInk)
            }
            .padding(.top, 8).padding(.bottom, 4)
            LazyVGrid(columns: columns, spacing: 12) {
                ForEach(SpaceExample.all) { example in
                    Button { composer = ComposerRequest(text: example.prompt) } label: {
                        TileBody(icon: example.symbol, color: example.color, title: example.title, line: example.line, time: nil)
                    }
                    .buttonStyle(TilePress())
                }
            }
        }
    }
}

struct SpaceExample: Identifiable {
    let title: String, line: String, symbol: String, color: StickerColorToken, prompt: String
    var id: String { title }
    /// The app is showing Chinese; everything else gets English.
    static let chinese = Bundle.main.preferredLocalizations.first?.hasPrefix("zh") == true
    static let all = [
        SpaceExample(title: String(localized: "行李清单"), line: String(localized: "分类打勾，不落东西"), symbol: "suitcase", color: .sky,
                     prompt: String(localized: "做一个行李清单：按证件、衣物、洗漱、电子设备分组，能打勾、能加东西，显示还差几样。")),
        SpaceExample(title: String(localized: "记账"), line: String(localized: "随手记，看这个月花哪了"), symbol: chinese ? "yensign.circle" : "dollarsign.circle", color: .butter,
                     prompt: String(localized: "做一个记账本：输入金额、选类别就能记一笔，显示这个月总共花了多少、每个类别各多少。")),
        SpaceExample(title: String(localized: "健身打卡"), line: String(localized: "每周练了几次"), symbol: "figure.run", color: .mint,
                     prompt: String(localized: "做一个健身打卡：每天点一下记录练了什么，显示本周次数、连续几天，目标是一周三次。")),
        SpaceExample(title: String(localized: "聚餐 AA"), line: String(localized: "谁付了，谁该给谁"), symbol: "fork.knife", color: .blush,
                     prompt: String(localized: "做一个聚餐 AA：加上参加的人和每笔谁付了多少，算出最后谁该给谁多少钱。")),
    ]
}

// MARK: - Tiles

/// The look every tile shares: a pastel card with an icon, a title and one line.
private struct TileBody<Corner: View>: View {
    let icon: String
    let color: StickerColorToken
    let title: String
    let line: String
    let time: String?
    @ViewBuilder var corner: () -> Corner
    @Environment(\.colorScheme) private var scheme
    @ScaledMetric(relativeTo: .headline) private var well: CGFloat = 40

    var body: some View {
        let palette = NaiwaPalette(scheme)
        let tint = StickerTheme.color(for: color)
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .top) {
                Image(systemName: icon)
                    .font(.system(size: well * 0.45, weight: .semibold))
                    .foregroundStyle(palette.isDark ? tint : palette.ink)
                    .frame(width: well, height: well)
                    .background(palette.isDark ? tint.opacity(0.16) : Color.white.opacity(0.75), in: .circle)
                Spacer(minLength: 4)
                corner()
                if let time {
                    Text(time).font(.caption).foregroundStyle(palette.isDark ? palette.softInk : palette.ink.opacity(0.6)).padding(.top, 2)
                }
            }
            Spacer(minLength: 14)
            Text(title).font(.headline).foregroundStyle(palette.ink).lineLimit(2).multilineTextAlignment(.leading)
            // A blank line keeps the titles of a row level.
            Text(line.isEmpty ? " " : line).font(.footnote)
                .foregroundStyle(palette.isDark ? palette.softInk : palette.ink.opacity(0.68)).lineLimit(1)
        }
        .padding(14)
        .frame(maxWidth: .infinity, minHeight: 148, alignment: .leading)
        .background {
            RoundedRectangle(cornerRadius: 22, style: .continuous).fill(palette.card)
                .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).fill(tint.opacity(palette.isDark ? 0.10 : 0.42)))
        }
        .contentShape(.rect(cornerRadius: 22))
    }
}

extension TileBody where Corner == EmptyView {
    init(icon: String, color: StickerColorToken, title: String, line: String, time: String?) {
        self.init(icon: icon, color: color, title: title, line: line, time: time) { EmptyView() }
    }
}

private struct TilePress: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(.snappy(duration: 0.18), value: configuration.isPressed)
    }
}

private struct SpaceTile: View {
    let space: Space
    let build: SpaceStore.Build?
    let onOpen: () -> Void
    let onChange: () -> Void
    @State private var renaming = false
    @State private var deleting = false

    var body: some View {
        let changing = build?.task.isActive == true
        Button(action: onOpen) {
            TileBody(icon: space.icon, color: space.color, title: space.title, line: changing ? String(localized: "奶蛙在改…") : space.summary,
                     time: changing ? nil : Self.ago(space.updatedAt)) {
                if changing { ProgressView().controlSize(.small) }
            }
        }
        .buttonStyle(TilePress())
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("space_\(space.id)")
        .contextMenu {
            Button { renaming = true } label: { Label("改名", systemImage: "pencil") }
            Button(action: onChange) { Label("换个说法改一改", systemImage: "slider.horizontal.3") }.disabled(changing)
            Button(role: .destructive) { deleting = true } label: { Label("删除", systemImage: "trash") }
        }
        .spaceActions(space, renaming: $renaming, deleting: $deleting)
    }

    static func ago(_ iso: String) -> String? {
        guard let date = ISO8601Parser.parse(iso) else { return nil }
        if Date().timeIntervalSince(date) < 60 { return String(localized: "刚刚") }
        let f = RelativeDateTimeFormatter()
        f.locale = .current
        f.unitsStyle = .short
        return f.localizedString(for: date, relativeTo: Date())
    }
}

/// A space on its way, or one that didn't work out.
private struct BuildTile: View {
    let build: SpaceStore.Build
    let needsYou: Bool
    let onOpen: () -> Void
    let onRetry: () -> Void
    let onDismiss: () -> Void
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let palette = NaiwaPalette(scheme)
        let task = build.task
        Button(action: onOpen) {
            VStack(alignment: .leading, spacing: 4) {
                TaskStatusIcon(status: task.status).frame(width: 40, height: 40)
                Spacer(minLength: 14)
                Text(task.title.replacingOccurrences(of: "^(做空间：(做一个)?|New space: )", with: "", options: .regularExpression))
                    .font(.headline).foregroundStyle(palette.ink).lineLimit(1)
                if task.status == "failed" {
                    HStack {
                        Text("没做成").font(.footnote).foregroundStyle(palette.softInk).lineLimit(1).minimumScaleFactor(0.8)
                        Spacer()
                        Button("重试", action: onRetry).font(.footnote.weight(.semibold)).lineLimit(1).fixedSize().buttonStyle(.bordered).controlSize(.small)
                    }
                } else {
                    Text(needsYou ? task.statusText : (task.progressNote ?? String(localized: "准备开始")))
                        .font(.footnote.weight(needsYou ? .semibold : .regular))
                        .foregroundStyle(needsYou ? palette.ink : palette.softInk)
                        .lineLimit(2, reservesSpace: true).multilineTextAlignment(.leading)
                        .contentTransition(.opacity)
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, minHeight: 148, alignment: .leading)
            .background(palette.card, in: .rect(cornerRadius: 22, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(palette.dashed, style: StrokeStyle(lineWidth: 1.2, dash: [5, 4])))
            .contentShape(.rect(cornerRadius: 22))
        }
        .buttonStyle(TilePress())
        .contextMenu {
            if task.status == "failed" {
                Button(role: .destructive, action: onDismiss) { Label("移除", systemImage: "trash") }
            }
        }
    }
}

// MARK: - Chat card

/// The spaces a reply made or changed; tap to open one.
struct SpaceCards: View {
    let events: [ToolEvent]
    @Environment(LifeStore.self) private var life
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let refs = events.filter { $0.status == "done" }.compactMap(\.space).reduce(into: [SpaceRef]()) { list, ref in
            // One card per space, with its latest name.
            if let i = list.firstIndex(where: { $0.id == ref.id }) { list[i] = ref } else { list.append(ref) }
        }
        if !refs.isEmpty {
            let palette = NaiwaPalette(scheme)
            VStack(spacing: 8) {
                ForEach(refs, id: \.id) { ref in
                    let live = SpaceStore.shared.space(ref.id)
                    let tint = StickerTheme.color(for: live?.color ?? ref.color)
                    Button { life.openSpace(ref.id) } label: {
                        HStack(spacing: 12) {
                            Image(systemName: Space.icon(live?.symbol ?? ref.symbol))
                                .font(.system(size: 17, weight: .semibold))
                                .foregroundStyle(palette.isDark ? tint : palette.ink)
                                .frame(width: 42, height: 42)
                                .background(tint.opacity(palette.isDark ? 0.18 : 0.5), in: .rect(cornerRadius: 12, style: .continuous))
                            VStack(alignment: .leading, spacing: 2) {
                                Text(live?.title ?? ref.title).font(.subheadline.weight(.semibold)).foregroundStyle(palette.ink).lineLimit(1)
                                Text(live.map(\.summary).flatMap { $0.isEmpty ? nil : $0 } ?? String(localized: "一个空间")).font(.footnote).foregroundStyle(palette.softInk).lineLimit(1)
                            }
                            Spacer(minLength: 4)
                            Text("打开").font(.subheadline.weight(.semibold)).foregroundStyle(palette.ink)
                                .padding(.horizontal, 14).padding(.vertical, 7)
                                .background(palette.subtleFill, in: .capsule)
                        }
                        .padding(12)
                        .background(palette.subtleFill, in: .rect(cornerRadius: 16, style: .continuous))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("打开空间 \(live?.title ?? ref.title)")
                }
            }
        }
    }
}
