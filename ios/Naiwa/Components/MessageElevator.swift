import SwiftUI

// MARK: - 消息电梯 (message elevator)
//
// The jump-to-latest button: appears once you're well away from the bottom, with a badge for replies
// that arrived while you were reading history.

/// Floating "back to latest" button above the composer.
struct JumpToLatestButton: View {
    let unseen: Int
    let colorScheme: ColorScheme
    let action: () -> Void

    private var palette: NaiwaPalette { NaiwaPalette(colorScheme) }

    var body: some View {
        Button(action: action) {
            Image(systemName: "arrow.down")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(palette.ink)
                .frame(width: 42, height: 42)
                .modifier(InteractiveGlassCircle(colorScheme: colorScheme))
        }
        .buttonStyle(JumpPressStyle())
        .overlay(alignment: .topTrailing) {
            badge
                .offset(x: 6, y: -5)
                .allowsHitTesting(false)
        }
        .animation(.spring(response: 0.35, dampingFraction: 0.7), value: unseen)
        .accessibilityLabel(unseen > 0 ? "有 \(unseen) 条新回复，跳过去" : "回到最新消息")
    }

    @ViewBuilder
    private var badge: some View {
        if unseen > 0 {
            Text("\(unseen)")
                .font(.system(size: 11, weight: .bold).monospacedDigit())
                .foregroundStyle(Color(hex: 0x1C1B1F))
                .contentTransition(.numericText(value: Double(unseen)))
                .padding(.horizontal, 5)
                .frame(minWidth: 18, minHeight: 18)
                .background(Capsule().fill(palette.accent))
                .overlay(Capsule().strokeBorder(palette.canvas, lineWidth: 1.5))
                .transition(.scale(scale: 0.3).combined(with: .opacity))
        }
    }
}

private struct JumpPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.9 : 1)
            .animation(.spring(response: 0.25, dampingFraction: 0.6), value: configuration.isPressed)
    }
}

private struct InteractiveGlassCircle: ViewModifier {
    let colorScheme: ColorScheme

    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content.glassEffect(.regular.interactive(), in: Circle())
        } else {
            content.modifier(GlassShape(shape: Circle(), colorScheme: colorScheme))
        }
    }
}
