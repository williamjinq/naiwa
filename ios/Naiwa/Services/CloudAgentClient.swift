import Foundation
import os

/// Network details go to the log only; the screen gets short, human copy (see `errorDescription`).
let netLog = Logger(subsystem: "dev.naiwa.app", category: "network")

enum CloudClientError: LocalizedError {
    case invalidURL
    case unauthorized(String)
    case httpError(Int, String)
    case decodingError(String)

    /// What the user sees. Server bodies never reach here raw: `extractServerError` keeps only the few
    /// messages that were written for people; everything else falls back to a message by status.
    var errorDescription: String? {
        switch self {
        case .invalidURL: return FriendlyError.unreachable
        case .unauthorized(let msg): return FriendlyError.isHuman(msg) ? msg : String(localized: "登录过期了，重新登录一下")
        case .httpError(let code, let msg): return FriendlyError.isHuman(msg) ? msg : FriendlyError.forStatus(code)
        case .decodingError: return FriendlyError.unreachable
        }
    }
}

/// Fixed, short copy for anything that goes wrong on the network.
enum FriendlyError {
    /// In the demo there is no Mac to blame.
    nonisolated(unsafe) static var isDemo = false

    static let offline = String(localized: "网络不太好，稍后再试")
    static let unreachable = String(localized: "连不上你的 Mac，看看它是不是醒着、联着网")
    static let busy = String(localized: "奶蛙这会儿有点忙，稍后再试")

    static func message(for error: Error) -> String {
        netLog.error("request failed: \(String(describing: error), privacy: .public)")
        if isDemo { return String(localized: "这是演示，连上你的 Mac 之后才能用") }
        if let error = error as? CloudClientError { return error.errorDescription ?? unreachable }
        if let error = error as? URLError {
            switch error.code {
            case .timedOut: return String(localized: "你的 Mac 半天没回应，稍后再试")
            // The phone itself is offline; anything else means the Mac didn't answer.
            case .notConnectedToInternet, .dataNotAllowed, .internationalRoamingOff: return offline
            default: return unreachable
            }
        }
        if (error as NSError).domain == NSURLErrorDomain { return offline }
        return unreachable
    }

    static func forStatus(_ code: Int) -> String {
        switch code {
        case 0: return offline
        case 429: return busy
        case 500...: return unreachable
        default: return String(localized: "没办成，稍后再试")
        }
    }

    /// Copy written for people, in the app's language: a Chinese line (e.g. 「删除失败」) or, when the app runs
    /// in English, a full English sentence; as opposed to a server body or a developer message ("not found").
    static func isHuman(_ text: String) -> Bool {
        let chinese = text.count <= 40 && AppLanguage.hasChinese(text)
        let english = !AppLanguage.isChinese && text.count <= 160 && AppLanguage.isEnglishSentence(text)
            && [".", "?"].contains(text.suffix(1))
        guard chinese || english else { return false }
        return !text.contains("<") && !text.contains("{") && !text.contains("http") && !text.contains("Error")
    }
}

#if DEBUG
/// QA switches, as launch arguments:
/// - `-naiwaSimulateOffline 1`: every request fails as if the phone had no network.
/// - `-naiwaSimulateStall 1`: the chat stream connects but 奶蛙 never answers (tests the turn cap).
/// - `-naiwaTurnTimeout <seconds>`: the cap on one chat turn (default 60).
enum NetSim {
    static var offline: Bool { UserDefaults.standard.bool(forKey: "naiwaSimulateOffline") }
    static var stall: Bool { UserDefaults.standard.bool(forKey: "naiwaSimulateStall") }
}
#endif

enum ChatStreamEvent {
    case userMessage(ChatMessage)
    case token(String)
    case tool(ToolEvent)
    /// Naiwa reacted to the user's message (may be the whole reply).
    case reaction(messageID: String, emoji: String)
    /// `nil` when Naiwa answered with only a reaction.
    case done(ChatMessage?)
    case error(String)
}

struct CloudAgentClient {
    var baseURL: String
    var sessionToken: String

    func makeRequest(path: String, method: String = "GET", body: Data? = nil, includeAuth: Bool = true) throws -> URLRequest {
        let trimmed = baseURL.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard let url = URL(string: "\(trimmed)\(path)") else {
            throw CloudClientError.invalidURL
        }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.timeoutInterval = 30
        // What the agent writes for the user by itself (labels, notices, errors) follows the app's language.
        request.setValue(Bundle.main.preferredLocalizations.first ?? "zh-Hans", forHTTPHeaderField: "X-Naiwa-Language")
        if includeAuth && !sessionToken.isEmpty {
            request.setValue("Bearer \(sessionToken)", forHTTPHeaderField: "Authorization")
        }
        if let body {
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        return request
    }

    /// Logs the body; returns only messages meant for people (sign-in errors, in the app's language), else "".
    private func extractServerError(_ data: Data, statusCode: Int, path: String?) -> String {
        let body = String(data: data.prefix(600), encoding: .utf8) ?? ""
        netLog.error("HTTP \(statusCode) \(path ?? "", privacy: .public): \(body, privacy: .public)")
        struct ErrorEnvelope: Decodable { let error: String }
        guard let decoded = try? JSONDecoder().decode(ErrorEnvelope.self, from: data) else { return "" }
        switch decoded.error {
        case "Incorrect email or password.": return String(localized: "邮箱或密码不对")
        case "An account with this email already exists.": return String(localized: "这个邮箱已经注册过了")
        case "Password must be at least 6 characters.": return String(localized: "密码至少要 6 位")
        case "Email and password are required.": return String(localized: "邮箱和密码都要填")
        // The host's own messages (pairing, missing settings) are written for people: show them.
        default: return FriendlyError.isHuman(decoded.error) ? decoded.error : ""
        }
    }

    /// A 401 from the worker's auth check (a JSON body), not from a proxy or captive portal in between.
    private static func isWorker401(_ http: HTTPURLResponse, _ data: Data) -> Bool {
        guard http.statusCode == 401 else { return false }
        return (try? JSONSerialization.jsonObject(with: data)) is [String: Any]
    }

    /// Debug-only failure injection (see `NetSim`).
    static func simulateFailureIfNeeded() async throws {
        #if DEBUG
        if NetSim.offline {
            try? await Task.sleep(for: .milliseconds(400))
            throw URLError(.notConnectedToInternet)
        }
        #endif
    }

    func send<T: Decodable>(_ request: URLRequest) async throws -> T {
        let data = try await sendForData(request)
        do {
            return try JSONDecoder().decode(T.self, from: data)
        } catch {
            netLog.error("decode \(String(describing: T.self), privacy: .public) failed: \(String(describing: error), privacy: .public)")
            throw CloudClientError.decodingError(error.localizedDescription)
        }
    }

    /// The checked response body, undecoded.
    private func sendForData(_ request: URLRequest) async throws -> Data {
        try await Self.simulateFailureIfNeeded()
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw CloudClientError.httpError(0, "")
        }
        let path = request.url?.path
        if Self.isWorker401(http, data) {
            throw CloudClientError.unauthorized(extractServerError(data, statusCode: 401, path: path))
        }
        guard (200...299).contains(http.statusCode) else {
            throw CloudClientError.httpError(http.statusCode, extractServerError(data, statusCode: http.statusCode, path: path))
        }
        return data
    }

    // Memory: run the overnight memory dream now
    func dreamNow() async throws -> DreamResult {
        var req = try makeRequest(path: "/api/memory/dream", method: "POST")
        req.timeoutInterval = 120
        return try await send(req)
    }

    // Voice: hold-to-talk clip (16 kHz mono wav) → text via Doubao Seed-ASR on the worker
    func transcribeVoice(wav: Data) async throws -> String {
        struct Body: Encodable { let audio: String; let format: String }
        struct Response: Decodable { let text: String }
        var req = try makeRequest(
            path: "/api/voice/transcribe",
            method: "POST",
            body: try JSONEncoder().encode(Body(audio: wav.base64EncodedString(), format: "wav"))
        )
        req.timeoutInterval = 12
        let res: Response = try await send(req)
        return res.text
    }

    // Auth
    func fetchAuthProviders() async throws -> AuthProviders {
        let req = try makeRequest(path: "/api/auth/providers", method: "GET", includeAuth: false)
        return try await send(req)
    }

    func register(email: String, password: String, displayName: String) async throws -> AuthResponse {
        struct Body: Encodable {
            let email: String
            let password: String
            let displayName: String
        }
        let body = try JSONEncoder().encode(Body(email: email, password: password, displayName: displayName))
        let req = try makeRequest(path: "/api/auth/register", method: "POST", body: body, includeAuth: false)
        return try await send(req)
    }

    func login(email: String, password: String) async throws -> AuthResponse {
        struct Body: Encodable {
            let email: String
            let password: String
        }
        let body = try JSONEncoder().encode(Body(email: email, password: password))
        let req = try makeRequest(path: "/api/auth/login", method: "POST", body: body, includeAuth: false)
        return try await send(req)
    }

    func loginWithApple(identityToken: String, fullName: String?, email: String?) async throws -> AuthResponse {
        struct Body: Encodable {
            let identityToken: String
            let fullName: String?
            let email: String?
        }
        let body = try JSONEncoder().encode(Body(identityToken: identityToken, fullName: fullName, email: email))
        let req = try makeRequest(path: "/api/auth/apple", method: "POST", body: body, includeAuth: false)
        return try await send(req)
    }

    // Push: the APNs token for this phone, so Naiwa's replies reach it when the app is closed
    func registerPushDevice(token: String, environment: String) async throws {
        struct Body: Encodable { let token: String; let environment: String }
        struct Ok: Decodable { let ok: Bool }
        let body = try JSONEncoder().encode(Body(token: token, environment: environment))
        let req = try makeRequest(path: "/api/push/devices", method: "POST", body: body)
        let _: Ok = try await send(req)
    }

    func unregisterPushDevice(token: String) async {
        guard let req = try? makeRequest(path: "/api/push/devices/\(token)", method: "DELETE") else { return }
        _ = try? await URLSession.shared.data(for: req)
    }

    func logout() async throws {
        let req = try makeRequest(path: "/api/auth/logout", method: "POST")
        _ = try? await URLSession.shared.data(for: req)
    }

    func fetchBootstrap() async throws -> BootstrapPayload {
        try await fetchBootstrapWithData().payload
    }

    /// Also returns the raw body, which the app keeps on disk to open instantly next launch.
    func fetchBootstrapWithData(timeout: TimeInterval = 20) async throws -> (payload: BootstrapPayload, data: Data) {
        var req = try makeRequest(path: "/api/bootstrap")
        req.timeoutInterval = max(3, timeout)
        let data = try await sendForData(req)
        do {
            return (try JSONDecoder().decode(BootstrapPayload.self, from: data), data)
        } catch {
            netLog.error("decode bootstrap failed: \(String(describing: error), privacy: .public)")
            throw CloudClientError.decodingError(error.localizedDescription)
        }
    }

    func createMemory(kind: MemoryKind, title: String, content: String, color: StickerColorToken, pinned: Bool) async throws -> MemoryCard {
        struct Body: Encodable {
            let kind: MemoryKind
            let title: String
            let content: String
            let color: StickerColorToken
            let pinned: Bool
        }
        let body = try JSONEncoder().encode(Body(kind: kind, title: title, content: content, color: color, pinned: pinned))
        let req = try makeRequest(path: "/api/memories", method: "POST", body: body)
        return try await send(req)
    }

    func updateMemory(id: String, kind: MemoryKind? = nil, title: String? = nil, content: String? = nil, pinned: Bool? = nil) async throws -> MemoryCard {
        struct Body: Encodable {
            let kind: MemoryKind?
            let title: String?
            let content: String?
            let pinned: Bool?
        }
        let body = try JSONEncoder().encode(Body(kind: kind, title: title, content: content, pinned: pinned))
        let req = try makeRequest(path: "/api/memories/\(id)", method: "PATCH", body: body)
        return try await send(req)
    }

    func deleteMemory(id: String) async throws {
        let req = try makeRequest(path: "/api/memories/\(id)", method: "DELETE")
        try await Self.simulateFailureIfNeeded()
        let (_, response) = try await URLSession.shared.data(for: req)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            throw CloudClientError.httpError(500, "Failed to delete memory")
        }
    }

    func createRoutine(name: String, prompt: String, intervalMinutes: Int, scheduleLabel: String, emoji: String, color: StickerColorToken) async throws -> Routine {
        struct Body: Encodable {
            let name: String
            let prompt: String
            let intervalMinutes: Int
            let scheduleLabel: String
            let emoji: String
            let color: StickerColorToken
        }
        let body = try JSONEncoder().encode(
            Body(name: name, prompt: prompt, intervalMinutes: intervalMinutes, scheduleLabel: scheduleLabel, emoji: emoji, color: color)
        )
        let req = try makeRequest(path: "/api/routines", method: "POST", body: body)
        return try await send(req)
    }

    func toggleRoutine(id: String, enabled: Bool) async throws -> Routine {
        struct Body: Encodable { let enabled: Bool }
        let body = try JSONEncoder().encode(Body(enabled: enabled))
        let req = try makeRequest(path: "/api/routines/\(id)", method: "PATCH", body: body)
        return try await send(req)
    }

    func deleteRoutine(id: String) async throws {
        let req = try makeRequest(path: "/api/routines/\(id)", method: "DELETE")
        try await Self.simulateFailureIfNeeded()
        let (_, response) = try await URLSession.shared.data(for: req)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            throw CloudClientError.httpError(500, "Failed to delete routine")
        }
    }

    func runRoutineNow(id: String) async throws -> RoutineRun {
        let req = try makeRequest(path: "/api/routines/\(id)/run", method: "POST")
        return try await send(req)
    }

    // MARK: Background tasks

    func fetchTasks() async throws -> [AgentTask] {
        struct Envelope: Decodable { let tasks: [AgentTask] }
        let res: Envelope = try await send(try makeRequest(path: "/api/tasks"))
        return res.tasks
    }

    func fetchTask(id: String) async throws -> TaskDetailPayload {
        try await send(try makeRequest(path: "/api/tasks/\(id)"))
    }

    func messageTask(id: String, text: String) async throws -> TaskStep {
        struct Envelope: Decodable { let step: TaskStep }
        let body = try JSONSerialization.data(withJSONObject: ["message": text])
        let res: Envelope = try await send(try makeRequest(path: "/api/tasks/\(id)/message", method: "POST", body: body))
        return res.step
    }

    func cancelTask(id: String) async throws -> AgentTask {
        struct Envelope: Decodable { let task: AgentTask }
        let res: Envelope = try await send(try makeRequest(path: "/api/tasks/\(id)/cancel", method: "POST", body: Data("{}".utf8)))
        return res.task
    }

    /// WebSocket request for live events (task progress, messages from background tasks).
    func eventsRequest() throws -> URLRequest {
        var request = try makeRequest(path: "/api/events")
        guard let url = request.url, var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            throw CloudClientError.invalidURL
        }
        parts.scheme = parts.scheme == "http" ? "ws" : "wss"
        request.url = parts.url
        return request
    }

    func clearChatHistory() async throws {
        let req = try makeRequest(path: "/api/chat/history", method: "DELETE")
        try await Self.simulateFailureIfNeeded()
        let (_, response) = try await URLSession.shared.data(for: req)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            throw CloudClientError.httpError(500, "Failed to clear chat")
        }
    }

    func updateSettings(
        provider: LLMProvider,
        baseUrl: String,
        model: String,
        apiKey: String?,
        personaName: String,
        timezone: String
    ) async throws -> PublicAgentSettings {
        struct Body: Encodable {
            let provider: LLMProvider
            let baseUrl: String
            let model: String
            let apiKey: String?
            let personaName: String
            let timezone: String
        }
        let body = try JSONEncoder().encode(
            Body(provider: provider, baseUrl: baseUrl, model: model, apiKey: apiKey, personaName: personaName, timezone: timezone)
        )
        let req = try makeRequest(path: "/api/settings", method: "PUT", body: body)
        return try await send(req)
    }

    /// 自带模型: what the model form would make, before saving. `apiKey` nil = the saved key.
    struct BrainDraft: Encodable {
        let provider: LLMProvider
        let baseUrl: String
        let model: String
        let apiKey: String?
    }

    struct BrainTestResult: Decodable {
        let ok: Bool
        let toolsOk: Bool?
        let latencyMs: Int?
        let error: String?
    }

    func testBrain(_ draft: BrainDraft) async throws -> BrainTestResult {
        var req = try makeRequest(path: "/api/settings/test", method: "POST", body: try JSONEncoder().encode(draft))
        req.timeoutInterval = 40
        return try await send(req)
    }

    func listModels(_ draft: BrainDraft) async throws -> (models: [String], error: String?) {
        struct Response: Decodable { let models: [String]; let error: String? }
        let req = try makeRequest(path: "/api/settings/models", method: "POST", body: try JSONEncoder().encode(draft))
        let res: Response = try await send(req)
        return (res.models, res.error)
    }

    func updateTimezone(_ timezone: String) async throws -> PublicAgentSettings {
        let body = try JSONEncoder().encode(["timezone": timezone])
        let req = try makeRequest(path: "/api/settings", method: "PUT", body: body)
        return try await send(req)
    }

    private static let streamSession: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 120
        config.timeoutIntervalForResource = 180
        // Fail fast when offline: the chat shows 没发出去 + 重试 instead of typing dots for minutes.
        config.waitsForConnectivity = false
        config.allowsCellularAccess = true
        config.allowsExpensiveNetworkAccess = true
        return URLSession(configuration: config)
    }()

    /// `clientMessageID` is the same for every attempt at one message, so the worker can drop repeats.
    func sendChatOnce(message: String, images: [Data] = [], files: [PendingChatFile] = [], clientMessageID: String, timeout: TimeInterval) async throws -> (userMessage: ChatMessage, message: ChatMessage?) {
        struct Body: Encodable { let message: String; let clientMessageId: String; let images: [String]?; let files: [ChatFilePayload]? }
        struct Response: Decodable {
            let userMessage: ChatMessage
            let message: ChatMessage?
        }
        let body = try JSONEncoder().encode(Body(message: message, clientMessageId: clientMessageID,
                                                 images: Self.imagePayload(images), files: Self.filePayload(files)))
        var req = try makeRequest(path: "/api/chat", method: "POST", body: body)
        req.timeoutInterval = max(3, timeout)
        req.assumesHTTP3Capable = false
        let res: Response = try await send(req)
        return (res.userMessage, res.message)
    }

    /// The user's emoji on one of Naiwa's replies (the full list; empty clears them).
    func setReactions(messageID: String, reactions: [String]) async throws {
        struct Body: Encodable { let reactions: [String] }
        struct Response: Decodable { let ok: Bool }
        let path = "/api/chat/messages/\(messageID.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? messageID)/reactions"
        let req = try makeRequest(path: path, method: "PUT", body: try JSONEncoder().encode(Body(reactions: reactions)))
        let _: Response = try await send(req)
    }

    /// Ends with `URLError(.timedOut)` after `timeout` seconds, however alive the connection looks.
    /// `images`: JPEGs sent as `data:image/jpeg;base64,...` (at most `ChatPhotoKit.limit`); the key is left
    /// out when there are none. `files`: documents as `{ name, mime, text }` (at most `ChatFileKit.limit`),
    /// left out when there are none. With photos or files, `message` may be empty.
    func streamChat(message: String, images: [Data] = [], files: [PendingChatFile] = [], clientMessageID: String, timeout: TimeInterval) -> AsyncThrowingStream<ChatStreamEvent, Error> {
        struct Body: Encodable { let message: String; let clientMessageId: String; let images: [String]?; let files: [ChatFilePayload]? }
        return stream(timeout: timeout, body: {
            try JSONEncoder().encode(Body(message: message, clientMessageId: clientMessageID,
                                          images: Self.imagePayload(images), files: Self.filePayload(files)))
        })
    }

    /// One document in a chat request: `{ "name": "...", "mime": "application/pdf", "text": "..." }`.
    struct ChatFilePayload: Encodable {
        let name: String
        let mime: String
        let text: String
    }

    private static func imagePayload(_ images: [Data]) -> [String]? {
        images.isEmpty ? nil : images.prefix(ChatPhotoKit.limit).map(ChatPhotoKit.dataURL)
    }

    private static func filePayload(_ files: [PendingChatFile]) -> [ChatFilePayload]? {
        files.isEmpty ? nil : files.prefix(ChatFileKit.limit).map { ChatFilePayload(name: $0.name, mime: $0.mime, text: $0.text) }
    }

    /// Saves the user's reactions on one of Naiwa's replies and lets Naiwa respond to the `added` ones.
    /// No `user_message` event; `done` carries `nil` when Naiwa chose to stay silent.
    /// `part` / `partText`: the bubble of a split reply the emoji went on, so Naiwa answers about that line.
    func streamReactionTurn(messageID: String, reactions: [String], added: [String],
                            part: Int? = nil, partText: String? = nil) -> AsyncThrowingStream<ChatStreamEvent, Error> {
        struct Reaction: Encodable {
            let messageId: String; let reactions: [String]; let added: [String]
            let part: Int?; let partText: String?
        }
        struct Body: Encodable { let reaction: Reaction }
        return stream(timeout: 60, body: {
            try JSONEncoder().encode(Body(reaction: Reaction(messageId: messageID, reactions: reactions, added: added,
                                                             part: part, partText: partText)))
        })
    }

    private func stream(timeout: TimeInterval = 120, body makeBody: @escaping () throws -> Data) -> AsyncThrowingStream<ChatStreamEvent, Error> {
        AsyncThrowingStream { continuation in
            let reader = Task {
                do {
                    try await Self.simulateFailureIfNeeded()
                    let body = try makeBody()
                    var req = try makeRequest(path: "/api/chat/stream", method: "POST", body: body)
                    req.setValue("text/event-stream", forHTTPHeaderField: "Accept")
                    req.setValue("no-cache", forHTTPHeaderField: "Cache-Control")
                    req.timeoutInterval = min(120, max(5, timeout))
                    req.assumesHTTP3Capable = false
                    #if DEBUG
                    if NetSim.stall {
                        try await Task.sleep(for: .seconds(3600))
                    }
                    #endif

                    let (bytes, response) = try await Self.streamSession.bytes(for: req)
                    guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
                        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
                        var head = Data()
                        for try await byte in bytes { head.append(byte); if head.count >= 600 { break } }
                        netLog.error("stream HTTP \(code): \(String(data: head, encoding: .utf8) ?? "", privacy: .public)")
                        if let http = response as? HTTPURLResponse, Self.isWorker401(http, head) {
                            throw CloudClientError.unauthorized("")
                        }
                        throw CloudClientError.httpError(code, "")
                    }

                    var currentEvent = ""
                    var currentData = ""
                    let decoder = JSONDecoder()

                    func flush() {
                        guard !currentEvent.isEmpty, !currentData.isEmpty else {
                            currentEvent = ""
                            currentData = ""
                            return
                        }
                        if let data = currentData.data(using: .utf8) {
                            switch currentEvent {
                            case "user_message":
                                if let msg = try? decoder.decode(ChatMessage.self, from: data) {
                                    continuation.yield(.userMessage(msg))
                                }
                            case "token":
                                struct TokenPayload: Decodable { let chunk: String }
                                if let payload = try? decoder.decode(TokenPayload.self, from: data) {
                                    continuation.yield(.token(payload.chunk))
                                }
                            case "tool":
                                if let ev = try? decoder.decode(ToolEvent.self, from: data) {
                                    continuation.yield(.tool(ev))
                                }
                            case "reaction":
                                struct ReactionPayload: Decodable { let messageId: String; let emoji: String }
                                if let payload = try? decoder.decode(ReactionPayload.self, from: data) {
                                    continuation.yield(.reaction(messageID: payload.messageId, emoji: payload.emoji))
                                }
                            case "done":
                                struct DonePayload: Decodable { let message: ChatMessage? }
                                if let payload = try? decoder.decode(DonePayload.self, from: data) {
                                    continuation.yield(.done(payload.message))
                                }
                            case "error":
                                struct ErrPayload: Decodable { let error: String }
                                if let payload = try? decoder.decode(ErrPayload.self, from: data) {
                                    continuation.yield(.error(payload.error))
                                }
                            default:
                                break
                            }
                        }
                        currentEvent = ""
                        currentData = ""
                    }

                    // Parse raw UTF-8 bytes explicitly so blank lines (\n\n) always flush SSE events
                    // (Swift's AsyncBytes.lines omits empty lines on some iOS builds).
                    var lineBuffer = Data()
                    for try await byte in bytes {
                        if byte == 0x0A { // '\n'
                            if lineBuffer.last == 0x0D { // strip '\r'
                                lineBuffer.removeLast()
                            }
                            let line = String(data: lineBuffer, encoding: .utf8) ?? ""
                            lineBuffer.removeAll(keepingCapacity: true)

                            if line.isEmpty {
                                flush()
                            } else if line.hasPrefix(":") {
                                // SSE keepalive comment (: ping)
                                continue
                            } else if line.hasPrefix("event:") {
                                currentEvent = line.dropFirst(6).trimmingCharacters(in: .whitespaces)
                            } else if line.hasPrefix("data:") {
                                let piece = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
                                currentData = currentData.isEmpty ? piece : "\(currentData)\n\(piece)"
                            }
                        } else {
                            lineBuffer.append(byte)
                        }
                    }
                    if !lineBuffer.isEmpty, let line = String(data: lineBuffer, encoding: .utf8) {
                        if line.hasPrefix("event:") {
                            currentEvent = line.dropFirst(6).trimmingCharacters(in: .whitespaces)
                        } else if line.hasPrefix("data:") {
                            let piece = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
                            currentData = currentData.isEmpty ? piece : "\(currentData)\n\(piece)"
                        }
                    }
                    flush()
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            // The worker's heartbeat keeps a stalled turn's connection alive: cap the whole stream.
            let watchdog = Task {
                try? await Task.sleep(for: .seconds(timeout))
                guard !Task.isCancelled else { return }
                netLog.error("chat stream hit its \(Int(timeout)) s cap")
                continuation.finish(throwing: URLError(.timedOut))
                reader.cancel()
            }
            continuation.onTermination = { _ in
                reader.cancel()
                watchdog.cancel()
            }
        }
    }
}
