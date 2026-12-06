import AuthenticationServices
import UIKit

@MainActor
final class OAuthCoordinator: NSObject, ASWebAuthenticationPresentationContextProviding {
    static let shared = OAuthCoordinator()

    private var activeSession: ASWebAuthenticationSession?

    func startGoogleSignIn(serverURL: String) async throws -> String {
        let trimmed = serverURL.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard let url = URL(string: "\(trimmed)/api/auth/google/start?scheme=naiwa") else {
            throw CloudClientError.invalidURL
        }

        return try await withCheckedThrowingContinuation { continuation in
            let session = ASWebAuthenticationSession(url: url, callbackURLScheme: "naiwa") { [weak self] callbackURL, error in
                Task { @MainActor in
                    self?.activeSession = nil
                    if let error {
                        continuation.resume(throwing: error)
                        return
                    }
                    guard let callbackURL,
                          let components = URLComponents(url: callbackURL, resolvingAgainstBaseURL: false)
                    else {
                        continuation.resume(throwing: CloudClientError.httpError(0, "Invalid callback URL."))
                        return
                    }
                    if let errMsg = components.queryItems?.first(where: { $0.name == "error" })?.value {
                        continuation.resume(throwing: CloudClientError.httpError(400, errMsg))
                        return
                    }
                    if let token = components.queryItems?.first(where: { $0.name == "token" })?.value, !token.isEmpty {
                        continuation.resume(returning: token)
                        return
                    }
                    continuation.resume(throwing: CloudClientError.httpError(400, "Missing session token from Google sign-in."))
                }
            }
            session.presentationContextProvider = self
            session.prefersEphemeralWebBrowserSession = false
            self.activeSession = session
            session.start()
        }
    }

    /// Opens an OAuth URL and waits for the worker to redirect back to naiwa://<host>?…;
    /// returns the callback's query items.
    func authorize(url: URL, host: String) async throws -> [String: String] {
        try await withCheckedThrowingContinuation { continuation in
            let session = ASWebAuthenticationSession(url: url, callbackURLScheme: "naiwa") { [weak self] callbackURL, error in
                Task { @MainActor in
                    self?.activeSession = nil
                    if let error {
                        continuation.resume(throwing: error)
                        return
                    }
                    guard let callbackURL,
                          let components = URLComponents(url: callbackURL, resolvingAgainstBaseURL: false),
                          components.host == host
                    else {
                        continuation.resume(throwing: CloudClientError.httpError(0, "Invalid callback URL."))
                        return
                    }
                    var items: [String: String] = [:]
                    for item in components.queryItems ?? [] { items[item.name] = item.value ?? "" }
                    continuation.resume(returning: items)
                }
            }
            session.presentationContextProvider = self
            session.prefersEphemeralWebBrowserSession = false
            self.activeSession = session
            session.start()
        }
    }

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap { $0.windows }
            .first { $0.isKeyWindow } ?? ASPresentationAnchor()
    }
}
