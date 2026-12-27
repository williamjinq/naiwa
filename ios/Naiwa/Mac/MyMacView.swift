import SwiftUI

/// The Mac Naiwa runs on: whether it answers, how the phone reaches it, and what it's working with.
struct MyMacView: View {
    @Environment(AgentStore.self) private var store
    @Environment(\.colorScheme) private var scheme
    @State private var link = MacLink.shared
    @State private var logins: [SavedLogin] = []
    @State private var forgetting: SavedLogin?
    @State private var pairing: PairSheet.Mode?
    @State private var confirmDisconnect = false
    @State private var disconnecting = false

    private var palette: NaiwaPalette { NaiwaPalette(scheme) }
    private var offline: Bool { link.reach == .offline }

    var body: some View {
        List {
            if link.isLegacyCloud && !link.isPaired { cloudSections } else { macSections }
        }
        .navigationTitle(link.isLegacyCloud && !link.isPaired ? "云端" : "我的 Mac")
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await reload() }
        .task { await reload() }
        .sheet(item: $pairing) { PairSheet(store: store, mode: $0) }
        .confirmationDialog(
            "忘掉 \(forgetting?.site ?? "") 的登录？",
            isPresented: Binding(get: { forgetting != nil }, set: { if !$0 { forgetting = nil } }),
            titleVisibility: .visible
        ) {
            Button("忘掉这个登录", role: .destructive) { if let login = forgetting { forget(login) } }
        } message: {
            Text("之后奶蛙打开这个网站时会是未登录状态。")
        }
    }

    // MARK: Mac

    @ViewBuilder private var macSections: some View {
        Section {
            HStack(spacing: 14) {
                Image(systemName: "macmini.fill")
                    .font(.title2)
                    .foregroundStyle(palette.ink)
                    .frame(width: 56, height: 56)
                    .background(palette.subtleFill, in: .rect(cornerRadius: 16, style: .continuous))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text(link.name).font(.title3.bold())
                    MacStatusLabel()
                }
                Spacer()
                if link.isChecking { ProgressView() }
            }
            .padding(.vertical, 4)
        }

        if offline {
            Section {
                Label("Mac 开着，而且没有睡眠", systemImage: "moon.zzz")
                Label("手机和 Mac 在同一 Wi-Fi，或者都开着 Tailscale", systemImage: "wifi")
                Label("在 Mac 终端运行 naiwa status，看奶蛙是否在运行", systemImage: "terminal")
                Button("重新连接") { Task { await reload(); if link.reach == .online { Haptics.success() } } }
                    .disabled(link.isChecking)
            } header: {
                Text("连不上，检查一下")
            } footer: {
                Text("连上之前可以看已有的内容，新消息发不出去。")
            }
        }

        Section {
            if let host = link.info?.host {
                if let model = host.model { row("型号", model) }
                if let os = host.os { row("系统", os) }
                if let version = host.version { row("奶蛙版本", version) }
                if !offline, let uptime = host.uptimeSeconds { row("已运行", Self.uptime(uptime)) }
                if let disk = host.freeDiskGB { row("可用空间", "\(Int(disk.rounded())) GB") }
                if let folder = host.workspace { row("工作文件夹", folder) }
            }
            let address = MacAddress.describe(link.pairing?.current ?? store.serverURL)
            row("当前地址", address.host)
            row("连接方式", address.route)
        } header: {
            Text("这台 Mac")
        } footer: {
            if let count = link.pairing?.addresses.count, count > 1 {
                Text("记住了 \(count) 个地址，当前的不通时会自动换一个。")
            }
        }

        if let info = link.info {
            Section {
                state("浏览器", ok: info.browser?.ready == true,
                      info.browser?.ready == true ? String(localized: "可用") : info.browser?.installed == false ? String(localized: "没装 Chrome") : String(localized: "没启动"))
                state("模型", ok: info.llm?.ready == true, info.llm?.ready == true ? (info.llm?.model ?? String(localized: "可用")) : String(localized: "还没配置"))
            } header: {
                Text("能力")
            } footer: {
                if info.browser?.installed == false {
                    Text("在 Mac 上装好 Google Chrome，奶蛙才能替你打开网页、填表。")
                } else if info.llm?.ready == false {
                    Text("到「设置 → 模型」填上你的 API Key，奶蛙才能回答。")
                }
            }
        }

        if !logins.isEmpty {
            Section {
                ForEach(logins) { login in
                    HStack {
                        Label(login.site, systemImage: "key")
                        Spacer()
                        Button("忘掉") { forgetting = login }
                            .font(.subheadline)
                            .buttonStyle(.borderless)
                            .accessibilityLabel("忘掉 \(login.site) 的登录")
                    }
                }
            } header: {
                Text("已登录的网站")
            } footer: {
                Text("登录只存在这台 Mac 上，奶蛙的任务会直接用。")
            }
        }

        Section {
            Button("重新配对") { pairing = .scan }
            Button(role: .destructive) { confirmDisconnect = true } label: {
                HStack {
                    Text("断开")
                    Spacer()
                    if disconnecting { ProgressView() }
                }
            }
            .disabled(disconnecting)
            .confirmationDialog("断开「\(link.name)」？", isPresented: $confirmDisconnect, titleVisibility: .visible) {
                Button("断开", role: .destructive) {
                    Haptics.thud()
                    disconnecting = true
                    Task { await link.disconnect(store) }
                }
            } message: {
                Text("对话、记忆和文件都留在 Mac 上，重新配对就能接着用。")
            }
        }
    }

    // MARK: Old cloud account

    @ViewBuilder private var cloudSections: some View {
        Section {
            VStack(alignment: .leading, spacing: 8) {
                Text("你还在用云端账号").font(.headline)
                Text("奶蛙现在可以跑在你自己的 Mac 上：数据留在家里，浏览器和文件用的也是这台 Mac。")
                    .font(.subheadline).foregroundStyle(.secondary)
            }
            .padding(.vertical, 4)
            Button("扫码配对我的 Mac") { pairing = .scan }
            Button("手动输入") { pairing = .manual }
        } footer: {
            Text("收藏和空间会跟着过去；云端的对话和记忆不会自动搬到 Mac。")
        }
        Section { row("当前地址", MacAddress.describe(store.serverURL).host) }
    }

    // MARK: Pieces

    private func row(_ title: LocalizedStringKey, _ value: String) -> some View {
        LabeledContent(title) { Text(value).textSelection(.enabled).multilineTextAlignment(.trailing) }
    }

    private func state(_ title: LocalizedStringKey, ok: Bool, _ value: String) -> some View {
        LabeledContent(title) {
            HStack(spacing: 6) {
                Image(systemName: ok ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                    .foregroundStyle(ok ? Color.green : Color.orange)
                    .accessibilityHidden(true)
                Text(value)
            }
        }
    }

    private static func uptime(_ seconds: Double) -> String {
        let f = DateComponentsFormatter()
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = .current
        f.calendar = calendar
        f.allowedUnits = seconds >= 86400 ? [.day, .hour] : [.hour, .minute]
        f.unitsStyle = .full
        return seconds < 60 ? String(localized: "刚启动") : (f.string(from: seconds) ?? "")
    }

    private func reload() async {
        await link.ensureReachable(store)
        await link.refreshInfo(store)
        if store.isDemo {
            logins = (SpaceExample.chinese ? ["taobao.com", "github.com", "12306.cn"] : ["amazon.com", "github.com", "united.com"]).map { SavedLogin(site: $0, updatedAt: "") }
            return
        }
        guard link.reach != .offline else { return }
        if !store.isConnected { await store.refresh(announce: false) }
        if let fresh = try? await store.client.savedLogins() { logins = fresh }
    }

    private func forget(_ login: SavedLogin) {
        Haptics.thud()
        guard !store.isDemo else { logins.removeAll { $0.id == login.id }; return }
        Task {
            do {
                try await store.client.forgetLogin(login.site)
                withAnimation { logins.removeAll { $0.id == login.id } }
            } catch { await reload() }
        }
    }
}

/// "● 在线 · 同一网络", kept live.
struct MacStatusLabel: View {
    @State private var link = MacLink.shared

    var body: some View {
        HStack(spacing: 6) {
            Circle().fill(color).frame(width: 8, height: 8).accessibilityHidden(true)
            Text(text).font(.subheadline).foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }

    private var color: Color {
        switch link.reach {
        case .online: return .green
        case .offline: return .red
        case .unknown: return .gray
        }
    }

    private var text: String {
        switch link.reach {
        case .online: return link.pairing.map { String(localized: "在线 · \(MacAddress.describe($0.current).route)") } ?? String(localized: "在线")
        case .offline: return String(localized: "离线")
        case .unknown: return String(localized: "正在连接…")
        }
    }
}
