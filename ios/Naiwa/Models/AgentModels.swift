import Foundation

enum StickerColorToken: String, Codable, CaseIterable, Identifiable {
    case butter, blush, mint, sky, lilac, peach
    var id: String { rawValue }
}

enum MemoryKind: String, Codable, CaseIterable, Identifiable {
    case preference, fact, person, place, habit, note
    var id: String { rawValue }

    var badgeLabel: String {
        switch self {
        case .preference: return String(localized: "偏好")
        case .fact: return String(localized: "事实")
        case .person: return String(localized: "人物")
        case .place: return String(localized: "地点")
        case .habit: return String(localized: "习惯")
        case .note: return String(localized: "笔记")
        }
    }
}

struct UserProfile: Identifiable, Codable, Hashable {
    let id: String
    let email: String
    let displayName: String
    let createdAt: String
}

struct AuthResponse: Codable {
    let token: String
    let user: UserProfile
}

struct AuthProviders: Codable, Equatable {
    let apple: Bool
    let google: Bool
    let email: Bool
}

struct MemoryCard: Identifiable, Codable, Hashable {
    let id: String
    let kind: MemoryKind
    let title: String
    let content: String
    let color: StickerColorToken
    let pinned: Bool
    let createdAt: String
    let updatedAt: String
}

struct Routine: Identifiable, Codable, Hashable {
    let id: String
    let name: String
    let prompt: String
    let intervalMinutes: Int
    /// One-time task: runs once at nextRunAt, then disables itself. Optional for older servers.
    let runOnce: Bool?
    let scheduleLabel: String
    let nextRunAt: String
    let lastRunAt: String?
    let lastOutput: String?
    var enabled: Bool
    let emoji: String
    let color: StickerColorToken
    let createdAt: String

    var isOneTime: Bool { runOnce ?? false }
    /// A one-time task that already ran.
    var isFinished: Bool { isOneTime && !enabled && lastRunAt != nil }

    var minutesUntilNextRun: Int {
        guard let date = ISO8601Parser.parse(nextRunAt) else { return intervalMinutes }
        // Rounded up: a task set for 3 hours from now reads 3 小时后, not 2 after the first second ticks by.
        let diff = Int((date.timeIntervalSinceNow / 60).rounded(.up))
        return max(0, diff)
    }
}

struct RoutineRun: Identifiable, Codable, Hashable {
    let id: String
    let routineId: String
    let routineName: String
    let emoji: String
    let status: String
    let summary: String
    let output: String
    let startedAt: String
    let finishedAt: String?
    /// What it found, for a routine that waits for something. Missing on older servers.
    var check: Notice.Check?
}

struct ToolEvent: Identifiable, Codable, Hashable {
    let id: String
    let name: String
    let label: String
    let status: String
    let detail: String
    let color: StickerColorToken
    /// status "awaiting": the pending action the user approves or denies.
    var actionId: String? = nil
    /// The background task this event started or reports on; shown as a task card.
    var taskId: String? = nil
    /// A workspace file this event made or delivers; shown as an attachment.
    var file: FileRef? = nil
    /// suggest_connector: the app kind to offer; shown as a connect card.
    var connector: String? = nil
    /// A space this event made or changed; shown as a card that opens it.
    var space: SpaceRef? = nil
    /// recommend: what to do and why; shown as a card that opens up.
    var suggestion: Suggestion? = nil
}

/// A suggestion card: the main pick first, then up to two others.
struct Suggestion: Codable, Hashable {
    let picks: [Option]

    struct Option: Codable, Hashable {
        let title: String
        let when: String
        let line: String
        let why: String
        /// The less obvious one.
        var offbeat: Bool? = nil
        /// The saved items it comes from.
        let saved: [Source]
        /// A web page found for it.
        var source: Source? = nil
    }

    struct Source: Codable, Hashable {
        let title: String
        var url: String? = nil
        var link: URL? { URL(web: url) }
    }
}

/// A space, as attached to a message.
struct SpaceRef: Codable, Hashable {
    let id: String
    let title: String
    let symbol: String
    let color: StickerColorToken
}

/// A workspace file attached to a message.
struct FileRef: Codable, Hashable {
    let path: String
    let size: Int
    let mime: String?
}

struct ChatMessage: Identifiable, Codable, Hashable {
    let id: String
    let role: String
    var content: String
    var toolEvents: [ToolEvent]
    let createdAt: String
    /// Emoji reactions in the order added. On an assistant message they're the user's; on a user message, Naiwa's.
    var reactions: [String] = []
    /// Photos sent with the message: server paths like `/api/chat/images/<messageId>-<n>.jpg`, loaded with
    /// the session token (see `ChatImageLoader`). nil when it has none.
    var images: [String]? = nil
    /// Documents sent with the message (metadata only; their text went to the model). nil when it has none.
    var files: [ChatFileMeta]? = nil

    var isUser: Bool { role == "user" }
}

/// A document attached to a message: its name, type and how many characters of text it carried.
struct ChatFileMeta: Codable, Hashable {
    let name: String
    let mime: String
    let chars: Int

    init(name: String, mime: String, chars: Int) {
        self.name = name
        self.mime = mime
        self.chars = chars
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = (try? c.decode(String.self, forKey: .name)) ?? (AppLanguage.isChinese ? "文件" : "File")
        mime = (try? c.decode(String.self, forKey: .mime)) ?? "text/plain"
        chars = (try? c.decode(Int.self, forKey: .chars)) ?? 0
    }

    private enum CodingKeys: String, CodingKey { case name, mime, chars }
}

extension ChatMessage {
    private enum CodingKeys: String, CodingKey { case id, role, content, toolEvents, createdAt, reactions, images, files }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        role = try c.decode(String.self, forKey: .role)
        content = try c.decode(String.self, forKey: .content)
        toolEvents = try c.decode([ToolEvent].self, forKey: .toolEvents)
        createdAt = try c.decode(String.self, forKey: .createdAt)
        reactions = try c.decodeIfPresent([String].self, forKey: .reactions) ?? []
        // Lenient: a missing, null or malformed list is just no photos.
        let images = (try? c.decodeIfPresent([String].self, forKey: .images)) ?? nil
        self.images = images?.isEmpty == false ? images : nil
        let files = (try? c.decodeIfPresent([ChatFileMeta].self, forKey: .files)) ?? nil
        self.files = files?.isEmpty == false ? files : nil
    }
}

enum LLMProvider: String, Codable, CaseIterable, Identifiable {
    case cloud, gemini, openai, anthropic, demo
    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .cloud: return String(localized: "Mac 上的默认模型")
        case .gemini: return "Personal Google / Vertex Gemini"
        case .openai: return "Personal OpenAI / Compatible"
        case .anthropic: return "Personal Anthropic Claude"
        case .demo: return "Demo Frog (No Key)"
        }
    }
}

struct PublicAgentSettings: Codable, Hashable {
    var provider: LLMProvider
    var baseUrl: String
    var model: String
    var personaName: String
    var timezone: String
    var hasApiKey: Bool
    var apiKeyHint: String
    var cloudBrainReady: Bool
    /// "provider|host" the saved key was entered for; the worker never sends it anywhere else.
    var apiKeyFor: String?
}

struct AgentStatusInfo: Codable, Hashable {
    let name: String
    let status: String
    let mode: LLMProvider
    let effectiveProvider: String
    let serverTime: String
    let uptimeSeconds: Int
}

struct BootstrapPayload: Codable {
    let user: UserProfile
    let agent: AgentStatusInfo
    let settings: PublicAgentSettings
    let memories: [MemoryCard]
    /// Short profile rewritten by the nightly memory dream; nil until the first dream.
    let memoryProfile: String?
    let lastDreamAt: String?
    let routines: [Routine]
    let runs: [RoutineRun]
    let messages: [ChatMessage]
    /// Recent background tasks (older servers don't send it).
    let tasks: [AgentTask]?
}

/// A background task: the chat agent hands work to a worker that runs in its own session.
struct AgentTask: Identifiable, Codable, Hashable {
    let id: String
    let title: String
    let brief: String
    var status: String
    var progressNote: String?
    /// status waiting_input: what the worker asked the user.
    let question: String?
    let resultSummary: String?
    let result: String?
    let error: String?
    let createdAt: String
    let startedAt: String?
    let finishedAt: String?
    /// Set on a sub-task: the task whose worker split it off.
    var parentId: String? = nil
    /// "chat" or "routine".
    var origin: String? = nil
    /// The task's cloud computer, if it started one.
    var computer: TaskComputer? = nil

    var isActive: Bool { ["queued", "running", "waiting_approval", "waiting_input"].contains(status) }

    var statusText: String {
        switch status {
        case "queued": return String(localized: "排队中")
        case "running": return String(localized: "在做")
        case "waiting_approval": return String(localized: "等你确认")
        case "waiting_input": return computer?.needsYou == true ? String(localized: "等你接手") : String(localized: "等你回复")
        case "done": return String(localized: "已完成")
        case "failed": return String(localized: "没做成")
        case "cancelled": return String(localized: "已取消")
        default: return status
        }
    }

    /// One line for a card: what it's doing now, or how it ended.
    var oneLiner: String {
        switch status {
        case "waiting_input":
            if computer?.needsYou == true, let reason = computer?.takeoverReason { return String(localized: "需要你接手电脑：\(reason)") }
            return question ?? String(localized: "等你回复")
        case "waiting_approval": return progressNote ?? String(localized: "有一步等你确认")
        case "done": return resultSummary ?? String(localized: "做完了")
        case "failed": return shownError ?? String(localized: "这次没做成")
        case "cancelled": return String(localized: "已经停下了")
        default: return progressNote ?? String(localized: "准备开始")
        }
    }

    /// The failure as the user should read it: the agent's own sentence, never a raw
    /// server/database error (e.g. "D1_ERROR: Your account has exceeded…").
    var shownError: String? {
        guard let error, !error.isEmpty else { return nil }
        let written = AppLanguage.hasChinese(error) || (!AppLanguage.isChinese && AppLanguage.isEnglishSentence(error))
        let technical = ["Error", "ERROR", "error:", "exceeded", "{", "http", "Exception", "timeout", "SQL"].contains { error.contains($0) }
        return written && !technical ? error : String(localized: "这次没做成，稍后再试一次")
    }
}

struct TaskStep: Identifiable, Codable, Hashable {
    let id: String
    let taskId: String
    /// tool | note | steer | approval
    let kind: String
    let name: String?
    let label: String
    let status: String
    let detail: String
    let color: StickerColorToken?
    let actionId: String?
    let createdAt: String
}

struct TaskDetailPayload: Decodable {
    let task: AgentTask
    let steps: [TaskStep]
    /// Sub-tasks the worker split off (older servers don't send it).
    let children: [AgentTask]?
}

/// Live events from the chat router's WebSocket.
struct RouterEventEnvelope: Decodable {
    let type: String
    let task: AgentTask?
    let taskId: String?
    let step: TaskStep?
    let message: ChatMessage?
}

enum ISO8601Parser {
    private static let withFractional: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    private static let standard: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()

    static func parse(_ raw: String) -> Date? {
        withFractional.date(from: raw) ?? standard.date(from: raw)
    }

    static func shortTime(_ raw: String) -> String {
        guard let date = parse(raw) else { return "" }
        return hourMinute.string(from: date)
    }

    /// "14:20" today, "昨天 14:20", else "12月15日 14:20": a bare time on an old row reads as today.
    static func dayTime(_ raw: String) -> String {
        guard let date = parse(raw) else { return "" }
        return Calendar.current.isDateInToday(date) ? hourMinute.string(from: date) : dayAndTime(date)
    }

    /// "今天 14:20", "昨天 14:20", else "12月15日 14:20".
    static func dayAndTime(_ date: Date) -> String {
        let time = hourMinute.string(from: date)
        if Calendar.current.isDateInToday(date) { return String(localized: "今天 \(time)") }
        if Calendar.current.isDateInYesterday(date) { return String(localized: "昨天 \(time)") }
        return monthDayTime.string(from: date)
    }

    // Built once: every task, routine and approval row formats a date on each body pass.
    private static let hourMinute = AppLanguage.dateFormatter("jmm")
    private static let monthDayTime = AppLanguage.dateFormatter("MMMdjmm")
    static let monthDay = AppLanguage.dateFormatter("MMMd")
}

/// The language the app is running in: Chinese, or English for every other phone.
enum AppLanguage {
    static let isChinese = Bundle.main.preferredLocalizations.first?.hasPrefix("zh") ?? false

    static func hasChinese(_ text: String) -> Bool {
        text.unicodeScalars.contains { (0x4E00...0x9FFF).contains($0.value) }
    }

    /// Starts like a sentence and has more than one word, unlike "not_found" or "path is required".
    static func isEnglishSentence(_ text: String) -> Bool {
        text.first?.isUppercase == true && text.contains(" ")
    }

    /// Chinese keeps its 24-hour "12月15日 14:20"; elsewhere the phone's own style ("Dec 15 at 2:20 PM").
    static func dateFormatter(_ template: String) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = isChinese ? Locale(identifier: "zh_CN") : .current
        formatter.setLocalizedDateFormatFromTemplate(template)
        return formatter
    }
}

struct DreamResult: Decodable {
    let ran: Bool
    let reason: String?
    let summary: String?
    let updated: Int
    let deleted: Int
    let created: Int
}
