import SwiftUI
import UIKit
import UserNotifications

@main
struct NaiwaApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        WindowGroup {
            ContentView()
        }
    }
}

final class AppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        UNUserNotificationCenter.current().delegate = self
        return true
    }

    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        let token = deviceToken.map { String(format: "%02x", $0) }.joined()
        Task { @MainActor in PushNotifications.shared.didReceive(token: token) }
    }

    func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {
        print("APNs registration failed: \(error.localizedDescription)")
    }

    // The server pushes every Naiwa message; while the app is open the chat already shows it.
    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        []
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        // ContentView refreshes everything when the scene becomes active; this only picks the tab.
        let kind = response.notification.request.content.userInfo["kind"] as? String
        await MainActor.run { PushTap.opened(kind) }
    }
}

/// Asks for notification permission and hands the APNs device token to whoever is signed in.
@MainActor
final class PushNotifications {
    static let shared = PushNotifications()

    #if DEBUG
    static let environment = "sandbox"
    #else
    static let environment = "production"
    #endif

    private(set) var deviceToken: String?
    /// Called with each new token; AgentStore uploads it to the worker.
    var onToken: ((String) -> Void)?

    /// Prompts once (later calls just re-register) and registers with APNs if allowed.
    func enable() async {
        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()
        var allowed = settings.authorizationStatus == .authorized
            || settings.authorizationStatus == .provisional
            || settings.authorizationStatus == .ephemeral
        if settings.authorizationStatus == .notDetermined {
            allowed = (try? await center.requestAuthorization(options: [.alert, .sound, .badge])) ?? false
        }
        guard allowed else { return }
        UIApplication.shared.registerForRemoteNotifications()
    }

    func didReceive(token: String) {
        deviceToken = token
        onToken?(token)
    }
}
