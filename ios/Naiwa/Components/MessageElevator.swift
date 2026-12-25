import SwiftUI

// MARK: - 消息电梯 (message elevator)
//
// The jump-to-latest button: appears once you're well away from the bottom. Just the arrow, no count.

/// Floating "back to latest" button above the composer.
struct JumpToLatestButton: View {
    let colorScheme: ColorScheme
    let action: () -> Void

    private var palette: NaiwaPalette { NaiwaPalette(colorScheme) }

    var body: some View {
        Button(action: action) {
            Image(systemName: "arrow.down")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(palette.ink)
                .frame(width: 40, height: 40)
                // Solid, not see-through glass: it floats over message text, which must not show through.
                .background(Circle().fill(palette.card))
                .overlay(Circle().strokeBorder(palette.stroke, lineWidth: 0.5))
                .shadow(color: .black.opacity(colorScheme == .dark ? 0.5 : 0.12), radius: 8, y: 2)
        }
        .buttonStyle(JumpPressStyle())
        .accessibilityLabel("回到最新消息")
    }
}

private struct JumpPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.9 : 1)
            .animation(.spring(response: 0.25, dampingFraction: 0.6), value: configuration.isPressed)
    }
}

// MARK: - Following the latest message

/// Where the feed sits, coarsened so scrolling only re-renders the chat when a threshold is crossed.
struct FeedPosition: Equatable {
    /// Within a couple of lines of the end, which reads as "at the bottom": new messages bring you down.
    var isNearBottom = true
    /// Exactly on the latest message, nothing hidden under the composer.
    var isAtBottom = true
    /// About a full screen up: worth offering the jump button.
    var isFar = false
    /// Clearly scrolled off the bottom (a few lines): enough to flag replies arriving below.
    var isAway = false
    /// Height left between the header and the composer/keyboard.
    var visibleHeight: CGFloat = 0
    /// Height of everything in the feed: grows with new messages, streamed words, and cards that land late.
    var contentHeight: CGFloat = 0
}

enum FeedScrollPhase { case idle, dragging, coasting }

/// Weak handle on the feed's UIScrollView, for what SwiftUI can't do: stopping a fling.
final class ScrollerRef {
    weak var scrollView: UIScrollView?
    private var touchStart: (offset: CGFloat, following: Bool)?

    /// A finger landed on the feed. `following`: it was keeping up with the latest message until then.
    func touchBegan(following: Bool) {
        touchStart = scrollView.map { ($0.contentOffset.y, following) }
    }

    /// The scroll came to rest. True if the feed was following and you didn't pull it up: a touch, or a
    /// reply growing under your finger, isn't you leaving the latest message.
    func stillFollowing() -> Bool {
        defer { touchStart = nil }
        guard let start = touchStart, start.following, let sv = scrollView else { return false }
        return sv.contentOffset.y > start.offset - 24
    }

    func stopMomentum() {
        guard let sv = scrollView, sv.isDecelerating || sv.isDragging else { return }
        sv.setContentOffset(sv.contentOffset, animated: false)
    }
}

/// Invisible view inside the scroll content that finds its enclosing UIScrollView.
struct ScrollerGrabber: UIViewRepresentable {
    let ref: ScrollerRef

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.isUserInteractionEnabled = false
        return view
    }

    func updateUIView(_ view: UIView, context: Context) {
        guard ref.scrollView == nil else { return }
        DispatchQueue.main.async {
            var node = view.superview
            while let current = node, !(current is UIScrollView) { node = current.superview }
            ref.scrollView = node as? UIScrollView
        }
    }
}

/// iOS 18 scroll observation for the elevator. On iOS 17 nothing reports, so the feed keeps
/// always following the bottom and the elevator stays out of the way.
struct FeedScrollTracking: ViewModifier {
    let onPosition: (FeedPosition) -> Void
    let onPhase: (FeedScrollPhase) -> Void

    func body(content: Content) -> some View {
        if #available(iOS 18.0, *) {
            content
                .onScrollGeometryChange(for: FeedPosition.self) { g in
                    // `containerSize` already leaves the insets out; `visibleRect` covers the whole feed,
                    // the part under the composer included.
                    let visible = g.containerSize.height
                    let distance = g.contentSize.height + g.contentInsets.bottom - g.visibleRect.maxY
                    return FeedPosition(
                        isNearBottom: distance < 120,
                        isAtBottom: distance < 2,
                        isFar: distance > max(560, visible * 0.9),
                        isAway: distance >= 120,
                        visibleHeight: visible.rounded(),
                        contentHeight: g.contentSize.height.rounded()
                    )
                } action: { _, new in
                    onPosition(new)
                }
                .onScrollPhaseChange { _, phase in
                    switch phase {
                    case .tracking, .interacting: onPhase(.dragging)
                    case .decelerating: onPhase(.coasting)
                    default: onPhase(.idle)
                    }
                }
        } else {
            content
        }
    }
}
