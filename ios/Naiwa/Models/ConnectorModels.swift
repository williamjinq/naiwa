import Foundation

/// A connected third-party app (Google Calendar, Gmail, Outlook, remote MCP server) as the worker reports it.
struct ConnectorInfo: Identifiable, Codable, Hashable {
    let id: String
    let kind: String
    let status: String
    let label: String
    let url: String?
    let tools: [String]
    let error: String?
    let createdAt: String

    var isActive: Bool { status == "active" }
}

struct ConnectorAvailability: Codable, Hashable {
    var googleCalendar: Bool
    var gmail: Bool
    var outlook: Bool
    var notion: Bool
    var mcp: Bool

    enum CodingKeys: String, CodingKey {
        case googleCalendar = "google_calendar"
        case gmail, outlook, notion, mcp
    }

    init(googleCalendar: Bool, gmail: Bool, outlook: Bool, notion: Bool, mcp: Bool) {
        self.googleCalendar = googleCalendar
        self.gmail = gmail
        self.outlook = outlook
        self.notion = notion
        self.mcp = mcp
    }

    /// Tolerates older workers that don't report every kind yet.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        googleCalendar = try c.decodeIfPresent(Bool.self, forKey: .googleCalendar) ?? false
        gmail = try c.decodeIfPresent(Bool.self, forKey: .gmail) ?? false
        outlook = try c.decodeIfPresent(Bool.self, forKey: .outlook) ?? false
        notion = try c.decodeIfPresent(Bool.self, forKey: .notion) ?? false
        mcp = try c.decodeIfPresent(Bool.self, forKey: .mcp) ?? true
    }

    static let none = ConnectorAvailability(googleCalendar: false, gmail: false, outlook: false, notion: false, mcp: true)
}

struct DeviceSyncInfo: Codable, Hashable {
    let capturedAt: String
    let calendar: Bool
    let reminders: Bool
    let health: Bool
}

struct ConnectorsPayload: Codable {
    let connectors: [ConnectorInfo]
    let available: ConnectorAvailability
    let secretsReady: Bool
    let device: DeviceSyncInfo?
}

struct ConnectResponse: Codable {
    let connector: ConnectorInfo
    let authUrl: String?
}

/// A write action (send email, create event, MCP write) waiting for the user's OK.
struct PendingAction: Identifiable, Codable, Hashable {
    let id: String
    let toolKey: String
    let label: String
    let summary: String
    let allowAlways: Bool
    let status: String
    let result: String?
    let createdAt: String
    let decidedAt: String?
    /// The background task that proposed it (nil: the chat agent), the top-level task it belongs to
    /// (the parent, for a sub-task), and their titles.
    var taskId: String? = nil
    var rootTaskId: String? = nil
    var taskTitle: String? = nil
    var rootTaskTitle: String? = nil

    var isPending: Bool { status == "pending" }
    /// A sub-task's action: it belongs to a different top-level task than the one that proposed it.
    var isFromSubtask: Bool { taskId != nil && rootTaskId != nil && taskId != rootTaskId }
}

struct ActionsPayload: Codable {
    let actions: [PendingAction]
    let alwaysAllowed: [String]
}

struct ActionDecisionResponse: Codable {
    let action: PendingAction
    let message: ChatMessage?
}

enum ActionDecision: String {
    case approve, always, deny
}
