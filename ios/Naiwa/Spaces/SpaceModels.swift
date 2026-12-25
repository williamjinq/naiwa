import Foundation
import UIKit

/// Any JSON value: a space's data has whatever shape its page gave it.
enum JSONValue: Codable, Hashable {
    case null, bool(Bool), number(Double), string(String), array([JSONValue]), object([String: JSONValue])

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let v = try? c.decode(Bool.self) { self = .bool(v) }
        else if let v = try? c.decode(Double.self) { self = .number(v) }
        else if let v = try? c.decode(String.self) { self = .string(v) }
        else if let v = try? c.decode([JSONValue].self) { self = .array(v) }
        else { self = .object(try c.decode([String: JSONValue].self)) }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .null: try c.encodeNil()
        case .bool(let v): try c.encode(v)
        // Whole numbers go out as integers: 3, not 3.0.
        case .number(let v): if let i = Int(exactly: v) { try c.encode(i) } else { try c.encode(v) }
        case .string(let v): try c.encode(v)
        case .array(let v): try c.encode(v)
        case .object(let v): try c.encode(v)
        }
    }

    var object: [String: JSONValue]? { if case .object(let v) = self { return v } else { return nil } }

    /// An id as text: pages may use 3 or "3".
    var text: String? {
        switch self {
        case .string(let v): return v
        case .number(let v): return Int(exactly: v).map(String.init) ?? String(v)
        default: return nil
        }
    }

    /// The value as JSON text, for handing to the page.
    var json: String {
        (try? JSONEncoder().encode(self)).flatMap { String(data: $0, encoding: .utf8) } ?? "null"
    }
}

/// One change to a space's data. The page, the phone and the worker all speak these.
struct SpaceOp: Codable, Hashable {
    /// set | remove | insert
    var op: String
    /// Object keys, array positions, or `{id}` for the array item with that id.
    var path: [JSONValue]
    var value: JSONValue?
    var index: Int?

    func applied(to root: JSONValue) -> JSONValue { Self.apply(self, path[...], root) }

    private static func apply(_ op: SpaceOp, _ path: ArraySlice<JSONValue>, _ node: JSONValue) -> JSONValue {
        guard let key = path.first else {
            switch op.op {
            case "set": return op.value ?? .null
            case "insert":
                guard case .array(var items) = node, let value = op.value else { return node }
                // Sent twice (or already in the server's copy): an item with this id is inserted once.
                if let id = value.object?["id"], items.contains(where: { $0.object?["id"] == id }) { return node }
                items.insert(value, at: max(0, min(op.index ?? items.count, items.count)))
                return .array(items)
            default: return node
            }
        }
        let rest = path.dropFirst()
        switch node {
        case .object(var fields):
            guard case .string(let name) = key else { return node }
            if rest.isEmpty, op.op == "remove" { fields[name] = nil; return .object(fields) }
            let child = fields[name] ?? (rest.isEmpty && op.op == "insert" ? .array([]) : .null)
            fields[name] = apply(op, rest, child)
            return .object(fields)
        case .array(var items):
            let at: Int?
            switch key {
            case .number(let n): at = Int(n)
            case .object(let ref): at = items.firstIndex { $0.object?["id"]?.text == ref["id"]?.text }
            // Same reading as the Mac's: an item's id, or a position written as text.
            case .string(let s): at = items.firstIndex { $0.object?["id"]?.text == s } ?? Int(s)
            default: at = nil
            }
            guard let at, at >= 0 else { return node }
            if at == items.count, rest.isEmpty, op.op == "set", let value = op.value { items.append(value); return .array(items) }
            guard at < items.count else { return node }
            if rest.isEmpty, op.op == "remove" { items.remove(at: at) } else { items[at] = apply(op, rest, items[at]) }
            return .array(items)
        case .null:
            // A path through something that isn't there yet.
            guard case .string(let name) = key, op.op != "remove" else { return node }
            return .object([name: apply(op, rest, rest.isEmpty && op.op == "insert" ? .array([]) : .null)])
        default:
            return node
        }
    }
}

/// A small app 奶蛙 built: its page runs in `SpaceView`, its data lives on the Mac.
struct Space: Identifiable, Codable, Hashable {
    var id: String
    var title: String
    var symbol: String
    var color: StickerColorToken
    /// One live line, e.g. 3/12 已收好.
    var summary: String
    var data: JSONValue
    var rev: Int
    var taskId: String?
    var createdAt: String
    var updatedAt: String

    init(id: String, title: String, symbol: String, color: StickerColorToken, summary: String, data: JSONValue,
         rev: Int = 1, taskId: String? = nil, createdAt: String, updatedAt: String) {
        self.id = id; self.title = title; self.symbol = symbol; self.color = color; self.summary = summary
        self.data = data; self.rev = rev; self.taskId = taskId; self.createdAt = createdAt; self.updatedAt = updatedAt
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        title = try c.decode(String.self, forKey: .title)
        symbol = (try? c.decode(String.self, forKey: .symbol)) ?? ""
        color = (try? c.decode(StickerColorToken.self, forKey: .color)) ?? .butter
        summary = (try? c.decode(String.self, forKey: .summary)) ?? ""
        data = (try? c.decode(JSONValue.self, forKey: .data)) ?? .object([:])
        rev = (try? c.decode(Int.self, forKey: .rev)) ?? 0
        taskId = try? c.decodeIfPresent(String.self, forKey: .taskId)
        createdAt = (try? c.decode(String.self, forKey: .createdAt)) ?? ""
        updatedAt = (try? c.decode(String.self, forKey: .updatedAt)) ?? ""
    }

    var icon: String { Self.icon(symbol) }

    /// The agent picks the symbol: anything iOS doesn't have (or a sparkle) falls back to the plain tile.
    static func icon(_ name: String) -> String {
        guard !name.isEmpty, !name.contains("sparkle"), UIImage(systemName: name) != nil else { return "square.grid.2x2" }
        return name
    }
}

/// A space's page as last fetched, with the data that was baked into it.
struct SpacePage: Codable, Hashable {
    var html: String
    var data: JSONValue
    /// `<!--ui:HASH-->`: the same for as long as only the data changes.
    var marker: String { String(html.prefix { $0 != "\n" }.prefix(120)).components(separatedBy: "-->").first ?? "" }
}

struct SpaceWithPage: Decodable { let space: Space; let page: String }
struct SpacePatch: Codable, Hashable {
    /// Lets the Mac recognise a patch sent again after its answer got lost.
    var patchId = UUID().uuidString
    var title: String?
    var summary: String?
    var ops: [SpaceOp]?
}

extension CloudAgentClient {
    func fetchSpaces() async throws -> [Space] {
        struct R: Decodable { let spaces: [Space] }
        let r: R = try await send(makeRequest(path: "/api/spaces"))
        return r.spaces
    }

    func fetchSpace(_ id: String) async throws -> SpaceWithPage { try await send(makeRequest(path: "/api/spaces/\(id)")) }

    func createChecklist(title: String, symbol: String, color: StickerColorToken, items: [JSONValue], clientId: String) async throws -> SpaceWithPage {
        let body = JSONValue.object([
            "title": .string(title), "symbol": .string(symbol), "color": .string(color.rawValue), "template": .string("checklist"),
            "data": .object(["items": .array(items)]), "clientId": .string(clientId),
        ])
        return try await send(makeRequest(path: "/api/spaces", method: "POST", body: JSONEncoder().encode(body)))
    }

    func buildSpace(prompt: String, spaceID: String?) async throws -> AgentTask {
        struct R: Decodable { let task: AgentTask }
        var body = ["prompt": prompt]
        body["spaceId"] = spaceID
        let r: R = try await send(makeRequest(path: "/api/spaces/build", method: "POST", body: JSONEncoder().encode(body)))
        return r.task
    }

    func patchSpace(_ id: String, _ patch: SpacePatch) async throws -> Space {
        struct R: Decodable { let space: Space }
        let r: R = try await send(makeRequest(path: "/api/spaces/\(id)", method: "PATCH", body: JSONEncoder().encode(patch)))
        return r.space
    }

    func deleteSpace(_ id: String) async throws {
        struct R: Decodable { let ok: Bool? }
        let _: R = try await send(makeRequest(path: "/api/spaces/\(id)", method: "DELETE"))
    }
}
