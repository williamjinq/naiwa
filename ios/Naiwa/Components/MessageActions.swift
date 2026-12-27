import SwiftUI
import UIKit

// MARK: - Long-press message actions (Muse-style)
//
// Long-pressing a bubble lifts a copy of it above a blurred scrim, with an emoji reaction bar
// above (Naiwa's replies only) and an action menu below. The original bubble hides meanwhile so
// the lifted copy reads as the same object.

/// A bubble that was long-pressed, with its on-screen frame (global coordinates).
struct PressedMessage: Equatable {
    let id: String
    let frame: CGRect
    /// Which bubble of a split reply was pressed; nil when the message is a single bubble.
    var part: Int? = nil
}

struct MessageAction: Identifiable {
    let title: String
    let systemImage: String
    let run: () -> Void
    var id: String { title }
}

enum ReactionPalette {
    static let quick = ["👍", "❤️", "😂", "😮", "😢", "🙏", "🔥", "🐸"]

    static let sections: [(title: String, emoji: [String])] = [
        (String(localized: "常用"), ["👍", "❤️", "😂", "😮", "😢", "🙏", "🔥", "🐸", "🎉", "👏", "🥹", "💯"]),
        (String(localized: "表情"), ["😀", "😄", "😁", "😆", "🥰", "😍", "🤩", "😎", "🤔", "🫠", "😴", "🤯",
                  "😭", "😤", "😅", "🙃", "😇", "🤭", "🫡", "🥲", "😬", "🤗", "😌", "🙈", "🥶", "😋"]),
        (String(localized: "手势"), ["👌", "✌️", "🤞", "🤝", "🙌", "💪", "👀", "🫶", "👋", "🤙", "☝️", "👎"]),
        (String(localized: "心意"), ["💛", "🧡", "💚", "💙", "💜", "🖤", "🤍", "💖", "⭐️", "🌟", "💫"]),
        (String(localized: "其他"), ["☕️", "🧋", "🍜", "🍰", "🌈", "☀️", "🌙", "🌸", "🍀", "🎈", "🎁", "🚀"]),
    ]
}

// MARK: Long-press trigger

/// Reports the bubble's global frame on a long press, and dips it slightly while pressing.
struct MessageLongPress: ViewModifier {
    let isEnabled: Bool
    let onPress: (CGRect) -> Void

    @State private var frame: CGRect = .zero
    @State private var isPressing = false

    func body(content: Content) -> some View {
        content
            .scaleEffect(isPressing ? 0.975 : 1)
            .animation(.spring(response: 0.3, dampingFraction: 0.7), value: isPressing)
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame = $0 }
            .onLongPressGesture(minimumDuration: 0.35, maximumDistance: 12) {
                guard isEnabled else { return }
                isPressing = false
                Haptic.press.play()
                onPress(frame)
            } onPressingChanged: { pressing in
                isPressing = pressing && isEnabled
            }
    }
}

// MARK: VoiceOver

/// The long-press menu for VoiceOver, which can't long-press a bubble: the same actions, as custom actions.
struct MessageAccessibility: ViewModifier {
    let isEnabled: Bool
    let actions: [MessageAction]
    /// Opens the reaction picker; nil where reactions don't apply (your own messages).
    let onReact: (() -> Void)?

    func body(content: Content) -> some View {
        content.accessibilityActions {
            if isEnabled {
                if let onReact { Button("添加表情回应", action: onReact) }
                ForEach(actions.map(\.title), id: \.self) { title in
                    Button(title) { actions.first { $0.title == title }?.run() }
                }
            }
        }
    }
}

// MARK: Overlay

struct MessageActionOverlay<Bubble: View>: View {
    let pressed: PressedMessage
    let isUser: Bool
    let currentReactions: [String]
    let showsReactions: Bool
    let actions: [MessageAction]
    let onReact: (String) -> Void
    let onMoreReactions: () -> Void
    let onDismiss: () -> Void
    @ViewBuilder let bubble: () -> Bubble

    @Environment(\.colorScheme) private var colorScheme
    @State private var appeared = false

    private let gap: CGFloat = 10
    private let barHeight: CGFloat = 54
    private let rowHeight: CGFloat = 48
    private let menuWidth: CGFloat = 214
    private let edge: CGFloat = 16

    private var palette: NaiwaPalette { NaiwaPalette(colorScheme) }

    /// 6 leading + 44 per emoji + 2 between, then 4 + 36 (+) + 8 trailing.
    private static var barContentWidth: CGFloat {
        let n = CGFloat(ReactionPalette.quick.count)
        return 6 + n * 44 + (n - 1) * 2 + 4 + 36 + 8
    }

    var body: some View {
        GeometryReader { geo in
            let layout = computeLayout(screen: geo.size)

            ZStack(alignment: .topLeading) {
                scrim
                    .onTapGesture { dismiss() }

                if showsReactions {
                    // Wider than the screen it scrolls, leaving the last emoji peeking out (as in Muse).
                    let barWidth = min(geo.size.width - edge * 2, Self.barContentWidth)
                    reactionBar
                        .frame(width: barWidth)
                        .offset(x: isUser ? geo.size.width - edge - barWidth : edge, y: layout.bubbleTop - gap - barHeight)
                        .scaleEffect(appeared ? 1 : 0.5, anchor: isUser ? .bottomTrailing : .bottomLeading)
                        .opacity(appeared ? 1 : 0)
                }

                bubble()
                    .frame(width: pressed.frame.width, height: layout.bubbleHeight, alignment: .top)
                    .clipped()
                    .mask(alignment: .top) {
                        // A clipped tall reply fades out at the bottom instead of cutting hard.
                        LinearGradient(
                            stops: [.init(color: .black, location: 0), .init(color: .black, location: layout.isClipped ? 0.82 : 1), .init(color: layout.isClipped ? .clear : .black, location: 1)],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    }
                    .allowsHitTesting(false)
                    .scaleEffect(appeared ? 1.02 : 1)
                    .shadow(color: .black.opacity(appeared ? (palette.isDark ? 0.5 : 0.16) : 0), radius: 22, x: 0, y: 10)
                    .offset(x: pressed.frame.minX, y: appeared ? layout.bubbleTop : pressed.frame.minY)

                menu
                    .frame(width: menuWidth)
                    .offset(
                        x: isUser ? pressed.frame.maxX - menuWidth : pressed.frame.minX,
                        y: layout.bubbleTop + layout.bubbleHeight + gap
                    )
                    .scaleEffect(appeared ? 1 : 0.6, anchor: isUser ? .topTrailing : .topLeading)
                    .opacity(appeared ? 1 : 0)
            }
            .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
        }
        .ignoresSafeArea()
        .onAppear {
            withAnimation(.spring(response: 0.38, dampingFraction: 0.78)) { appeared = true }
        }
    }

    // MARK: Layout

    private struct Layout {
        let bubbleTop: CGFloat
        let bubbleHeight: CGFloat
        let isClipped: Bool
    }

    private func computeLayout(screen: CGSize) -> Layout {
        let insets = Self.windowSafeArea
        let minTop = insets.top + 12
        let maxBottom = screen.height - insets.bottom - 12
        let above = showsReactions ? barHeight + gap : 0
        let below = gap + CGFloat(actions.count) * rowHeight + 12

        let maxBubble = max(80, maxBottom - minTop - above - below)
        let height = min(pressed.frame.height, maxBubble)

        var top = pressed.frame.minY
        top = min(top, maxBottom - below - height)   // room for the menu below
        top = max(top, minTop + above)               // room for the bar above
        return Layout(bubbleTop: top, bubbleHeight: height, isClipped: height < pressed.frame.height - 1)
    }

    private static var windowSafeArea: UIEdgeInsets {
        UIApplication.shared.connectedScenes
            .compactMap { ($0 as? UIWindowScene)?.keyWindow }
            .first?.safeAreaInsets ?? UIEdgeInsets(top: 59, left: 0, bottom: 34, right: 0)
    }

    // MARK: Pieces

    private var scrim: some View {
        ZStack {
            Rectangle().fill(.ultraThinMaterial)
            Color.black.opacity(palette.isDark ? 0.45 : 0.18)
        }
        .opacity(appeared ? 1 : 0)
        .ignoresSafeArea()
    }

    private var reactionBar: some View {
        HStack(spacing: 4) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 2) {
                    ForEach(Array(ReactionPalette.quick.enumerated()), id: \.element) { index, emoji in
                        Button {
                            Haptic.select.play()
                            dismiss { onReact(emoji) }
                        } label: {
                            Text(emoji)
                                .font(.system(size: 28))
                                .frame(width: 44, height: 44)
                                .background {
                                    if currentReactions.contains(emoji) {
                                        Circle().fill(palette.isDark ? Color.white.opacity(0.18) : Color.black.opacity(0.08))
                                    }
                                }
                        }
                        .buttonStyle(EmojiPressStyle())
                        .scaleEffect(appeared ? 1 : 0.3)
                        .animation(
                            .spring(response: 0.36, dampingFraction: 0.6).delay(0.03 + Double(index) * 0.025),
                            value: appeared
                        )
                        .accessibilityLabel("回应 \(emoji)")
                    }
                }
                .padding(.leading, 6)
            }

            Button {
                dismiss { onMoreReactions() }
            } label: {
                Image(systemName: "plus")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(palette.softInk)
                    .frame(width: 36, height: 36)
                    .background(Circle().fill(palette.subtleFill))
            }
            .buttonStyle(EmojiPressStyle())
            .padding(.trailing, 8)
            .accessibilityLabel("更多表情")
        }
        .frame(height: barHeight)
        .modifier(GlassShape(shape: Capsule(), colorScheme: colorScheme))
    }

    private var menu: some View {
        VStack(spacing: 0) {
            ForEach(actions) { action in
                Button {
                    dismiss { action.run() }
                } label: {
                    HStack(spacing: 14) {
                        Image(systemName: action.systemImage)
                            .font(.system(size: 17, weight: .regular))
                            .frame(width: 22)
                        Text(action.title)
                            .font(.system(size: 16.5))
                        Spacer(minLength: 0)
                    }
                    .foregroundStyle(palette.ink)
                    .padding(.horizontal, 18)
                    .frame(height: rowHeight)
                    .contentShape(Rectangle())
                }
                .buttonStyle(MenuRowStyle())
            }
        }
        .padding(.vertical, 6)
        .modifier(GlassShape(shape: RoundedRectangle(cornerRadius: 24, style: .continuous), colorScheme: colorScheme))
    }

    private func dismiss(then action: (() -> Void)? = nil) {
        withAnimation(.spring(response: 0.3, dampingFraction: 0.9)) { appeared = false }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.22) {
            onDismiss()
            action?()
        }
    }
}

private struct EmojiPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 1.25 : 1)
            .animation(.spring(response: 0.22, dampingFraction: 0.55), value: configuration.isPressed)
    }
}

private struct MenuRowStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(Color.primary.opacity(configuration.isPressed ? 0.08 : 0))
    }
}

/// Liquid Glass on iOS 26, frosted material before.
struct GlassShape<S: InsettableShape>: ViewModifier {
    let shape: S
    let colorScheme: ColorScheme

    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content
                .glassEffect(.regular, in: shape)
                .contentShape(shape)
        } else {
            content
                .background(shape.fill(.regularMaterial))
                .overlay(shape.strokeBorder(colorScheme == .dark ? Color.white.opacity(0.12) : Color.black.opacity(0.06), lineWidth: 0.8))
                .clipShape(shape)
                .shadow(color: .black.opacity(colorScheme == .dark ? 0.4 : 0.12), radius: 18, x: 0, y: 8)
        }
    }
}

// MARK: - Reaction pill on a bubble

/// The reactions pinned to a bubble's bottom corner: one small chip holding every emoji, ringed in
/// the canvas colour so it looks cut out of the bubble edge (Muse / iMessage style).
struct ReactionBadge: View {
    let emojis: [String]
    let fill: Color
    let ring: Color

    var body: some View {
        HStack(spacing: 2) {
            ForEach(emojis, id: \.self) { emoji in
                Text(emoji)
                    .font(.system(size: 17))
                    .transition(.scale(scale: 0.3).combined(with: .opacity))
            }
        }
        .padding(.horizontal, emojis.count > 1 ? 9 : 0)
        .frame(minWidth: 34, minHeight: 34)
        .background(Capsule().fill(fill))
        .overlay(Capsule().stroke(ring, lineWidth: 3))
        .animation(.spring(response: 0.35, dampingFraction: 0.6), value: emojis)
        .allowsHitTesting(false)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("回应 \(emojis.joined(separator: " "))")
    }
}

// MARK: - Full emoji picker ("+")

struct ReactionPickerSheet: View {
    let current: [String]
    let onPick: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    private var palette: NaiwaPalette { NaiwaPalette(colorScheme) }

    private let columns = Array(repeating: GridItem(.flexible(), spacing: 4), count: 6)

    var body: some View {
        NavigationStack {
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 22) {
                    ForEach(ReactionPalette.sections, id: \.title) { section in
                        VStack(alignment: .leading, spacing: 8) {
                            Text(section.title)
                                .font(.system(size: 13, weight: .semibold))
                                .tracking(1)
                                .foregroundStyle(palette.softInk)
                                .padding(.leading, 6)
                            LazyVGrid(columns: columns, spacing: 4) {
                                ForEach(section.emoji, id: \.self) { emoji in
                                    Button {
                                        Haptic.select.play()
                                        onPick(emoji)
                                        dismiss()
                                    } label: {
                                        Text(emoji)
                                            .font(.system(size: 32))
                                            .frame(maxWidth: .infinity)
                                            .frame(height: 54)
                                            .background(
                                                RoundedRectangle(cornerRadius: 16, style: .continuous)
                                                    .fill(current.contains(emoji) ? palette.subtleFill : Color.clear)
                                            )
                                    }
                                    .buttonStyle(EmojiPressStyle())
                                }
                            }
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
            }
            .background(palette.canvas.ignoresSafeArea())
            .navigationTitle("回应")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { dismiss() }
                }
            }
        }
    }
}

// MARK: - Select text ("选择")

struct SelectableTextSheet: View {
    let text: String
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        NavigationStack {
            SelectableTextView(text: text, textColor: UIColor(NaiwaPalette(colorScheme).ink))
                .padding(.horizontal, 12)
                .background(NaiwaPalette(colorScheme).canvas.ignoresSafeArea())
                .navigationTitle("选择文字")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("完成") { dismiss() }
                    }
                }
        }
    }
}

private struct SelectableTextView: UIViewRepresentable {
    let text: String
    let textColor: UIColor

    func makeUIView(context: Context) -> UITextView {
        let view = UITextView()
        view.isEditable = false
        view.isSelectable = true
        view.backgroundColor = .clear
        view.textContainerInset = UIEdgeInsets(top: 16, left: 4, bottom: 32, right: 4)
        view.dataDetectorTypes = [.link]
        return view
    }

    func updateUIView(_ view: UITextView, context: Context) {
        let style = NSMutableParagraphStyle()
        style.lineSpacing = 5
        view.attributedText = NSAttributedString(string: text, attributes: [
            .font: UIFont.systemFont(ofSize: 17),
            .foregroundColor: textColor,
            .paragraphStyle: style,
        ])
    }
}

// MARK: - Share ("分享")

enum ShareSheet {
    static func present(_ text: String) {
        guard let root = UIApplication.shared.connectedScenes
            .compactMap({ ($0 as? UIWindowScene)?.keyWindow })
            .first?.rootViewController else { return }
        var top = root
        while let presented = top.presentedViewController { top = presented }
        let vc = UIActivityViewController(activityItems: [text], applicationActivities: nil)
        vc.popoverPresentationController?.sourceView = top.view
        top.present(vc, animated: true)
    }
}

// MARK: - Quoted replies ("回复")

enum MessageQuote {
    /// The `> …` line prepended to a message that replies to another one.
    static func block(for message: ChatMessage) -> String {
        "> \(snippet(of: message.isUser ? split(message.content).body : ReplyParts.parse(message.content).plainText, limit: 60))\n\n"
    }

    static func snippet(of text: String, limit: Int) -> String {
        let plain = text
            .replacingOccurrences(of: #"[#*`>_~]|\[([^\]]*)\]\([^)]*\)"#, with: "$1", options: .regularExpression)
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
        return plain.count > limit ? String(plain.prefix(limit)) + "…" : plain
    }

    /// Splits a leading `> quote` paragraph from the message body.
    static func split(_ content: String) -> (quote: String?, body: String) {
        guard content.hasPrefix("> "), let range = content.range(of: "\n\n") else { return (nil, content) }
        let quote = content[..<range.lowerBound]
            .split(separator: "\n")
            .map { $0.hasPrefix("> ") ? String($0.dropFirst(2)) : String($0) }
            .joined(separator: " ")
        return (quote, String(content[range.upperBound...]))
    }
}
