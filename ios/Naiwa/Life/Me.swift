import SwiftUI

/// Your things (favorites, spaces, feeds) and what Naiwa keeps for you in the cloud.
struct MeView: View {
    @Environment(AgentStore.self) private var store
    @Environment(LifeStore.self) private var life
    @State private var sheet: ProfileTab?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack(spacing: 14) {
                        Image("NaiwaLogo").resizable().frame(width: 56, height: 56).clipShape(.rect(cornerRadius: 16))
                        VStack(alignment: .leading, spacing: 3) {
                            Text(store.currentUser?.displayName ?? "奶蛙").font(.system(size: 20, weight: .bold))
                            if let email = store.currentUser?.email, !email.isEmpty {
                                Text(email).font(.system(size: 14)).foregroundStyle(.secondary)
                            }
                        }
                    }
                    .padding(.vertical, 4)
                }
                Section {
                    NavigationLink { LibraryView() } label: {
                        row("收藏", "bookmark", count: life.data.saved.count)
                    }
                    NavigationLink { RoomsView() } label: {
                        row("空间", "square.grid.2x2", count: life.data.rooms.count)
                    }
                    NavigationLink { FeedsView() } label: {
                        row("RSS 订阅", "dot.radiowaves.up.forward", count: life.data.feeds.count)
                    }
                } footer: {
                    Text("收藏、空间和订阅目前只保存在这台设备上。")
                }
                Section("奶蛙") {
                    Button { sheet = .about } label: { row("记忆", "brain") }
                    Button { sheet = .tasks } label: { row("任务与定时任务", "clock", count: store.activeTasks.count) }
                    Button { sheet = .approvals } label: { row("待确认", "checkmark.shield", count: store.pendingApprovals.count) }
                    Button { sheet = .connectors } label: { row("连接器", "point.3.connected.trianglepath.dotted") }
                    Button { sheet = .settings } label: { row("设置", "gearshape") }
                }
                .foregroundStyle(.primary)
            }
            .navigationTitle("我的")
            .sheet(item: $sheet) { NaiwaProfileSheet(store: store, initialTab: $0) }
        }
    }

    private func row(_ title: String, _ icon: String, count: Int = 0) -> some View {
        HStack {
            Label(title, systemImage: icon)
            Spacer()
            if count > 0 { Text("\(count)").foregroundStyle(.secondary) }
        }
    }
}
