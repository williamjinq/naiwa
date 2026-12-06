import SwiftUI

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

    private var palette: NaiwaPalette { NaiwaPalette(colorScheme) }

    static func title(for c: ConnectorInfo) -> String {
        switch c.kind {
        case "google_calendar": return "Google 日历"
        case "gmail": return "Gmail"
        case "outlook": return "Outlook"
        case "notion": return "Notion"
        default: return c.label
        }
    }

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
                    Text("服务器还没设置 CONNECTOR_SECRET，暂时无法连接账号。")
                        .font(.system(size: 14))
                        .foregroundStyle(palette.softInk)
                }
            }

            Section {
                accountRow(kind: "google_calendar", title: "Google 日历", icon: "calendar", available: store.connectorAvailability.googleCalendar)
                accountRow(kind: "gmail", title: "Gmail", icon: "envelope", available: store.connectorAvailability.gmail)
                accountRow(kind: "outlook", title: "Outlook 邮件与日历", icon: "tray.full", available: store.connectorAvailability.outlook)
                accountRow(kind: "notion", title: "Notion", icon: "doc.text", available: store.connectorAvailability.notion)
            } header: {
                Text("账号")
            } footer: {
                Text("Naiwa 读取内容不需要你确认；发邮件、建日程、写 Notion 前会先弹出确认卡片。这些账号都通过 Composio 授权；Notion 只能看到你授权时勾选的页面。")
            }

            Section {
                deviceToggle(.calendar, title: "日历", icon: "calendar.badge.clock", hint: "包括同步到 iPhone 的所有账号")
                deviceToggle(.reminders, title: "提醒事项", icon: "checklist", hint: "只读未完成的提醒")
                deviceToggle(.health, title: "健康", icon: "heart", hint: "步数、活动、睡眠、静息心率（每日汇总）")
            } header: {
                Text("iPhone")
            } footer: {
                if let at = store.deviceSync?.capturedAt, let date = ISO8601Parser.parse(at) {
                    Text("上次同步 \(date.formatted(.relative(presentation: .named)))。打开 App 时自动同步，定时任务用的是最近一次的数据。")
                } else {
                    Text("数据保存在你的 Naiwa 云端，用于回答问题和定时任务。打开 App 时自动同步。")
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
            await store.loadConnectors()
            await store.loadActions()
        }
        .sheet(isPresented: $showAddMCP) { addMCPSheet }
        .confirmationDialog(
            "断开 \(pendingDisconnect.map(Self.title(for:)) ?? "")？",
            isPresented: Binding(get: { pendingDisconnect != nil }, set: { if !$0 { pendingDisconnect = nil } }),
            titleVisibility: .visible
        ) {
            Button("断开", role: .destructive) {
                if let c = pendingDisconnect { Haptics.thud(); Task { await store.disconnect(c) } }
            }
        }
    }

    // MARK: Rows

    @ViewBuilder
    private func accountRow(kind: String, title: String, icon: String, available: Bool) -> some View {
        let c = store.connector(kind: kind)
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 15, weight: .semibold))
                .frame(width: 30, height: 30)
                .background(Circle().fill(palette.subtleFill))
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 15, weight: .semibold))
                Text(subtitle(c, available: available))
                    .font(.system(size: 12.5))
                    .foregroundStyle(c?.status == "error" ? .orange : palette.softInk)
                    .lineLimit(1)
            }
            Spacer()
            if store.connectingKind == kind {
                ProgressView()
            } else if let c, c.isActive {
                connectedBadge
                moreMenu {
                    disconnectButton(c)
                }
            } else {
                Button(c == nil ? "连接" : "重新连接") { Task { if await store.connect(kind: kind) { Haptics.success() } } }
                    .font(.system(size: 14, weight: .semibold))
                    .disabled(!available || !store.connectorSecretsReady || store.connectingKind != nil)
            }
        }
        .buttonStyle(.borderless)
    }

    private func subtitle(_ c: ConnectorInfo?, available: Bool) -> String {
        guard available else { return "服务器未配置" }
        guard let c else { return "未连接" }
        if c.status == "error" { return c.error ?? "需要重新连接" }
        return c.label
    }

    private func deviceToggle(_ source: DeviceDataSync.Source, title: String, icon: String, hint: String) -> some View {
        Toggle(isOn: Binding(
            get: { deviceOn[source] ?? false },
            set: { newValue in
                deviceOn[source] = newValue
                Haptics.select()
                Task { deviceOn[source] = await store.setDeviceSource(source, enabled: newValue) }
            }
        )) {
            HStack(spacing: 12) {
                Image(systemName: icon)
                    .font(.system(size: 15, weight: .semibold))
                    .frame(width: 30, height: 30)
                    .background(Circle().fill(palette.subtleFill))
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.system(size: 15, weight: .semibold))
                    Text(hint).font(.system(size: 12.5)).foregroundStyle(palette.softInk).lineLimit(1)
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
                Text(c.status == "error" ? (c.error ?? "需要重新连接") : "\(c.tools.count) 个工具 · \(c.url.flatMap { URL(string: $0)?.host } ?? "")")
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
                .frame(width: 30, height: 30)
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
    private var action: PendingAction? { store.actions[actionID] }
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

            Text(action?.summary ?? fallbackDetail)
                .font(.system(size: 13.5))
                .foregroundStyle(palette.softInk)
                .lineLimit(status == "pending" ? 12 : 2)
                .frame(maxWidth: .infinity, alignment: .leading)

            if status == "pending" {
                HStack(spacing: 8) {
                    button("批准", filled: true) { await decide(.approve) }
                    if action?.allowAlways ?? false {
                        button("总是允许", filled: false) { await decide(.always) }
                    }
                    button("拒绝", filled: false) { await decide(.deny) }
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
            guard action.taskId != nil else { return "聊天里" }
            if action.isFromSubtask { return "子任务「\(action.taskTitle ?? "")」· 属于「\(action.rootTaskTitle ?? "")」" }
            return "任务「\(action.taskTitle ?? "")」"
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
        case "approved": return "已完成"
        case "running": return "已批准，执行中…"
        case "denied": return "已拒绝"
        case "failed": return "没成功"
        default: return ""
        }
    }

    private func decide(_ decision: ActionDecision) async {
        guard deciding == nil else { return }
        if decision == .deny { Haptics.tap() } else { Haptics.success() }
        await store.decide(actionID: actionID, decision)
    }

    private func button(_ title: String, filled: Bool, action: @escaping () async -> Void) -> some View {
        Button {
            Task { await action() }
        } label: {
            Text(title)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(filled ? palette.onInk : palette.ink)
                .padding(.horizontal, 14)
                .frame(height: 34)
                .background(Capsule().fill(filled ? palette.ink : palette.card))
                .overlay(Capsule().stroke(palette.stroke, lineWidth: filled ? 0 : 1))
        }
        .buttonStyle(.plain)
    }
}
