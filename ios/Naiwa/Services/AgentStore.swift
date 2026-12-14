import AuthenticationServices
import Foundation
import Observation
import UIKit

@MainActor
@Observable
final class AgentStore {
    private static let sessionAccount = "cloud-session-token"

    var serverURL: String {
        didSet { UserDefaults.standard.set(serverURL, forKey: "naiwa.serverURL") }
    }

    var sessionToken: String = ""
    var currentUser: UserProfile?
    var isRestoringSession = true
    var isAuthenticating = false
    var authError: String?
    var authProviders = AuthProviders(apple: true, google: false, email: true)

    var isConnected = false
    var isSyncing = false
    /// A chat (or reaction) turn is live: Naiwa is replying to the latest thing you did.
    var isStreaming = false
    /// Which turn is live (each send takes over), and whether the worker has saved its message yet.
    @ObservationIgnored private var liveTurn = 0
    @ObservationIgnored private var liveTurnSaved = false
    /// Bumped once per reply from Naiwa that lands while the app is open, however many bubbles
    /// (or stream events) it takes; the chat plays one haptic per bump.
    var replyLandings = 0
    /// Turns whose reply was already counted in `replyLandings`.
    @ObservationIgnored private var answeredTurns: Set<Int> = []
    /// Approvals the user just decided, shown as decided while the server runs (or skips) the action.
    var decidingActions: [String: ActionDecision] = [:]
    /// Bumped whenever the feed changes locally, so a refresh that started earlier doesn't overwrite it.
    @ObservationIgnored private var localFeedEdits = 0
    /// User bubble already in the feed whose voice clip is still being recognized.
    var transcribingMessageID: String?
    /// Voice bubble whose clip produced no text; shown briefly, then removed.
    var unheardMessageID: String?
    var runningRoutineID: String?
    var bannerNotice: String?
    /// Set to scroll the chat to a message (from the profile's file list); the chat clears it.
    var jumpToMessageID: String?
    /// Debounced reaction sends, and the value the server last had for each, by message id.
    @ObservationIgnored private var reactionSyncTasks: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var reactionSyncedValues: [String: [String]] = [:]

    var agentName = "Naiwa"
    var agentMode: LLMProvider = .cloud
    var effectiveProvider = "cloud"
    var settings = PublicAgentSettings(
        provider: .cloud,
        baseUrl: "https://api.openai.com/v1",
        model: "gemini-4-neon",
        personaName: "Naiwa",
        timezone: "Asia/Shanghai",
        hasApiKey: false,
        apiKeyHint: "",
        cloudBrainReady: false
    )

    var memories: [MemoryCard] = []
    var memoryProfile: String?
    /// 证件夹 (see PersonalInfoView.swift); loaded on its own, not in bootstrap.
    var personalInfo: [PersonalInfoItem] = []
    var personalInfoReads: [PersonalInfoRead] = []
    var lastDreamAt: Date?
    var isDreaming = false
    var routines: [Routine] = []
    var runs: [RoutineRun] = []
    var messages: [ChatMessage] = []
    /// Background tasks, newest first, and the timelines of the ones opened in the app.
    var tasks: [AgentTask] = []
    var taskSteps: [String: [TaskStep]] = [:]
    /// Sub-tasks by parent id (kept out of `tasks`, which is the top-level list).
    var taskChildren: [String: [AgentTask]] = [:]
    @ObservationIgnored var liveEvents: LiveEventsSocket?
    /// DEBUG screenshot mode (`-naiwaDemo`): canned data, no network.
    @ObservationIgnored var isDemo = false

    // Connectors & approvals (see AgentStore+Connectors.swift)
    var connectors: [ConnectorInfo] = []
    var connectorAvailability = ConnectorAvailability.none
    var connectorCatalog: [ConnectorCatalogEntry] = []
    /// Suggestion cards the user answered this session (connected or "not now"), by event id.
    var answeredSuggestions: [String: SuggestionAnswer] = [:]
    var connectorSecretsReady = true
    var deviceSync: DeviceSyncInfo?
    var actions: [String: PendingAction] = [:]
    var alwaysAllowed: [String] = []
    var connectingKind: String?
    var connectorError: String?


    var isAuthenticated: Bool {
        currentUser != nil && !sessionToken.isEmpty
    }

    var client: CloudAgentClient {
        CloudAgentClient(baseURL: serverURL, sessionToken: sessionToken)
    }

    init() {
        // Set per build in ios/Config (NAIWA_CLOUD_URL).
        let cloudURL = (Bundle.main.object(forInfoDictionaryKey: "NaiwaCloudURL") as? String)
            .flatMap { $0.isEmpty ? nil : $0 } ?? "http://127.0.0.1:8787"
        let saved = UserDefaults.standard.string(forKey: "naiwa.serverURL")
        if let saved, !saved.isEmpty, !saved.contains("127.0.0.1") {
            self.serverURL = saved
        } else {
            self.serverURL = cloudURL
        }
        self.sessionToken = KeychainHelper.read(account: Self.sessionAccount) ?? ""
    }

    var nextActiveRoutine: Routine? {
        routines
            .filter { $0.enabled }
            .sorted { $0.minutesUntilNextRun < $1.minutesUntilNextRun }
            .first
    }

    func restoreSessionIfPossible() async {
        isRestoringSession = true
        defer { isRestoringSession = false }
        #if DEBUG
        if let scenario = UserDefaults.standard.string(forKey: "naiwaDemo") {
            loadDemo(scenario)
            return
        }
        #endif

        guard !sessionToken.isEmpty else { return }
        // Open on what we had last time; the network refresh below brings it up to date.
        if let data = try? Data(contentsOf: Self.bootstrapCacheURL),
           let cached = try? JSONDecoder().decode(BootstrapPayload.self, from: data) {
            apply(cached)
            messages = cached.messages
            isRestoringSession = false
        }
        await refresh(announce: false)
    }

    private static var bootstrapCacheURL: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("naiwa-bootstrap.json")
    }

    func register(email: String, password: String, displayName: String) async {
        isAuthenticating = true
        authError = nil
        defer { isAuthenticating = false }

        do {
            let res = try await client.register(
                email: email.trimmingCharacters(in: .whitespacesAndNewlines),
                password: password,
                displayName: displayName.trimmingCharacters(in: .whitespacesAndNewlines)
            )
            persistSession(token: res.token, user: res.user)
            await refresh(announce: false)
        } catch {
            authError = error.localizedDescription
        }
    }

    func login(email: String, password: String) async {
        isAuthenticating = true
        authError = nil
        defer { isAuthenticating = false }

        do {
            let res = try await client.login(
                email: email.trimmingCharacters(in: .whitespacesAndNewlines),
                password: password
            )
            persistSession(token: res.token, user: res.user)
            await refresh(announce: false)
        } catch {
            authError = error.localizedDescription
        }
    }

    func signInWithApple(identityToken: String, fullName: String?, email: String?) async {
        isAuthenticating = true
        authError = nil
        defer { isAuthenticating = false }

        do {
            let res = try await client.loginWithApple(identityToken: identityToken, fullName: fullName, email: email)
            persistSession(token: res.token, user: res.user)
            await refresh(announce: false)
        } catch {
            authError = error.localizedDescription
        }
    }

    func loadAuthProviders() async {
        if let fetched = try? await client.fetchAuthProviders() {
            authProviders = fetched
        }
    }

    func signInWithGoogle() async {
        isAuthenticating = true
        authError = nil
        defer { isAuthenticating = false }

        do {
            let token = try await OAuthCoordinator.shared.startGoogleSignIn(serverURL: serverURL)
            sessionToken = token
            KeychainHelper.save(token, account: Self.sessionAccount)
            await refresh(announce: false)
        } catch let error as ASWebAuthenticationSessionError where error.code == .canceledLogin {
            return
        } catch {
            authError = error.localizedDescription
        }
    }

    func signOut() async {
        if !sessionToken.isEmpty {
            if let token = PushNotifications.shared.deviceToken {
                await client.unregisterPushDevice(token: token)
            }
            try? await client.logout()
        }
        clearLocalSession()
    }

    private func persistSession(token: String, user: UserProfile) {
        sessionToken = token
        currentUser = user
        KeychainHelper.save(token, account: Self.sessionAccount)
    }

    private func clearLocalSession() {
        sessionToken = ""
        currentUser = nil
        actions = [:]
        alwaysAllowed = []
        connectors = []
        deviceSync = nil
        isConnected = false
        memories = []
        memoryProfile = nil
        personalInfo = []
        personalInfoReads = []
        lastDreamAt = nil
        routines = []
        runs = []
        messages = []
        bannerNotice = nil
        pushEnabled = false
        disconnectLiveEvents()
        tasks = []
        taskSteps = [:]
        liveTurn += 1
        isStreaming = false
        decidingActions = [:]
        try? FileManager.default.removeItem(at: Self.bootstrapCacheURL)
        KeychainHelper.delete(account: Self.sessionAccount)
    }

    /// `announce: false` for loads that only catch up (launch, sign-in, back from background): replies
    /// they bring in were missed, not arriving now, so they don't count as landing.
    func refresh(announce: Bool = true) async {
        guard !sessionToken.isEmpty, !isDemo else { return }
        isSyncing = true
        defer { isSyncing = false }

        let editsBefore = localFeedEdits
        do {
            let (boot, data) = try await client.fetchBootstrapWithData()
            isConnected = true
            bannerNotice = nil
            apply(boot)
            // A message sent while this was loading is newer than the snapshot: keep the feed as is.
            if localFeedEdits == editsBefore {
                let known = Set(messages.map(\.id))
                messages = boot.messages + messages.filter { $0.id == transcribingMessageID }
                if announce, !known.isEmpty,
                   boot.messages.contains(where: { $0.role == "assistant" && !$0.content.isEmpty && !known.contains($0.id) }) {
                    // While a turn is live, what a refresh brings in is (most likely) its reply.
                    noteReply(turn: isStreaming ? liveTurn : nil)
                }
            }
            try? data.write(to: Self.bootstrapCacheURL, options: .atomic)
            connectLiveEvents()
            CatchphraseVoice.shared.playIfNeeded(messages: boot.messages, userID: boot.user.id)
            enablePushIfNeeded()
            syncTimezoneIfNeeded()
            // iPhone calendar/reminders/health for the cloud, and approval states for the cards in chat.
            Task {
                await syncDeviceDataIfNeeded()
                await loadActions()
            }
        } catch let error as CloudClientError {
            if case .unauthorized = error {
                clearLocalSession()
                authError = "Session expired. Please sign in again."
            } else {
                isConnected = false
                bannerNotice = error.localizedDescription
            }
        } catch {
            isConnected = false
            bannerNotice = "Can't reach cloud server at \(serverURL)"
        }
    }

    /// Everything in a bootstrap but the chat feed, which `refresh` merges with what's in flight.
    private func apply(_ boot: BootstrapPayload) {
        currentUser = boot.user
        agentName = boot.agent.name
        agentMode = boot.agent.mode
        effectiveProvider = boot.agent.effectiveProvider
        settings = boot.settings
        memories = boot.memories
        memoryProfile = boot.memoryProfile
        lastDreamAt = boot.lastDreamAt.flatMap(ISO8601Parser.parse)
        routines = boot.routines
        runs = boot.runs
        if let bootTasks = boot.tasks { tasks = bootTasks }
    }

    private var pushEnabled = false

    /// Once signed in: ask for notification permission and keep the worker's copy of this phone's token current.
    private func enablePushIfNeeded() {
        guard !pushEnabled, isAuthenticated else { return }
        pushEnabled = true
        let push = PushNotifications.shared
        push.onToken = { [weak self] token in
            guard let self, self.isAuthenticated else { return }
            let client = self.client
            Task { try? await client.registerPushDevice(token: token, environment: PushNotifications.environment) }
        }
        Task { await push.enable() }
    }

    /// Called when the app comes back to the foreground: pick up replies that finished while it was away.
    func resumeFromBackground() async {
        guard isAuthenticated, !isStreaming else { return }
        await refresh(announce: false)
    }

    /// After the stream broke (usually because the user switched apps), wait for the worker to save the
    /// reply instead of showing an error: the turn keeps running server-side and is pushed when done.
    private func awaitPersistedReply(afterUserMessageID userID: String?) async -> Bool {
        for attempt in 0..<20 {
            if attempt > 0 { try? await Task.sleep(for: .seconds(3)) }
            guard isAuthenticated else { return false }
            await refresh()
            guard isConnected else { continue }
            let start = userID.flatMap { id in messages.firstIndex(where: { $0.id == id }) } ?? -1
            if messages.indices.contains(start + 1),
               messages[(start + 1)...].contains(where: { $0.role == "assistant" && !$0.content.isEmpty }) {
                return true
            }
            // Naiwa may answer with only a reaction on the user's message.
            if messages.indices.contains(start), !messages[start].reactions.isEmpty {
                return true
            }
        }
        return false
    }

    /// Hold-to-talk release: the user's bubble appears immediately with a loading state while
    /// `recognize` runs, then fills with the recognized text and is sent like a typed message
    /// (interrupting Naiwa if she's still replying).
    func sendVoice(recognize: () async -> String?) async {
        guard isAuthenticated, transcribingMessageID == nil else { return }

        let pendingID = "tmp_v_\(UUID().uuidString.prefix(6))"
        messages.append(ChatMessage(
            id: pendingID, role: "user", content: "", toolEvents: [],
            createdAt: ISO8601DateFormatter().string(from: Date())
        ))
        localFeedEdits += 1
        transcribingMessageID = pendingID

        let text = await recognize()?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

        transcribingMessageID = nil
        // The bubble is gone if the chat was cleared (or reloaded) meanwhile: drop the message.
        guard messages.contains(where: { $0.id == pendingID }) else { return }

        if text.isEmpty {
            unheardMessageID = pendingID
            try? await Task.sleep(for: .seconds(1.6))
            messages.removeAll { $0.id == pendingID }
            if unheardMessageID == pendingID { unheardMessageID = nil }
            return
        }
        await sendChat(text, replacing: pendingID)
    }

    /// Takes over the chat for a new turn. A reply still streaming isn't cut off here: the worker
    /// stops it when this turn's message arrives (keeping what it had said) and its stream ends on its
    /// own, while this turn owns `isStreaming` and the end-of-turn refresh.
    private func beginTurn() async -> Int {
        // The worker interrupts the reply only for messages it has seen arrive after it: wait (briefly)
        // until the message being interrupted is saved, so the two can't overtake each other.
        if isStreaming {
            for _ in 0..<100 where !liveTurnSaved && isStreaming {
                try? await Task.sleep(for: .milliseconds(50))
            }
        }
        liveTurn += 1
        liveTurnSaved = false
        localFeedEdits += 1
        isStreaming = true
        return liveTurn
    }

    /// Counts a reply landing: once per turn when it belongs to one, otherwise once per call
    /// (a task's report, a routine's run, ...).
    func noteReply(turn: Int? = nil) {
        if let turn {
            guard answeredTurns.insert(turn).inserted else { return }
        }
        replyLandings += 1
    }

    /// Ends a turn, unless a newer one has taken over the chat.
    private func endTurn(_ turn: Int) {
        guard turn == liveTurn else { return }
        isStreaming = false
    }

    func sendChat(_ rawText: String, replacing pendingID: String? = nil) async {
        let text = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, isAuthenticated else {
            if let pendingID { messages.removeAll { $0.id == pendingID } }
            return
        }

        let tempUserID = "tmp_u_\(UUID().uuidString.prefix(6))"
        let tempAssistantID = "tmp_a_\(UUID().uuidString.prefix(6))"
        let nowISO = ISO8601DateFormatter().string(from: Date())

        // On screen first, before waiting on anything.
        let userMessage = ChatMessage(id: tempUserID, role: "user", content: text, toolEvents: [], createdAt: nowISO)
        if let pendingID, let idx = messages.firstIndex(where: { $0.id == pendingID }) {
            messages[idx] = userMessage
        } else {
            messages.append(userMessage)
        }
        messages.append(ChatMessage(id: tempAssistantID, role: "assistant", content: "", toolEvents: [], createdAt: nowISO))

        let turn = await beginTurn()
        // Keep streaming for the ~30 s iOS allows after the user switches away; past that the push takes over.
        let backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "naiwa-chat")
        defer {
            endTurn(turn)
            UIApplication.shared.endBackgroundTask(backgroundTask)
        }
        /// Still the latest turn. An interrupted one only finishes its own bubbles: no refresh or
        /// fallback that could clobber (or re-send ahead of) the newer turn.
        var isLive: Bool { turn == liveTurn }

        /// The reply bubble, re-added if it went missing (e.g. a refresh) while this is the latest turn.
        func replyBubble() -> Int? {
            if let idx = messages.firstIndex(where: { $0.id == tempAssistantID }) { return idx }
            guard isLive else { return nil }
            messages.append(ChatMessage(id: tempAssistantID, role: "assistant", content: "", toolEvents: [], createdAt: nowISO))
            return messages.count - 1
        }

        var receivedDone = false
        var receivedServerUser = false
        var serverUserID: String?

        do {
            for try await event in client.streamChat(message: text) {
                switch event {
                case .userMessage(let serverUser):
                    receivedServerUser = true
                    serverUserID = serverUser.id
                    if isLive { liveTurnSaved = true }
                    if let idx = messages.firstIndex(where: { $0.id == tempUserID }) {
                        messages[idx] = serverUser
                    }
                case .token(let chunk):
                    if let idx = replyBubble() {
                        messages[idx].content += chunk
                        if !chunk.isEmpty { noteReply(turn: turn) }
                    }
                case .tool(let toolEvent):
                    if let idx = replyBubble() {
                        messages[idx].toolEvents.append(toolEvent)
                    }
                case .reaction(let messageID, let emoji):
                    if let idx = messages.firstIndex(where: { $0.id == messageID }) {
                        if !messages[idx].reactions.contains(emoji) { messages[idx].reactions.append(emoji) }
                    }
                    noteReply(turn: turn)
                    // Keep the typing bubble: after reacting, the worker still runs a whole model round
                    // to decide whether to also write, and removing it here left seconds of dead air
                    // before the text. A reaction-only turn drops it at `done`.
                case .done(let serverAssistant):
                    receivedDone = true
                    if let serverAssistant {
                        if let idx = replyBubble() { messages[idx] = serverAssistant }
                        noteReply(turn: turn)
                    } else {
                        // Reaction-only (or interrupted before saying anything): no reply bubble.
                        messages.removeAll { $0.id == tempAssistantID }
                    }
                case .error(let errMsg):
                    receivedDone = true
                    if let idx = replyBubble() {
                        messages[idx].content = "出错啦：\(errMsg)"
                    }
                }
            }
            guard isLive else {
                if !receivedDone { messages.removeAll { $0.id == tempAssistantID && $0.content.isEmpty } }
                return
            }
            if !receivedDone {
                // Stream ended without `done`; sync latest assistant reply from server or fall back once.
                if receivedServerUser {
                    _ = await awaitPersistedReply(afterUserMessageID: serverUserID)
                } else {
                    let fallback = try await client.sendChatOnce(message: text)
                    if let idx = messages.firstIndex(where: { $0.id == tempUserID }) {
                        messages[idx] = fallback.userMessage
                    }
                    if let idx = replyBubble() {
                        if let reply = fallback.message { messages[idx] = reply; noteReply(turn: turn) } else { messages.remove(at: idx) }
                    }
                    await refresh()
                }
            } else {
                await refresh()
            }
        } catch let error as CloudClientError {
            if case .unauthorized = error {
                clearLocalSession()
                authError = "Session expired. Please sign in again."
            } else if let idx = replyBubble() {
                messages[idx].content = "连接异常：\(error.localizedDescription)"
            }
        } catch {
            guard isLive else {
                messages.removeAll { $0.id == tempAssistantID && $0.content.isEmpty }
                return
            }
            // If SSE dropped transiently before finishing, retry once via plain JSON `/api/chat`.
            if !receivedDone && !receivedServerUser {
                if let fallback = try? await client.sendChatOnce(message: text) {
                    if let idx = messages.firstIndex(where: { $0.id == tempUserID }) {
                        messages[idx] = fallback.userMessage
                    }
                    if let idx = replyBubble() {
                        if let reply = fallback.message { messages[idx] = reply; noteReply(turn: turn) } else { messages.remove(at: idx) }
                    }
                    await refresh()
                    return
                }
            } else if receivedServerUser {
                // The server already accepted the message and finishes the turn on its own.
                if await awaitPersistedReply(afterUserMessageID: serverUserID) {
                    return
                }
            }
            if let idx = replyBubble() {
                messages[idx].content = "连接中断：\(error.localizedDescription)"
            }
        }
    }

    /// Adds or removes one of the user's emoji on a Naiwa reply (a message can carry several).
    /// After a short pause (so quick changes of mind collapse into one), newly added emoji are sent
    /// as a turn Naiwa can answer — e.g. 👍 on "要不要我排个时间表？" gets the schedule.
    func toggleReaction(_ emoji: String, on messageID: String) {
        guard let idx = messages.firstIndex(where: { $0.id == messageID }),
              messages[idx].role == "assistant",
              !messageID.hasPrefix("tmp_") else { return }
        let previous = messages[idx].reactions
        // Remember what the server has, so a quick tap-and-untap sends nothing.
        if reactionSyncTasks[messageID] == nil { reactionSyncedValues[messageID] = previous }
        if let i = previous.firstIndex(of: emoji) {
            messages[idx].reactions.remove(at: i)
        } else {
            messages[idx].reactions.append(emoji)
        }
        reactionSyncTasks[messageID]?.cancel()
        reactionSyncTasks[messageID] = Task {
            try? await Task.sleep(for: .seconds(1.2))
            guard !Task.isCancelled else { return }
            reactionSyncTasks[messageID] = nil
            let synced = reactionSyncedValues.removeValue(forKey: messageID) ?? []
            guard let message = messages.first(where: { $0.id == messageID }) else { return }
            let current = message.reactions
            guard current != synced else { return }
            let added = current.filter { !synced.contains($0) }
            if !added.isEmpty, !isStreaming {
                await runReactionTurn(on: messageID, reactions: current, added: added, rollbackTo: synced)
                return
            }
            do {
                try await client.setReactions(messageID: messageID, reactions: current)
            } catch {
                rollBackReactions(on: messageID, from: current, to: synced)
                bannerNotice = "表情没发出去：\(error.localizedDescription)"
            }
        }
    }

    /// Restores the server's reactions after a failed send, unless the user changed them meanwhile.
    private func rollBackReactions(on messageID: String, from sent: [String], to previous: [String]) {
        if let i = messages.firstIndex(where: { $0.id == messageID }), messages[i].reactions == sent {
            messages[i].reactions = previous
        }
    }

    /// Streams Naiwa's answer to new reactions. The reply bubble only appears once Naiwa starts
    /// answering, since staying silent is a valid response.
    private func runReactionTurn(on messageID: String, reactions: [String], added: [String], rollbackTo previous: [String]) async {
        let turn = await beginTurn()
        liveTurnSaved = true // nothing to save first: a message sent now may interrupt it right away
        let backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "naiwa-reaction")
        defer {
            endTurn(turn)
            UIApplication.shared.endBackgroundTask(backgroundTask)
        }

        let tempAssistantID = "tmp_a_\(UUID().uuidString.prefix(6))"
        var started = false
        func ensureBubble() -> Int? {
            // Interrupted by a newer message: don't open a bubble below it.
            if !started, turn == liveTurn {
                started = true
                messages.append(ChatMessage(
                    id: tempAssistantID, role: "assistant", content: "", toolEvents: [],
                    createdAt: ISO8601DateFormatter().string(from: Date())
                ))
            }
            return messages.firstIndex(where: { $0.id == tempAssistantID })
        }

        var receivedDone = false
        do {
            for try await event in client.streamReactionTurn(messageID: messageID, reactions: reactions, added: added) {
                switch event {
                case .token(let chunk):
                    if let idx = ensureBubble() {
                        messages[idx].content += chunk
                        if !chunk.isEmpty { noteReply(turn: turn) }
                    }
                case .tool(let toolEvent):
                    if let idx = ensureBubble() { messages[idx].toolEvents.append(toolEvent) }
                case .done(let reply):
                    receivedDone = true
                    if let reply {
                        if let idx = ensureBubble() { messages[idx] = reply; noteReply(turn: turn) }
                    } else {
                        messages.removeAll { $0.id == tempAssistantID }
                    }
                case .error(let errMsg):
                    receivedDone = true
                    if let idx = ensureBubble() { messages[idx].content = "出错啦：\(errMsg)" }
                case .userMessage, .reaction:
                    break
                }
            }
            if !receivedDone { messages.removeAll { $0.id == tempAssistantID && $0.content.isEmpty } }
            if turn == liveTurn { await refresh() }
        } catch let error as CloudClientError {
            messages.removeAll { $0.id == tempAssistantID && $0.content.isEmpty }
            if case .unauthorized = error {
                clearLocalSession()
                authError = "Session expired. Please sign in again."
            } else if !started {
                // Never reached the server: the reactions weren't saved either.
                rollBackReactions(on: messageID, from: reactions, to: previous)
                bannerNotice = "表情没发出去：\(error.localizedDescription)"
            }
        } catch {
            // The connection dropped; the server finishes the turn and pushes any reply.
            messages.removeAll { $0.id == tempAssistantID && $0.content.isEmpty }
            if turn == liveTurn { await refresh() }
        }
    }

    func addMemory(kind: MemoryKind, title: String, content: String, color: StickerColorToken, pinned: Bool) async {
        guard isAuthenticated else { return }
        do {
            let card = try await client.createMemory(kind: kind, title: title, content: content, color: color, pinned: pinned)
            memories.insert(card, at: 0)
        } catch {
            bannerNotice = error.localizedDescription
        }
    }

    func updateMemory(_ id: String, kind: MemoryKind? = nil, title: String? = nil, content: String? = nil, pinned: Bool? = nil) async {
        guard isAuthenticated else { return }
        do {
            let card = try await client.updateMemory(id: id, kind: kind, title: title, content: content, pinned: pinned)
            if let i = memories.firstIndex(where: { $0.id == id }) { memories[i] = card }
        } catch {
            bannerNotice = "记忆没改成：\(error.localizedDescription)"
        }
    }

    func deleteMemory(_ id: String) async {
        memories.removeAll { $0.id == id }
        try? await client.deleteMemory(id: id)
    }

    func addRoutine(name: String, prompt: String, intervalMinutes: Int, scheduleLabel: String, emoji: String, color: StickerColorToken) async {
        guard isAuthenticated else { return }
        do {
            let routine = try await client.createRoutine(
                name: name,
                prompt: prompt,
                intervalMinutes: intervalMinutes,
                scheduleLabel: scheduleLabel,
                emoji: emoji,
                color: color
            )
            routines.insert(routine, at: 0)
        } catch {
            bannerNotice = error.localizedDescription
        }
    }

    func toggleRoutine(_ routine: Routine) async {
        let nextEnabled = !routine.enabled
        if let idx = routines.firstIndex(where: { $0.id == routine.id }) {
            routines[idx].enabled = nextEnabled
        }
        do {
            let updated = try await client.toggleRoutine(id: routine.id, enabled: nextEnabled)
            if let idx = routines.firstIndex(where: { $0.id == routine.id }) { routines[idx] = updated }
        } catch {
            if let idx = routines.firstIndex(where: { $0.id == routine.id }) { routines[idx].enabled = routine.enabled }
            bannerNotice = error.localizedDescription
        }
    }

    func deleteRoutine(_ id: String) async {
        do {
            try await client.deleteRoutine(id: id)
            routines.removeAll { $0.id == id }
        } catch {
            bannerNotice = error.localizedDescription
        }
    }

    func runRoutineNow(_ routine: Routine) async {
        guard isAuthenticated else { return }
        runningRoutineID = routine.id
        defer { runningRoutineID = nil }
        do {
            let run = try await client.runRoutineNow(id: routine.id)
            runs.insert(run, at: 0)
            await refresh()
        } catch {
            bannerNotice = error.localizedDescription
        }
    }

    /// Tidies memory now instead of waiting for the night, then reloads profile and entries.
    func dreamNow() async -> DreamResult? {
        guard isAuthenticated, !isDreaming else { return nil }
        isDreaming = true
        defer { isDreaming = false }
        do {
            let result = try await client.dreamNow()
            await refresh()
            return result
        } catch {
            bannerNotice = error.localizedDescription
            return nil
        }
    }

    func transcribeVoice(_ wav: Data) async throws -> String {
        try await client.transcribeVoice(wav: wav)
    }

    func clearChat() async {
        messages = []
        localFeedEdits += 1
        try? await client.clearChatHistory()
        await refresh()
    }

    /// The cloud schedules routines and reads "now" in the user's timezone: keep it on the phone's.
    private func syncTimezoneIfNeeded() {
        let here = TimeZone.current.identifier
        guard settings.timezone != here else { return }
        Task {
            if let updated = try? await client.updateTimezone(here) {
                settings = updated
                if let fresh = try? await client.fetchBootstrap() { routines = fresh.routines }
            }
        }
    }

    /// 设置 → 模型. Throws so the form can show the error in place. `apiKey` nil keeps the saved key.
    func saveBrain(provider: LLMProvider, baseUrl: String, model: String, apiKey: String?) async throws {
        let updated = try await client.updateSettings(
            provider: provider,
            baseUrl: baseUrl,
            model: model,
            apiKey: apiKey,
            personaName: settings.personaName,
            timezone: settings.timezone
        )
        settings = updated
        agentMode = updated.provider
    }

    func saveCloudSettings(
        provider: LLMProvider,
        baseUrl: String,
        model: String,
        apiKey: String?,
        personaName: String,
        timezone: String
    ) async -> Bool {
        do {
            let updated = try await client.updateSettings(
                provider: provider,
                baseUrl: baseUrl,
                model: model,
                apiKey: apiKey?.isEmpty == true ? nil : apiKey,
                personaName: personaName,
                timezone: timezone
            )
            settings = updated
            agentMode = updated.provider
            agentName = updated.personaName
            isConnected = true
            bannerNotice = nil
            await refresh()
            return true
        } catch {
            bannerNotice = error.localizedDescription
            return false
        }
    }
}

