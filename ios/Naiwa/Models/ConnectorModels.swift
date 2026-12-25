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
    /// Every kind the server reported, including apps added after this build (todoist, slack, …).
    var all: [String: Bool] = [:]

    func isAvailable(_ kind: String) -> Bool { all[kind] ?? false }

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
        all = (try? decoder.singleValueContainer().decode([String: Bool].self)) ?? [:]
    }

    /// The same flat shape the worker sends, so `all` survives the local cache round trip.
    func encode(to encoder: Encoder) throws {
        var flat = all
        flat["google_calendar"] = googleCalendar
        flat["gmail"] = gmail
        flat["outlook"] = outlook
        flat["notion"] = notion
        flat["mcp"] = mcp
        var c = encoder.singleValueContainer()
        try c.encode(flat)
    }

    static let none = ConnectorAvailability(googleCalendar: false, gmail: false, outlook: false, notion: false, mcp: true)
}

/// An app the server can connect in one tap (OAuth through Composio), as listed by the worker.
struct ConnectorCatalogEntry: Codable, Hashable, Identifiable {
    let kind: String
    let name: String
    let blurb: String
    let category: String
    /// Gmail, Outlook, Google Calendar, Notion: shown in the 账号 section.
    let builtin: Bool

    var id: String { kind }

    /// SF Symbol for the app's category (Composio's logos are SVG, which SwiftUI can't load remotely).
    var icon: String {
        switch category {
        case "mail": return "envelope"
        case "calendar": return "calendar"
        case "files": return "folder"
        case "docs": return "doc.richtext"
        case "tasks": return "checklist"
        case "chat": return "bubble.left.and.bubble.right"
        case "dev": return "chevron.left.forwardslash.chevron.right"
        case "meetings": return "video"
        case "notes": return "note.text"
        default: return "app.connected.to.app.below.fill"
        }
    }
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
    /// Missing from older workers.
    let catalog: [ConnectorCatalogEntry]?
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

/// How the user answered a "connect this app" card in chat.
enum SuggestionAnswer: String, Codable {
    case connected, dismissed
}

enum ActionDecision: String {
    case approve, always, deny
}
