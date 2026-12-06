import AuthenticationServices
import SwiftUI
import UIKit

/// Minimal sign-in screen: Apple, optional Google (when enabled on server), and email.
struct WelcomeAuthView: View {
    @Bindable var store: AgentStore
    @Environment(\.colorScheme) private var colorScheme

    @State private var step: Step = .options
    @State private var isCreatingAccount = false
    @State private var displayName = ""
    @State private var email = ""
    @State private var password = ""

    private enum Step { case options, email }

    private var palette: NaiwaPalette { NaiwaPalette(colorScheme) }
    private var primaryInk: Color { palette.ink }
    private var secondaryInk: Color { palette.softInk }
    private var fieldBg: Color { palette.card }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Spacer()
            header
            Spacer()

            VStack(spacing: 12) {
                switch step {
                case .options:
                    optionsStep
                case .email:
                    emailStep
                }

                if let error = store.authError, !error.isEmpty {
                    Text(error)
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(Color.red)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: .infinity)
                        .transition(.opacity)
                }
            }
            .disabled(store.isAuthenticating)

            Text("By continuing you agree to Naiwa's Terms and Privacy Policy.")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(secondaryInk)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
                .padding(.top, 20)
        }
        .padding(24)
        .background { palette.canvas.ignoresSafeArea() }
        .animation(.snappy, value: step)
        .animation(.snappy, value: isCreatingAccount)
        .animation(.snappy, value: store.authError)
        .sensoryFeedback(.error, trigger: store.authError) { _, new in new != nil }
        .task { await store.loadAuthProviders() }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 14) {
            Image("NaiwaLogo")
                .resizable()
                .scaledToFill()
                .frame(width: 84, height: 84)
                .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
                .shadow(color: Color.black.opacity(colorScheme == .dark ? 0.5 : 0.12), radius: 12, x: 0, y: 5)

            Text("Your cloud\nnaiwa.")
                .font(.system(size: 36, weight: .bold))
                .foregroundStyle(primaryInk)
                .fixedSize(horizontal: false, vertical: true)

            Text("Chat, save links, remember preferences, and let Naiwa run routines in the background.")
                .font(.system(size: 16.5, weight: .regular))
                .foregroundStyle(secondaryInk)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: - Steps

    private var optionsStep: some View {
        VStack(spacing: 12) {
            AppleSignInCapsuleButton { request in
                request.requestedScopes = [.fullName, .email]
            } onCompletion: { result in
                handleAppleSignIn(result)
            }

            if store.authProviders.google {
                AuthOptionButton(title: "Continue with Google", symbol: "g.circle.fill") {
                    Task { await store.signInWithGoogle() }
                }
            }

            AuthOptionButton(title: "Continue with email", symbol: "envelope.fill") {
                store.authError = nil
                step = .email
            }
        }
    }

    private var emailStep: some View {
        VStack(spacing: 12) {
            if isCreatingAccount {
                capsuleTextField("Your name", text: $displayName)
                    .textContentType(.name)
                    .textInputAutocapitalization(.words)
            }

            capsuleTextField("you@example.com", text: $email)
                .keyboardType(.emailAddress)
                .textContentType(.emailAddress)
                .textInputAutocapitalization(.never)

            SecureField("Password", text: $password)
                .font(.system(size: 16.5, weight: .regular))
                .foregroundStyle(primaryInk)
                .textContentType(isCreatingAccount ? .newPassword : .password)
                .submitLabel(.go)
                .onSubmit(submitEmailAuth)
                .padding(.horizontal, 20)
                .frame(height: 54)
                .background(fieldBg, in: Capsule())

            Button(action: submitEmailAuth) {
                Group {
                    if store.isAuthenticating {
                        ProgressView().tint(palette.onInk)
                    } else {
                        Text(isCreatingAccount ? "Create account" : "Sign in")
                    }
                }
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(canSubmitEmail ? palette.onInk : secondaryInk)
                .frame(maxWidth: .infinity)
                .frame(height: 54)
                .background(
                    canSubmitEmail ? palette.ink : palette.subtleFill,
                    in: Capsule()
                )
            }
            .buttonStyle(.plain)
            .disabled(!canSubmitEmail || store.isAuthenticating)

            Button(isCreatingAccount ? "Already have an account? Sign in" : "New here? Create an account") {
                store.authError = nil
                isCreatingAccount.toggle()
            }
            .font(.system(size: 14.5, weight: .semibold))
            .foregroundStyle(primaryInk)
            .padding(.top, 2)

            Button("Other ways to sign in") {
                store.authError = nil
                step = .options
            }
            .font(.system(size: 14.5, weight: .semibold))
            .foregroundStyle(secondaryInk)
        }
    }

    private var canSubmitEmail: Bool {
        let trimmed = email.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.contains("@") && password.count >= 6
    }

    private func capsuleTextField(_ placeholder: String, text: Binding<String>) -> some View {
        TextField(placeholder, text: text)
            .font(.system(size: 16.5, weight: .regular))
            .foregroundStyle(primaryInk)
            .autocorrectionDisabled()
            .padding(.horizontal, 20)
            .frame(height: 54)
            .background(fieldBg, in: Capsule())
    }

    private func submitEmailAuth() {
        guard canSubmitEmail, !store.isAuthenticating else { return }
        let cleanEmail = email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        Task {
            if isCreatingAccount {
                await store.register(email: cleanEmail, password: password, displayName: displayName)
            } else {
                await store.login(email: cleanEmail, password: password)
            }
        }
    }

    private func handleAppleSignIn(_ result: Result<ASAuthorization, Error>) {
        switch result {
        case .success(let auth):
            guard let credential = auth.credential as? ASAuthorizationAppleIDCredential,
                  let tokenData = credential.identityToken,
                  let identityToken = String(data: tokenData, encoding: .utf8)
            else {
                store.authError = "Could not read Apple identity token."
                return
            }
            let formatter = PersonNameComponentsFormatter()
            let name = credential.fullName.map { formatter.string(from: $0).trimmingCharacters(in: .whitespacesAndNewlines) }
            let cleanName = (name?.isEmpty == false) ? name : nil
            Task {
                await store.signInWithApple(identityToken: identityToken, fullName: cleanName, email: credential.email)
            }
        case .failure(let error):
            if (error as? ASAuthorizationError)?.code == .canceled { return }
            store.authError = error.localizedDescription
        }
    }
}

// MARK: - Buttons

private struct AppleSignInCapsuleButton: View {
    let onRequest: (ASAuthorizationAppleIDRequest) -> Void
    let onCompletion: (Result<ASAuthorization, Error>) -> Void

    @Environment(\.colorScheme) private var colorScheme
    @State private var flow = AppleSignInFlow()

    var body: some View {
        Button {
            let request = ASAuthorizationAppleIDProvider().createRequest()
            onRequest(request)
            flow.start(request, completion: onCompletion)
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "apple.logo")
                    .font(.system(size: 18, weight: .semibold))
                Text("Continue with Apple")
                    .font(.system(size: 17, weight: .semibold))
            }
            .foregroundStyle(colorScheme == .dark ? Color.black : Color.white)
            .frame(maxWidth: .infinity)
            .frame(height: 54)
            .background(colorScheme == .dark ? Color.white : Color.black, in: Capsule())
        }
        .buttonStyle(.plain)
    }
}

@MainActor
private final class AppleSignInFlow: NSObject, ASAuthorizationControllerDelegate, ASAuthorizationControllerPresentationContextProviding {
    private var controller: ASAuthorizationController?
    private var completion: ((Result<ASAuthorization, Error>) -> Void)?

    func start(_ request: ASAuthorizationAppleIDRequest, completion: @escaping (Result<ASAuthorization, Error>) -> Void) {
        self.completion = completion
        let controller = ASAuthorizationController(authorizationRequests: [request])
        controller.delegate = self
        controller.presentationContextProvider = self
        self.controller = controller
        controller.performRequests()
    }

    private func finish(_ result: Result<ASAuthorization, Error>) {
        completion?(result)
        completion = nil
        controller = nil
    }

    nonisolated func authorizationController(controller: ASAuthorizationController, didCompleteWithAuthorization authorization: ASAuthorization) {
        MainActor.assumeIsolated { finish(.success(authorization)) }
    }

    nonisolated func authorizationController(controller: ASAuthorizationController, didCompleteWithError error: Error) {
        MainActor.assumeIsolated { finish(.failure(error)) }
    }

    nonisolated func presentationAnchor(for controller: ASAuthorizationController) -> ASPresentationAnchor {
        MainActor.assumeIsolated {
            UIApplication.shared.connectedScenes
                .compactMap { $0 as? UIWindowScene }
                .flatMap(\.windows)
                .first(where: \.isKeyWindow) ?? ASPresentationAnchor()
        }
    }
}

private struct AuthOptionButton: View {
    let title: String
    let symbol: String
    let action: () -> Void
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: symbol)
                    .font(.system(size: 17, weight: .bold))
                Text(title)
                    .font(.system(size: 17, weight: .semibold))
            }
            .foregroundStyle(NaiwaPalette(colorScheme).ink)
            .frame(maxWidth: .infinity)
            .frame(height: 54)
            .modifier(AuthGlassCapsuleModifier(colorScheme: colorScheme))
        }
        .buttonStyle(.plain)
    }
}

private struct AuthGlassCapsuleModifier: ViewModifier {
    let colorScheme: ColorScheme

    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content
                .glassEffect(.regular.interactive(), in: .capsule)
                .contentShape(Capsule())
        } else {
            content
                .background(
                    Capsule()
                        .fill(NaiwaPalette(colorScheme).card)
                        .overlay(Capsule().stroke(NaiwaPalette(colorScheme).stroke, lineWidth: 0.5))
                )
        }
    }
}
