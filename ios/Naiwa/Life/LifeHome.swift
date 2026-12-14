import SwiftUI

/// Signed-in home: chat with Naiwa, read what it found, and keep what matters.
struct LifeHome: View {
    @Bindable var store: AgentStore
    @State private var life: LifeStore
    @Environment(\.scenePhase) private var phase

    init(store: AgentStore, account: String) {
        self.store = store
        _life = State(initialValue: LifeStore(account: account))
    }

    var body: some View {
        @Bindable var state = life
        TabView(selection: $state.tab) {
            ChatView(store: store)
                .tabItem { Label("奶蛙", systemImage: "bubble.left.and.bubble.right.fill") }.tag(0)
            DiscoverView()
                .tabItem { Label("发现", systemImage: "sparkles") }.tag(1)
            MeView()
                .tabItem { Label("我的", systemImage: "person.crop.circle") }.tag(2)
        }
        .tint(Color.primary)
        .sheet(item: $state.importPick) { pick in CaptureView(pick: pick) }
        .environment(life).environment(store)
        .onAppear {
            consumeShared()
            #if DEBUG
            // `-naiwaDemoHome 1` opens a tab directly, for screenshots.
            if store.isDemo { life.tab = UserDefaults.standard.integer(forKey: "naiwaDemoHome") }
            #endif
        }
        .onChange(of: phase) { _, new in if new == .active { consumeShared() } }
        .onChange(of: store.jumpToMessageID) { _, id in if id != nil { life.tab = 0 } }
        .alert("奶蛙", isPresented: Binding(get: { life.notice != nil }, set: { if !$0 { life.notice = nil } })) {
            Button("好") {}
        } message: { Text(life.notice ?? "") }
    }

    /// Picks up the oldest item saved from the system share sheet, one at a time.
    private func consumeShared() {
        guard life.importPick == nil, let item = SharedQueue.first() else { return }
        life.importPick = Pick(id: item.id, title: item.title, note: item.body, topic: "收藏", source: item.url)
    }
}

/// Ink-filled capsule, the primary action style across Naiwa.
struct NaiwaPrimaryButton: ButtonStyle {
    @Environment(\.colorScheme) private var scheme
    func makeBody(configuration: Configuration) -> some View {
        let palette = NaiwaPalette(scheme)
        configuration.label
            .font(.system(size: 16, weight: .semibold))
            .frame(maxWidth: .infinity).frame(height: 50)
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
            .font(.system(size: 16, weight: .semibold))
            .frame(maxWidth: .infinity).frame(height: 50)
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
