import SwiftUI

// The faces of 留意's cards: one headline, a short reason, the buttons.

/// The layout they share: what it is and when, the reason, whatever belongs to it, buttons last. Text that doesn't fit
/// scrolls inside the card, under its heading.
private struct NoticeFace<Detail: View, Buttons: View, Options: View>: View {
    let moves: NoticeCardMoves
    let symbol: String
    let title: String
    let pill: LocalizedStringKey?
    let source: String
    let text: String
    var monospaced = false
    /// Its picture takes the room that is left; without one the words are larger.
    var picture: CardPicture?
    @ViewBuilder let detail: Detail
    @ViewBuilder let buttons: Buttons
    @ViewBuilder let options: Options
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var room: CGFloat = 0
    @State private var needed: CGFloat = 0

    private var fits: Bool { needed <= room + 1 }
    /// A heading this long scrolls with the rest, so it can't push everything else off the card.
    private var longTitle: Bool { typeSize.isAccessibilitySize || title.count > 60 }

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
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(NaiwaPalette(scheme).onUserBubble)
                .frame(width: 30, height: 30)
                .background(NaiwaPalette(scheme).userBubble, in: Circle())
                .accessibilityHidden(true)
            if longTitle { Spacer(minLength: 0) } else { heading.frame(maxWidth: .infinity, alignment: .leading).padding(.top, 2) }
            // VoiceOver finds a Menu even on a hidden card, so the ones behind only show the dots.
            if moves.isFront {
                Menu { options } label: { dots }
                    .accessibilityLabel("更多")
                    .accessibilityIdentifier("notice_more")
            } else {
                dots
            }
        }
        .padding(.leading, 18)
        .padding(.trailing, 8)
        .padding(.top, 18)
        .contentShape(Rectangle())
        .gesture(moves.handle, including: fits ? .subviews : .all)
    }

    private var dots: some View {
        Image(systemName: "ellipsis")
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(NaiwaPalette(scheme).softInk)
            .frame(width: 44, height: 44, alignment: .center)
            .contentShape(Rectangle())
            .padding(.top, -8)
    }

    private var heading: some View {
        let palette = NaiwaPalette(scheme)
        return VStack(alignment: .leading, spacing: 5) {
            Text(title)
                .font(picture == nil ? .title2.weight(.semibold) : .title3.weight(.semibold))
                .foregroundStyle(palette.ink)
                .accessibilityAddTraits(.isHeader)
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                if let pill {
                    Text(pill)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(palette.onUserBubble)
                        .padding(.horizontal, 7).padding(.vertical, 2)
                        .background(palette.userBubble, in: Capsule())
                        .fixedSize()
                }
                Text(source).font(.footnote).foregroundStyle(palette.softInk)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .combine)
        .accessibilityAction(named: "先收起来") { moves.leave(.putAway) }
    }

    private var column: some View {
        VStack(alignment: .leading, spacing: 0) {
            if longTitle { heading.padding(.top, 10) }
            if !text.isEmpty { words.padding(.top, 14) }
            detail.padding(.top, 14)
            if let picture { picture.padding(.top, 14).padding(.bottom, 16) } else { Spacer(minLength: 24) }
            VStack(spacing: 10) { buttons }
        }
        .padding(.bottom, 18)
        .frame(maxWidth: .infinity, minHeight: room, alignment: .leading)
        .padding(.horizontal, 18)
    }

    private var words: some View {
        Text(text)
            .font(monospaced ? .callout.monospaced() : picture == nil ? .body : .subheadline)
            .lineSpacing(monospaced ? 2 : 5)
            .foregroundStyle(NaiwaPalette(scheme).ink.opacity(0.8))
            .fixedSize(horizontal: false, vertical: true)
    }
}

private struct CardButton: View {
    enum Look { case filled, soft, outline }
    let title: String
    var look = Look.soft
    let action: () -> Void
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let palette = NaiwaPalette(scheme)
        let shape = RoundedRectangle(cornerRadius: 25, style: .continuous)
        Button(action: action) {
            Text(title)
                .font(.callout.weight(.semibold))
                .multilineTextAlignment(.center)
                .foregroundStyle(look == .filled ? palette.onInk : palette.ink)
                .padding(.horizontal, 16).padding(.vertical, 8)
                .frame(maxWidth: .infinity, minHeight: 50)
                .background(look == .filled ? palette.ink : look == .soft ? palette.subtleFill : .clear, in: shape)
                .overlay { if look == .outline { shape.strokeBorder(palette.ink.opacity(0.14)) } }
                .contentShape(shape)
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Something Naiwa noticed

struct NoticeCard: View {
    let notice: Notice
    let client: CloudAgentClient
    let moves: NoticeCardMoves
    let act: () -> Void
    let ask: () -> Void
    /// The picture that didn't come: the card is laid out as if it had none.
    @State private var missing: String?

    private var symbol: String {
        if notice.routine != nil { return "clock.arrow.circlepath" }
        if notice.dueAt != nil { return "calendar" }
        return notice.action?.kind == "task" ? "list.bullet.clipboard" : "bell"
    }

    private var origin: String { notice.routine.map(NoticeTime.asked) ?? notice.source }

    private var picture: CardPicture? {
        guard let image = notice.image, image.id != missing else { return nil }
        return CardPicture(picture: image, client: client) { missing = image.id }
    }

    var body: some View {
        NoticeFace(moves: moves, symbol: symbol, title: notice.title, pill: notice.isUrgent ? "要紧" : nil,
                   source: [NoticeTime.moment(notice.createdAt), origin].filter { !$0.isEmpty }.joined(separator: " · "),
                   text: notice.body, picture: picture) {
            VStack(alignment: .leading, spacing: 14) {
                if let due = NoticeTime.due(notice.dueAt) { DueLine(text: due.text, late: due.late) }
                // One check is what the card says already.
                if let checks = notice.checks, checks.count > 1 { CheckRow(checks: checks) }
            }
        } buttons: {
            ButtonPair {
                if let action = notice.action {
                    CardButton(title: action.label, look: .filled, action: act).accessibilityIdentifier("notice_act")
                } else {
                    CardButton(title: String(localized: "知道了"), look: .filled) { moves.leave(.done) }
                }
            } second: {
                CardButton(title: String(localized: "问奶蛙"), look: .outline, action: ask).accessibilityIdentifier("notice_ask")
            }
        } options: {
            if notice.action != nil {
                Button { moves.leave(.done) } label: { Label("知道了", systemImage: "checkmark") }
            }
            Button { moves.leave(.putAway) } label: { Label("不用管", systemImage: "xmark") }
            if !notice.topic.isEmpty {
                Button { moves.leave(.muted) } label: { Label("少提「\(notice.topic)」", systemImage: "bell.slash") }
            }
        }
    }
}

/// The main button and a smaller one beside it; one above the other when the text is large.
private struct ButtonPair<First: View, Second: View>: View {
    @ViewBuilder let first: First
    @ViewBuilder let second: Second
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        if typeSize.isAccessibilitySize {
            VStack(spacing: 10) { first; second }
        } else {
            HStack(spacing: 8) {
                first
                second.fixedSize(horizontal: true, vertical: false)
            }
        }
    }
}

/// The routine's last few runs, as the server recorded them.
private struct CheckRow: View {
    let checks: [Notice.Check]
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 6)) : AnyLayout(HStackLayout(spacing: 6))
        layout {
            ForEach(Array(zip(checks, NoticeTime.labels(checks)).enumerated()), id: \.offset) { cell($1.0, day: $1.1) }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(6)
        .background(NaiwaPalette(scheme).subtleFill, in: .rect(cornerRadius: 15, style: .continuous))
        .accessibilityIdentifier("notice_checks")
    }

    private func cell(_ check: Notice.Check, day: String) -> some View {
        let palette = NaiwaPalette(scheme)
        let hit = check.outcome == "hit"
        // Not having been able to look is never shown as having found nothing.
        let failed = check.outcome != "hit" && check.outcome != "miss"
        let result = failed ? String(localized: "没查成") : check.result
        return VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 4) {
                Image(systemName: hit ? "checkmark" : failed ? "exclamationmark.circle" : "minus").font(.caption2.weight(.bold))
                Text(day).font(.caption.weight(.medium))
            }
            .foregroundStyle(hit ? palette.onUserBubble : palette.softInk)
            Text(result)
                .font(.footnote.weight(hit ? .semibold : .regular))
                .foregroundStyle(hit ? palette.onUserBubble : palette.ink.opacity(0.7))
        }
        .padding(.horizontal, 10).padding(.vertical, 8)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(hit ? palette.userBubble : palette.card, in: .rect(cornerRadius: 10, style: .continuous))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([day, result, failed ? check.result : ""].filter { !$0.isEmpty }.joined(separator: ", "))
    }
}

/// The card's picture, filling the room it gets.
private struct CardPicture: View {
    let picture: Notice.Picture
    let client: CloudAgentClient
    let failed: () -> Void
    @State private var image: UIImage?
    @Environment(\.colorScheme) private var scheme

    private var path: String { "/api/images/\(picture.id)" }

    var body: some View {
        NaiwaPalette(scheme).subtleFill
            .frame(maxWidth: .infinity, minHeight: 150, idealHeight: 150, maxHeight: .infinity)
            .overlay {
                if let asset = picture.asset { Image(asset).resizable().scaledToFill() }
                else if let image = image ?? ChatImageLoader.shared.cached(path) { Image(uiImage: image).resizable().scaledToFill() }
            }
            .overlay(alignment: .bottomTrailing) {
                if let credit = picture.credit {
                    Text(credit)
                        .font(.system(size: 9))
                        .foregroundStyle(.white.opacity(0.9))
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(.black.opacity(0.35), in: Capsule())
                        .padding(8)
                        .accessibilityLabel("照片：\(credit)")
                }
            }
            .clipShape(.rect(cornerRadius: 14, style: .continuous))
            .accessibilityIdentifier("notice_picture")
            .task(id: picture.id) {
                guard picture.asset == nil, image == nil else { return }
                image = await ChatImageLoader.shared.image(path, client: client)
                if image == nil, !Task.isCancelled { failed() }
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
        NoticeFace(moves: moves, symbol: command != nil ? "terminal" : "hand.raised", title: action?.label ?? "", pill: failed ? "没成功" : "等你处理",
                   source: source, text: command?.text ?? action?.summary ?? "", monospaced: command != nil) {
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
            CardButton(title: String(localized: "知道了"), look: .filled) { moves.leave(.putAway) }
        } else if let deciding {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text(deciding == .deny ? "已拒绝" : "已批准，执行中…").font(.subheadline)
            }
            .foregroundStyle(.secondary)
            .frame(minHeight: 52)
        } else {
            CardButton(title: String(localized: "批准"), look: .filled) { decide(.approve) }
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
        NoticeFace(moves: moves, symbol: needsHands ? "hand.point.up.left" : "questionmark.bubble", title: headline, pill: answered ? nil : "等你处理",
                   source: String(localized: "任务「\(task.title)」"), text: "") {
            if let failure { Text(failure).font(.footnote).foregroundStyle(.red) }
        } buttons: {
            if needsHands {
                CardButton(title: String(localized: "去接手"), look: .filled, action: takeOver)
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
