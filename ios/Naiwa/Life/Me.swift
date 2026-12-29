import SwiftUI

/// Pages pushed from 我.
enum MePage: Hashable {
    case mac, reports, library, feeds, profile(ProfileTab)

    #if DEBUG
    init?(launch: String) {
        switch launch {
        case "mac": self = .mac
        case "reports": self = .reports
        case "library": self = .library
        case "feeds": self = .feeds
        case "tasks": self = .profile(.tasks)
        case "about": self = .profile(.about)
        case "connectors": self = .profile(.connectors)
        case "approvals": self = .profile(.approvals)
        case "settings": self = .profile(.settings)
        default: return nil
        }
    }
    #endif
}

/// Your Mac, what Naiwa is doing and has reported, your saved things, and everything there is to set up.
struct MeView: View {
    @Binding var path: NavigationPath
    @Environment(AgentStore.self) private var store
    @Environment(LifeStore.self) private var life
    @Environment(\.colorScheme) private var scheme
    @State private var link = MacLink.shared
    @ScaledMetric(relativeTo: .title3) private var avatar: CGFloat = 56

    var body: some View {
        NavigationStack(path: $path) {
            List {
                if store.isDemo {
                    Section {
                        Button("连接我的 Mac") { Task { await link.leaveDemo(store) } }
                    } header: {
                        Text("正在看演示")
                    } footer: {
                        Text("这里的内容都是示例，什么也不会真的发出去。")
                    }
                }
                Section { account }
                Section {
                    NavigationLink(value: MePage.mac) { macRow }
                } footer: {
                    if link.reach == .offline { Text("Mac 没有回应，点进去看看怎么恢复。") }
                }
                Section {
                    NavigationLink(value: MePage.profile(.tasks)) { row("任务", "list.bullet.clipboard", count: store.activeTasks.count) }
                    NavigationLink(value: MePage.reports) { row("报告与订阅", "newspaper") }
                }
                Section {
                    NavigationLink(value: MePage.library) { row("收藏", "bookmark", count: life.data.saved.count) }
                    NavigationLink(value: MePage.feeds) { row("RSS 订阅", "dot.radiowaves.up.forward", count: life.data.feeds.count) }
                } footer: {
                    Text("收藏的文字和链接会同步到你的 Mac，奶蛙给你出主意时会用到，用到的内容会发给你选的模型服务商。照片和订阅只保存在这台手机上。")
                }
                Section("奶蛙") {
                    NavigationLink(value: MePage.profile(.about)) { row("关于你与记忆", "brain", count: store.memories.count) }
                    NavigationLink(value: MePage.profile(.connectors)) { row("连接器", "link", count: store.connectors.filter(\.isActive).count) }
                    NavigationLink(value: MePage.profile(.approvals)) { row("审批记录", "checkmark.shield") }
                    NavigationLink(value: MePage.profile(.settings)) { row("设置", "gearshape") }
                }
            }
            .navigationTitle("我")
            .navigationDestination(for: MePage.self) { page in
                switch page {
                case .mac: MyMacView()
                case .reports: DiscoverView()
                case .library: LibraryView()
                case .feeds: FeedsView()
                case .profile(let tab): ProfilePage(tab: tab)
                }
            }
        }
    }

    private var account: some View {
        let name = store.currentUser?.displayName ?? ""
        let palette = NaiwaPalette(scheme)
        return HStack(spacing: 14) {
            Text(name.first.map { String($0).uppercased() } ?? String(localized: "我"))
                .font(.title2.weight(.semibold))
                .foregroundStyle(palette.onUserBubble)
                .frame(width: avatar, height: avatar)
                .background(palette.userBubble, in: Circle())
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(name.isEmpty ? String(localized: "我") : name).font(.title3.bold())
                // A paired account has no real address of its own.
                if !link.isPaired, let email = store.currentUser?.email, !email.isEmpty {
                    Text(email).font(.subheadline).foregroundStyle(.secondary)
                }
            }
        }
        .padding(.vertical, 4)
    }

    private var macRow: some View {
        HStack {
            Label(link.isLegacyCloud && !link.isPaired ? String(localized: "换到我的 Mac") : link.name, systemImage: "macmini")
            Spacer()
            if link.isPaired { MacStatusLabel() }
        }
    }

    private func row(_ title: LocalizedStringKey, _ icon: String, count: Int = 0) -> some View {
        HStack {
            Label(title, systemImage: icon)
            Spacer()
            if count > 0 { Text("\(count)").foregroundStyle(.secondary) }
        }
    }
}

/// One page of Naiwa's profile, pushed.
struct ProfilePage: View {
    let tab: ProfileTab
    @Environment(AgentStore.self) private var store

    var body: some View {
        NaiwaProfileSheet(store: store, initialTab: tab, embedded: true)
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
    }

    private var title: String {
        switch tab {
        case .about: return String(localized: "关于你")
        case .tasks: return String(localized: "任务")
        case .approvals: return String(localized: "审批记录")
        case .connectors: return String(localized: "连接器")
        case .settings: return String(localized: "设置")
        }
    }
}
