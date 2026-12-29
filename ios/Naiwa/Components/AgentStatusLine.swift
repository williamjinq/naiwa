import SwiftUI

/// What Naiwa is doing right now, for the chat header by the avatar (never inside a bubble).
/// Derived from the live turn: whether the answer is streaming, else the last tool that ran.
/// Between turns it shows when a background task has the Mac.
@MainActor
enum AgentActivity {
    /// Live status while something runs, nil when idle.
    static func live(_ store: AgentStore) -> String? {
        if !store.decidingActions.isEmpty { return String(localized: "在办…") }
        if store.isStreaming {
            let turn = turnMessages(store.messages)
            if let last = turn.last, !last.content.isEmpty { return String(localized: "在回你…") }
            let events = turn.flatMap(\.toolEvents)
            if events.contains(where: { $0.status == "awaiting" }) { return String(localized: "等你点头…") }
            if let last = events.last, let verb = toolVerb(last.name) { return verb }
            return String(localized: "在想…")
        }
        if store.activeTasks.contains(where: { $0.computer?.status == "active" }) { return String(localized: "在用 Mac…") }
        return nil
    }

    /// The reply bubbles after the latest user message.
    private static func turnMessages(_ messages: [ChatMessage]) -> [ChatMessage] {
        let start = messages.lastIndex(where: \.isUser).map { $0 + 1 } ?? messages.startIndex
        return messages[start...].filter { !$0.isUser }
    }

    static func toolVerb(_ name: String) -> String? {
        switch name {
        case "web_search": String(localized: "在搜索…")
        case "fetch_webpage": String(localized: "在读网页…")
        case "delegate_task", "message_task", "cancel_task": String(localized: "在安排任务…")
        case "list_tasks", "get_task", "task_result", "task_file": String(localized: "在看任务…")
        case "search_memory", "read_chat": String(localized: "在翻记忆…")
        case "search_saved": String(localized: "在翻收藏…")
        case "recommend": String(localized: "在挑…")
        case "save_memory", "update_memory": String(localized: "在记下来…")
        case "create_routine", "list_routines", "update_routine", "delete_routine": String(localized: "在排定时…")
        case "create_file": String(localized: "在写文件…")
        case let n where n.hasPrefix("computer_") || n.hasPrefix("browser_"): String(localized: "在用 Mac…")
        default: nil
        }
    }
}

/// The name pill under the avatar: just the name at rest, 「奶蛙 · 在搜索…」 while it works.
/// Each state holds at least 0.8 s so it never flickers.
struct AgentStatusPill<Background: ViewModifier>: View {
    let store: AgentStore
    let background: Background
    let primary: Color
    let secondary: Color

    @State private var shown: String?
    @State private var changedAt = Date.distantPast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let status = AgentActivity.live(store)
        // No stack spacing: the empty status slot would still get its gap and push 「Naiwa」 off-centre.
        // The dot carries the gaps, so at rest the pill is just the name.
        HStack(spacing: 0) {
            Text(store.agentName)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(primary)
            if shown != nil {
                Text("·")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(secondary.opacity(0.7))
                    .padding(.horizontal, 5)
                    .transition(.opacity)
            }
            // One status at a time: the old one fades out quickly, the new one rises in, both in the same slot.
            ZStack(alignment: .leading) {
                if let shown {
                    Group {
                        ShimmerText(text: shown, base: secondary, highlight: primary, animate: !reduceMotion)
                    }
                    .font(.system(size: 13, weight: .medium))
                    .lineLimit(1)
                    .id(shown)
                    .transition(.asymmetric(
                        insertion: .opacity.combined(with: .offset(y: 5)).animation(.smooth(duration: 0.3).delay(0.1)),
                        removal: .opacity.combined(with: .offset(y: -5)).animation(.easeOut(duration: 0.15))
                    ))
                }
            }
        }
        .fixedSize()
        .padding(.horizontal, 12)
        .padding(.vertical, 5)
        .modifier(background)
        .animation(.smooth(duration: 0.35), value: shown)
        .accessibilityElement(children: .combine)
        .task(id: status) {
            let wait = 0.8 - Date().timeIntervalSince(changedAt)
            if wait > 0 { try? await Task.sleep(for: .seconds(wait)) }
            guard !Task.isCancelled else { return }
            if shown != status { changedAt = Date() }
            shown = status
        }
    }
}

/// Status text with a soft highlight sweeping across it while Naiwa works.
private struct ShimmerText: View {
    let text: String
    let base: Color
    let highlight: Color
    let animate: Bool
    @State private var phase: CGFloat = -1

    var body: some View {
        Text(text)
            .foregroundStyle(base)
            .overlay {
                if animate {
                    GeometryReader { geo in
                        LinearGradient(
                            colors: [highlight.opacity(0), highlight.opacity(0.9), highlight.opacity(0)],
                            startPoint: .leading, endPoint: .trailing
                        )
                        .frame(width: geo.size.width * 0.6)
                        .offset(x: phase * geo.size.width * 1.3)
                    }
                    .mask(Text(text))
                    .allowsHitTesting(false)
                }
            }
            .onAppear {
                guard animate else { return }
                phase = -0.6
                withAnimation(.linear(duration: 1.4).repeatForever(autoreverses: false).delay(0.2)) { phase = 1 }
            }
    }
}

/// A gentle breathing bob on the mascot while Naiwa works. Still under Reduce Motion.
struct AgentWorkingBob: ViewModifier {
    let working: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        if working && !reduceMotion {
            content.phaseAnimator([false, true]) { view, up in
                view
                    .scaleEffect(up ? 1.04 : 1, anchor: .bottom)
                    .offset(y: up ? -1.5 : 0)
            } animation: { _ in .easeInOut(duration: 0.9) }
        } else {
            content
        }
    }
}

/// 重试 under a chat turn that got no reply (see `AgentStore.failedTurns`).
struct ChatTurnRetryButton: View {
    let action: () -> Void
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let palette = NaiwaPalette(colorScheme)
        Button(action: action) {
            Label("重试", systemImage: "arrow.clockwise")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(palette.ink)
                .padding(.horizontal, 14).padding(.vertical, 7)
                .background(palette.card, in: Capsule())
                .overlay(Capsule().strokeBorder(palette.stroke, lineWidth: 0.5))
                .frame(minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
