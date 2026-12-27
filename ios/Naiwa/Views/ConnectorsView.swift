import SwiftUI

/// Last-known connectors per account, so the page opens on real state (and still shows it offline).
@MainActor private enum ConnectorCache {
    private struct Saved: Codable {
        var connectors: [ConnectorInfo]
        var available: [String: Bool]
        var catalog: [ConnectorCatalogEntry]
        var secretsReady: Bool
    }

    private static func file(_ user: String) -> URL {
        URL.cachesDirectory.appendingPathComponent("connectors-\(user.filter { $0.isLetter || $0.isNumber || $0 == "_" }).json")
    }

    /// True when the store already has, or now has, something real to show.
    static func restore(into store: AgentStore) -> Bool {
        if store.isDemo || !store.connectors.isEmpty { return true }
        guard let user = store.currentUser?.id, let data = try? Data(contentsOf: file(user)),
              let saved = try? JSONDecoder().decode(Saved.self, from: data),
              let raw = try? JSONEncoder().encode(saved.available),
              let available = try? JSONDecoder().decode(ConnectorAvailability.self, from: raw) else { return false }
        store.connectors = saved.connectors
        store.connectorAvailability = available
        if store.connectorCatalog.isEmpty { store.connectorCatalog = saved.catalog }
        store.connectorSecretsReady = saved.secretsReady
        return true
    }

    static func save(_ store: AgentStore) {
        // `all` is only filled by an answer from the server.
        guard !store.isDemo, let user = store.currentUser?.id, !store.connectorAvailability.all.isEmpty else { return }
        let saved = Saved(connectors: store.connectors, available: store.connectorAvailability.all,
                          catalog: store.connectorCatalog, secretsReady: store.connectorSecretsReady)
        try? JSONEncoder().encode(saved).write(to: file(user), options: .atomic)
    }
}

// MARK: - Connectors tab

/// "连接器" tab of the profile sheet: accounts, iPhone data, MCP servers and always-allowed actions.
/// `header` is rendered as the first, background-less row so the tab shares the profile's avatar header.
struct ConnectorsTab<Header: View>: View {
    @Bindable var store: AgentStore
    @ViewBuilder var header: () -> Header
    @Environment(\.colorScheme) private var colorScheme

    @State private var deviceOn: [DeviceDataSync.Source: Bool] = [:]
    @State private var showAddMCP = false
    @State private var mcpURL = ""
    @State private var mcpName = ""
    @State private var mcpToken = ""
    @State private var pendingDisconnect: ConnectorInfo?
    /// A device source the system said no to: point to Settings instead of silently flipping back.
    @State private var deniedSource: String?
    /// Real state is on screen (cached or fetched), so 未连接 can be believed.
    @State private var known = false

    private var palette: NaiwaPalette { NaiwaPalette(colorScheme) }

    var body: some View {
        List {
            Section {
                header()
                    .frame(maxWidth: .infinity)
                    .padding(.top, 12)
            }
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets())

            if let error = store.connectorError {
                Section {
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .font(.system(size: 14))
                        .foregroundStyle(.orange)
                }
            }
            if !store.connectorSecretsReady {
                Section {
                    Text("你的 Mac 还没生成连接密钥，暂时连不了账号。更新 Mac 上的奶蛙后重试。")
                        .font(.system(size: 14))
                        .foregroundStyle(palette.softInk)
                }
            }

            Section {
                accountRow(kind: "google_calendar", title: String(localized: "Google 日历"), icon: "calendar", available: store.connectorAvailability.googleCalendar)
                accountRow(kind: "gmail", title: "Gmail", icon: "envelope", available: store.connectorAvailability.gmail)
                accountRow(kind: "outlook", title: String(localized: "Outlook 邮件与日历"), icon: "tray.full", available: store.connectorAvailability.outlook)
                accountRow(kind: "notion", title: "Notion", icon: "doc.text", available: store.connectorAvailability.notion)
            } header: {
                Text("账号")
            } footer: {
                Text("同一个应用可以连多个账号（比如工作和个人邮箱）：点 ⋯ →「添加另一个账号」。Naiwa 会一起查，发信、建日程时用合适的那个。读取内容不需要你确认；发邮件、建日程、写 Notion 前会先弹出确认卡片。这些账号都通过 Composio 授权；Notion 只能看到你授权时勾选的页面。")
            }

            let moreApps = store.connectorCatalog.filter { !$0.builtin }
            if !moreApps.isEmpty {
                Section {
                    ForEach(moreApps) { app in
                        accountRow(kind: app.kind, title: app.name, icon: app.icon, available: store.connectorAvailability.isAvailable(app.kind), idleText: app.blurb)
                    }
                } header: {
                    Text("更多应用")
                } footer: {
                    Text("同样通过 Composio 一键授权。读取不用确认；发消息、建任务、改文件这类操作会先弹确认卡片。聊天里用到没连的应用时，Naiwa 也会直接弹出连接卡片。")
                }
            }

            Section {
                deviceToggle(.calendar, title: String(localized: "日历"), icon: "calendar.badge.clock", hint: String(localized: "包括同步到 iPhone 的所有账号"))
                deviceToggle(.reminders, title: String(localized: "提醒事项"), icon: "checklist", hint: String(localized: "只读未完成的提醒"))
                deviceToggle(.health, title: String(localized: "健康"), icon: "heart", hint: String(localized: "步数、活动、睡眠、静息心率（每日汇总）"))
            } header: {
                Text("iPhone")
            } footer: {
                if let at = store.deviceSync?.capturedAt, let date = ISO8601Parser.parse(at) {
                    Text("上次同步 \(date.formatted(.relative(presentation: .named)))。打开 App 时自动同步，定时任务用的是最近一次的数据。")
                } else {
                    Text("数据保存在你的 Mac 上，用于回答问题和定时任务。打开 App 时自动同步。")
                }
            }

            Section {
                ForEach(store.mcpConnectors) { c in
                    mcpRow(c)
                }
                Button {
                    showAddMCP = true
                } label: {
                    Label("添加 MCP 服务器", systemImage: "plus.circle")
                }
            } header: {
                Text("MCP 服务器")
            } footer: {
                Text("填入远程 MCP 地址（https，Streamable HTTP），例如 Linear、GitHub、Zapier。需要登录的服务器会自动打开授权页。")
            }
        }
        .scrollContentBackground(.hidden)
        .listSectionSpacing(20)
        .task {
            for s in DeviceDataSync.Source.allCases { deviceOn[s] = DeviceDataSync.shared.isEnabled(s) }
            if ConnectorCache.restore(into: store) { known = true }
            await store.loadConnectors()
            known = true
            ConnectorCache.save(store)
            await store.loadActions()
        }
        .onChange(of: store.connectors) { _, _ in if known { ConnectorCache.save(store) } }
        .alert("没有\(deniedSource ?? "")权限", isPresented: Binding(get: { deniedSource != nil }, set: { if !$0 { deniedSource = nil } })) {
            Button("去设置") {
                if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("在 iPhone 设置里允许奶蛙访问\(deniedSource ?? "")，再回来打开。")
        }
        .sheet(isPresented: $showAddMCP) { addMCPSheet }
        .confirmationDialog(
            "断开 \(pendingDisconnect.map(disconnectTitle) ?? "")？",
            isPresented: Binding(get: { pendingDisconnect != nil }, set: { if !$0 { pendingDisconnect = nil } }),
            titleVisibility: .visible
        ) {
            Button("断开", role: .destructive) {
                if let c = pendingDisconnect { Haptics.thud(); Task { await store.disconnect(c) } }
            }
        }
    }

    /// "Gmail（work@a.com）": with several accounts the address says which one goes.
    private func disconnectTitle(_ c: ConnectorInfo) -> String {
        if c.kind == "mcp" { return c.label }
        let name = store.connectorName(c.kind)
        return c.label == name || c.label.isEmpty ? name : String(localized: "\(name)（\(c.label)）")
    }

    // MARK: Rows

    /// An app and its accounts: one row while it has at most one account, then a row per account
    /// (work and personal Gmail, two Notion workspaces …) under the app's row.
    @ViewBuilder
    private func accountRow(kind: String, title: String, icon: String, available: Bool, idleText: String = String(localized: "未连接")) -> some View {
        let accounts = store.connectors(kind: kind)
        let single = accounts.count == 1 ? accounts.first : nil
        // Nothing known yet: don't claim 未连接 before the first answer.
        let loading = accounts.isEmpty && !known
        HStack(spacing: 12) {
            ConnectorIcon(kind: kind, fallback: icon, size: 30)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 15, weight: .semibold))
                Text(loading ? String(localized: "正在读取…") : subtitle(accounts, available: available, idleText: idleText))
                    .font(.system(size: 12.5))
                    .foregroundStyle(single?.status == "error" ? .orange : palette.softInk)
                    .lineLimit(1)
            }
            Spacer()
            if store.connectingKind == kind || loading {
                ProgressView()
            } else if accounts.isEmpty {
                connectButton(String(localized: "连接"), kind: kind, available: available)
            } else if let single, !single.isActive {
                connectButton(String(localized: "重新连接"), kind: kind, available: available, replacing: single)
            } else if let single {
                connectedBadge
                moreMenu {
                    Button("添加另一个账号", systemImage: "plus") { connect(kind: kind) }
                        .disabled(!available || !store.connectorSecretsReady || store.connectingKind != nil)
                    disconnectButton(single)
                }
            } else {
                connectButton(String(localized: "添加账号"), kind: kind, available: available)
            }
        }
        .buttonStyle(.borderless)

        if accounts.count > 1 {
            ForEach(accounts) { c in
                accountSubRow(c, kind: kind, available: available)
            }
        }
    }

    /// One account of an app with several, indented under the app's row.
    private func accountSubRow(_ c: ConnectorInfo, kind: String, available: Bool) -> some View {
        HStack(spacing: 10) {
            Image(systemName: c.isActive ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                .font(.system(size: 14))
                .foregroundStyle(c.isActive ? .green : .orange)
            VStack(alignment: .leading, spacing: 1) {
                Text(c.label)
                    .font(.system(size: 14))
                    .lineLimit(1)
                    .truncationMode(.middle)
                if !c.isActive {
                    Text(c.error ?? String(localized: "需要重新连接"))
                        .font(.system(size: 12))
                        .foregroundStyle(.orange)
                        .lineLimit(2)
                }
            }
            Spacer()
            if !c.isActive, store.connectingKind != kind {
                connectButton(String(localized: "重新连接"), kind: kind, available: available, replacing: c)
            }
            moreMenu {
                if !c.isActive {
                    Button("重新连接", systemImage: "arrow.clockwise") { connect(kind: kind, replacing: c) }
                        .disabled(!available || store.connectingKind != nil)
                }
                disconnectButton(c)
            }
        }
        .padding(.leading, 42)
        .buttonStyle(.borderless)
        .swipeActions {
            Button("断开", role: .destructive) { pendingDisconnect = c }
        }
    }

    private func connectButton(_ title: String, kind: String, available: Bool, replacing: ConnectorInfo? = nil) -> some View {
        Button(title) { connect(kind: kind, replacing: replacing) }
            .font(.system(size: 14, weight: .semibold))
            .disabled(!available || !store.connectorSecretsReady || store.connectingKind != nil)
    }

    private func connect(kind: String, replacing: ConnectorInfo? = nil) {
        Task { if await store.connect(kind: kind, replacing: replacing) { Haptics.success() } }
    }

    private func subtitle(_ accounts: [ConnectorInfo], available: Bool, idleText: String) -> String {
        guard available else { return String(localized: "Mac 上未配置") }
        guard let first = accounts.first else { return idleText }
        guard accounts.count == 1 else { return String(localized: "\(accounts.count) 个账号") }
        if first.status == "error" { return first.error ?? String(localized: "需要重新连接") }
        return first.label
    }

    private func deviceToggle(_ source: DeviceDataSync.Source, title: String, icon: String, hint: String) -> some View {
        Toggle(isOn: Binding(
            // Falls back to the saved setting so the first frame matches (no off → on flip).
            get: { deviceOn[source] ?? DeviceDataSync.shared.isEnabled(source) },
            set: { newValue in
                deviceOn[source] = newValue
                Haptics.select()
                Task {
                    let on = await store.setDeviceSource(source, enabled: newValue)
                    deviceOn[source] = on
                    if newValue, !on { deniedSource = title }
                }
            }
        )) {
            HStack(spacing: 12) {
                Image(systemName: icon)
                    .font(.system(size: 15, weight: .semibold))
                    .frame(width: 30, height: 30)
                    .background(Circle().fill(palette.subtleFill))
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.system(size: 15, weight: .semibold))
                    Text(hint).font(.system(size: 12.5)).foregroundStyle(palette.softInk).lineLimit(1).minimumScaleFactor(0.8)
                }
            }
        }
        .tint(palette.accent)
    }

    private func mcpRow(_ c: ConnectorInfo) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "puzzlepiece.extension")
                .font(.system(size: 15, weight: .semibold))
                .frame(width: 30, height: 30)
                .background(Circle().fill(palette.subtleFill))
            VStack(alignment: .leading, spacing: 2) {
                Text(c.label).font(.system(size: 15, weight: .semibold))
                Text(c.status == "error" ? (c.error ?? String(localized: "需要重新连接")) : String(localized: "\(c.tools.count) 个工具 · \(c.url.flatMap { URL(string: $0)?.host } ?? "")"))
                    .font(.system(size: 12.5))
                    .foregroundStyle(c.status == "error" ? .orange : palette.softInk)
                    .lineLimit(1)
            }
            Spacer()
            if c.status != "error" { connectedBadge }
            moreMenu {
                Button("刷新工具列表", systemImage: "arrow.clockwise") { Task { await store.refreshConnector(c) } }
                disconnectButton(c)
            }
        }
        .swipeActions {
            Button("断开", role: .destructive) { pendingDisconnect = c }
            Button("刷新") { Task { await store.refreshConnector(c) } }
        }
        .contextMenu {
            Button("刷新工具列表", systemImage: "arrow.clockwise") { Task { await store.refreshConnector(c) } }
            disconnectButton(c)
        }
    }

    /// Quiet "connected" state shown instead of an action button once an account/server is linked.
    private var connectedBadge: some View {
        // HStack instead of Label: Label's icon–title gap is too wide for a small badge.
        HStack(spacing: 3) {
            Image(systemName: "checkmark.circle.fill")
            Text("已连接")
        }
        .font(.system(size: 13, weight: .semibold))
        .foregroundStyle(.green)
    }

    /// Red text and red icon: menus tint only the title of a destructive item by default.
    private func disconnectButton(_ c: ConnectorInfo) -> some View {
        Button(role: .destructive) {
            pendingDisconnect = c
        } label: {
            Label {
                Text("断开")
            } icon: {
                Image(systemName: "trash").foregroundStyle(.red)
            }
        }
        .tint(.red)
    }

    /// "…" button; destructive actions like 断开 live here rather than inline.
    private func moreMenu<Items: View>(@ViewBuilder _ items: () -> Items) -> some View {
        Menu(content: items) {
            Image(systemName: "ellipsis")
                .font(.system(size: 14, weight: .bold))
                .foregroundStyle(palette.softInk)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .accessibilityLabel("更多")
    }

    // MARK: Add MCP

    private var addMCPSheet: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("https://mcp.example.com/mcp", text: $mcpURL)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    TextField("名称（可选）", text: $mcpName)
                } header: {
                    Text("服务器")
                }
                Section {
                    SecureField("Access token（可选）", text: $mcpToken)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                } footer: {
                    Text("大多数服务器留空即可，会自动跳转到授权页。只有不支持 OAuth 的服务器才需要粘贴 token。")
                }
                if let error = store.connectorError {
                    Section { Text(error).foregroundStyle(.orange).font(.system(size: 14)) }
                }
            }
            .navigationTitle("添加 MCP 服务器")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { showAddMCP = false }
                }
                ToolbarItem(placement: .confirmationAction) {
                    if store.connectingKind == "mcp" {
                        ProgressView()
                    } else {
                        Button("连接") {
                            Task {
                                let ok = await store.connect(
                                    kind: "mcp",
                                    url: mcpURL.trimmingCharacters(in: .whitespacesAndNewlines),
                                    name: mcpName.isEmpty ? nil : mcpName,
                                    token: mcpToken.isEmpty ? nil : mcpToken
                                )
                                if ok {
                                    Haptics.success()
                                    mcpURL = ""; mcpName = ""; mcpToken = ""
                                    showAddMCP = false
                                }
                            }
                        }
                        .disabled(!mcpURL.lowercased().hasPrefix("https://"))
                    }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}

// MARK: - App logos

/// An app's logo on a white tile (bundled in Assets → ConnectorLogos as `connector-<kind>`; the
/// white tile keeps dark logos like GitHub's visible in dark mode). Apps added on the server after
/// this build fall back to a category symbol.
struct ConnectorIcon: View {
    let kind: String
    let fallback: String
    var size: CGFloat = 30
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: size * 0.27, style: .continuous)
        if let logo = UIImage(named: "connector-\(kind)") {
            Image(uiImage: logo)
                .resizable()
                .scaledToFit()
                .padding(size * 0.16)
                .frame(width: size, height: size)
                .background(shape.fill(.white))
                .overlay(shape.stroke(Color.black.opacity(colorScheme == .dark ? 0 : 0.08), lineWidth: 0.5))
        } else {
            Image(systemName: fallback)
                .font(.system(size: size * 0.5, weight: .semibold))
                .frame(width: size, height: size)
                .background(Circle().fill(NaiwaPalette(colorScheme).subtleFill))
        }
    }
}

// MARK: - Connect suggestions in chat

/// "Connect Gmail" cards Naiwa shows when a request needs an app that isn't connected yet.
struct ConnectorSuggestionCards: View {
    @Bindable var store: AgentStore
    let events: [ToolEvent]

    var body: some View {
        let suggestions = events.filter { $0.connector != nil && $0.status == "done" }
        if !suggestions.isEmpty {
            VStack(spacing: 10) {
                ForEach(suggestions) { event in
                    ConnectorSuggestionCard(store: store, eventID: event.id, kind: event.connector ?? "", reason: event.detail)
                }
            }
        }
    }
}

struct ConnectorSuggestionCard: View {
    @Bindable var store: AgentStore
    let eventID: String
    let kind: String
    let reason: String
    @Environment(\.colorScheme) private var colorScheme

    private var palette: NaiwaPalette { NaiwaPalette(colorScheme) }
    private var entry: ConnectorCatalogEntry? { store.connectorCatalog.first { $0.kind == kind } }
    private var isConnected: Bool { store.connector(kind: kind)?.isActive ?? false }
    private var isConnecting: Bool { store.connectingKind == kind }
    private var answer: SuggestionAnswer? { store.suggestionAnswer(eventID: eventID) }

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            ConnectorIcon(kind: kind, fallback: entry?.icon ?? "app.connected.to.app.below.fill", size: 40)

            VStack(alignment: .leading, spacing: 3) {
                Text("连接 \(store.connectorName(kind))")
                    .font(.system(size: 14.5, weight: .semibold))
                    .foregroundStyle(palette.ink)
                Text(isConnected ? String(localized: "已连接，可以用了") : answer == .dismissed ? String(localized: "先不连，需要时在设置 → 连接器里连") : reason)
                    .font(.system(size: 12.5))
                    .foregroundStyle(palette.softInk)
                    .lineLimit(2)
            }
            Spacer(minLength: 4)

            if isConnected {
                HStack(spacing: 3) {
                    Image(systemName: "checkmark.circle.fill")
                    Text("已连接")
                }
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.green)
            } else if isConnecting {
                ProgressView().controlSize(.small)
            } else if answer != .dismissed {
                VStack(spacing: 6) {
                    Button {
                        Haptics.tap()
                        Task { await store.connectFromSuggestion(eventID: eventID, kind: kind) }
                    } label: {
                        Text("连接")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(palette.onInk)
                            .padding(.horizontal, 16)
                            .frame(height: 32)
                            .background(Capsule().fill(palette.ink))
                    }
                    .buttonStyle(.plain)
                    .disabled(store.connectingKind != nil || !store.connectorAvailability.isAvailable(kind))

                    Button("暂不") {
                        Haptics.select()
                        Task { await store.dismissSuggestion(eventID: eventID, kind: kind) }
                    }
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(palette.softInk)
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(14)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(palette.subtleFill)
                .overlay(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .stroke(palette.dashed, style: StrokeStyle(lineWidth: 1, dash: isConnected || answer == .dismissed ? [] : [4, 3]))
                )
        )
        .animation(.snappy(duration: 0.2), value: isConnected)
        .animation(.snappy(duration: 0.2), value: answer)
        .task {
            if store.connectorCatalog.isEmpty { await store.loadConnectors() }
        }
    }
}

// MARK: - Approval cards in chat

/// Approve / always allow / deny for write actions the agent prepared (shown under the reply).
struct ApprovalCards: View {
    @Bindable var store: AgentStore
    let events: [ToolEvent]

    var body: some View {
        let pending = events.filter { $0.status == "awaiting" && $0.actionId != nil }
        if !pending.isEmpty {
            VStack(spacing: 10) {
                ForEach(pending) { event in
                    ApprovalCard(store: store, actionID: event.actionId ?? "", fallbackLabel: event.label, fallbackDetail: event.detail)
                }
            }
        }
    }
}

/// One write action to approve, always allow, or deny. In chat it sits under the reply; in the
/// Profile's 审批 tab and a task's detail it also says where it came from.
struct ApprovalCard: View {
    @Bindable var store: AgentStore
    let actionID: String
    var fallbackLabel = ""
    var fallbackDetail = ""
    /// Show which task (or the chat) proposed it; tapping it calls `onOpenTask` with the top-level task id.
    var showsSource = false
    var onOpenTask: ((String) -> Void)? = nil
    @Environment(\.colorScheme) private var colorScheme

    private var palette: NaiwaPalette { NaiwaPalette(colorScheme) }
    @State private var failure: String?
    private var action: PendingAction? { store.actions[actionID] }
    /// `mac_run`: the command, then a blank line and the reason (worker/src/connectors/toolkit.ts).
    private var macCommand: (text: String, reason: String)? {
        guard let action, action.toolKey == "mac_run" else { return nil }
        guard let split = action.summary.range(of: "\n\n", options: .backwards) else { return (action.summary, "") }
        return (String(action.summary[..<split.lowerBound]), String(action.summary[split.upperBound...]))
    }
    /// Just tapped and still on its way to the server: shown as decided already.
    private var deciding: ActionDecision? { store.decidingActions[actionID] }
    private var status: String {
        if let deciding { return deciding == .deny ? "denied" : "running" }
        return action?.status ?? "pending"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if showsSource, let action { sourceLine(action) }
            HStack(spacing: 6) {
                Image(systemName: statusIcon)
                Text(action?.label ?? fallbackLabel)
                    .font(.system(size: 14, weight: .semibold))
                Spacer()
                if status == "running" {
                    ProgressView().controlSize(.mini)
                }
                if status != "pending" {
                    Text(statusText)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(palette.softInk)
                }
            }
            .foregroundStyle(palette.ink)

            if status == "pending", let command = macCommand {
                // A command that runs on your Mac with full access: all of it, never cut short.
                Text(command.text)
                    .font(.system(size: 13, design: .monospaced))
                    .foregroundStyle(palette.ink)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
                    .background(palette.card, in: .rect(cornerRadius: 10))
                if !command.reason.isEmpty {
                    Text(command.reason).font(.system(size: 13.5)).foregroundStyle(palette.softInk)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Text("批准后会以你的账号权限执行。看不懂就拒绝。")
                    .font(.system(size: 12.5)).foregroundStyle(palette.softInk)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text(action?.summary ?? fallbackDetail)
                    .font(.system(size: 13.5))
                    .foregroundStyle(palette.softInk)
                    .lineLimit(status == "pending" ? nil : 2)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            if let failure {
                Text(failure).font(.system(size: 13)).foregroundStyle(.red)
            }

            if status == "pending" {
                HStack(spacing: 8) {
                    button(String(localized: "批准"), filled: true) { await decide(.approve) }
                    if action?.allowAlways ?? false {
                        button(String(localized: "总是允许"), filled: false) { await decide(.always) }
                    }
                    button(String(localized: "拒绝"), filled: false) { await decide(.deny) }
                }
                .transition(.opacity)
            }
        }
        .padding(14)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(palette.subtleFill)
                .overlay(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .stroke(palette.dashed, style: StrokeStyle(lineWidth: 1, dash: status == "pending" ? [4, 3] : []))
                )
        )
        .animation(.snappy(duration: 0.2), value: status)
        .task {
            if action == nil { await store.loadActions() }
        }
    }

    @ViewBuilder
    private func sourceLine(_ action: PendingAction) -> some View {
        let text: String = {
            guard action.taskId != nil else { return String(localized: "聊天里") }
            if action.isFromSubtask { return String(localized: "子任务「\(action.taskTitle ?? "")」· 属于「\(action.rootTaskTitle ?? "")」") }
            return String(localized: "任务「\(action.taskTitle ?? "")」")
        }()
        let label = HStack(spacing: 4) {
            Image(systemName: action.taskId == nil ? "bubble.left" : "list.bullet.clipboard")
            Text(text).lineLimit(1)
            if action.rootTaskId != nil, onOpenTask != nil {
                Image(systemName: "chevron.right").font(.system(size: 9, weight: .bold))
            }
        }
        .font(.system(size: 12, weight: .medium))
        .foregroundStyle(palette.softInk)

        if let root = action.rootTaskId, let onOpenTask {
            Button { onOpenTask(root) } label: { label }.buttonStyle(.plain)
        } else {
            label
        }
    }

    private var statusIcon: String {
        switch status {
        case "approved": return "checkmark.circle.fill"
        case "running": return "checkmark.circle"
        case "denied": return "xmark.circle"
        case "failed": return "exclamationmark.triangle"
        default: return "hand.raised"
        }
    }

    private var statusText: String {
        switch status {
        case "approved": return String(localized: "已完成")
        case "running": return String(localized: "已批准，执行中…")
        case "denied": return String(localized: "已拒绝")
        case "failed": return String(localized: "没成功")
        default: return ""
        }
    }

    private func decide(_ decision: ActionDecision) async {
        guard deciding == nil else { return }
        if decision == .deny { Haptics.tap() } else { Haptics.success() }
        failure = nil
        failure = await store.decide(actionID: actionID, decision)
    }

    private func button(_ title: String, filled: Bool, action: @escaping () async -> Void) -> some View {
        Button {
            Task { await action() }
        } label: {
            Text(title)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(filled ? palette.onInk : palette.ink)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .padding(.horizontal, 14)
                .frame(height: 34)
                .background(Capsule().fill(filled ? palette.ink : palette.card))
                .overlay(Capsule().stroke(palette.stroke, lineWidth: filled ? 0 : 1))
        }
        .buttonStyle(.plain)
    }
}
