import SwiftUI
import UserNotifications

struct ContentView: View {
    @State private var store = AgentStore()
    @State private var link = MacLink.shared
    @State private var pairLink: URL?
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        Group {
            if showWelcome {
                WelcomeAuthView(store: store)
            } else if store.isRestoringSession || (link.isSwitching && !store.isAuthenticated) {
                splashView
            } else if !store.isAuthenticated {
                WelcomeAuthView(store: store)
                    .transition(.opacity)
            } else {
                LifeHome(store: store, account: store.currentUser?.id ?? "local")
                    .id(store.currentUser?.id)
                    .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.25), value: store.isAuthenticated)
        .onAppear { AppAppearance.current.apply() }
        .task {
            #if DEBUG
            // `-naiwaOpenMac 1`: demo account and a canned Mac, on the 我的 Mac page.
            if UserDefaults.standard.bool(forKey: "naiwaOpenMac") {
                link.loadDemo()
                store.loadDemo(UserDefaults.standard.string(forKey: "naiwaDemo") ?? "idle")
                store.isRestoringSession = false
                return
            }
            #endif
            // Away from home the saved address may be the wrong one: find the Mac before loading from it.
            if !store.sessionToken.isEmpty { await link.ensureReachable(store) }
            await store.restoreSessionIfPossible()
            link.watchNetwork(store)
            #if DEBUG
            // `-naiwaPairLink naiwa://pair?…` pairs at launch without asking, for testing.
            if let text = UserDefaults.standard.string(forKey: "naiwaPairLink"), let invite = PairInvite(text: text) {
                do { try await link.pair(invite, store: store) } catch { store.authError = error.localizedDescription }
            }
            #endif
            await link.refreshInfo(store)
        }
        .onOpenURL { pairLink = $0 }
        // Opened by the link itself: wait for the first real screen, or the question goes down with the splash.
        .task(id: "\(pairLink?.absoluteString ?? "")\(store.isRestoringSession)") {
            guard let url = pairLink, !store.isRestoringSession else { return }
            try? await Task.sleep(for: .seconds(0.4))
            guard !Task.isCancelled else { return }
            pairLink = nil
            PairLinkPrompt.open(url, store: store)
        }
        // Signed out (or the Mac dropped this phone): the saved pairing is no use without a new code.
        .onChange(of: store.isAuthenticated) { _, signedIn in
            if !signedIn, !store.isAuthenticated, !store.isRestoringSession, !link.isPairing, !link.isSwitching { link.forget() }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background { store.disconnectLiveEvents() }
            guard phase == .active else { return }
            // Pushed replies are already in the chat once the app is open.
            UNUserNotificationCenter.current().removeAllDeliveredNotifications()
            guard !store.isRestoringSession else { return }
            Task { await link.recheck(store) }
        }
    }

    /// `-naiwaWelcome 1` (DEBUG) shows the welcome screen whoever is signed in.
    private var showWelcome: Bool {
        #if DEBUG
        return UserDefaults.standard.bool(forKey: "naiwaWelcome")
        #else
        return false
        #endif
    }

    private var splashView: some View {
        ZStack {
            NaiwaPalette(colorScheme).canvas
                .ignoresSafeArea()
            Image("NaiwaLogo")
                .resizable()
                .scaledToFill()
                .frame(width: 88, height: 88)
                .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
                .shadow(color: Color.black.opacity(colorScheme == .dark ? 0.5 : 0.12), radius: 12, x: 0, y: 5)
        }
    }
}

#Preview {
    ContentView()
}
