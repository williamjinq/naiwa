import Foundation

/// Connectors (Google Calendar, Gmail, Outlook, MCP servers, iPhone data) and write-action approvals.
extension AgentStore {
    func loadConnectors() async {
        guard isAuthenticated, !isDemo else { return }
        restoreConnectorCaches()
        do {
            let payload = try await client.fetchConnectors()
            applyConnectors(payload)
            connectorsFetched = true
            saveConnectorCache()
        } catch {
            connectorError = FriendlyError.message(for: error)
        }
        // Even after a failed load: the error shows, and the rows go back to their buttons.
        connectorsLoaded = true
        // Same main-actor turn as the assignment above, so the demo accounts never render missing.
        
    }

    /// The connectors page is showing real state (not placeholders).
    var connectorsKnown: Bool { connectorsLoaded || isDemo }

    private func applyConnectors(_ payload: ConnectorsPayload) {
        connectors = payload.connectors
        connectorAvailability = payload.available
        if let catalog = payload.catalog { connectorCatalog = catalog }
        connectorSecretsReady = payload.secretsReady
        deviceSync = payload.device
    }

    // MARK: Local cache (last-known state, shown before the network answers)

    private static func cacheURL(_ name: String, userID: String) -> URL {
        let safe = userID.filter { $0.isLetter || $0.isNumber || $0 == "_" || $0 == "-" }
        return FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("naiwa-\(name)-\(safe).json")
    }

    /// Puts the last-known connectors, iPhone sync state and approvals on screen right away, so the connectors page never opens on 未连接 for a connected app.
    /// Synchronous; does its work once per signed-in user (called at launch and from `loadConnectors`).
    func restoreConnectorCaches() {
        guard !isDemo, let userID = currentUser?.id, restoredCachesUserID != userID else { return }
        restoredCachesUserID = userID
        let decoder = JSONDecoder()
        if !connectorsLoaded,
           let data = try? Data(contentsOf: Self.cacheURL("connectors", userID: userID)),
           let payload = try? decoder.decode(ConnectorsPayload.self, from: data) {
            applyConnectors(payload)
            connectorsLoaded = true
        }
        
        if actions.isEmpty, alwaysAllowed.isEmpty,
           let data = try? Data(contentsOf: Self.cacheURL("actions", userID: userID)),
           let payload = try? decoder.decode(ActionsPayload.self, from: data) {
            for cached in payload.actions { actions[cached.id] = cached }
            alwaysAllowed = payload.alwaysAllowed
        }
    }

    /// What the server last reported (the demo's local accounts live in their own store).
    private func saveConnectorCache() {
        guard !isDemo, let userID = currentUser?.id else { return }
        let payload = ConnectorsPayload(
            connectors: connectors,
            available: connectorAvailability,
            catalog: connectorCatalog,
            secretsReady: connectorSecretsReady,
            device: deviceSync
        )
        guard let data = try? JSONEncoder().encode(payload) else { return }
        try? data.write(to: Self.cacheURL("connectors", userID: userID), options: .atomic)
    }

    private func saveActionsCache() {
        guard !isDemo, let userID = currentUser?.id else { return }
        let payload = ActionsPayload(actions: Array(actions.values), alwaysAllowed: alwaysAllowed)
        guard let data = try? JSONEncoder().encode(payload) else { return }
        try? data.write(to: Self.cacheURL("actions", userID: userID), options: .atomic)
    }

    /// On sign-out: the caches belong to the account that's leaving.
    func removeConnectorCaches() {
        guard let userID = currentUser?.id else { return }
        for name in ["connectors", "actions"] {
            try? FileManager.default.removeItem(at: Self.cacheURL(name, userID: userID))
        }
    }

    /// Whether `kind` can be connected for real on this server (Composio key, CONNECTOR_SECRET …).
    func canConnect(_ kind: String) -> Bool {
        let a = connectorAvailability
        let available: Bool
        switch kind {
        case "google_calendar": available = a.googleCalendar
        case "gmail": available = a.gmail
        case "outlook": available = a.outlook
        case "notion": available = a.notion
        case "mcp": available = a.mcp
        default: available = a.isAvailable(kind)
        }
        return connectorSecretsReady && available
    }

    /// The first account of an app (apps can have several, e.g. work and personal Gmail).
    func connector(kind: String) -> ConnectorInfo? {
        connectors.first { $0.kind == kind && $0.isActive } ?? connectors.first { $0.kind == kind }
    }

    /// Every account connected for an app, oldest first.
    func connectors(kind: String) -> [ConnectorInfo] {
        connectors.filter { $0.kind == kind }
    }

    /// Display name for a connector kind ("todoist" → "Todoist").
    func connectorName(_ kind: String) -> String {
        if let entry = connectorCatalog.first(where: { $0.kind == kind }) {
            return kind == "google_calendar" ? String(localized: "Google 日历") : entry.name
        }
        switch kind {
        case "google_calendar": return String(localized: "Google 日历")
        case "gmail": return "Gmail"
        case "outlook": return "Outlook"
        case "notion": return "Notion"
        default: return kind
        }
    }

    var mcpConnectors: [ConnectorInfo] {
        connectors.filter { $0.kind == "mcp" }
    }

    /// Connects an app (or one more account of it); OAuth apps open the provider's sign-in sheet.
    /// `replacing` reconnects that account instead. Returns true when connected.
    @discardableResult
    func connect(kind: String, url: String? = nil, name: String? = nil, token: String? = nil, replacing: ConnectorInfo? = nil) async -> Bool {
        guard !isDemo else { return false }
        connectingKind = kind
        connectorError = nil
        defer { connectingKind = nil }
        do {
            let res = try await client.connect(kind: kind, url: url, name: name, token: token, replace: replacing?.id)
            if let raw = res.authUrl, let authURL = URL(string: raw) {
                let callback = try await OAuthCoordinator.shared.authorize(url: authURL, host: "connector")
                if callback["status"] != "ok" {
                    connectorError = callback["error"] ?? String(localized: "连接没有完成")
                    await loadConnectors()
                    return false
                }
            }
            await loadConnectors()
            return true
        } catch {
            if (error as NSError).domain == "com.apple.AuthenticationServices.WebAuthenticationSession" {
                // The user closed the sign-in sheet.
                connectorError = nil
            } else {
                connectorError = FriendlyError.message(for: error)
            }
            await loadConnectors()
            return false
        }
    }

    // MARK: Suggestion cards in chat

    private static let answeredKey = "naiwa.answeredConnectorSuggestions"

    /// Read from views: no state changes here (answers from earlier launches come from UserDefaults).
    func suggestionAnswer(eventID: String) -> SuggestionAnswer? {
        if let answer = answeredSuggestions[eventID] { return answer }
        let saved = UserDefaults.standard.dictionary(forKey: Self.answeredKey) as? [String: String]
        return saved?[eventID].flatMap(SuggestionAnswer.init(rawValue:))
    }

    private func answerSuggestion(eventID: String, _ answer: SuggestionAnswer) {
        answeredSuggestions[eventID] = answer
        var saved = UserDefaults.standard.dictionary(forKey: Self.answeredKey) as? [String: String] ?? [:]
        saved[eventID] = answer.rawValue
        UserDefaults.standard.set(saved, forKey: Self.answeredKey)
    }

    /// "连接" on a suggestion card: runs the normal sign-in, then tells Naiwa so it picks the
    /// original request back up.
    func connectFromSuggestion(eventID: String, kind: String) async {
        guard await connect(kind: kind) else { return }
        answerSuggestion(eventID: eventID, .connected)
        await sendChat(String(localized: "我连好 \(connectorName(kind)) 了，继续吧"))
    }

    /// "暂不" on a suggestion card: hides it and asks the server not to suggest the app for a week.
    func dismissSuggestion(eventID: String, kind: String) async {
        answerSuggestion(eventID: eventID, .dismissed)
        guard !isDemo else { return }
        try? await client.dismissConnectorSuggestion(kind: kind)
    }

    func disconnect(_ connector: ConnectorInfo) async {
        if isDemo {
            connectors.removeAll { $0.id == connector.id }
            return
        }
        do {
            try await client.disconnect(connectorID: connector.id)
            connectors.removeAll { $0.id == connector.id }
            saveConnectorCache()
        } catch {
            connectorError = FriendlyError.message(for: error)
        }
    }

    func refreshConnector(_ connector: ConnectorInfo) async {
        if isDemo { return }
        do {
            let updated = try await client.refreshConnector(connectorID: connector.id)
            if let i = connectors.firstIndex(where: { $0.id == updated.id }) { connectors[i] = updated }
            saveConnectorCache()
        } catch {
            connectorError = FriendlyError.message(for: error)
        }
    }

    // MARK: iPhone data

    func setDeviceSource(_ source: DeviceDataSync.Source, enabled: Bool) async -> Bool {
        let on = await DeviceDataSync.shared.setEnabled(source, enabled)
        await DeviceDataSync.shared.syncIfNeeded(client: client, force: true)
        await loadConnectors()
        return on
    }

    func syncDeviceDataIfNeeded() async {
        guard isAuthenticated else { return }
        await DeviceDataSync.shared.syncIfNeeded(client: client)
    }

    // MARK: Approvals

    func loadActions() async {
        guard isAuthenticated, !isDemo, let payload = try? await client.fetchActions() else { return }
        for action in payload.actions { actions[action.id] = action }
        alwaysAllowed = payload.alwaysAllowed
        saveActionsCache()
    }

    /// Returns nil when the server took the decision, else a short message for wherever it was tapped
    /// (the card, a task page): the chat's banner is out of sight from the sheets and other tabs.
    @discardableResult
    func decide(actionID: String, _ decision: ActionDecision) async -> String? {
        if isDemo {
            #if DEBUG
            // `-naiwaDemo 1 -naiwaSimulateOffline 1` plays the failure path too.
            if NetSim.offline {
                decidingActions[actionID] = decision
                try? await Task.sleep(for: .milliseconds(400))
                decidingActions[actionID] = nil
                return decision == .deny ? String(localized: "没拒绝成：\(FriendlyError.offline)") : String(localized: "没批成：\(FriendlyError.offline)")
            }
            #endif
            decideDemo(actionID: actionID, decision)
            return nil
        }
        // The card shows the decision right away; the server may take a while to run the action.
        decidingActions[actionID] = decision
        defer { decidingActions[actionID] = nil }
        do {
            let res = try await client.decide(actionID: actionID, decision: decision)
            // The response doesn't carry the task context the list has: keep it.
            var decided = res.action
            if let old = actions[decided.id] {
                decided.taskId = decided.taskId ?? old.taskId
                decided.rootTaskId = old.rootTaskId
                decided.taskTitle = old.taskTitle
                decided.rootTaskTitle = old.rootTaskTitle
            }
            actions[decided.id] = decided
            if let message = res.message, !messages.contains(where: { $0.id == message.id }) {
                messages.append(message)
                if message.role == "assistant" { noteReply() }
            }
            if decision == .always { await loadActions() }
            saveActionsCache()
            return nil
        } catch {
            let reason = FriendlyError.message(for: error)
            let message = decision == .deny ? String(localized: "没拒绝成：\(reason)") : String(localized: "没批成：\(reason)")
            // A card in the chat has no line of its own for this.
            bannerNotice = message
            return message
        }
    }

    func revokeAlwaysAllow(_ toolKey: String) async {
        try? await client.revokeAlwaysAllow(toolKey: toolKey)
        alwaysAllowed.removeAll { $0 == toolKey }
        saveActionsCache()
    }

    // MARK: Approvals overview

    /// Actions waiting on the user, newest first.
    var pendingApprovals: [PendingAction] {
        actions.values.filter(\.isPending).sorted { $0.createdAt > $1.createdAt }
    }

    /// Decided actions, newest decision first.
    var approvalHistory: [PendingAction] {
        actions.values.filter { !$0.isPending }.sorted { ($0.decidedAt ?? $0.createdAt) > ($1.decidedAt ?? $1.createdAt) }
    }

    /// Readable name for an "always allow" tool key.
    func alwaysAllowLabel(_ key: String) -> String {
        switch key {
        case "calendar_create_event": return String(localized: "新建日程")
        case "notion_create_page": return String(localized: "新建 Notion 页面")
        case "notion_append": return String(localized: "追加到 Notion")
        case let key where key.hasPrefix("app:"):
            // app:SLACK_SEND_MESSAGE → "Slack · send message"
            let slug = String(key.dropFirst(4))
            let compact = slug.replacingOccurrences(of: "_", with: "")
            let app = connectorCatalog.first { compact.hasPrefix($0.kind.replacingOccurrences(of: "_", with: "").uppercased()) }
            return "\(app?.name ?? "") · \(slug.lowercased().replacingOccurrences(of: "_", with: " "))"
        default:
            // mcp:<connectorId>:<tool>
            let parts = key.split(separator: ":", maxSplits: 2).map(String.init)
            if parts.count == 3, let c = connectors.first(where: { $0.id == parts[1] }) {
                return "\(c.label) · \(parts[2])"
            }
            return key
        }
    }
}

// MARK: - Routine edits

extension AgentStore {
    /// Renames a routine or changes what it does (`PATCH /api/routines/:id`); the schedule stays.
    /// Returns nil when saved, else a short message for the edit sheet.
    func updateRoutine(_ routine: Routine, name: String, prompt: String) async -> String? {
        func local() -> Routine {
            Routine(id: routine.id, name: name, prompt: prompt, intervalMinutes: routine.intervalMinutes, runOnce: routine.runOnce,
                    scheduleLabel: routine.scheduleLabel, nextRunAt: routine.nextRunAt, lastRunAt: routine.lastRunAt,
                    lastOutput: routine.lastOutput, enabled: routine.enabled, emoji: routine.emoji, color: routine.color,
                    createdAt: routine.createdAt)
        }
        if isDemo {
            if let i = routines.firstIndex(where: { $0.id == routine.id }) { routines[i] = local() }
            return nil
        }
        do {
            struct Body: Encodable { let name: String; let prompt: String }
            let body = try JSONEncoder().encode(Body(name: name, prompt: prompt))
            let req = try client.makeRequest(path: "/api/routines/\(routine.id)", method: "PATCH", body: body)
            let updated: Routine = try await client.send(req)
            if let i = routines.firstIndex(where: { $0.id == routine.id }) { routines[i] = updated }
            return nil
        } catch {
            return String(localized: "没存上：\(FriendlyError.message(for: error))")
        }
    }

    /// Adds a 定时 task from its page (`POST /api/routines`), the same way the chat does. A daily one names
    /// its time in the label ("每天 08:30"), which the server reads to keep it on that wall-clock time.
    /// Returns nil when created, else a short message for the create sheet.
    func createRoutine(name: String, prompt: String, schedule: RoutineSchedule) async -> String? {
        if isDemo {
            let now = Date()
            routines.insert(Routine(id: "rtn_\(UUID().uuidString.prefix(8))", name: name, prompt: prompt,
                                    intervalMinutes: schedule.intervalMinutes, runOnce: false, scheduleLabel: schedule.label,
                                    nextRunAt: ISO8601DateFormatter().string(from: schedule.nextRun(after: now)), lastRunAt: nil,
                                    lastOutput: nil, enabled: true, emoji: "⏰", color: .butter,
                                    createdAt: ISO8601DateFormatter().string(from: now)), at: 0)
            return nil
        }
        do {
            let routine = try await client.createRoutine(name: name, prompt: prompt, intervalMinutes: schedule.intervalMinutes,
                                                         scheduleLabel: schedule.label, emoji: "⏰", color: .butter)
            routines.insert(routine, at: 0)
            return nil
        } catch {
            return String(localized: "没建成：\(FriendlyError.message(for: error))")
        }
    }
}

/// When a 定时 task made on its page runs: every day at a time, or every few hours.
enum RoutineSchedule: Equatable {
    case daily(hour: Int, minute: Int)
    case everyHours(Int)

    var intervalMinutes: Int {
        switch self {
        case .daily: 1440
        case .everyHours(let h): h * 60
        }
    }

    var label: String {
        switch self {
        // The server finds the time in the label: always 24-hour "HH:mm", whatever the language.
        case .daily(let h, let m): String(localized: "每天 \(String(format: "%02d:%02d", h, m))")
        case .everyHours(1): String(localized: "每小时")
        case .everyHours(let h): String(localized: "每 \(h) 小时")
        }
    }

    func nextRun(after now: Date) -> Date {
        switch self {
        case .daily(let h, let m):
            let cal = Calendar.current
            let today = cal.date(bySettingHour: h, minute: m, second: 0, of: now) ?? now
            return today > now ? today : cal.date(byAdding: .day, value: 1, to: today) ?? today
        case .everyHours(let h):
            return now.addingTimeInterval(Double(h) * 3600)
        }
    }
}
