import SwiftUI

/// One card in 留意's stack.
enum NoticeDeckItem: Identifiable, Equatable {
    /// `failed`: approved here, but it didn't go through. The card only says so.
    case approval(id: String, failed: Bool)
    case task(AgentTask)
    case notice(Notice)

    var id: String {
        switch self {
        case .approval(let id, let failed): return failed ? "failed:\(id)" : "approval:\(id)"
        case .task(let task): return Self.key(task)
        case .notice(let notice): return "notice:\(notice.id)"
        }
    }

    /// The question is part of it: a task that asks something new is a new card.
    static func key(_ task: AgentTask) -> String {
        "task:\(task.id)|\(task.question ?? "")|\(task.computer?.needsYou == true ? "hands" : "")"
    }
}

/// How a card left the stack. None of them approves, rejects or answers anything.
enum NoticeExit { case putAway, done, muted }

/// The cards as a stack, one at a time. The front one follows the finger up and off; the next eases forward from
/// behind. Pulling it down refreshes. Sideways drags do nothing.
struct NoticeDeck<Face: View>: View {
    let items: [NoticeDeckItem]
    /// The card that was just put back: it comes in from above, the way it left.
    let returning: String?
    /// False while the front card is being decided on.
    let canLeave: (NoticeDeckItem) -> Bool
    let open: (NoticeDeckItem) -> Void
    let refresh: () -> Void
    /// Called once the card is out of sight.
    let onLeave: (NoticeDeckItem, NoticeExit) -> Void
    @ViewBuilder let face: (NoticeDeckItem, NoticeCardMoves) -> Face

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Where the finger has the front card: negative is up.
    @State private var lift: CGFloat = 0
    /// Whose `lift` that is. The next card must not inherit it when it becomes the front one.
    @State private var lifted: String?
    @State private var armed = false
    @State private var drag = DragKind.none
    /// The card on its way out, and how far it flew.
    @State private var leaving: (id: String, y: CGFloat)?
    /// Cards taller than the screen allows scroll inside; only their top line drags.
    @State private var tall: Set<String> = []
    /// The front card once it has been there for a moment, so a second tap meant for the last card can't press its buttons.
    @State private var settled: String?
    @State private var keyboardUp = false

    private enum DragKind { case none, vertical, ignored }
    private let threshold: CGFloat = 96
    private let peek: CGFloat = 13
    private let depthShown = 3

    var body: some View {
        GeometryReader { geo in
            ZStack {
                ForEach(Array(items.prefix(depthShown).enumerated()).reversed(), id: \.element.id) { depth, item in
                    card(item, depth: depth, height: geo.size.height)
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
        .padding(.bottom, peek * CGFloat(depthShown - 1))
        .animation(reduceMotion ? .easeInOut(duration: 0.2) : .spring(response: 0.42, dampingFraction: 0.84), value: items.map(\.id))
        .haptic(.swipeThreshold, trigger: armed) { _, now in now && leaving == nil }
        .onChange(of: items.first?.id) { _, _ in frontChanged() }
        .task(id: items.first?.id) {
            guard let front = items.first?.id else { return }
            try? await Task.sleep(for: .milliseconds(350))
            if !Task.isCancelled { settled = front }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in keyboardUp = true }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in keyboardUp = false }
    }

    // MARK: Cards

    /// 0…1: how close the front card is to leaving, which brings the next one forward.
    private var progress: CGFloat {
        guard let front = items.first?.id else { return 0 }
        if leaving?.id == front { return 1 }
        return lifted == front ? min(1, max(0, -lift) / threshold) : 0
    }

    private func card(_ item: NoticeDeckItem, depth: Int, height: CGFloat) -> some View {
        let front = depth == 0
        let gone = leaving?.id == item.id
        let step = front ? 0 : CGFloat(depth) - progress
        // Blank until it starts coming forward: a tall card would show a slice of its text along the edge.
        return surface(item, front: front, words: front ? 1 : depth == 1 ? min(1, progress * 3) : 0, height: height)
            // Behind is a shade darker, so the edges read as separate cards.
            .overlay { RoundedRectangle(cornerRadius: 28, style: .continuous).fill(.black.opacity(0.035 * step)).allowsHitTesting(false) }
            .scaleEffect(1 - 0.05 * step, anchor: .bottom)
            .offset(y: peek * step)
            .offset(y: gone ? leaving?.y ?? 0 : lifted == item.id ? lift : 0)
            .opacity(gone ? 0 : 1)
            .zIndex(Double(depthShown - depth))
            .transition(.asymmetric(insertion: insertion(item, height: height), removal: .opacity))
    }

    private func insertion(_ item: NoticeDeckItem, height: CGFloat) -> AnyTransition {
        item.id == returning && !reduceMotion ? .offset(y: -height).combined(with: .opacity) : .opacity
    }

    private func surface(_ item: NoticeDeckItem, front: Bool, words: Double, height: CGFloat) -> some View {
        let ready = front && settled == item.id && leaving == nil
        let moves = NoticeCardMoves(
            isFront: front,
            leave: { leave(item, $0, height: height) },
            handle: AnyGesture(dragGesture(item, height: height).map { _ in () }),
            fits: { fits in if fits { tall.remove(item.id) } else { tall.insert(item.id) } })
        return face(item, moves)
            .opacity(words)
            .allowsHitTesting(ready)
            .modifier(NoticeCardSurface())
            .contentShape(.rect(cornerRadius: 28, style: .continuous))
            .onTapGesture { if ready { open(item) } }
            .gesture(dragGesture(item, height: height), including: tall.contains(item.id) ? .subviews : .all)
            .allowsHitTesting(front)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier(front ? "notice_front" : "")
            .accessibilityHidden(!front)
    }

    // MARK: Moves

    private func dragGesture(_ item: NoticeDeckItem, height: CGFloat) -> some Gesture {
        // Measured on the screen: the card itself moves with the finger.
        DragGesture(minimumDistance: 10, coordinateSpace: .global)
            .onChanged { dragged($0.translation, item) }
            .onEnded { released($0, item, height: height) }
    }

    private func dragged(_ move: CGSize, _ item: NoticeDeckItem) {
        guard leaving == nil, item.id == items.first?.id else { return }
        // Decided once per drag.
        if drag == .none { drag = abs(move.height) > abs(move.width) ? .vertical : .ignored }
        guard drag == .vertical else { return }
        lifted = item.id
        let free = move.height < 0 && canLeave(item)
        lift = free ? move.height : 44 * (move.height / (abs(move.height) + 120))
        armed = free && -move.height > threshold
    }

    private func released(_ value: DragGesture.Value, _ item: NoticeDeckItem, height: CGFloat) {
        defer { drag = .none }
        guard leaving == nil, drag == .vertical, item.id == items.first?.id else { return }
        let (moved, heading) = (value.translation.height, value.predictedEndTranslation.height)
        // A quick flick counts even when the finger didn't go far, unless it turned back.
        if canLeave(item), -moved > threshold || (-moved > 24 && -heading > threshold * 2.4) {
            return leave(item, .putAway, height: height)
        }
        if moved > 40, keyboardUp {
            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        } else if moved > 120 {
            Haptic.pullRefresh.play()
            refresh()
        } else if moved < -12 {
            Haptic.swipeCancel.play()
        }
        withAnimation(reduceMotion ? .easeOut(duration: 0.2) : .spring(response: 0.42, dampingFraction: 0.74)) { settleBack() }
    }

    private func settleBack() {
        lift = 0
        armed = false
    }

    private func leave(_ item: NoticeDeckItem, _ exit: NoticeExit, height: CGFloat) {
        guard leaving == nil, item.id == items.first?.id, canLeave(item) else { return }
        Haptic.swipeCommit(.up).play()
        withAnimation(reduceMotion ? .easeOut(duration: 0.2) : .spring(response: 0.34, dampingFraction: 0.95)) {
            // Reduce Motion: fades where it is.
            leaving = (item.id, reduceMotion ? (lifted == item.id ? lift : 0) : -height * 0.95)
        }
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(240))
            onLeave(item, exit)
            // Normally the card is gone from `items` by now. If it isn't, it mustn't stay invisible.
            try? await Task.sleep(for: .milliseconds(900))
            if leaving?.id == item.id { withAnimation { leaving = nil; settleBack() } }
        }
    }

    /// Another card is in front, whether this one flew off or its business got settled elsewhere.
    private func frontChanged() {
        leaving = nil
        settleBack()
        if drag != .none { drag = .ignored }
    }
}

/// What a card's own controls can do to the stack.
struct NoticeCardMoves {
    let isFront: Bool
    let leave: (NoticeExit) -> Void
    /// Drags the card from its top line, for cards whose middle scrolls.
    let handle: AnyGesture<Void>
    let fits: (Bool) -> Void
}

private struct NoticeCardSurface: ViewModifier {
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        let palette = NaiwaPalette(scheme)
        let shape = RoundedRectangle(cornerRadius: 28, style: .continuous)
        content
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(palette.card, in: shape)
            .clipShape(shape)
            .overlay(shape.strokeBorder(palette.stroke))
            .compositingGroup()
            .shadow(color: .black.opacity(palette.isDark ? 0 : 0.07), radius: 14, y: 5)
    }
}
