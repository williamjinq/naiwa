import Foundation
import UIKit

/// Background tasks: the chat agent delegates work to workers that run in their own sessions.
/// Progress and results arrive live over the router's WebSocket while the app is open.
extension AgentStore {
    /// Running top-level tasks as the user should see them (see `display`), the ones waiting on the user first.
    var activeTasks: [AgentTask] {
        let active = tasks.filter(\.isActive).map(display)
        return active.filter(needsYou) + active.filter { !needsYou($0) }
    }

    /// Approvals waiting on a top-level task, including its sub-tasks' (which the parent otherwise hides).
    func pendingApprovals(for task: AgentTask) -> [PendingAction] {
        pendingApprovals.filter { $0.rootTaskId == task.id || $0.taskId == task.id }
    }

    func needsYou(_ task: AgentTask) -> Bool {
        task.status == "waiting_input" || task.status == "waiting_approval" || !pendingApprovals(for: task).isEmpty
    }

    /// A task with its sub-tasks' pending approvals surfaced: a parent waiting on a sub-task that waits on
    /// the user shows as waiting on the user.
    func display(_ task: AgentTask) -> AgentTask {
        guard task.isActive, task.status != "waiting_input" else { return task }
        let waiting = pendingApprovals(for: task)
        guard let first = waiting.first else { return task }
        var shown = task
        shown.status = "waiting_approval"
        let what = waiting.count > 1 ? String(localized: "\(first.label) 等 \(waiting.count) 项") : first.label
        let title = first.taskTitle ?? ""
        shown.progressNote = first.isFromSubtask
            ? String(localized: "子任务「\(title)」要你确认：\(what)")
            : String(localized: "要你确认：\(what)")
        return shown
    }

    /// How many things are waiting on the user: tasks with a question or approval, plus the chat agent's own approvals.
    var waitingOnUserCount: Int {
        activeTasks.filter(needsYou).count + pendingApprovals.filter { $0.taskId == nil }.count
    }

    func task(_ id: String) -> AgentTask? {
        (tasks.first { $0.id == id } ?? taskChildren.values.lazy.flatMap { $0 }.first { $0.id == id }).map(display)
    }

    func upsertTask(_ task: AgentTask) {
        if let parent = task.parentId {
            var children = taskChildren[parent] ?? []
            if let i = children.firstIndex(where: { $0.id == task.id }) { children[i] = task } else { children.append(task) }
            taskChildren[parent] = children
            return
        }
        if let i = tasks.firstIndex(where: { $0.id == task.id }) {
            tasks[i] = task
        } else {
            tasks.insert(task, at: 0)
        }
    }

    func loadTasks() async {
        guard isAuthenticated, !isDemo, let list = try? await client.fetchTasks() else { return }
        tasks = list
    }

    /// Fetches a task and its timeline (when its detail page opens).
    func loadTask(_ id: String) async {
        guard isAuthenticated, !isDemo else { return }
        do {
            let detail = try await client.fetchTask(id: id)
            upsertTask(detail.task)
            taskSteps[id] = detail.steps
            if let children = detail.children { taskChildren[id] = children }
            // Approval cards in the timeline need their action states.
            if detail.steps.contains(where: { $0.actionId != nil }) { await loadActions() }
        } catch {
            // The detail opens on what the list already had; the chat's banner says when the network is down.
            netLog.error("task detail load failed: \(String(describing: error), privacy: .public)")
        }
    }

    /// Adds details, changes the plan, or answers the task's question; the worker reads it next step.
    /// Returns nil when sent, else a short message for the task's page (it's a sheet over the chat).
    func sendToTask(_ id: String, text: String) async -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if isDemo {
            // The scripted demo has no server: the note lands in the timeline like a sent one.
            appendStep(TaskStep(id: "step_\(UUID().uuidString.prefix(6))", taskId: id, kind: "steer", name: nil, label: String(localized: "你补充了"),
                                status: "pending", detail: trimmed, color: .sky, actionId: nil,
                                createdAt: ISO8601DateFormatter().string(from: Date())))
            return nil
        }
        do {
            let step = try await client.messageTask(id: id, text: trimmed)
            appendStep(step)
            return nil
        } catch {
            return String(localized: "没发出去：\(FriendlyError.message(for: error))")
        }
    }

    /// Returns nil when stopped, else a short message for the task's page.
    @discardableResult
    func cancelTask(_ id: String) async -> String? {
        if isDemo, var task = task(id) {
            task.status = "cancelled"
            upsertTask(task)
            return nil
        }
        do {
            upsertTask(try await client.cancelTask(id: id))
            return nil
        } catch {
            return String(localized: "没停下：\(FriendlyError.message(for: error))")
        }
    }

    private func appendStep(_ step: TaskStep) {
        var steps = taskSteps[step.taskId] ?? []
        guard !steps.contains(where: { $0.id == step.id }) else { return }
        steps.append(step)
        taskSteps[step.taskId] = steps
    }

    // MARK: Live events

    func connectLiveEvents() {
        guard isAuthenticated, let request = try? client.eventsRequest() else { return }
        if liveEvents == nil {
            liveEvents = LiveEventsSocket { [weak self] data in self?.handleLiveEvent(data) }
        }
        liveEvents?.connect(request)
    }

    func disconnectLiveEvents() {
        liveEvents?.disconnect()
    }

    /// A message pushed live (a task's report) goes where its time puts it: a report that started
    /// before the user's latest message sits above it, not between that message and its answer.
    private func insertByTime(_ message: ChatMessage) {
        guard let at = ISO8601Parser.parse(message.createdAt) else { return messages.append(message) }
        if let idx = messages.firstIndex(where: { other in
            guard let t = ISO8601Parser.parse(other.createdAt) else { return false }
            return t > at
        }) {
            messages.insert(message, at: idx)
        } else {
            messages.append(message)
        }
    }

    private func handleLiveEvent(_ data: Data) {
        guard let event = try? JSONDecoder().decode(RouterEventEnvelope.self, from: data) else { return }
        switch event.type {
        case "task":
            if let task = event.task {
                upsertTask(task)
                if task.origin == "routine", !task.isActive {
                    Task { await refresh(announce: false) }
                }
            }
        case "task_step":
            if let step = event.step { appendStep(step) }
        case "notice", "notice_scan":
            NoticeStore.shared.handle(data)
        case "message":
            guard let message = event.message, !messages.contains(where: { $0.id == message.id }) else { return }
            insertByTime(message)
            if message.role == "assistant" { noteReply() }
            if message.toolEvents.contains(where: { $0.actionId != nil }) {
                Task { await loadActions() }
            }
        case "space", "space_deleted":
            SpaceStore.shared.handle(data)
        default:
            break
        }
    }
}

/// The app's WebSocket to its chat router. Reconnects with backoff until disconnected on purpose.
@MainActor
final class LiveEventsSocket {
    private let onMessage: (Data) -> Void
    private var socket: URLSessionWebSocketTask?
    private var request: URLRequest?
    private var keepalive: Task<Void, Never>?
    private var reconnect: Task<Void, Never>?
    private var failures = 0

    init(onMessage: @escaping (Data) -> Void) {
        self.onMessage = onMessage
    }

    func connect(_ request: URLRequest) {
        // Already connected for this account: nothing to do.
        if socket != nil, self.request?.value(forHTTPHeaderField: "Authorization") == request.value(forHTTPHeaderField: "Authorization") { return }
        self.request = request
        open()
    }

    func disconnect() {
        request = nil
        reconnect?.cancel()
        reconnect = nil
        close()
    }

    private func open() {
        close()
        guard let request else { return }
        let task = URLSession.shared.webSocketTask(with: request)
        socket = task
        task.resume()
        receive(task)
        keepalive = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(25))
                guard let self, let socket = self.socket, socket === task else { return }
                socket.send(.string("ping")) { _ in }
            }
        }
    }

    private func close() {
        keepalive?.cancel()
        keepalive = nil
        socket?.cancel(with: .goingAway, reason: nil)
        socket = nil
    }

    private func receive(_ task: URLSessionWebSocketTask) {
        task.receive { [weak self] result in
            Task { @MainActor in
                guard let self, self.socket === task else { return }
                switch result {
                case .success(let message):
                    self.failures = 0
                    switch message {
                    case .string(let text) where text != "pong":
                        self.onMessage(Data(text.utf8))
                    case .data(let data):
                        self.onMessage(data)
                    default:
                        break
                    }
                    self.receive(task)
                case .failure:
                    self.scheduleReconnect()
                }
            }
        }
    }

    private func scheduleReconnect() {
        close()
        guard request != nil else { return }
        failures += 1
        let delay = min(30.0, pow(2.0, Double(min(failures, 5))))
        reconnect?.cancel()
        reconnect = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled else { return }
            self?.open()
        }
    }
}

// MARK: - Demo data

/// The demo offered on the welcome screen (scenario `tour`), with no network.
/// `-naiwaDemo idle|running|waiting|approvals|history|suggest|empty` (launch argument) fills the app with canned data and no network.
extension AgentStore {
    /// Two Gmail accounts, one Google Calendar, one Notion workspace that needs reconnecting.
    func loadDemoConnectors() {
        func c(_ id: String, _ kind: String, _ label: String, error: String? = nil) -> ConnectorInfo {
            ConnectorInfo(id: id, kind: kind, status: error == nil ? "active" : "error", label: label, url: nil, tools: [], error: error, createdAt: Self.iso(-86400))
        }
        connectors = [
            c("con_g1", "gmail", "alex@example.com"),
            c("con_g2", "gmail", "alex.personal@example.com"),
            c("con_c1", "google_calendar", "alex@example.com"),
            c("con_n1", "notion", "Naiwa Team"),
            c("con_n2", "notion", "Personal", error: "Sign-in expired. Reconnect in Settings → Connectors."),
        ]
        connectorAvailability = ConnectorAvailability(googleCalendar: true, gmail: true, outlook: true, notion: true, mcp: true)
    }

    func loadDemo(_ scenario: String) {
        isDemo = true
        #if DEBUG
        // `-naiwaDemoAppearance light|dark` pins the appearance for screenshots, regardless of the phone's setting.
        if let style = UserDefaults.standard.string(forKey: "naiwaDemoAppearance") {
            let ui: UIUserInterfaceStyle = style == "dark" ? .dark : style == "light" ? .light : .unspecified
            for case let scene as UIWindowScene in UIApplication.shared.connectedScenes {
                scene.windows.forEach { $0.overrideUserInterfaceStyle = ui }
            }
        }
        #endif
        sessionToken = "demo"
        currentUser = UserProfile(id: "u_demo", email: "demo@example.com", displayName: "Demo", createdAt: Self.iso(-86400 * 30))
        agentName = "Naiwa"
        loadDemoConnectors()
        messages = [
            Self.message("m1", "user", String(localized: "帮我查下明天去蒙特雷几点出发比较好"), -3600),
            Self.message("m2", "assistant", String(localized: "好，我去翻下你 Gmail 里的酒店和行程邮件，算好时间叫你。"), -3590, taskId: "t_done1"),
            Self.message("m3", "user", String(localized: "顺便看看这周末湾区有什么展"), -600),
            Self.message("m4", "assistant", String(localized: "交给我，查好了告诉你。"), -590, taskId: "t_run2"),
        ]
        if scenario == "long" {
            let questions = [
                String(localized: "帮我查下明天去蒙特雷几点出发比较好"), String(localized: "顺便看看这周末湾区有什么展"), String(localized: "SFMOMA 周六几点开门"),
                String(localized: "帮我记住我喜欢喝冰燕麦拿铁"), String(localized: "下周三下午有空吗"), String(localized: "给房东回个邮件说周五前转账"),
                String(localized: "推荐几本适合通勤听的有声书"), String(localized: "AirPods Pro 现在哪里最便宜"), String(localized: "提醒我值机时选连座"),
                String(localized: "今天的三件要事是什么"), String(localized: "帮我总结一下这周的会议纪要"), String(localized: "周末天气怎么样，要不要带伞"),
                String(localized: "找一家适合四个人的川菜馆"), String(localized: "明早 8 点叫我起床"),
            ]
            let answer = String(localized: "好的，我看了一下。\n\n") + String(repeating: String(localized: "这里是比较长的一段回答，包含一些细节和建议，方便你快速判断要不要继续。"), count: 4)
                + String(localized: "\n\n- 第一点：先确认时间\n- 第二点：再看交通\n- 第三点：最后订位")
            messages = questions.enumerated().flatMap { i, q -> [ChatMessage] in
                let at = TimeInterval(-86400 * 3 + i * 18000)
                return [Self.message("lq\(i)", "user", q, at), Self.message("la\(i)", "assistant", i % 3 == 0 ? answer : String(localized: "收到，交给我。"), at + 10)]
            }
        }
        if scenario == "bubbles" {
            messages = [
                Self.message("b1", "user", String(localized: "没卡能去 costco 加油么"), -400),
                Self.message("b2", "assistant", String(localized: "不行，Costco 加油是会员制的。\n\n油枪第一步要刷会员卡，没卡启动不了。有会员只是没带卡的话，用 Costco App 里的电子会员卡扫码一样能加。\n\n你们在去旧金山的路上，直接找个 Chevron 或 Shell 就行，便宜那几毛不值得绕路。"), -390),
                Self.message("b3", "user", String(localized: "想去逛街感受圣诞氛围"), -120),
                Self.message("b4", "assistant", String(localized: "去 Union Square，树、滑冰场和百货橱窗都在一块。\n\n路线：\n- 16:30 到，停 **Union Square Garage，333 Post St**\n- 先拍树，再上坡看 Fairmont 大堂的姜饼屋\n- 17:30 后顺 Market St 看 Let's Glow 投影\n\n4 点 50 天黑亮灯，中午出发刚好。"), -110),
            ]
        }
        if scenario == "suggest" || scenario == "tour" {
            var card = Self.message("s2", "assistant", SuggestionDemo.reply, -7190)
            card.toolEvents = [SuggestionDemo.event]
            let chat = [Self.message("s1", "user", SuggestionDemo.question, -7200), card]
            messages = scenario == "suggest" ? chat : chat + messages
        }
        #if DEBUG
        // `-naiwaDemo suggest -naiwaDemoPick 0–2` opens that pick on the card.
        if let pick = UserDefaults.standard.string(forKey: "naiwaDemoPick") { openSuggestion = "\(SuggestionDemo.event.id)#\(pick)" }
        if let shot = UserDefaults.standard.string(forKey: "naiwaDemoShot") { Self.captureScreen(named: shot) }
        #endif
        guard scenario != "empty" else { return }
        routines = [
            Routine(id: "r1", name: String(localized: "早间简报"), prompt: String(localized: "每天早上 8 点整理今日日程、天气和重要邮件"), intervalMinutes: 1440, runOnce: false,
                    scheduleLabel: String(localized: "每天 08:00"), nextRunAt: Self.iso(3600 * 9), lastRunAt: Self.iso(-3600 * 15),
                    lastOutput: String(localized: "今天 3 个会议，下午有雨记得带伞。"), enabled: true, emoji: "☀️", color: .butter, createdAt: Self.iso(-86400 * 10)),
            Routine(id: "r2", name: String(localized: "盯 AC563 值机"), prompt: String(localized: "开放值机时提醒我选连座"), intervalMinutes: 0, runOnce: true,
                    scheduleLabel: String(localized: "单次"), nextRunAt: Self.iso(86400 * 4), lastRunAt: nil, lastOutput: nil,
                    enabled: true, emoji: "✈️", color: .sky, createdAt: Self.iso(-86400)),
        ]
        if scenario == "history" { routines = [] }
        runs = [
            RoutineRun(id: "run1", routineId: "r1", routineName: String(localized: "早间简报"), emoji: "☀️", status: "completed",
                       summary: String(localized: "今天 3 个会议，下午有雨"), output: String(localized: "## 今天\n- **10:00** 产品周会（线上）\n- **14:30** 和 Lisa 1:1\n- **16:00** 牙医复诊\n\n下午 3 点后有雨，出门带伞。Gmail 里有一封房东的邮件等你回复。"),
                       startedAt: Self.iso(-3600 * 15), finishedAt: Self.iso(-3600 * 15 + 90)),
        ]
        // Relative, so the demo never goes stale.
        let day = { (offset: Double) in String(Self.iso(offset * 86400).prefix(10)) }
        let doc = { (id: String, type: PersonalInfoType, label: String, fields: [String: String], summary: String) in
            PersonalInfoItem(id: id, type: type, label: label, fields: fields, summary: summary, expiresOn: fields["expiryDate"],
                             createdAt: Self.iso(-86400), updatedAt: Self.iso(-86400))
        }
        personalInfo = [
            doc("pi_pp", .passport, String(localized: "中国护照"), ["surname": "ZHANG", "givenNames": "XIAOMING", "number": "EJ4826193", "nationality": "CN",
                                              "issuingCountry": "CN", "dateOfBirth": "1994-08-21", "sex": "M", "placeOfBirth": "SHANGHAI",
                                              "issueDate": day(-3625), "expiryDate": day(27), "issuingAuthority": "National Immigration Administration"], String(localized: "CN · 尾号 6193")),
            doc("pi_id", .idCard, String(localized: "中国身份证"), ["fullName": String(localized: "张小明"), "number": "310104199408214417", "issuingCountry": "CN",
                                              "dateOfBirth": "1994-08-21", "sex": "M", "expiryDate": day(900)], String(localized: "CN · 尾号 4417")),
            doc("pi_dl", .driversLicense, String(localized: "加州驾照"), ["fullName": "Xiaoming Zhang", "number": "Y8823104", "licenseClass": "C",
                                                    "issuingCountry": "US", "issuingRegion": "California", "expiryDate": day(45)], String(localized: "US · 尾号 3104")),
            doc("pi_ff", .frequentFlyer, String(localized: "星空联盟金卡"), ["program": "Miles & More", "airline": "Lufthansa", "number": "992004871236",
                                                    "fullName": "Xiaoming Zhang", "tier": "Gold"], "Miles & More · Gold"),
            doc("pi_addr", .address, String(localized: "家里地址"), ["recipient": "Xiaoming Zhang", "line1": "1 Infinite Loop", "line2": "Apt 4B",
                                                "city": "Cupertino", "state": "CA", "postalCode": "95014", "country": "US", "phone": "+1 408 555 0137"], "Cupertino · US"),
            doc("pi_ct", .contact, String(localized: "联系方式"), ["fullName": String(localized: "张小明"), "phone": "+86 138 0013 8000", "email": "xiaoming@example.com"], ""),
        ]
        personalInfoReads = [PersonalInfoRead(id: "r1", itemId: "pi_pp", itemLabel: String(localized: "中国护照"), purpose: String(localized: "填国航订票乘机人"), createdAt: Self.iso(-3600))]
        var list: [AgentTask] = [
            Self.task("t_done1", String(localized: "蒙特雷行程时间"), "done", -7200, summary: String(localized: "建议 8:30 出发，走 1 号公路约 2 小时")),
            Self.task("t_done2", String(localized: "早间简报"), "done", -3600 * 15, summary: String(localized: "今天 3 个会议，下午有雨"), origin: "routine"),
            Self.task("t_fail", String(localized: "比价 AirPods"), "failed", -86400, error: String(localized: "商家页面打不开，换个说法再试试")),
            Self.task("t_cancel", String(localized: "整理相册里的收据"), "cancelled", -86400 * 2),
        ]
        if scenario == "running" || scenario == "waiting" {
            list.insert(Self.task("t_run", String(localized: "查邮件定出发时间"), "running", -60, note: String(localized: "正在读 Residence Inn 的确认邮件…")), at: 0)
            list.insert(Self.task("t_run2", String(localized: "调研湾区周末展览"), "running", -30, note: String(localized: "已找到 6 个，正在筛选")), at: 0)
        }
        if scenario == "waiting" {
            list.insert(Self.task("t_wait", String(localized: "订周六餐厅"), "waiting_input", -20, question: String(localized: "两个人还是四个人？要不要靠窗？")), at: 0)
        }
        if scenario == "approvals" || scenario == "tour" {
            // A parent whose sub-task waits on an approval (the parent itself only says it's waiting on sub-tasks),
            // a task waiting on its own approval, and the chat agent's own approval.
            list.insert(Self.task("t_run2", String(localized: "调研湾区周末展览"), "running", -900, note: String(localized: "等 2 个子任务完成")), at: 0)
            list.insert(Self.task("t_mail", String(localized: "回复房东邮件"), "waiting_approval", -300, note: String(localized: "草稿写好了，等你确认")), at: 0)
            taskChildren["t_run2"] = [
                Self.task("t_sub1", String(localized: "订 SFMOMA 门票"), "waiting_approval", -120, parent: "t_run2"),
                Self.task("t_sub2", String(localized: "查 de Young 开放时间"), "done", -200, summary: String(localized: "周六 9:30–17:15"), parent: "t_run2"),
            ]
            messages.append(Self.message("m5", "user", String(localized: "周日下午三点帮我约个牙医"), -60))
            var reply = Self.message("m6", "assistant", String(localized: "日程备好了，你点一下就加上。"), -50)
            reply.toolEvents = [ToolEvent(id: "tool_m6", name: "calendar_create_event", label: String(localized: "新建日程"), status: "awaiting",
                                          detail: String(localized: "周日 15:00–16:00 · 看牙医"), color: .butter, actionId: "act_chat")]
            messages.append(reply)
            for a in [
                PendingAction(id: "act_chat", toolKey: "calendar_create_event", label: String(localized: "新建日程"), summary: String(localized: "周日 15:00–16:00 · 看牙医\n日历：iPhone 日历"), allowAlways: true,
                              status: "pending", result: nil, createdAt: Self.iso(-50), decidedAt: nil),
                PendingAction(id: "act_sub", toolKey: "mac_run", label: String(localized: "在你的 Mac 上执行命令"), summary: String(localized: "mkdir -p ~/Documents/票据 && mv ~/Downloads/SFMOMA*.pdf ~/Documents/票据/\n\n把买好的门票从「下载」挪到「票据」文件夹"), allowAlways: false,
                              status: "pending", result: nil, createdAt: Self.iso(-110), decidedAt: nil,
                              taskId: "t_sub1", rootTaskId: "t_run2", taskTitle: String(localized: "订 SFMOMA 门票"), rootTaskTitle: String(localized: "调研湾区周末展览")),
                PendingAction(id: "act_mail", toolKey: "gmail_send", label: String(localized: "发送邮件"), summary: String(localized: "收件人：landlord@example.com\n主题：Re: 这个月的房租\n好的，我周五前转账，谢谢！"), allowAlways: false,
                              status: "pending", result: nil, createdAt: Self.iso(-280), decidedAt: nil,
                              taskId: "t_mail", rootTaskId: "t_mail", taskTitle: String(localized: "回复房东邮件"), rootTaskTitle: String(localized: "回复房东邮件")),
                PendingAction(id: "act_h1", toolKey: "calendar_create_event", label: String(localized: "新建日程"), summary: String(localized: "周五 19:00 · 和 Alex 吃饭"), allowAlways: true,
                              status: "approved", result: nil, createdAt: Self.iso(-7300), decidedAt: Self.iso(-7200)),
                PendingAction(id: "act_h2", toolKey: "notion_append", label: String(localized: "追加到 Notion"), summary: String(localized: "「旅行清单」追加 6 条"), allowAlways: true,
                              status: "approved", result: nil, createdAt: Self.iso(-30000), decidedAt: Self.iso(-29000),
                              taskId: "t_done1", rootTaskId: "t_done1", taskTitle: String(localized: "蒙特雷行程时间"), rootTaskTitle: String(localized: "蒙特雷行程时间")),
                PendingAction(id: "act_h3", toolKey: "gmail_send", label: String(localized: "发送邮件"), summary: String(localized: "收件人：hr@company.com · 请假申请"), allowAlways: false,
                              status: "denied", result: nil, createdAt: Self.iso(-90000), decidedAt: Self.iso(-86000)),
                PendingAction(id: "act_h4", toolKey: "notion_create_page", label: String(localized: "新建 Notion 页面"), summary: String(localized: "「读书笔记 / 本月」"), allowAlways: true,
                              status: "failed", result: "parent page not shared", createdAt: Self.iso(-180000), decidedAt: Self.iso(-179000)),
            ] { actions[a.id] = a }
            alwaysAllowed = ["calendar_create_event", "notion_append"]
        }
        if scenario == "computer" || scenario == "tour" {
            var shop = Self.task("t_comp", String(localized: "比价 AirPods"), "waiting_input", -120, note: String(localized: "需要你接手电脑：登录一下示例商店"),
                                 question: String(localized: "需要你接手电脑：登录一下示例商店"))
            shop.computer = TaskComputer(status: "takeover", takeoverReason: String(localized: "登录一下示例商店"))
            list.insert(shop, at: 0)
            if scenario == "computer" {
                var research = Self.task("t_run2", String(localized: "调研湾区周末展览"), "running", -300, note: String(localized: "打开网页：SFMOMA 展览"))
                research.computer = TaskComputer(status: "active", takeoverReason: nil)
                list.insert(research, at: 1)
            }
            messages.append(Self.message("m7", "user", String(localized: "帮我看看 AirPods Pro 哪家店最便宜"), -130))
            messages.append(Self.message("m8", "assistant", String(localized: "好，我开台电脑去看看。"), -125, taskId: "t_comp"))
        }
        tasks = list
    }

    /// Demo decisions just flip the status locally.
    func decideDemo(actionID: String, _ decision: ActionDecision) {
        guard var a = actions[actionID] else { return }
        a = PendingAction(id: a.id, toolKey: a.toolKey, label: a.label, summary: a.summary, allowAlways: a.allowAlways,
                          status: decision == .deny ? "denied" : "approved", result: nil, createdAt: a.createdAt,
                          decidedAt: Self.iso(0), taskId: a.taskId, rootTaskId: a.rootTaskId, taskTitle: a.taskTitle, rootTaskTitle: a.rootTaskTitle)
        actions[actionID] = a
    }

    #if DEBUG
    /// Saves the window (sheets included) to Documents/<name>.png once the UI has settled.
    private static func captureScreen(named name: String) {
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(3.5))
            guard let window = UIApplication.shared.connectedScenes.compactMap({ ($0 as? UIWindowScene)?.keyWindow }).first else { return }
            let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
                window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
            }
            let url = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("\(name).png")
            try? image.pngData()?.write(to: url)
        }
    }
    #endif

    private static func iso(_ offset: TimeInterval) -> String {
        ISO8601DateFormatter().string(from: Date().addingTimeInterval(offset))
    }

    private static func message(_ id: String, _ role: String, _ text: String, _ offset: TimeInterval, taskId: String? = nil) -> ChatMessage {
        var events: [ToolEvent] = []
        if let taskId {
            events = [ToolEvent(id: "tool_\(id)", name: "delegate_task", label: "Started a task", status: "done", detail: String(localized: "后台任务"), color: .sky, taskId: taskId)]
        }
        return ChatMessage(id: id, role: role, content: text, toolEvents: events, createdAt: iso(offset))
    }

    private static func task(_ id: String, _ title: String, _ status: String, _ offset: TimeInterval,
                             note: String? = nil, question: String? = nil, summary: String? = nil,
                             error: String? = nil, origin: String = "chat", parent: String? = nil) -> AgentTask {
        let finished = ["done", "failed", "cancelled"].contains(status)
        return AgentTask(id: id, title: title, brief: title, status: status, progressNote: note, question: question,
                         resultSummary: summary, result: summary, error: error, createdAt: iso(offset - 120),
                         startedAt: iso(offset - 100), finishedAt: finished ? iso(offset) : nil, parentId: parent, origin: origin)
    }
}
