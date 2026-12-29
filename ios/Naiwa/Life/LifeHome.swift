import SwiftUI

/// Signed-in home: chat with Naiwa, the spaces it built, what needs you, and everything about you.
struct LifeHome: View {
    @Bindable var store: AgentStore
    @State private var life: LifeStore
    @State private var notices = NoticeStore.shared
    @State private var tabTaps = 0
    @State private var noticesPath = NavigationPath()
    @State private var mePath = NavigationPath()
    @Environment(\.scenePhase) private var phase

    init(store: AgentStore, account: String) {
        self.store = store
        let life = LifeStore(account: account)
        if store.isDemo, life.data.saved.isEmpty, UserDefaults.standard.string(forKey: "naiwaDemo") != "empty" { life.data.saved = SuggestionDemo.saved }
        #if DEBUG
        let defaults = UserDefaults.standard
        // `-naiwaDemoHome 0–3` opens a tab directly, for screenshots.
        if store.isDemo { life.tab = min(Tab.me, defaults.integer(forKey: "naiwaDemoHome")) }
        // `-naiwaOpenMac 1` opens 我的 Mac with a canned Mac; `-naiwaDemoMe tasks|reports|library|approvals|…` another page of 我.
        if let page = defaults.bool(forKey: "naiwaOpenMac") ? .mac : defaults.string(forKey: "naiwaDemoMe").flatMap(MePage.init(launch:)) {
            life.tab = Tab.me
            var path = NavigationPath()
            path.append(page)
            _mePath = State(initialValue: path)
        }
        #endif
        _life = State(initialValue: life)
    }

    /// Tab tags. Tasks, reports, connectors and settings live inside 我.
    enum Tab { static let chat = 0, spaces = 1, notices = 2, me = 3 }

    var body: some View {
        @Bindable var state = life
        TabView(selection: Binding(get: { life.tab }, set: { tab in
            if tab == life.tab { popToRoot(tab) }
            guard tab != life.tab else { return }
            life.tab = tab
            tabTaps += 1
        })) {
            ChatView(store: store)
                .tabItem { Label { Text("奶蛙") } icon: { Image(uiImage: TabIcons.mascot(selected: life.tab == Tab.chat)) } }
                .tag(Tab.chat)
            SpacesHome()
                .tabItem { tabLabel("空间", "square.grid.2x2", Tab.spaces) }
                .tag(Tab.spaces)
            NoticesView(store: store, path: $noticesPath)
                .tabItem { tabLabel("留意", "bell", Tab.notices) }
                .badge(notices.badge(store))
                .tag(Tab.notices)
            MeView(path: $mePath)
                .tabItem { tabLabel("我", "person.crop.circle", Tab.me) }
                .tag(Tab.me)
        }
        // Direct taps only: a deep link that switches tabs stays quiet.
        .onChange(of: tabTaps) { _, _ in Haptics.select() }
        .tint(Color.primary)
        .sheet(item: $state.importPick) { pick in CaptureView(pick: pick) }
        .environment(life).environment(store)
        .onAppear {
            consumeShared()
            openPushed()
        }
        .onChange(of: phase) { _, new in if new == .active { consumeShared() } }
        .onReceive(NotificationCenter.default.publisher(for: PushTap.name)) { _ in openPushed() }
        // Loaded here rather than when the tab opens, so the badge is right from the start. Again on return and on
        // reconnect: live events sent in between are gone.
        .task(id: "\(store.sessionToken)\(phase == .active)\(store.isConnected)") {
            guard phase == .active else { return }
            await notices.attach(store)
        }
        // After every change, and whenever the Mac is back.
        .task(id: SavedSync(saved: life.data.saved, session: store.sessionToken, active: phase == .active, connected: store.isConnected)) {
            guard phase == .active else { return }
            await life.syncSaved(store)
        }
        .onChange(of: store.jumpToMessageID) { _, id in if id != nil { life.tab = Tab.chat } }
        .alert("奶蛙", isPresented: Binding(get: { life.notice != nil }, set: { if !$0 { life.notice = nil } })) {
            Button("好") {}
        } message: { Text(life.notice ?? "") }
    }

    private struct SavedSync: Equatable { let saved: [Pick]; let session: String; let active, connected: Bool }

    private func popToRoot(_ tab: Int) {
        if tab == Tab.spaces { NotificationCenter.default.post(name: .spacesPopToRoot, object: nil) }
        if tab == Tab.notices { noticesPath = NavigationPath() }
        if tab == Tab.me { mePath = NavigationPath() }
    }

    /// A tapped notification lands on the tab it's about.
    private func openPushed() {
        guard let kind = PushTap.take() else { return }
        switch kind {
        case "approval", "notice": noticesPath = NavigationPath(); life.tab = Tab.notices
        case "chat": life.tab = Tab.chat
        default: break
        }
    }

    /// Smaller-than-default glyph, outline unless selected. Rendered once each: tab bars redraw on every switch.
    private func tabLabel(_ title: LocalizedStringKey, _ symbol: String, _ tag: Int) -> some View {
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

extension Notification.Name {
    /// The 空间 tab was tapped while it's in front.
    static let spacesPopToRoot = Notification.Name("naiwa.spacesPopToRoot")
}

/// The kind of the notification the user tapped, kept until the home screen is there to act on it.
@MainActor enum PushTap {
    static let name = Notification.Name("naiwa.pushTap")
    private static var kind: String?

    static func opened(_ kind: String?) {
        self.kind = kind
        NotificationCenter.default.post(name: name, object: nil)
    }

    static func take() -> String? {
        defer { kind = nil }
        return kind
    }
}

@MainActor private enum TabIcons {
    /// Naiwa's own face. Full colour art has no outline version, so it's dimmed on the other tabs instead.
    static func mascot(selected: Bool) -> UIImage {
        let name = "mascot-\(selected)"
        if let image = made[name] { return image }
        guard let logo = UIImage(named: "NaiwaLogo") else { return image("bubble.left.and.bubble.right", weight: .regular) }
        let rect = CGRect(x: 0, y: 0, width: 25, height: 25)
        let image = UIGraphicsImageRenderer(size: rect.size).image { _ in
            UIBezierPath(roundedRect: rect, cornerRadius: 7).addClip()
            logo.draw(in: rect, blendMode: .normal, alpha: selected ? 1 : 0.6)
        }.withRenderingMode(.alwaysOriginal)
        made[name] = image
        return image
    }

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
