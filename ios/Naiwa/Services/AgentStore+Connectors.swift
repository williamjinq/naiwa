import Foundation

/// Connectors (Google Calendar, Gmail, Outlook, MCP servers, iPhone data) and write-action approvals.
extension AgentStore {
    func loadConnectors() async {
        guard isAuthenticated, !isDemo else { return }
        do {
            let payload = try await client.fetchConnectors()
            connectors = payload.connectors
            connectorAvailability = payload.available
            if let catalog = payload.catalog { connectorCatalog = catalog }
            connectorSecretsReady = payload.secretsReady
            deviceSync = payload.device
        } catch {
            connectorError = error.localizedDescription
        }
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
            return kind == "google_calendar" ? "Google 日历" : entry.name
        }
        switch kind {
        case "google_calendar": return "Google 日历"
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
        connectingKind = kind
        connectorError = nil
        defer { connectingKind = nil }
        do {
            let res = try await client.connect(kind: kind, url: url, name: name, token: token, replace: replacing?.id)
            if let raw = res.authUrl, let authURL = URL(string: raw) {
                let callback = try await OAuthCoordinator.shared.authorize(url: authURL, host: "connector")
                if callback["status"] != "ok" {
                    connectorError = callback["error"] ?? "连接没有完成"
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
                connectorError = error.localizedDescription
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
        await sendChat("我连好 \(connectorName(kind)) 了，继续吧")
    }

    /// "暂不" on a suggestion card: hides it and asks the server not to suggest the app for a week.
    func dismissSuggestion(eventID: String, kind: String) async {
        answerSuggestion(eventID: eventID, .dismissed)
        guard !isDemo else { return }
        try? await client.dismissConnectorSuggestion(kind: kind)
    }

    func disconnect(_ connector: ConnectorInfo) async {
        do {
            try await client.disconnect(connectorID: connector.id)
            connectors.removeAll { $0.id == connector.id }
        } catch {
            connectorError = error.localizedDescription
        }
    }

    func refreshConnector(_ connector: ConnectorInfo) async {
        do {
            let updated = try await client.refreshConnector(connectorID: connector.id)
            if let i = connectors.firstIndex(where: { $0.id == updated.id }) { connectors[i] = updated }
        } catch {
            connectorError = error.localizedDescription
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
    }

    func decide(actionID: String, _ decision: ActionDecision) async {
        #if DEBUG
        if isDemo { decideDemo(actionID: actionID, decision); return }
        #endif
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
        } catch {
            bannerNotice = "没批成：\(error.localizedDescription)"
        }
    }

    func revokeAlwaysAllow(_ toolKey: String) async {
        try? await client.revokeAlwaysAllow(toolKey: toolKey)
        alwaysAllowed.removeAll { $0 == toolKey }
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
        case "calendar_create_event": return "新建日程"
        case "notion_create_page": return "新建 Notion 页面"
        case "notion_append": return "追加到 Notion"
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
