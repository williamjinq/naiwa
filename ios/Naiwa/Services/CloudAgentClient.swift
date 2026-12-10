import Foundation

enum CloudClientError: LocalizedError {
    case invalidURL
    case unauthorized(String)
    case httpError(Int, String)
    case decodingError(String)

    var errorDescription: String? {
        switch self {
        case .invalidURL: return "Invalid Cloud Agent URL"
        case .unauthorized(let msg): return msg
        case .httpError(_, let msg): return msg
        case .decodingError(let msg): return "Decode error: \(msg)"
        }
    }
}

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
        if includeAuth && !sessionToken.isEmpty {
            request.setValue("Bearer \(sessionToken)", forHTTPHeaderField: "Authorization")
        }
        if let body {
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        return request
    }

    private func extractServerError(_ data: Data, statusCode: Int) -> String {
        struct ErrorEnvelope: Decodable { let error: String }
        if let decoded = try? JSONDecoder().decode(ErrorEnvelope.self, from: data), !decoded.error.isEmpty {
            return decoded.error
        }
        if let text = String(data: data, encoding: .utf8), !text.isEmpty {
            return text
        }
        return HTTPURLResponse.localizedString(forStatusCode: statusCode)
    }

    func send<T: Decodable>(_ request: URLRequest) async throws -> T {
        let data = try await sendForData(request)
        do {
            return try JSONDecoder().decode(T.self, from: data)
        } catch {
            throw CloudClientError.decodingError(error.localizedDescription)
        }
    }

    /// The checked response body, undecoded.
    private func sendForData(_ request: URLRequest) async throws -> Data {
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw CloudClientError.httpError(0, "No HTTP response")
        }
        if http.statusCode == 401 {
            throw CloudClientError.unauthorized(extractServerError(data, statusCode: 401))
        }
        guard (200...299).contains(http.statusCode) else {
            throw CloudClientError.httpError(http.statusCode, extractServerError(data, statusCode: http.statusCode))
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
    func fetchBootstrapWithData() async throws -> (payload: BootstrapPayload, data: Data) {
        let data = try await sendForData(try makeRequest(path: "/api/bootstrap"))
        do {
            return (try JSONDecoder().decode(BootstrapPayload.self, from: data), data)
        } catch {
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
        config.waitsForConnectivity = true
        config.allowsCellularAccess = true
        config.allowsExpensiveNetworkAccess = true
        return URLSession(configuration: config)
    }()

    func sendChatOnce(message: String) async throws -> (userMessage: ChatMessage, message: ChatMessage?) {
        struct Body: Encodable { let message: String }
        struct Response: Decodable {
            let userMessage: ChatMessage
            let message: ChatMessage?
        }
        let body = try JSONEncoder().encode(Body(message: message))
        var req = try makeRequest(path: "/api/chat", method: "POST", body: body)
        req.timeoutInterval = 120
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

    func streamChat(message: String) -> AsyncThrowingStream<ChatStreamEvent, Error> {
        struct Body: Encodable { let message: String }
        return stream(body: { try JSONEncoder().encode(Body(message: message)) })
    }

    /// Saves the user's reactions on one of Naiwa's replies and lets Naiwa respond to the `added` ones.
    /// No `user_message` event; `done` carries `nil` when Naiwa chose to stay silent.
    func streamReactionTurn(messageID: String, reactions: [String], added: [String]) -> AsyncThrowingStream<ChatStreamEvent, Error> {
        struct Reaction: Encodable { let messageId: String; let reactions: [String]; let added: [String] }
        struct Body: Encodable { let reaction: Reaction }
        return stream(body: {
            try JSONEncoder().encode(Body(reaction: Reaction(messageId: messageID, reactions: reactions, added: added)))
        })
    }

    private func stream(body makeBody: @escaping () throws -> Data) -> AsyncThrowingStream<ChatStreamEvent, Error> {
        AsyncThrowingStream { continuation in
            Task {
                do {
                    let body = try makeBody()
                    var req = try makeRequest(path: "/api/chat/stream", method: "POST", body: body)
                    req.setValue("text/event-stream", forHTTPHeaderField: "Accept")
                    req.setValue("no-cache", forHTTPHeaderField: "Cache-Control")
                    req.timeoutInterval = 120
                    req.assumesHTTP3Capable = false

                    let (bytes, response) = try await Self.streamSession.bytes(for: req)
                    guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
                        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
                        if code == 401 {
                            throw CloudClientError.unauthorized("Session expired. Please sign in again.")
                        }
                        throw CloudClientError.httpError(code, "Stream failed (\(code))")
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
        }
    }
}
