import SwiftUI
import UserNotifications

struct ContentView: View {
    @State private var store = AgentStore()
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        Group {
            if store.isRestoringSession {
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
            await store.restoreSessionIfPossible()
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background { store.disconnectLiveEvents() }
            guard phase == .active else { return }
            // Pushed replies are already in the chat once the app is open.
            UNUserNotificationCenter.current().removeAllDeliveredNotifications()
            Task { await store.resumeFromBackground() }
        }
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
