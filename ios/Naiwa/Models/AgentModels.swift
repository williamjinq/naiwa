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
        case .preference: return "偏好"
        case .fact: return "事实"
        case .person: return "人物"
        case .place: return "地点"
        case .habit: return "习惯"
        case .note: return "笔记"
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
        let diff = Int(date.timeIntervalSinceNow / 60)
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

    var isUser: Bool { role == "user" }
}

extension ChatMessage {
    private enum CodingKeys: String, CodingKey { case id, role, content, toolEvents, createdAt, reactions }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        role = try c.decode(String.self, forKey: .role)
        content = try c.decode(String.self, forKey: .content)
        toolEvents = try c.decode([ToolEvent].self, forKey: .toolEvents)
        createdAt = try c.decode(String.self, forKey: .createdAt)
        reactions = try c.decodeIfPresent([String].self, forKey: .reactions) ?? []
    }
}

enum LLMProvider: String, Codable, CaseIterable, Identifiable {
    case cloud, gemini, openai, anthropic, demo
    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .cloud: return "Cloud Default (Gemini 4 Neon)"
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
        case "queued": return "排队中"
        case "running": return "进行中"
        case "waiting_approval": return "等你确认"
        case "waiting_input": return computer?.needsYou == true ? "等你接手" : "等你回复"
        case "done": return "已完成"
        case "failed": return "没做成"
        case "cancelled": return "已取消"
        default: return status
        }
    }

    /// One line for a card: what it's doing now, or how it ended.
    var oneLiner: String {
        switch status {
        case "waiting_input":
            if computer?.needsYou == true, let reason = computer?.takeoverReason { return "需要你接手电脑：\(reason)" }
            return question ?? "等你回复"
        case "waiting_approval": return progressNote ?? "有一步等你确认"
        case "done": return resultSummary ?? "做完了"
        case "failed": return error ?? "这次没做成"
        case "cancelled": return "已经停下了"
        default: return progressNote ?? "准备开始"
        }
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
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm"
        return formatter.string(from: date)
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
