import SwiftUI

extension View {
    /// Hold-to-talk gesture: press and hold to record, slide up to cancel, release to send (recognition continues inside the sent bubble).
    func holdToTalk(
        voice: VoiceInput,
        isEnabled: Bool = true,
        onClip: @escaping (VoiceClip) -> Void
    ) -> some View {
        modifier(HoldToTalkModifier(voice: voice, isEnabled: isEnabled, onClip: onClip))
    }
}

private struct HoldToTalkModifier: ViewModifier {
    let voice: VoiceInput
    let isEnabled: Bool
    let onClip: (VoiceClip) -> Void

    @GestureState private var isHolding = false
    @State private var frame: CGRect = .zero

    private let cancelDistance: CGFloat = 40

    func body(content: Content) -> some View {
        content
            .gesture(
                LongPressGesture(minimumDuration: 0.12)
                    .sequenced(before: DragGesture(minimumDistance: 0, coordinateSpace: .global))
                    .updating($isHolding) { value, state, _ in
                        guard case .second(true, _) = value else { return }
                        state = true
                    }
                    .onChanged { value in
                        guard case .second(true, let drag) = value, voice.isActive else { return }
                        let cancelling = (drag?.translation.height ?? 0) < -cancelDistance
                        if voice.isCancelling != cancelling {
                            voice.isCancelling = cancelling
                        }
                    },
                including: isEnabled ? .all : .subviews
            )
            .onChange(of: isHolding) { _, holding in
                if holding {
                    voice.start(frame: frame)
                } else {
                    (voice.isCancelling ? Haptic.recordCancel : Haptic.recordSend).play()
                    Task {
                        if let clip = await voice.finish() {
                            onClip(clip)
                        }
                    }
                }
            }
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame = $0 }
            .haptic(.recordStart, trigger: isHolding) { _, holding in holding }
            .haptic(.select, trigger: voice.isCancelling)
    }
}

/// Rising breathing glow, live animated white waveform, and cancel hint.
struct VoiceOverlay: View {
    let voice: VoiceInput

    private var isShown: Bool {
        voice.isListening || voice.error != nil
    }

    private var showsTranscript: Bool {
        voice.isListening && voice.error == nil && !voice.transcript.isEmpty
    }

    private var tint: Color {
        if voice.error != nil { return Color.black.opacity(0.75) }
        // Blue while listening, red once a swipe up will cancel (red reads as 取消).
        return voice.isCancelling ? Color(hex: 0xFF6B57) : Color(hex: 0x3A7BFF)
    }

    private var hint: String {
        if let error = voice.error { return error }
        return voice.isCancelling ? String(localized: "松开取消") : String(localized: "松开发送 · 上滑取消")
    }

    var body: some View {
        GeometryReader { proxy in
            let bounds = proxy.frame(in: .global)
            let input = voice.inputFrame.isEmpty
                ? CGRect(x: bounds.minX + 16, y: bounds.maxY - 84, width: bounds.width - 32, height: 50)
                : voice.inputFrame.offsetBy(dx: -bounds.minX, dy: -bounds.minY)

            if isShown {
                ZStack(alignment: .top) {
                    VoiceGlowView(level: voice.error == nil && !voice.isCancelling ? voice.level : 0, tint: tint)
                        .frame(height: max(280, proxy.size.height - input.midY + 230))
                        .frame(maxHeight: .infinity, alignment: .bottom)
                        .transition(.opacity)

                    Text(hint)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.white)
                        .shadow(color: tint.opacity(0.55), radius: 6)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 32)
                        .frame(width: proxy.size.width)
                        .contentTransition(.opacity)
                        .alignmentGuide(.top) { $0[.bottom] - (input.midY - 46) }
                        .transition(.move(edge: .bottom).combined(with: .opacity))

                    // Live Doubao transcript: the latest words stay visible, older ones scroll off the top.
                    if showsTranscript {
                        Text(voice.transcript)
                            .font(.system(size: 17, weight: .regular))
                            .foregroundStyle(.white)
                            .shadow(color: tint.opacity(0.45), radius: 6)
                            .lineLimit(3)
                            .truncationMode(.head)
                            .multilineTextAlignment(.center)
                            .lineSpacing(3)
                            .padding(.horizontal, 32)
                            .frame(width: proxy.size.width)
                            .alignmentGuide(.top) { $0[.bottom] - (input.midY - 46 - 30) }
                            .transition(.opacity)
                    }

                    VoiceWaveformView(level: voice.level, isMuted: voice.isCancelling || voice.error != nil)
                        .frame(width: max(input.width - 36, 120), height: 32)
                        .position(x: input.midX, y: input.midY)
                        .transition(.opacity)
                }
                .frame(width: proxy.size.width, height: proxy.size.height)
            }
        }
        .ignoresSafeArea()
        .animation(.snappy(duration: 0.18), value: isShown)
        .animation(.snappy(duration: 0.12), value: voice.isCancelling)
        .animation(.snappy(duration: 0.2), value: voice.error)
        .animation(.easeOut(duration: 0.25), value: showsTranscript)
        .allowsHitTesting(false)
    }
}

private struct VoiceGlowView: View {
    let level: Double
    let tint: Color

    var body: some View {
        TimelineView(.animation) { timeline in
            let t = timeline.date.timeIntervalSinceReferenceDate
            GeometryReader { proxy in
                let w = proxy.size.width
                let h = proxy.size.height
                let lift = 1 + 0.35 * level + 0.04 * sin(t * 1.6)
                ZStack {
                    LinearGradient(
                        stops: [
                            .init(color: tint.opacity(0), location: 0),
                            .init(color: tint.opacity(0.85), location: 0.45),
                            .init(color: tint, location: 1),
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    ZStack {
                        Ellipse()
                            .fill(tint.opacity(0.85))
                            .frame(width: w * 0.95, height: h * 1.1 * lift)
                            .position(x: w * (0.3 + 0.1 * sin(t * 0.7)), y: h)
                        Ellipse()
                            .fill(tint)
                            .frame(width: w * 1.05, height: h * 1.25 * lift)
                            .position(x: w * (0.72 + 0.1 * sin(t * 0.55 + 1.4)), y: h)
                        Ellipse()
                            .fill(Color.white.opacity(0.22))
                            .frame(width: w * 0.7, height: h * 0.9 * lift)
                            .position(x: w * (0.5 + 0.18 * sin(t * 0.9 + 2.6)), y: h * 1.05)
                    }
                    .blur(radius: 36)
                }
            }
        }
        .mask(
            LinearGradient(
                stops: [
                    .init(color: .clear, location: 0),
                    .init(color: .black.opacity(0.95), location: 0.3),
                    .init(color: .black, location: 1),
                ],
                startPoint: .top,
                endPoint: .bottom
            )
        )
        .animation(.smooth(duration: 0.3), value: tint)
    }
}

private struct VoiceWaveformView: View {
    let level: Double
    let isMuted: Bool

    var body: some View {
        TimelineView(.animation) { timeline in
            let t = timeline.date.timeIntervalSinceReferenceDate
            Canvas { context, size in
                let barWidth: CGFloat = 2.5
                let step: CGFloat = 5
                let count = max(Int((size.width - barWidth) / step) + 1, 1)
                let start = (size.width - CGFloat(count - 1) * step - barWidth) / 2
                for i in 0..<count {
                    let p = count > 1 ? Double(i) / Double(count - 1) : 0.5
                    let shape = sin(p * .pi)
                    let wobble = 0.5 + 0.25 * sin(t * 9 + Double(i) * 0.55) + 0.25 * sin(t * 5.3 - Double(i) * 0.31)
                    let height = isMuted ? 4 : 4 + (size.height - 4) * min(level * 1.4, 1) * shape * (0.3 + 0.7 * wobble)
                    let bar = CGRect(x: start + CGFloat(i) * step, y: (size.height - height) / 2, width: barWidth, height: height)
                    let fade = min(1, p * 8, (1 - p) * 8)
                    context.fill(Path(roundedRect: bar, cornerRadius: barWidth / 2), with: .color(.white.opacity(0.35 + 0.65 * fade)))
                }
            }
        }
    }
}

// MARK: - Above the tab bar

extension View {
    /// Draws `content` in a transparent window over the whole app, the native tab bar included.
    /// Touches pass through unless `interactive` (e.g. while a message menu is open).
    /// Uses global coordinates, so frames measured `.global` in the app line up.
    func windowOverlay<Overlay: View>(interactive: Bool, @ViewBuilder content: @escaping () -> Overlay) -> some View {
        background(WindowOverlayHost(interactive: interactive, content: content))
    }
}

private struct WindowOverlayHost<Overlay: View>: UIViewRepresentable {
    let interactive: Bool
    let content: () -> Overlay

    final class Coordinator {
        var window: UIWindow?
        var host: UIHostingController<AnyView>?
    }

    final class Anchor: UIView {
        var onWindow: ((UIWindow?) -> Void)?
        override func didMoveToWindow() {
            super.didMoveToWindow()
            onWindow?(window)
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> Anchor {
        let view = Anchor()
        view.isUserInteractionEnabled = false
        view.backgroundColor = .clear
        return view
    }

    func updateUIView(_ view: Anchor, context: Context) {
        let coordinator = context.coordinator
        let root = AnyView(content().environment(\.colorScheme, context.environment.colorScheme))
        let interactive = interactive
        view.onWindow = { window in
            guard let scene = window?.windowScene else {
                coordinator.window?.isHidden = true
                return
            }
            install(in: scene, root: root, interactive: interactive, coordinator: coordinator)
        }
        if let scene = view.window?.windowScene {
            install(in: scene, root: root, interactive: interactive, coordinator: coordinator)
        }
    }

    private func install(in scene: UIWindowScene, root: AnyView, interactive: Bool, coordinator: Coordinator) {
        if let host = coordinator.host, let window = coordinator.window, window.windowScene === scene {
            host.rootView = root
        } else {
            let host = UIHostingController(rootView: root)
            host.view.backgroundColor = .clear
            let window = UIWindow(windowScene: scene)
            window.windowLevel = .normal + 1
            window.backgroundColor = .clear
            window.rootViewController = host
            coordinator.host = host
            coordinator.window = window
        }
        coordinator.window?.isUserInteractionEnabled = interactive
        coordinator.window?.isHidden = false
    }

    static func dismantleUIView(_ view: Anchor, coordinator: Coordinator) {
        coordinator.window?.isHidden = true
        coordinator.window = nil
        coordinator.host = nil
    }
}
