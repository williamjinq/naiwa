import Foundation

/// Connector, device-sync and approval endpoints of the worker.
extension CloudAgentClient {
    func fetchConnectors() async throws -> ConnectorsPayload {
        try await send(try makeRequest(path: "/api/connectors"))
    }

    /// For OAuth apps the response carries an authUrl to open in ASWebAuthenticationSession.
    /// `replace`: the account being reconnected; the server drops it once the new sign-in succeeds.
    /// Without it, an OAuth app gets one more account (signing in to the same address again replaces it).
    func connect(kind: String, url: String? = nil, name: String? = nil, token: String? = nil, replace: String? = nil) async throws -> ConnectResponse {
        struct Body: Encodable { let url: String?; let name: String?; let token: String?; let replace: String? }
        var req = try makeRequest(
            path: "/api/connectors/\(kind)/connect",
            method: "POST",
            body: try JSONEncoder().encode(Body(url: url, name: name, token: token, replace: replace))
        )
        req.timeoutInterval = 45
        return try await send(req)
    }

    /// "Not now" on a suggestion card: the server stops suggesting this app for a week.
    func dismissConnectorSuggestion(kind: String) async throws {
        struct Ok: Decodable { let ok: Bool }
        let _: Ok = try await send(try makeRequest(path: "/api/connectors/\(kind)/dismiss-suggestion", method: "POST"))
    }

    func disconnect(connectorID: String) async throws {
        struct Ok: Decodable { let ok: Bool }
        let _: Ok = try await send(try makeRequest(path: "/api/connectors/\(connectorID)", method: "DELETE"))
    }

    func refreshConnector(connectorID: String) async throws -> ConnectorInfo {
        struct Response: Decodable { let connector: ConnectorInfo }
        let res: Response = try await send(try makeRequest(path: "/api/connectors/\(connectorID)/refresh", method: "POST"))
        return res.connector
    }

    func uploadDeviceSnapshot(_ json: Data) async throws {
        struct Ok: Decodable { let ok: Bool }
        let _: Ok = try await send(try makeRequest(path: "/api/device/snapshot", method: "PUT", body: json))
    }

    func fetchActions() async throws -> ActionsPayload {
        try await send(try makeRequest(path: "/api/actions"))
    }

    func decide(actionID: String, decision: ActionDecision) async throws -> ActionDecisionResponse {
        struct Body: Encodable { let decision: String }
        var req = try makeRequest(
            path: "/api/actions/\(actionID)",
            method: "POST",
            body: try JSONEncoder().encode(Body(decision: decision.rawValue))
        )
        req.timeoutInterval = 60
        return try await send(req)
    }

    func revokeAlwaysAllow(toolKey: String) async throws {
        struct Ok: Decodable { let ok: Bool }
        let key = toolKey.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? toolKey
        let _: Ok = try await send(try makeRequest(path: "/api/actions/always/\(key)", method: "DELETE"))
    }
}
