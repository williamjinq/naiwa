import SwiftUI

// The faces of 留意's cards: one headline, a short reason, the buttons.

/// The layout they share. Text that doesn't fit scrolls inside the card, buttons last.
private struct NoticeFace<Lead: View, Detail: View, Buttons: View, Options: View>: View {
    let moves: NoticeCardMoves
    let title: String
    let text: String
    var monospaced = false
    @ViewBuilder let lead: Lead
    @ViewBuilder let detail: Detail
    @ViewBuilder let buttons: Buttons
    @ViewBuilder let options: Options
    @Environment(\.colorScheme) private var scheme
    @State private var room: CGFloat = 0
    @State private var needed: CGFloat = 0

    private var fits: Bool { needed <= room + 1 }

    var body: some View {
        VStack(spacing: 0) {
            topLine
            ScrollView {
                column
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { needed = $0 }
            }
            .scrollDisabled(fits)
            .scrollBounceBehavior(.basedOnSize)
            .scrollDismissesKeyboard(.interactively)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { room = $0 }
        }
        .onChange(of: fits, initial: true) { _, fits in moves.fits(fits) }
    }

    private var topLine: some View {
        HStack(spacing: 8) {
            lead
            Spacer(minLength: 0)
            // VoiceOver finds a Menu even on a hidden card, so the ones behind only show the dots.
            if moves.isFront {
                Menu { options } label: { dots }
                    .accessibilityLabel("更多")
                    .accessibilityIdentifier("notice_more")
            } else {
                dots
            }
        }
        .padding(.horizontal, 24)
        .padding(.top, 12)
        .contentShape(Rectangle())
        .gesture(moves.handle, including: fits ? .subviews : .all)
    }

    private var dots: some View {
        Image(systemName: "ellipsis")
            .font(.body.weight(.semibold))
            .foregroundStyle(NaiwaPalette(scheme).softInk)
            .frame(width: 44, height: 44, alignment: .trailing)
            .contentShape(Rectangle())
    }

    private var column: some View {
        VStack(alignment: .leading, spacing: 0) {
            words
            detail.padding(.top, 16)
            Spacer(minLength: 28)
            VStack(spacing: 10) { buttons }
        }
        .padding(.bottom, 22)
        .frame(maxWidth: .infinity, minHeight: room, alignment: .leading)
        .padding(.horizontal, 24)
    }

    private var words: some View {
        let palette = NaiwaPalette(scheme)
        return VStack(alignment: .leading, spacing: 14) {
            Text(title)
                .font(.title.weight(.bold))
                .foregroundStyle(palette.ink)
                .accessibilityAddTraits(.isHeader)
            if !text.isEmpty {
                Text(text)
                    .font(monospaced ? .callout.monospaced() : .body)
                    .lineSpacing(monospaced ? 2 : 5)
                    .foregroundStyle(palette.ink.opacity(0.72))
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(.top, 14)
        .accessibilityElement(children: .combine)
        .accessibilityAction(named: "先收起来") { moves.leave(.putAway) }
    }
}

/// Which kind of card this is, then where it came from. The pill is only for what can't wait.
private struct CardLead: View {
    let pill: LocalizedStringKey?
    let source: String
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let palette = NaiwaPalette(scheme)
        HStack(spacing: 8) {
            if let pill {
                Text(pill)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(palette.onUserBubble)
                    .padding(.horizontal, 9).padding(.vertical, 4)
                    .background(StickerTheme.naiwaYellow, in: Capsule())
                    .fixedSize()
            }
            Text(source).font(.footnote).foregroundStyle(palette.softInk).lineLimit(1)
        }
    }
}

private struct CardButton: View {
    let title: String
    var filled = false
    let action: () -> Void
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let palette = NaiwaPalette(scheme)
        Button(action: action) {
            Text(title)
                .font(.body.weight(.semibold))
                .multilineTextAlignment(.center)
                .foregroundStyle(filled ? palette.onInk : palette.ink)
                .padding(.horizontal, 16).padding(.vertical, 8)
                .frame(maxWidth: .infinity, minHeight: 52)
                .background(filled ? palette.ink : palette.subtleFill, in: .rect(cornerRadius: 26, style: .continuous))
                .contentShape(.rect(cornerRadius: 26, style: .continuous))
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Something Naiwa noticed

struct NoticeCard: View {
    let notice: Notice
    let moves: NoticeCardMoves
    let act: () -> Void

    var body: some View {
        NoticeFace(moves: moves, title: notice.title, text: notice.body) {
            CardLead(pill: notice.isUrgent ? "要紧" : nil,
                     source: [notice.source, NoticeTime.ago(notice.createdAt)].filter { !$0.isEmpty }.joined(separator: " · "))
        } detail: {
            if let due = NoticeTime.due(notice.dueAt) { DueLine(text: due.text, late: due.late) }
        } buttons: {
            if let action = notice.action { CardButton(title: action.label, filled: true, action: act) }
            CardButton(title: String(localized: "知道了"), filled: notice.action == nil) { moves.leave(.done) }
        } options: {
            Button { moves.leave(.putAway) } label: { Label("不用管", systemImage: "xmark") }
            if !notice.topic.isEmpty {
                Button { moves.leave(.muted) } label: { Label("少提「\(notice.topic)」", systemImage: "bell.slash") }
            }
        }
    }
}

private struct DueLine: View {
    let text: String
    let late: Bool
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        HStack(spacing: 6) { Image(systemName: "calendar"); Text(text) }
            .font(.subheadline.weight(.medium))
            .foregroundStyle(late ? Color.red : NaiwaPalette(scheme).softInk)
    }
}

// MARK: - An action waiting for a yes

/// The same decisions as `ApprovalCard`, laid out for the stack.
struct ApprovalNoticeCard: View {
    @Bindable var store: AgentStore
    let actionID: String
    let failed: Bool
    let moves: NoticeCardMoves
    let openTask: (String) -> Void
    @State private var failure: String?

    private var action: PendingAction? { store.actions[actionID] }
    private var deciding: ActionDecision? { store.decidingActions[actionID] }

    /// `mac_run`: the command, then a blank line and the reason (worker/src/connectors/toolkit.ts).
    private var command: (text: String, reason: String)? {
        guard let action, action.toolKey == "mac_run" else { return nil }
        guard let split = action.summary.range(of: "\n\n", options: .backwards) else { return (action.summary, "") }
        return (String(action.summary[..<split.lowerBound]), String(action.summary[split.upperBound...]))
    }

    private var source: String {
        guard let action, action.taskId != nil else { return String(localized: "聊天里") }
        return String(localized: "任务「\(action.rootTaskTitle ?? action.taskTitle ?? "")」")
    }

    var body: some View {
        NoticeFace(moves: moves, title: action?.label ?? "", text: command?.text ?? action?.summary ?? "", monospaced: command != nil) {
            CardLead(pill: failed ? "没成功" : "等你处理", source: source)
        } detail: {
            detail
        } buttons: {
            buttons
        } options: {
            Button { moves.leave(.putAway) } label: { Label("先放着", systemImage: "tray") }
            if let root = action?.rootTaskId {
                Button { openTask(root) } label: { Label("看这个任务", systemImage: "list.bullet.clipboard") }
            }
        }
    }

    private var detail: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let command {
                if !command.reason.isEmpty { Text(command.reason).font(.body) }
                if !failed { Text("批准后会以你的账号权限执行。看不懂就拒绝。").font(.footnote).foregroundStyle(.secondary) }
            }
            if let failure { Text(failure).font(.footnote).foregroundStyle(.red) }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private var buttons: some View {
        if failed {
            CardButton(title: String(localized: "知道了"), filled: true) { moves.leave(.putAway) }
        } else if let deciding {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text(deciding == .deny ? "已拒绝" : "已批准，执行中…").font(.subheadline)
            }
            .foregroundStyle(.secondary)
            .frame(minHeight: 52)
        } else {
            CardButton(title: String(localized: "批准"), filled: true) { decide(.approve) }
            HStack(spacing: 10) {
                if action?.allowAlways == true { CardButton(title: String(localized: "总是允许")) { decide(.always) } }
                CardButton(title: String(localized: "拒绝")) { decide(.deny) }
            }
        }
    }

    private func decide(_ decision: ActionDecision) {
        guard deciding == nil else { return }
        if decision == .deny { Haptics.tap() } else { Haptics.success() }
        failure = nil
        Task { failure = await store.decide(actionID: actionID, decision) }
    }
}

// MARK: - A task that stopped to ask

/// Answer it right here, or take over the browser.
struct WaitingTaskCard: View {
    @Bindable var store: AgentStore
    let task: AgentTask
    let answered: Bool
    /// Kept by the page, so putting the card away doesn't lose what was typed.
    @Binding var draft: String
    let moves: NoticeCardMoves
    let onAnswered: () -> Void
    let open: () -> Void
    let takeOver: () -> Void
    @State private var sending = false
    @State private var failure: String?
    @Environment(\.colorScheme) private var scheme

    private var needsHands: Bool { task.computer?.needsYou == true }
    private var blank: Bool { draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    private var headline: String {
        if needsHands { return task.computer?.takeoverReason ?? String(localized: "需要你接手浏览器") }
        return task.question ?? String(localized: "等你回复")
    }

    var body: some View {
        NoticeFace(moves: moves, title: headline, text: "") {
            CardLead(pill: answered ? nil : "等你处理", source: String(localized: "任务「\(task.title)」"))
        } detail: {
            if let failure { Text(failure).font(.footnote).foregroundStyle(.red) }
        } buttons: {
            if needsHands {
                CardButton(title: String(localized: "去接手"), filled: true, action: takeOver)
            } else if answered {
                HStack(spacing: 6) { Image(systemName: "checkmark"); Text("回复了，奶蛙接着做") }
                    .font(.subheadline).foregroundStyle(.secondary).frame(minHeight: 52)
            } else {
                replyField
            }
        } options: {
            Button { moves.leave(.putAway) } label: { Label("先放着", systemImage: "tray") }
            Button(action: open) { Label("看这个任务", systemImage: "list.bullet.clipboard") }
        }
    }

    private var replyField: some View {
        let palette = NaiwaPalette(scheme)
        return HStack(alignment: .bottom, spacing: 8) {
            TextField("回复", text: $draft, axis: .vertical)
                .lineLimit(1 ... 5)
                .font(.body)
                .padding(.horizontal, 18).padding(.vertical, 15)
                .background(palette.subtleFill, in: .rect(cornerRadius: 26, style: .continuous))
            Button { Task { await send() } } label: {
                Group {
                    if sending { ProgressView().tint(palette.onInk) } else { Image(systemName: "arrow.up").font(.body.weight(.bold)) }
                }
                .foregroundStyle(palette.onInk)
                .frame(width: 52, height: 52)
                .background(palette.ink.opacity(blank ? 0.3 : 1), in: Circle())
            }
            .buttonStyle(.plain)
            .disabled(blank || sending)
            .accessibilityLabel("发送回复")
        }
    }

    private func send() async {
        sending = true
        defer { sending = false }
        failure = await store.sendToTask(task.id, text: draft)
        if failure == nil { Haptics.success(); draft = ""; onAnswered() } else { Haptics.error() }
    }
}
