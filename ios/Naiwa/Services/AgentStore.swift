import AuthenticationServices
import Foundation
import Observation
import UIKit

@MainActor
@Observable
final class AgentStore {
    private static let sessionAccount = "cloud-session-token"
    /// The signed-in user, kept next to the token so a launch without network still opens signed in.
    private static let savedUserKey = "naiwa.signedInUser"

    /// A chat turn that ended without a reply; the chat shows 重试 under its bubble.
    struct FailedTurn {
        let text: String
        /// Same id on every attempt, so the worker can tell a retry from a new message.
        let clientMessageID: String
        /// The user's bubble (a temp id, or the server's once it saved the message).
        let userBubbleID: String
        /// Set when the worker saved the message: retrying first checks whether the reply came in.
        let serverUserID: String?
        /// The photos sent with it, sent again on 重试.
        var images: [Data] = []
        /// The documents sent with it, sent again on 重试.
        var files: [PendingChatFile] = []
    }

    /// The longest one chat turn keeps the typing dots up before giving up gently.
    static var turnTimeout: TimeInterval {
        #if DEBUG
        let override = UserDefaults.standard.double(forKey: "naiwaTurnTimeout")
        if override > 0 { return override }
        #endif
        return 60
    }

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
    /// Failed chat turns by their reply bubble's id.
    var failedTurns: [String: FailedTurn] = [:]
    /// The JPEGs you sent, by your message's id (the temp one, then the server's): the bubble shows
    /// these instead of downloading them again, so nothing flickers when the server echoes the message.
    var localImages: [String: [Data]] = [:]
    /// The documents you sent, by your message's id, until (and after) the server echoes them.
    var localFiles: [String: [ChatFileMeta]] = [:]
    /// Bootstrap failures in a row; the banner only shows from the third one (launch retries quietly).
    @ObservationIgnored private var refreshFailures = 0
    @ObservationIgnored private var quietRetryTask: Task<Void, Never>?
    /// The typing bubble of a turn waiting for its saved reply; refreshes keep it on screen meanwhile.
    @ObservationIgnored private var waitingBubbleID: String?
    /// Set to scroll the chat to a message (from the profile's file list); the chat clears it.
    var jumpToMessageID: String?
    /// Debounced reaction sends, and the value the server last had for each, by message id.
    @ObservationIgnored private var reactionSyncTasks: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var reactionSyncedValues: [String: [String]] = [:]
    /// Which bubble of a split reply each of the user's emoji sits on, by message id then emoji (client-only;
    /// the server keeps the message's list). An emoji with no entry sits on the last bubble.
    var reactionParts: [String: [String: [Int]]] = AgentStore.loadReactionParts()
    /// The bubble a pending reaction turn is about, so 奶蛙 knows which line was reacted to.
    @ObservationIgnored var reactionPartHint: [String: (part: Int, text: String)] = [:]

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
    /// The demo (welcome screen, or `-naiwaDemo` in DEBUG): canned data, no network.
    @ObservationIgnored var isDemo = false { didSet { FriendlyError.isDemo = isDemo } }

    // Connectors & approvals (see AgentStore+Connectors.swift)
    var connectors: [ConnectorInfo] = []
    var connectorAvailability = ConnectorAvailability.none
    var connectorCatalog: [ConnectorCatalogEntry] = []
    /// The pick opened on a suggestion card, "<event id>#<index>"; one at a time.
    var openSuggestion: String?
    /// Suggestion cards the user answered this session (connected or "not now"), by event id.
    var answeredSuggestions: [String: SuggestionAnswer] = [:]
    var connectorSecretsReady = true
    var deviceSync: DeviceSyncInfo?
    var actions: [String: PendingAction] = [:]
    var alwaysAllowed: [String] = []
    var connectingKind: String?
    var connectorError: String?
    /// True once the connector state is known (from the local cache or the server); until then the
    /// connectors page shows placeholders instead of 未连接.
    var connectorsLoaded = false
    /// The user whose cached connectors/approvals were restored (see `restoreConnectorCaches`).
    @ObservationIgnored var restoredCachesUserID: String?
    /// The server answered a connectors load this session (the cache alone doesn't count).
    @ObservationIgnored var connectorsFetched = false


    var isAuthenticated: Bool {
        currentUser != nil && !sessionToken.isEmpty
    }

    var client: CloudAgentClient {
        // Anything the demo doesn't act out goes nowhere.
        CloudAgentClient(baseURL: isDemo ? "http://demo.invalid" : serverURL, sessionToken: sessionToken)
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
        #if DEBUG
        // `-naiwaSessionToken <token>` signs in as that account, for testing on the simulator.
        if let token = UserDefaults.standard.string(forKey: "naiwaSessionToken"), !token.isEmpty { self.sessionToken = token }
        #endif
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
        // A saved token means signed in. Only a 401 from the worker signs out; the network failing
        // (offline, 5xx, a body we can't read) opens on what we had last time and retries quietly.
        if currentUser == nil { currentUser = Self.loadSavedUser() }
        if let data = (try? Data(contentsOf: Self.bootstrapCacheURL)) ?? (try? Data(contentsOf: Self.legacyBootstrapCacheURL)),
           let cached = try? JSONDecoder().decode(BootstrapPayload.self, from: data) {
            apply(cached)
            messages = cached.messages
            restoreConnectorCaches()
        }
        if currentUser == nil {
            // Token from an older build, and no copy of the profile: the bootstrap fills it in.
            currentUser = UserProfile(id: "local", email: "", displayName: "", createdAt: "")
        }
        isRestoringSession = false
        await refresh(announce: false)
    }

    /// Application Support, not Caches: iOS may purge Caches, and this is what a launch without
    /// network opens on.
    private static var bootstrapCacheURL: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("naiwa-bootstrap.json")
    }

    private static var legacyBootstrapCacheURL: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("naiwa-bootstrap.json")
    }

    private static func loadSavedUser() -> UserProfile? {
        guard let data = UserDefaults.standard.data(forKey: savedUserKey) else { return nil }
        return try? JSONDecoder().decode(UserProfile.self, from: data)
    }

    private static func saveUser(_ user: UserProfile) {
        if let data = try? JSONEncoder().encode(user) { UserDefaults.standard.set(data, forKey: savedUserKey) }
    }

    /// The worker said the token is no longer valid (an explicit 401).
    private func sessionExpired() {
        clearLocalSession()
        authError = String(localized: "登录过期了，重新登录一下")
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
            authError = FriendlyError.message(for: error)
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
            authError = FriendlyError.message(for: error)
        }
    }

    /// Signs in to the Mac the phone was just paired with. Whatever an earlier account left on this phone
    /// (its chat cache, connectors) belongs to another server and goes first.
    func adoptPairedSession(serverURL: String, token: String, user: UserProfile) async {
        if isAuthenticated { clearLocalSession() }
        authError = nil
        self.serverURL = serverURL
        persistSession(token: token, user: user)
        await refresh(announce: false)
    }

    /// No answer from the server at all (offline, timeout, connection lost), as opposed to an HTTP error.
    static func isNetworkError(_ error: Error) -> Bool {
        if error is URLError { return (error as? URLError)?.code != .cancelled }
        return (error as NSError).domain == NSURLErrorDomain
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
            authError = FriendlyError.message(for: error)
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
            authError = FriendlyError.message(for: error)
        }
    }

    func signOut() async {
        if !sessionToken.isEmpty, !isDemo {
            if let token = PushNotifications.shared.deviceToken {
                await client.unregisterPushDevice(token: token)
            }
            try? await client.logout()
        }
        clearLocalSession()
        isDemo = false
    }

    private func persistSession(token: String, user: UserProfile) {
        sessionToken = token
        currentUser = user
        Self.saveUser(user)
        KeychainHelper.save(token, account: Self.sessionAccount)
    }

    private func clearLocalSession() {
        removeConnectorCaches()
        NoticeStore.shared.signOut()
        sessionToken = ""
        currentUser = nil
        actions = [:]
        alwaysAllowed = []
        connectors = []
        connectorAvailability = .none
        connectorCatalog = []
        connectorsLoaded = false
        restoredCachesUserID = nil
        connectorsFetched = false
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
        taskChildren = [:]
        liveTurn += 1
        isStreaming = false
        decidingActions = [:]
        failedTurns = [:]
        refreshFailures = 0
        quietRetryTask?.cancel()
        quietRetryTask = nil
        try? FileManager.default.removeItem(at: Self.bootstrapCacheURL)
        try? FileManager.default.removeItem(at: Self.legacyBootstrapCacheURL)
        UserDefaults.standard.removeObject(forKey: Self.savedUserKey)
        KeychainHelper.delete(account: Self.sessionAccount)
    }

    /// `announce: false` for loads that only catch up (launch, sign-in, back from background): replies
    /// they bring in were missed, not arriving now, so they don't count as landing.
    func refresh(announce: Bool = true, timeout: TimeInterval = 20) async {
        guard !sessionToken.isEmpty, !isDemo else { return }
        isSyncing = true
        defer { isSyncing = false }

        let editsBefore = localFeedEdits
        do {
            let (boot, data) = try await client.fetchBootstrapWithData(timeout: timeout)
            isConnected = true
            bannerNotice = nil
            refreshFailures = 0
            quietRetryTask?.cancel()
            quietRetryTask = nil
            apply(boot)
            restoreConnectorCaches()
            // A message sent while this was loading is newer than the snapshot: keep the feed as is.
            if localFeedEdits == editsBefore {
                let known = Set(messages.map(\.id))
                let keep = keptLocalBubbles(against: boot.messages)
                messages = Self.anchoring(messages.filter { keep.contains($0.id) }, from: messages, into: boot.messages)
                    + messages.filter { $0.id == transcribingMessageID || $0.id == waitingBubbleID }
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
        } catch CloudClientError.unauthorized {
            sessionExpired()
        } catch {
            if error is CancellationError || (error as? URLError)?.code == .cancelled { return }
            isConnected = false
            refreshFailures += 1
            if refreshFailures == 1 { firstRefreshFailureAt = Date() }
            let message = FriendlyError.message(for: error)
            // Cellular cold starts (and iOS's 「允许使用无线数据」 prompt) often lose the first tries: the
            // banner waits for 3 retries over ~18 s, and meanwhile the chat shows it's loading.
            let quietFor = Date().timeIntervalSince(firstRefreshFailureAt ?? Date())
            if refreshFailures > Self.quietRetries, quietFor >= 15 { bannerNotice = message }
            startQuietRetry()
        }
    }

    /// Bootstrap retries (3 s, 6 s, 9 s apart) before the banner shows.
    static let quietRetries = 3
    @ObservationIgnored private var firstRefreshFailureAt: Date?


    /// Keeps trying the bootstrap in the background (3 s, 6 s, 9 s, then 18 s … every 30 s) until it works.
    private func startQuietRetry() {
        guard quietRetryTask == nil, isAuthenticated, !isDemo else { return }
        quietRetryTask = Task { [weak self] in
            var delay: Double = 3
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(delay))
                guard let self, !Task.isCancelled, self.isAuthenticated, !self.isConnected else { return }
                if !self.isStreaming { await self.refresh(announce: false) }
                delay = delay < 9 ? delay + 3 : min(delay * 2, 30)
            }
        }
    }

    /// Failed turns' bubbles a refresh keeps (the server doesn't have them), after dropping the ones
    /// whose reply has come in since.
    private func keptLocalBubbles(against server: [ChatMessage]) -> Set<String> {
        var keep: Set<String> = []
        for (bubbleID, turn) in failedTurns {
            if let userID = turn.serverUserID {
                if Self.hasReply(in: server, after: userID) {
                    failedTurns[bubbleID] = nil
                    continue
                }
            } else {
                keep.insert(turn.userBubbleID)
            }
            keep.insert(bubbleID)
        }
        return keep
    }

    /// Naiwa answered the user's message `userID`: a reply after it (before the user's next message),
    /// or a reaction on it. A reply to a later message doesn't count.
    static func hasReply(in feed: [ChatMessage], after userID: String) -> Bool {
        guard let start = feed.firstIndex(where: { $0.id == userID }) else { return false }
        if !feed[start].reactions.isEmpty { return true }
        for msg in feed[(start + 1)...] {
            if msg.role == "user" { return false }
            if msg.role == "assistant", !msg.content.isEmpty, !msg.id.hasPrefix("tmp_") { return true }
        }
        return false
    }

    /// Puts each kept local bubble back where it was: right after the message that preceded it in
    /// `old`, instead of below everything the server has. One with no anchor goes at the end.
    static func anchoring(_ kept: [ChatMessage], from old: [ChatMessage], into server: [ChatMessage]) -> [ChatMessage] {
        var result = server
        for bubble in kept {
            guard let oldIndex = old.firstIndex(where: { $0.id == bubble.id }) else { result.append(bubble); continue }
            let anchor = old[..<oldIndex].reversed().first { prev in result.contains { $0.id == prev.id } }
            if let anchor, let at = result.firstIndex(where: { $0.id == anchor.id }) {
                result.insert(bubble, at: at + 1)
            } else {
                result.append(bubble)
            }
        }
        return result
    }

    private static func secondsLeft(_ deadline: ContinuousClock.Instant) -> Double {
        let left = (deadline - .now).components
        return Double(left.seconds) + Double(left.attoseconds) / 1e18
    }

    /// Everything in a bootstrap but the chat feed, which `refresh` merges with what's in flight.
    private func apply(_ boot: BootstrapPayload) {
        if currentUser != boot.user { Self.saveUser(boot.user) }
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
    /// Gives up at `deadline` (the turn's cap), so the typing dots never outlast it.
    private func awaitPersistedReply(afterUserMessageID userID: String?, until deadline: ContinuousClock.Instant) async -> Bool {
        var first = true
        while !Task.isCancelled {
            if !first { try? await Task.sleep(for: .seconds(3)) }
            first = false
            let left = Self.secondsLeft(deadline)
            guard isAuthenticated, left > 2 else { return false }
            await refresh(timeout: min(10, left))
            guard isConnected else { continue }
            if let userID {
                if Self.hasReply(in: messages, after: userID) { return true }
            } else if messages.last(where: { !$0.id.hasPrefix("tmp_") })?.role == "assistant" {
                return true
            }
        }
        return false
    }

    /// Before sending a message again: did the worker save it anyway (the connection broke after it
    /// arrived)? Returns its id. Without the worker deduping by `clientMessageId`, this is what keeps a
    /// retry from sending the same message twice.
    private func deliveredUserMessageID(_ text: String, notIn known: Set<String>, deadline: ContinuousClock.Instant) async -> String? {
        let timeout = min(8, max(3, Self.secondsLeft(deadline)))
        guard let boot = try? await client.fetchBootstrapWithData(timeout: timeout).payload else { return nil }
        return boot.messages.last(where: { $0.role == "user" && $0.content == text && !known.contains($0.id) })?.id
    }

    /// 重试 on a failed turn: picks up a reply that came in meanwhile, else sends the message again
    /// with the same client id.
    func retryFailedTurn(_ bubbleID: String) async {
        guard let turn = failedTurns.removeValue(forKey: bubbleID) else { return }
        messages.removeAll { $0.id == bubbleID }
        localFeedEdits += 1
        if let userID = turn.serverUserID {
            await refresh(announce: false)
            if Self.hasReply(in: messages, after: userID) { return }
        }
        await sendChat(turn.text, images: turn.images, files: turn.files, replacing: turn.userBubbleID, clientMessageID: turn.clientMessageID)
    }

    /// Hold-to-talk release: the user's bubble appears immediately with a loading state while
    /// `recognize` runs, then fills with the recognized text and is sent like a typed message
    /// (interrupting Naiwa if she's still replying).
    /// `images` / `files`: photos and documents waiting in the composer, sent along with what was said.
    func sendVoice(images: [Data] = [], files: [PendingChatFile] = [], recognize: () async -> String?) async {
        guard isAuthenticated, transcribingMessageID == nil else { return }

        let pendingID = "tmp_v_\(UUID().uuidString.prefix(6))"
        messages.append(ChatMessage(
            id: pendingID, role: "user", content: "", toolEvents: [],
            createdAt: ISO8601DateFormatter().string(from: Date())
        ))
        if !images.isEmpty { localImages[pendingID] = images }
        if !files.isEmpty { localFiles[pendingID] = files.map(\.meta) }
        localFeedEdits += 1
        transcribingMessageID = pendingID

        let text = await recognize()?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

        transcribingMessageID = nil
        // The bubble is gone if the chat was cleared (or reloaded) meanwhile: drop the message.
        guard messages.contains(where: { $0.id == pendingID }) else { return }

        // Not heard, but there are photos or files: they still go, on their own.
        if text.isEmpty, images.isEmpty, files.isEmpty {
            unheardMessageID = pendingID
            try? await Task.sleep(for: .seconds(1.6))
            messages.removeAll { $0.id == pendingID }
            localFiles[pendingID] = nil
            if unheardMessageID == pendingID { unheardMessageID = nil }
            return
        }
        await sendChat(text, images: images, files: files, replacing: pendingID)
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

    /// `clientMessageID` is set on a retry: the same id as the first attempt.
    /// `images`: JPEGs (see `ChatPhotoKit`), at most four; `files`: documents' text (see `ChatFileKit`), at
    /// most three. With photos or files the text may be empty.
    func sendChat(_ rawText: String, images rawImages: [Data] = [], files rawFiles: [PendingChatFile] = [],
                  replacing pendingID: String? = nil, clientMessageID: String? = nil) async {
        let text = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        let images = Array(rawImages.prefix(ChatPhotoKit.limit))
        let files = Array(rawFiles.prefix(ChatFileKit.limit))
        let fileMetas = files.map(\.meta)
        guard !text.isEmpty || !images.isEmpty || !files.isEmpty, isAuthenticated else {
            if let pendingID {
                messages.removeAll { $0.id == pendingID }
                localImages[pendingID] = nil
                localFiles[pendingID] = nil
            }
            return
        }
        // The demo has no server: say so instead of calling one with its placeholder token.
        if isDemo {
            let now = ISO8601DateFormatter().string(from: Date())
            if let pendingID { messages.removeAll { $0.id == pendingID }; localImages[pendingID] = nil; localFiles[pendingID] = nil }
            let id = "demo_u_\(UUID().uuidString.prefix(6))"
            localImages[id] = images.isEmpty ? nil : images
            localFiles[id] = files.isEmpty ? nil : fileMetas
            messages.append(ChatMessage(id: id, role: "user", content: text, toolEvents: [], createdAt: now))
            messages.append(ChatMessage(id: "demo_a_\(UUID().uuidString.prefix(6))", role: "assistant",
                                        content: String(localized: "这是演示数据，连上你的 Mac 之后我就能真的回你了。"), toolEvents: [], createdAt: now))
            return
        }

        let clientID = clientMessageID ?? "cm_\(UUID().uuidString)"
        let tempUserID = "tmp_u_\(UUID().uuidString.prefix(6))"
        let tempAssistantID = "tmp_a_\(UUID().uuidString.prefix(6))"
        let nowISO = ISO8601DateFormatter().string(from: Date())
        /// Server messages already on screen, to tell whether the worker saved this one.
        let knownIDs = Set(messages.map(\.id).filter { !$0.hasPrefix("tmp_") })

        // On screen first, before waiting on anything.
        let userMessage = ChatMessage(id: tempUserID, role: "user", content: text, toolEvents: [], createdAt: nowISO)
        if !images.isEmpty { localImages[tempUserID] = images }
        if !fileMetas.isEmpty { localFiles[tempUserID] = fileMetas }
        if let pendingID {
            localImages[pendingID] = nil
            localFiles[pendingID] = nil
        }
        if let pendingID, let idx = messages.firstIndex(where: { $0.id == pendingID }) {
            messages[idx] = userMessage
        } else {
            messages.append(userMessage)
        }
        messages.append(ChatMessage(id: tempAssistantID, role: "assistant", content: "", toolEvents: [], createdAt: nowISO))

        let turn = await beginTurn()
        // The whole turn (stream, fallback, waiting for a saved reply) ends by this time.
        let deadline = ContinuousClock.now + .seconds(Self.turnTimeout)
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
        var streamError: String?
        var serverUserID: String?

        /// Gentle end to a turn that got no reply, with 重试 under it.
        func fail() {
            guard let idx = replyBubble() else { return }
            messages[idx].toolEvents.removeAll { $0.status == "running" }
            messages[idx].content = Self.failureText(streamError: streamError, delivered: serverUserID != nil)
            failedTurns[tempAssistantID] = FailedTurn(
                text: text, clientMessageID: clientID,
                userBubbleID: serverUserID ?? tempUserID, serverUserID: serverUserID,
                images: images, files: files
            )
        }

        var failure: Error?
        do {
            for try await event in client.streamChat(message: text, images: images, files: files, clientMessageID: clientID, timeout: Self.turnTimeout) {
                switch event {
                case .userMessage(let serverUser):
                    serverUserID = serverUser.id
                    if isLive { liveTurnSaved = true }
                    adoptLocalImages(from: tempUserID, to: serverUser, images: images)
                    adoptLocalFiles(from: tempUserID, to: serverUser.id, files: fileMetas)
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
                    netLog.error("chat stream error event: \(errMsg, privacy: .public)")
                    streamError = errMsg
                }
            }
        } catch {
            failure = error
            netLog.error("chat stream ended: \(String(describing: error), privacy: .public)")
        }

        if case .unauthorized? = failure as? CloudClientError {
            sessionExpired()
            return
        }
        guard isLive else {
            if !receivedDone { messages.removeAll { $0.id == tempAssistantID && $0.content.isEmpty } }
            return
        }
        if receivedDone {
            await refresh()
            return
        }
        if streamError != nil {
            fail()
            return
        }

        // The stream broke or hit the cap before `done`. If it broke before `user_message`, check
        // whether the worker saved the message anyway, so it isn't sent twice.
        if serverUserID == nil {
            serverUserID = await deliveredUserMessageID(text, notIn: knownIDs, deadline: deadline)
            if let serverUserID, let idx = messages.firstIndex(where: { $0.id == tempUserID }) {
                let saved = ChatMessage(id: serverUserID, role: "user", content: text, toolEvents: [], createdAt: nowISO)
                adoptLocalImages(from: tempUserID, to: saved, images: images)
                adoptLocalFiles(from: tempUserID, to: saved.id, files: fileMetas)
                messages[idx] = saved
            }
        }
        guard isLive else { return }
        if let serverUserID {
            // The worker has the message and finishes the turn on its own (and pushes the reply).
            // Typing dots while it does: drop any half-streamed text, the saved reply replaces it.
            if let idx = replyBubble() { messages[idx].content = "" }
            waitingBubbleID = tempAssistantID
            defer { if waitingBubbleID == tempAssistantID { waitingBubbleID = nil } }
            if await awaitPersistedReply(afterUserMessageID: serverUserID, until: deadline) {
                messages.removeAll { $0.id == tempAssistantID }
                return
            }
            if isLive { fail() }
            return
        }

        // Never reached the worker: one plain-JSON try with what's left of the turn's time.
        let left = Self.secondsLeft(deadline)
        if left > 5 {
            do {
                let fallback = try await client.sendChatOnce(message: text, images: images, files: files, clientMessageID: clientID, timeout: left)
                adoptLocalImages(from: tempUserID, to: fallback.userMessage, images: images)
                adoptLocalFiles(from: tempUserID, to: fallback.userMessage.id, files: fileMetas)
                if let idx = messages.firstIndex(where: { $0.id == tempUserID }) {
                    messages[idx] = fallback.userMessage
                }
                if let idx = replyBubble() {
                    if let reply = fallback.message { messages[idx] = reply; noteReply(turn: turn) } else { messages.remove(at: idx) }
                }
                await refresh()
                return
            } catch CloudClientError.unauthorized {
                sessionExpired()
                return
            } catch {
                netLog.error("chat fallback failed: \(String(describing: error), privacy: .public)")
            }
        }
        if isLive { fail() }
    }

    /// What a failed turn's bubble says. A model error (wrong key, no quota) is the owner's to fix, so its
    /// reason shows; a plain network failure gets one short line.
    private static func failureText(streamError: String?, delivered: Bool) -> String {
        if let streamError, !streamError.isEmpty { return String(localized: "这次没回成：\(String(streamError.prefix(160)))") }
        return delivered ? String(localized: "等了一会儿还没回上来。你的 Mac 可能还在忙，稍后再看看。") : String(localized: "没连上你的 Mac，这条没发出去。")
    }

    /// The server saved your message: its photos stay on screen from the local JPEGs, under its id, and
    /// the paths it gave them are filled from the same JPEGs so they never download again.
    private func adoptLocalImages(from tempID: String, to saved: ChatMessage, images: [Data]) {
        guard !images.isEmpty else { return }
        localImages[tempID] = nil
        localImages[saved.id] = images
        if let paths = saved.images { ChatImageLoader.shared.prime(paths: paths, with: images) }
    }

    /// Same for its documents: the cards keep showing from what was picked until the server's list arrives.
    private func adoptLocalFiles(from tempID: String, to savedID: String, files: [ChatFileMeta]) {
        guard !files.isEmpty, tempID != savedID else { return }
        localFiles[tempID] = nil
        localFiles[savedID] = files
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
                netLog.error("reactions failed: \(String(describing: error), privacy: .public)")
                bannerNotice = String(localized: "表情没发出去，稍后再试")
            }
        }
    }

    private static let reactionPartsKey = "naiwaReactionParts"

    private static func loadReactionParts() -> [String: [String: [Int]]] {
        guard let data = UserDefaults.standard.data(forKey: reactionPartsKey) else { return [:] }
        return (try? JSONDecoder().decode([String: [String: [Int]]].self, from: data)) ?? [:]
    }

    /// The user's emoji on bubble `part` of a reply split into `count` bubbles.
    func reactions(on msg: ChatMessage, part: Int, of count: Int) -> [String] {
        let map = reactionParts[msg.id] ?? [:]
        return msg.reactions.filter { e in (map[e] ?? [count - 1]).contains { min($0, count - 1) == part } }
    }

    /// Records a tap of `emoji` on bubble `part` (adds it there, or takes it off that bubble). Returns true when
    /// the message's own list changes too (first bubble with it, or last one without), so the caller toggles it.
    func notePartReaction(_ emoji: String, on messageID: String, part: Int, of count: Int) -> Bool {
        let onMessage = messages.first { $0.id == messageID }?.reactions.contains(emoji) ?? false
        var map = reactionParts[messageID] ?? [:]
        var parts = onMessage ? (map[emoji] ?? [count - 1]).map { min($0, count - 1) } : []
        if let i = parts.firstIndex(of: part) { parts.remove(at: i) } else { parts.append(part) }
        map[emoji] = parts.isEmpty ? nil : parts
        reactionParts[messageID] = map.isEmpty ? nil : map
        if let data = try? JSONEncoder().encode(reactionParts) {
            UserDefaults.standard.set(data, forKey: Self.reactionPartsKey)
        }
        return parts.isEmpty == onMessage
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
            let hint = reactionPartHint.removeValue(forKey: messageID)
            for try await event in client.streamReactionTurn(messageID: messageID, reactions: reactions, added: added,
                                                             part: hint?.part, partText: hint?.text) {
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
                    netLog.error("reaction turn error event: \(errMsg, privacy: .public)")
                    if let idx = ensureBubble() { messages[idx].content = Self.failureText(streamError: errMsg, delivered: true) }
                case .userMessage, .reaction:
                    break
                }
            }
            if !receivedDone { messages.removeAll { $0.id == tempAssistantID && $0.content.isEmpty } }
            if turn == liveTurn { await refresh() }
        } catch let error as CloudClientError {
            messages.removeAll { $0.id == tempAssistantID && $0.content.isEmpty }
            if case .unauthorized = error {
                sessionExpired()
            } else if !started {
                // Never reached the server: the reactions weren't saved either.
                netLog.error("reaction turn failed: \(String(describing: error), privacy: .public)")
                rollBackReactions(on: messageID, from: reactions, to: previous)
                bannerNotice = String(localized: "表情没发出去，稍后再试")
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
            bannerNotice = FriendlyError.message(for: error)
        }
    }

    func updateMemory(_ id: String, kind: MemoryKind? = nil, title: String? = nil, content: String? = nil, pinned: Bool? = nil) async {
        guard isAuthenticated else { return }
        do {
            let card = try await client.updateMemory(id: id, kind: kind, title: title, content: content, pinned: pinned)
            if let i = memories.firstIndex(where: { $0.id == id }) { memories[i] = card }
        } catch {
            netLog.error("memory update failed: \(String(describing: error), privacy: .public)")
            bannerNotice = String(localized: "记忆没改成，稍后再试")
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
            bannerNotice = FriendlyError.message(for: error)
        }
    }

    /// Returns nil when it went through, else a short message for the 定时 page (the switch flips back).
    @discardableResult
    func toggleRoutine(_ routine: Routine) async -> String? {
        let nextEnabled = !routine.enabled
        if let idx = routines.firstIndex(where: { $0.id == routine.id }) {
            routines[idx].enabled = nextEnabled
        }
        if isDemo { return nil }
        do {
            let updated = try await client.toggleRoutine(id: routine.id, enabled: nextEnabled)
            if let idx = routines.firstIndex(where: { $0.id == routine.id }) { routines[idx] = updated }
            return nil
        } catch {
            if let idx = routines.firstIndex(where: { $0.id == routine.id }) { routines[idx].enabled = routine.enabled }
            let reason = FriendlyError.message(for: error)
            return nextEnabled ? String(localized: "没打开：\(reason)") : String(localized: "没暂停：\(reason)")
        }
    }

    /// Removes the row only once the server agreed. Returns nil when deleted, else a short message for
    /// the 定时 page (it sits in a sheet over the chat, so the chat's banner would be out of sight).
    @discardableResult
    func deleteRoutine(_ id: String) async -> String? {
        if isDemo { routines.removeAll { $0.id == id }; return nil }
        do {
            try await client.deleteRoutine(id: id)
            routines.removeAll { $0.id == id }
            return nil
        } catch {
            return String(localized: "没删掉：\(FriendlyError.message(for: error))")
        }
    }

    /// Returns nil when it ran, else a short message for the 定时 page.
    @discardableResult
    func runRoutineNow(_ routine: Routine) async -> String? {
        guard isAuthenticated else { return nil }
        runningRoutineID = routine.id
        defer { runningRoutineID = nil }
        if isDemo { try? await Task.sleep(for: .seconds(1.2)); return nil }
        do {
            let run = try await client.runRoutineNow(id: routine.id)
            runs.insert(run, at: 0)
            await refresh()
            return nil
        } catch {
            return String(localized: "没跑起来：\(FriendlyError.message(for: error))")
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
            bannerNotice = FriendlyError.message(for: error)
            return nil
        }
    }

    func transcribeVoice(_ wav: Data) async throws -> String {
        try await client.transcribeVoice(wav: wav)
    }

    func clearChat() async {
        messages = []
        localImages = [:]
        localFiles = [:]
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
            bannerNotice = FriendlyError.message(for: error)
            return false
        }
    }
}

