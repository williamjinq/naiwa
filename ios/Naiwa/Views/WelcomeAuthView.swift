import AuthenticationServices
import SwiftUI
import UIKit

/// First screen: pair with the Mac Naiwa runs on. Builds with a server of their own (NAIWA_CLOUD_URL) also
/// offer the older account sign-in: Apple, Google (when enabled there), and email.
struct WelcomeAuthView: View {
    @Bindable var store: AgentStore
    @Environment(\.colorScheme) private var colorScheme

    @State private var step: Step = .pair
    @State private var pairing: PairSheet.Mode?
    @State private var isCreatingAccount = false
    @State private var displayName = ""
    @State private var email = ""
    @State private var password = ""

    private enum Step { case pair, options, email }

    /// The build's own server, if it has one.
    private var accountServer: String? {
        guard let url = Bundle.main.object(forInfoDictionaryKey: "NaiwaCloudURL") as? String,
              URL(string: url)?.host()?.isEmpty == false else { return nil }
        return url
    }

    private var palette: NaiwaPalette { NaiwaPalette(colorScheme) }
    private var primaryInk: Color { palette.ink }
    private var secondaryInk: Color { palette.softInk }
    private var fieldBg: Color { palette.card }

    var body: some View {
        GeometryReader { geo in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    Spacer()
                    if step != .email {
                        header
                    } else {
                        Text(isCreatingAccount ? "创建奶蛙账号" : "欢迎回来")
                            .font(.largeTitle.bold())
                            .padding(.bottom, 24)
                    }
                    Spacer(minLength: 10)

                    VStack(spacing: 12) {
                        switch step {
                        case .pair:
                            pairStep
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

                    if step != .pair {
                        Button("返回配对") {
                            store.authError = nil
                            step = .pair
                        }
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(secondaryInk)
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .padding(.top, 8)
                    }
                }
                .padding(24)
                .frame(minHeight: geo.size.height)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .background { palette.canvas.ignoresSafeArea() }
        .animation(.snappy, value: step)
        .animation(.snappy, value: isCreatingAccount)
        .animation(.snappy, value: store.authError)
        .sensoryFeedback(.error, trigger: store.authError) { _, new in new != nil }
        .sheet(item: $pairing) { PairSheet(store: store, mode: $0) }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 14) {
            Image("NaiwaLogo")
                .resizable()
                .scaledToFill()
                .frame(width: 84, height: 84)
                .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
                .shadow(color: Color.black.opacity(colorScheme == .dark ? 0.5 : 0.12), radius: 12, x: 0, y: 5)

            Text(step == .pair ? "在你的 Mac 上\n运行奶蛙" : "使用已有账号")
                .font(.largeTitle.bold())
                .foregroundStyle(primaryInk)
                .fixedSize(horizontal: false, vertical: true)

            Text(step == .pair
                ? "1. 在旧 Mac 或 Mac mini 上装好奶蛙\n2. 扫它显示的二维码，手机就连上了"
                : "登录之前的云端账号。之后可以在「我」里换到自己的 Mac。")
                .font(.callout)
                .lineSpacing(5)
                .foregroundStyle(secondaryInk)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: - Steps

    private var pairStep: some View {
        VStack(spacing: 12) {
            Button { pairing = .scan } label: { Label("扫码配对", systemImage: "qrcode.viewfinder") }
                .buttonStyle(NaiwaPrimaryButton())
            Button("手动输入") { pairing = .manual }
                .buttonStyle(NaiwaSecondaryButton())
            Button("先看看演示") { MacLink.shared.startDemo(store) }
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(secondaryInk)
                .frame(maxWidth: .infinity, minHeight: 44)
            if let server = accountServer {
                Button("使用已有账号登录") {
                    // The last server used may have been a Mac.
                    store.serverURL = server
                    store.authError = nil
                    step = .options
                    Task { await store.loadAuthProviders() }
                }
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(secondaryInk)
                .frame(minHeight: 44)
            }
        }
    }

    private var optionsStep: some View {
        VStack(spacing: 12) {
            AppleSignInCapsuleButton { request in
                request.requestedScopes = [.fullName, .email]
            } onCompletion: { result in
                handleAppleSignIn(result)
            }

            if store.authProviders.google {
                AuthOptionButton(title: String(localized: "使用 Google 继续"), symbol: "g.circle.fill") {
                    Task { await store.signInWithGoogle() }
                }
            }

            AuthOptionButton(title: String(localized: "使用邮箱继续"), symbol: "envelope.fill") {
                store.authError = nil
                step = .email
            }
        }
    }

    private var emailStep: some View {
        VStack(spacing: 12) {
            if isCreatingAccount {
                capsuleTextField(String(localized: "你的名字"), text: $displayName)
                    .textContentType(.name)
                    .textInputAutocapitalization(.words)
            }

            capsuleTextField("you@example.com", text: $email)
                .keyboardType(.emailAddress)
                .textContentType(.emailAddress)
                .textInputAutocapitalization(.never)

            SecureField("密码（至少 6 位）", text: $password)
                .font(.system(size: 16.5, weight: .regular))
                .foregroundStyle(primaryInk)
            #if !LIFE_FIXTURE
                .textContentType(isCreatingAccount ? .newPassword : .password)
            #endif
                .submitLabel(.go)
                .onSubmit(submitEmailAuth)
                .padding(.horizontal, 20)
                .frame(minHeight: 54)
                .background(fieldBg, in: Capsule())

            Button(action: submitEmailAuth) {
                Group {
                    if store.isAuthenticating {
                        ProgressView().tint(palette.onInk)
                    } else {
                        Text(isCreatingAccount ? "创建账号" : "登录")
                    }
                }
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(canSubmitEmail ? palette.onInk : secondaryInk)
                .frame(maxWidth: .infinity)
                .frame(minHeight: 54)
                .background(
                    canSubmitEmail ? palette.ink : palette.subtleFill,
                    in: Capsule()
                )
            }
            .buttonStyle(.plain)
            .disabled(!canSubmitEmail || store.isAuthenticating)

            Button(isCreatingAccount ? "已有账号？登录" : "第一次来？创建账号") {
                store.authError = nil
                isCreatingAccount.toggle()
            }
            .font(.system(size: 14.5, weight: .semibold))
            .foregroundStyle(primaryInk)
            .padding(.top, 2)

            Button("其他登录方式") {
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
            .frame(minHeight: 54)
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
                store.authError = String(localized: "无法读取 Apple 身份信息。")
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
                Text("使用 Apple 继续")
                    .font(.system(size: 17, weight: .semibold))
            }
            .foregroundStyle(colorScheme == .dark ? Color.black : Color.white)
            .frame(maxWidth: .infinity)
            .frame(minHeight: 54)
            .background(colorScheme == .dark ? Color.white : Color.black, in: Capsule())
        }
        .buttonStyle(.plain)
    }
}

@MainActor
private final class AppleSignInFlow: NSObject, ASAuthorizationControllerDelegate,
    ASAuthorizationControllerPresentationContextProviding
{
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

    nonisolated func authorizationController(
        controller _: ASAuthorizationController,
        didCompleteWithAuthorization authorization: ASAuthorization
    ) {
        MainActor.assumeIsolated { finish(.success(authorization)) }
    }

    nonisolated func authorizationController(controller _: ASAuthorizationController, didCompleteWithError error: Error) {
        MainActor.assumeIsolated { finish(.failure(error)) }
    }

    nonisolated func presentationAnchor(for _: ASAuthorizationController) -> ASPresentationAnchor {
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
            .frame(minHeight: 54)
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
