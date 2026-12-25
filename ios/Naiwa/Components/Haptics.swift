import SwiftUI
import UIKit

/// One place for haptics, so the app has a consistent feel:
/// - `tap`: a light confirmation that something was sent or started (send a message, run now).
/// - `select`: moving between options (tabs, toggles, expanding).
/// - `thud`: something was removed or stopped (delete, forget, disconnect, cancel).
/// - `success` / `warning` / `error`: outcomes, mostly from the background (task done, needs you, failed).
/// - `soft`: a reply landed.
@MainActor
enum Haptics {
    private static let light = UIImpactFeedbackGenerator(style: .light)
    private static let medium = UIImpactFeedbackGenerator(style: .medium)
    private static let softGen = UIImpactFeedbackGenerator(style: .soft)
    private static let selection = UISelectionFeedbackGenerator()
    private static let notify = UINotificationFeedbackGenerator()

    static func tap() { light.impactOccurred() }
    static func select() { selection.selectionChanged() }
    static func thud() { medium.impactOccurred() }
    static func soft() { softGen.impactOccurred(intensity: 0.7) }
    static func success() { notify.notificationOccurred(.success) }
    static func warning() { notify.notificationOccurred(.warning) }
    static func error() { notify.notificationOccurred(.error) }
}

/// Haptics for things that happen on their own while the app is open: a reply arrives, a background
/// task finishes or fails, a task needs you, something waits for approval, an error banner shows.
/// Only transitions seen live count; the first load and reconnect refreshes stay silent.
/// A reply buzzes once however many bubbles it has, and only while the chat itself is on screen.
struct AgentEventHaptics: ViewModifier {
    @Bindable var store: AgentStore
    var chatInFront: Bool
    @Environment(\.scenePhase) private var scenePhase
    @State private var lastStatus: [String: String] = [:]
    @State private var lastNeedsYou: Set<String> = []
    @State private var lastApprovals: Set<String> = []
    @State private var primed = false

    func body(content: Content) -> some View {
        content
            .onChange(of: store.tasks) { _, tasks in tasksChanged(tasks) }
            .onChange(of: store.pendingApprovals.map(\.id)) { _, ids in approvalsChanged(ids) }
            .onChange(of: store.replyLandings) { _, _ in
                if chatInFront, scenePhase == .active { Haptic.messageArrived.play() }
            }
            .onChange(of: store.bannerNotice) { _, notice in
                if let notice, !notice.isEmpty { Haptics.error() }
            }
            .task {
                lastStatus = Dictionary(store.tasks.map { ($0.id, $0.status) }, uniquingKeysWith: { a, _ in a })
                lastNeedsYou = Set(store.tasks.filter { $0.computer?.needsYou == true }.map(\.id))
                lastApprovals = Set(store.pendingApprovals.map(\.id))
                // Let the first refresh land before anything counts as "new".
                try? await Task.sleep(for: .seconds(2))
                primed = true
            }
    }

    private func tasksChanged(_ tasks: [AgentTask]) {
        defer {
            lastStatus = Dictionary(tasks.map { ($0.id, $0.status) }, uniquingKeysWith: { a, _ in a })
            lastNeedsYou = Set(tasks.filter { $0.computer?.needsYou == true }.map(\.id))
        }
        guard primed else { return }
        var finished = false, failed = false, needsYou = false
        for task in tasks {
            if let before = lastStatus[task.id], before != task.status, ["queued", "running", "waiting_approval", "waiting_input"].contains(before) {
                if task.status == "done" { finished = true }
                if task.status == "failed" { failed = true }
            }
            if task.computer?.needsYou == true, !lastNeedsYou.contains(task.id) { needsYou = true }
            if task.status == "waiting_input", let before = lastStatus[task.id], before != "waiting_input" { needsYou = true }
        }
        // One haptic per update, the most important one.
        if failed { Haptics.error() } else if needsYou { Haptics.warning() } else if finished { Haptics.success() }
    }

    private func approvalsChanged(_ ids: [String]) {
        defer { lastApprovals = Set(ids) }
        guard primed else { return }
        if !Set(ids).subtracting(lastApprovals).isEmpty { Haptics.warning() }
    }
}

extension View {
    func agentEventHaptics(_ store: AgentStore, chatInFront: Bool) -> some View {
        modifier(AgentEventHaptics(store: store, chatInFront: chatInFront))
    }
}
