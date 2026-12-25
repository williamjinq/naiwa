import SwiftUI

/// Signed-in home: chat with Naiwa, read what it found, and keep what matters.
struct LifeHome: View {
    @Bindable var store: AgentStore
    @State private var life: LifeStore
    @State private var tabTaps = 0
    @State private var tasksPath = NavigationPath()
    @State private var mePath = NavigationPath()
    @Environment(\.scenePhase) private var phase
    @Environment(\.colorScheme) private var scheme

    init(store: AgentStore, account: String) {
        self.store = store
        let life = LifeStore(account: account)
        #if DEBUG
        // `-naiwaDemoHome 1` opens a tab directly, for screenshots.
        if store.isDemo { life.tab = min(Tab.me, UserDefaults.standard.integer(forKey: "naiwaDemoHome")) }
        // `-naiwaOpenMac 1` opens 我的 Mac with a canned Mac.
        if UserDefaults.standard.bool(forKey: "naiwaOpenMac") {
            life.tab = Tab.me
            var path = NavigationPath()
            path.append(MePage.mac)
            _mePath = State(initialValue: path)
        }
        #endif
        _life = State(initialValue: life)
    }

    /// Tab tags. Connectors, approvals and settings live inside 我的.
    enum Tab { static let chat = 0, discover = 1, tasks = 2, me = 3 }

    var body: some View {
        @Bindable var state = life
        TabView(selection: Binding(get: { life.tab }, set: { tab in
            if tab == life.tab { popToRoot(tab) }
            guard tab != life.tab else { return }
            life.tab = tab
            tabTaps += 1
        })) {
            ChatView(store: store)
                .tabItem { tabLabel("奶蛙", "bubble.left.and.bubble.right", Tab.chat) }.tag(Tab.chat)
            DiscoverView()
                .tabItem { tabLabel("发现", "newspaper", Tab.discover) }.tag(Tab.discover)
            NavigationStack(path: $tasksPath) {
                NaiwaProfileSheet(store: store, initialTab: .tasks, embedded: true)
                    .navigationTitle("任务")
                    .navigationBarTitleDisplayMode(.inline)
                    .safeAreaInset(edge: .top, spacing: 0) { approvalsBanner }
                    .navigationDestination(for: ProfileTab.self) { ProfilePage(tab: $0) }
            }
            .tabItem { tabLabel("任务", "list.bullet.clipboard", Tab.tasks) }
            // A task waiting for a yes is in both lists: count it once.
            .badge(max(store.activeTasks.count, store.pendingApprovals.count))
            .tag(Tab.tasks)
            MeView(path: $mePath)
                .tabItem { tabLabel("我的", "person.crop.circle", Tab.me) }
                .tag(Tab.me)
        }
        // Direct taps only: a deep link that switches tabs stays quiet.
        .onChange(of: tabTaps) { _, _ in Haptics.select() }
        .tint(Color.primary)
        .sheet(item: $state.importPick) { pick in CaptureView(pick: pick) }
        .environment(life).environment(store)
        .onAppear {
            consumeShared()
        }
        .onChange(of: phase) { _, new in if new == .active { consumeShared() } }
        .onChange(of: store.jumpToMessageID) { _, id in if id != nil { life.tab = 0 } }
        .alert("奶蛙", isPresented: Binding(get: { life.notice != nil }, set: { if !$0 { life.notice = nil } })) {
            Button("好") {}
        } message: { Text(life.notice ?? "") }
    }

    private func popToRoot(_ tab: Int) {
        if tab == Tab.tasks { tasksPath = NavigationPath() }
        if tab == Tab.me { mePath = NavigationPath() }
    }

    /// What's waiting for a yes, pinned above the task list.
    @ViewBuilder private var approvalsBanner: some View {
        let count = store.pendingApprovals.count
        if count > 0 {
            let palette = NaiwaPalette(scheme)
            NavigationLink(value: ProfileTab.approvals) {
                HStack(spacing: 10) {
                    Image(systemName: "checkmark.shield.fill")
                    Text("有 \(count) 件事等你确认").fontWeight(.semibold)
                    Spacer()
                    Image(systemName: "chevron.right").font(.footnote.weight(.semibold))
                }
                .font(.subheadline)
                .foregroundStyle(palette.onUserBubble)
                .padding(.horizontal, 16)
                .frame(minHeight: 48)
                .background(palette.userBubble, in: .rect(cornerRadius: 16, style: .continuous))
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 18)
            .padding(.vertical, 8)
            .background(palette.canvas)
        }
    }

    /// Smaller-than-default glyph, outline unless selected. Rendered once each: tab bars redraw on every switch.
    private func tabLabel(_ title: String, _ symbol: String, _ tag: Int) -> some View {
        let selected = life.tab == tag
        return Label {
            Text(title)
        } icon: {
            Image(uiImage: TabIcons.image(selected ? symbol + ".fill" : symbol, weight: selected ? .semibold : .regular))
        }
    }

    /// Picks up the oldest item saved from the system share sheet, one at a time.
    private func consumeShared() {
        guard life.importPick == nil, let item = SharedQueue.first() else { return }
        life.importPick = Pick(id: item.id, title: item.title, note: item.body, topic: "收藏", source: item.url)
    }
}

@MainActor private enum TabIcons {
    private static var made: [String: UIImage] = [:]
    static func image(_ name: String, weight: UIImage.SymbolWeight) -> UIImage {
        if let image = made[name] { return image }
        let image = TabGlyph.image(name, weight: weight)
        made[name] = image
        return image
    }
}

/// Ink-filled capsule, the primary action style across Naiwa.
struct NaiwaPrimaryButton: ButtonStyle {
    @Environment(\.colorScheme) private var scheme
    func makeBody(configuration: Configuration) -> some View {
        let palette = NaiwaPalette(scheme)
        configuration.label
            .font(.callout.weight(.semibold))
            .frame(maxWidth: .infinity).frame(minHeight: 50)
            .foregroundStyle(palette.onInk)
            .background(palette.ink, in: Capsule())
            .opacity(configuration.isPressed ? 0.85 : 1)
    }
}

/// Quiet capsule for secondary actions.
struct NaiwaSecondaryButton: ButtonStyle {
    @Environment(\.colorScheme) private var scheme
    func makeBody(configuration: Configuration) -> some View {
        let palette = NaiwaPalette(scheme)
        configuration.label
            .font(.callout.weight(.semibold))
            .frame(maxWidth: .infinity).frame(minHeight: 50)
            .foregroundStyle(palette.ink)
            .background(palette.subtleFill, in: Capsule())
            .opacity(configuration.isPressed ? 0.7 : 1)
    }
}

/// A saved item, article or space step in a list.
struct PickRow: View {
    let pick: Pick
    @Environment(LifeStore.self) private var life
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        HStack(spacing: 12) {
            thumbnail
            VStack(alignment: .leading, spacing: 3) {
                Text(pick.title).font(.system(size: 16, weight: .semibold)).lineLimit(2)
                let detail = pick.preview.isEmpty ? (pick.link?.host ?? "") : pick.preview
                if !detail.isEmpty {
                    Text(detail).font(.system(size: 14)).foregroundStyle(.secondary).lineLimit(2)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .contentShape(Rectangle())
    }

    @ViewBuilder private var thumbnail: some View {
        if let img = life.image(pick.photo) {
            Image(uiImage: img).resizable().scaledToFill().frame(width: 44, height: 44).clipShape(.rect(cornerRadius: 10))
        } else {
            Group {
                if let emoji = pick.emoji { Text(emoji).font(.system(size: 20)) }
                else { Image(systemName: pick.link != nil ? "link" : "text.alignleft").font(.system(size: 16, weight: .semibold)) }
            }
            .foregroundStyle(.secondary)
            .frame(width: 44, height: 44)
            .background(NaiwaPalette(scheme).subtleFill, in: .rect(cornerRadius: 10))
        }
    }
}
