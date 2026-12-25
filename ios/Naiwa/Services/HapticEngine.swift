import CoreHaptics
import SwiftUI
import UIKit

// MARK: - Vocabulary

/// Which way a card left the deck. Each direction has its own feel:
/// `.right` (去做 / like) lands firm and bright, `.left` (知道了 / skip) is a soft flick,
/// `.up` (少推这类 / mute) is a falling double, `.down` matches `.left`.
enum HapticDirection: Hashable, Sendable { case left, right, up, down }

/// The app's haptic vocabulary. Pick by *meaning*, not by strength:
///
/// Touch
/// - `tap`: a plain button did its thing (open, send, start).
/// - `select`: moved between options (tabs, chips, segmented, picker rows). Crisp, tiny.
/// - `press` / `release`: finger down / up on a physical-feeling button (`HapticButtonStyle`).
/// - `toggleOn` / `toggleOff`: rising vs falling two-step click.
/// - `thud`: destructive or stopping (delete, forget, disconnect, clear).
/// - `undo`: something came back (撤销). Soft reverse.
///
/// Gestures
/// - `swipeThreshold`: dragging crossed the commit point (a detent you can feel). Fire on crossing *into* the armed state only.
/// - `swipeCancel`: released before the threshold, card springs back. Very soft.
/// - `swipeCommit(direction)`: the card flew off.
/// - `pullRefresh`: pull-to-refresh armed / started.
///
/// Outcomes
/// - `success`: Duolingo "correct": a rising two-tap. Booked, saved, imported, step done.
/// - `checkOff`: ticking a checklist item. Crisp click with a bright tick; lighter than `success`.
/// - `celebrate`: ~0.65 s build → hit → shimmer tail. Reserve for big wins: 空间生成完成, 订好了, a space reaches 100 %.
/// - `warning`: needs you (approval waiting). Two even knocks.
/// - `error`: Duolingo "wrong": a dull, soft, low buzz. Never harsh.
///
/// Ambient (rate-limited, dropped while a bigger haptic is playing)
/// - `tick`: generic progress / stream tick.
/// - `progress(fraction)`: a fill tick whose weight rises with `fraction` (0...1), for progress bars filling up.
/// - `streamStart`: the agent started answering (soft swell). Once per reply.
/// - `messageArrived`: a new agent bubble landed. Barely there.
/// - `cardLanded`: one GenUI block snapped into place (use staggered via `withHapticSequence`).
///
/// Voice
/// - `recordStart` / `recordSend` / `recordCancel`: hold-to-talk lifecycle.
enum Haptic: Hashable, Sendable {
    case tap, select, tabSwitch, press, release, toggleOn, toggleOff, thud, undo
    case swipeThreshold, swipeCancel, swipeCommit(HapticDirection), pullRefresh
    case success, checkOff, celebrate, warning, error
    case tick, progress(Double), streamStart, messageArrived, cardLanded
    case recordStart, recordSend, recordCancel

    /// Fire it. `Haptic.success.play()`.
    @MainActor func play() { HapticEngine.shared.play(self) }
}

// MARK: - Engine

/// Prewarmed Core Haptics engine with a UIFeedbackGenerator fallback.
///
/// - Honors the in-app switch (`UserDefaults` key `HapticEngine.enabledKey`, default on) and the
///   system "System Haptics" switch (Core Haptics and the feedback generators both go silent on their own).
/// - Silent when the app is not active.
/// - Reduce Motion turns `celebrate` into `success`.
/// - Ambient haptics are rate-limited and dropped while a stronger pattern is still playing,
///   so streaming text / fast-arriving cards never turn into a constant buzz.
@MainActor
final class HapticEngine {
    static let shared = HapticEngine()
    static let enabledKey = "haptics.enabled"

    /// In-app switch. Bind with `@AppStorage(HapticEngine.enabledKey) var haptics = true`.
    var isEnabled: Bool {
        get { UserDefaults.standard.object(forKey: Self.enabledKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: Self.enabledKey) }
    }

    private let supportsCore = CHHapticEngine.capabilitiesForHardware().supportsHaptics
    private var engine: CHHapticEngine?
    private var engineRunning = false
    private var players: [String: CHHapticPatternPlayer] = [:]
    private var lastFired: [String: CFTimeInterval] = [:]
    private var busyUntil: CFTimeInterval = 0
    private var busyPriority = 0
    private var observers: [NSObjectProtocol] = []

    private let lightGen = UIImpactFeedbackGenerator(style: .light)
    private let mediumGen = UIImpactFeedbackGenerator(style: .medium)
    private let heavyGen = UIImpactFeedbackGenerator(style: .heavy)
    private let softGen = UIImpactFeedbackGenerator(style: .soft)
    private let rigidGen = UIImpactFeedbackGenerator(style: .rigid)
    private let selectionGen = UISelectionFeedbackGenerator()
    private let notifyGen = UINotificationFeedbackGenerator()

    private init() {
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { HapticEngine.shared.prewarm() }
        })
        observers.append(center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { HapticEngine.shared.sleep() }
        })
    }

    /// Start the engine and build the common players so the first haptic has no latency.
    /// Call once at launch (e.g. `.task { HapticEngine.shared.prewarm() }` on the root view). Safe to call repeatedly.
    func prewarm() {
        guard isEnabled else { return }
        [lightGen, mediumGen, softGen, rigidGen].forEach { $0.prepare() }
        selectionGen.prepare(); notifyGen.prepare()
        guard supportsCore else { return }
        if engine == nil { makeEngine() }
        startEngine()
        for h in [Haptic.tap, .select, .press, .release, .success, .messageArrived, .cardLanded, .swipeThreshold] {
            _ = player(for: h)
        }
    }

    /// Play a haptic. Cheap to call from anywhere on the main actor; it decides whether it should actually fire.
    func play(_ haptic: Haptic) {
        guard isEnabled, UIApplication.shared.applicationState == .active else { return }
        var haptic = haptic
        if haptic == .celebrate, UIAccessibility.isReduceMotionEnabled { haptic = .success }

        let spec = haptic.spec
        let now = CACurrentMediaTime()
        // A lighter haptic never interrupts a heavier one that is still playing.
        if now < busyUntil, spec.priority < busyPriority { return }
        // Per-kind rate limit (streams, fast cards, rapid selection changes).
        if let last = lastFired[haptic.rateKey], now - last < spec.minInterval { return }
        lastFired[haptic.rateKey] = now
        busyUntil = now + spec.duration
        busyPriority = spec.priority

        if supportsCore, playCore(haptic) { return }
        playFallback(spec.fallback)
    }

    /// Fire the same haptic `count` times, `interval` apart (bypasses the per-kind limit for the sequence itself).
    func playSequence(_ haptic: Haptic, count: Int, interval: TimeInterval = 0.08) {
        guard count > 0 else { return }
        for i in 0..<count {
            DispatchQueue.main.asyncAfter(deadline: .now() + interval * Double(i)) {
                self.lastFired[haptic.rateKey] = nil
                self.play(haptic)
            }
        }
    }

    // MARK: Core Haptics

    private func makeEngine() {
        do {
            let engine = try CHHapticEngine()
            engine.playsHapticsOnly = true            // never touches the audio session (hold-to-talk keeps recording)
            engine.isAutoShutdownEnabled = false      // we stop it ourselves in the background
            engine.stoppedHandler = { _ in
                Task { @MainActor in HapticEngine.shared.engineRunning = false }
            }
            engine.resetHandler = {
                Task { @MainActor in
                    let s = HapticEngine.shared
                    s.players.removeAll()
                    s.engineRunning = false
                    s.startEngine()
                }
            }
            self.engine = engine
        } catch {
            engine = nil
        }
    }

    private func startEngine() {
        guard let engine, !engineRunning else { return }
        do { try engine.start(); engineRunning = true } catch { engineRunning = false }
    }

    private func sleep() {
        engine?.stop(completionHandler: nil)
        engineRunning = false
        players.removeAll()
    }

    private func player(for haptic: Haptic) -> CHHapticPatternPlayer? {
        let key = haptic.cacheKey
        if let p = players[key] { return p }
        guard let engine, let pattern = try? haptic.spec.pattern() else { return nil }
        guard let p = try? engine.makePlayer(with: pattern) else { return nil }
        players[key] = p
        return p
    }

    private func playCore(_ haptic: Haptic) -> Bool {
        if engine == nil { makeEngine() }
        startEngine()
        guard engineRunning, let player = player(for: haptic) else { return false }
        do {
            try player.start(atTime: CHHapticTimeImmediate)
            return true
        } catch {
            // The engine may have been stopped under us; rebuild once.
            players.removeAll()
            engineRunning = false
            startEngine()
            guard let retry = self.player(for: haptic) else { return false }
            return (try? retry.start(atTime: CHHapticTimeImmediate)) != nil
        }
    }

    // MARK: Fallback

    private func playFallback(_ steps: [Fallback]) {
        for step in steps {
            let fire: @MainActor @Sendable () -> Void = { [self] in
                switch step.kind {
                case .light: lightGen.impactOccurred(intensity: step.intensity)
                case .medium: mediumGen.impactOccurred(intensity: step.intensity)
                case .heavy: heavyGen.impactOccurred(intensity: step.intensity)
                case .soft: softGen.impactOccurred(intensity: step.intensity)
                case .rigid: rigidGen.impactOccurred(intensity: step.intensity)
                case .selection: selectionGen.selectionChanged()
                case .success: notifyGen.notificationOccurred(.success)
                case .warning: notifyGen.notificationOccurred(.warning)
                case .error: notifyGen.notificationOccurred(.error)
                }
            }
            if step.delay <= 0 { fire() } else { DispatchQueue.main.asyncAfter(deadline: .now() + step.delay) { fire() } }
        }
    }
}

// MARK: - Pattern specs

private struct Fallback {
    enum Kind { case light, medium, heavy, soft, rigid, selection, success, warning, error }
    var delay: TimeInterval = 0
    var kind: Kind
    var intensity: CGFloat = 1
}

/// A sharp click (transient) or a short buzz (continuous, optionally ramped).
private struct Beat {
    var time: TimeInterval
    var intensity: Float
    var sharpness: Float
    var duration: TimeInterval = 0              // 0 = transient
    var rampTo: Float? = nil                    // continuous only: intensity at the end
}

private func T(_ t: TimeInterval, _ i: Float, _ s: Float) -> Beat { Beat(time: t, intensity: i, sharpness: s) }
private func C(_ t: TimeInterval, _ d: TimeInterval, _ i: Float, _ s: Float, to: Float? = nil) -> Beat {
    Beat(time: t, intensity: i, sharpness: s, duration: d, rampTo: to)
}

private struct HapticSpec {
    var beats: [Beat]
    var fallback: [Fallback]
    /// 0 ambient, 1 touch, 2 outcome, 3 celebration.
    var priority: Int
    /// Minimum seconds between two of this kind.
    var minInterval: TimeInterval = 0.03

    var duration: TimeInterval { beats.map { $0.time + max($0.duration, 0.02) }.max() ?? 0 }

    func pattern() throws -> CHHapticPattern {
        var events: [CHHapticEvent] = []
        var curves: [CHHapticParameterCurve] = []
        for b in beats {
            let params = [
                CHHapticEventParameter(parameterID: .hapticIntensity, value: b.intensity),
                CHHapticEventParameter(parameterID: .hapticSharpness, value: b.sharpness),
            ]
            if b.duration > 0 {
                events.append(CHHapticEvent(eventType: .hapticContinuous, parameters: params, relativeTime: b.time, duration: b.duration))
                if let to = b.rampTo, b.intensity > 0 {
                    // Intensity control is a multiplier on the event's own intensity.
                    curves.append(CHHapticParameterCurve(
                        parameterID: .hapticIntensityControl,
                        controlPoints: [
                            .init(relativeTime: 0, value: 1),
                            .init(relativeTime: b.duration, value: max(0, min(1, to / b.intensity))),
                        ],
                        relativeTime: b.time))
                }
            } else {
                events.append(CHHapticEvent(eventType: .hapticTransient, parameters: params, relativeTime: b.time))
            }
        }
        return try CHHapticPattern(events: events, parameterCurves: curves)
    }
}

private extension Double {
    var clamped01: Double { Swift.max(0, Swift.min(1, self)) }
}

private extension Haptic {
    var rateKey: String {
        switch self {
        case .swipeCommit: "swipeCommit"
        case .progress: "progress"
        default: cacheKey
        }
    }

    var cacheKey: String {
        switch self {
        case .swipeCommit(let d): "swipeCommit.\(d)"
        case .progress(let f): "progress.\(Int((max(0, min(1, f)) * 10).rounded()))"
        default: String(describing: self)
        }
    }

    var spec: HapticSpec {
        switch self {
        // Touch
        case .tap:
            HapticSpec(beats: [T(0, 0.6, 0.55)], fallback: [.init(kind: .light)], priority: 1)
        case .select:
            HapticSpec(beats: [T(0, 0.42, 0.9)], fallback: [.init(kind: .selection)], priority: 0, minInterval: 0.035)
        case .tabSwitch:
            // Top-level tab: a clear, crisp click, firmer than a selection tick.
            HapticSpec(beats: [T(0, 0.6, 0.7)], fallback: [.init(kind: .light, intensity: 0.9)], priority: 1, minInterval: 0.05)
        case .press:
            // Finger down: soft, a little dull, like a key starting to travel.
            HapticSpec(beats: [T(0, 0.45, 0.3)], fallback: [.init(kind: .soft, intensity: 0.6)], priority: 0, minInterval: 0.05)
        case .release:
            // Finger up: crisp click, the key bottoms out.
            HapticSpec(beats: [T(0, 0.7, 0.75)], fallback: [.init(kind: .rigid, intensity: 0.7)], priority: 1, minInterval: 0.05)
        case .toggleOn:
            HapticSpec(beats: [T(0, 0.45, 0.45), T(0.055, 0.8, 0.85)],
                       fallback: [.init(kind: .light, intensity: 0.6), .init(delay: 0.055, kind: .rigid, intensity: 0.8)], priority: 1)
        case .toggleOff:
            HapticSpec(beats: [T(0, 0.65, 0.6), T(0.055, 0.35, 0.25)],
                       fallback: [.init(kind: .light, intensity: 0.8), .init(delay: 0.055, kind: .soft, intensity: 0.4)], priority: 1)
        case .thud:
            HapticSpec(beats: [T(0, 0.9, 0.2), C(0.005, 0.07, 0.4, 0.1, to: 0.05)],
                       fallback: [.init(kind: .medium)], priority: 1)
        case .undo:
            HapticSpec(beats: [T(0, 0.35, 0.4), T(0.07, 0.6, 0.65)],
                       fallback: [.init(kind: .soft, intensity: 0.5), .init(delay: 0.07, kind: .light)], priority: 1)

        // Gestures
        case .swipeThreshold:
            // A detent: very sharp, short, mid weight.
            HapticSpec(beats: [T(0, 0.62, 0.95)], fallback: [.init(kind: .rigid, intensity: 0.6)], priority: 1, minInterval: 0.15)
        case .swipeCancel:
            HapticSpec(beats: [T(0, 0.28, 0.2)], fallback: [.init(kind: .soft, intensity: 0.35)], priority: 0, minInterval: 0.15)
        case .swipeCommit(let d):
            switch d {
            case .right:
                // A short whoosh, then a firm, bright landing.
                HapticSpec(beats: [C(0, 0.07, 0.15, 0.3, to: 0.45), T(0.07, 0.9, 0.7)],
                           fallback: [.init(kind: .medium)], priority: 1, minInterval: 0.1)
            case .left, .down:
                HapticSpec(beats: [C(0, 0.06, 0.12, 0.25, to: 0.35), T(0.06, 0.6, 0.4)],
                           fallback: [.init(kind: .light)], priority: 1, minInterval: 0.1)
            case .up:
                // 少推这类: a falling double, "less of this".
                HapticSpec(beats: [T(0, 0.7, 0.6), T(0.08, 0.38, 0.25)],
                           fallback: [.init(kind: .medium, intensity: 0.8), .init(delay: 0.08, kind: .soft, intensity: 0.4)],
                           priority: 1, minInterval: 0.1)
            }
        case .pullRefresh:
            HapticSpec(beats: [T(0, 0.55, 0.7)], fallback: [.init(kind: .light)], priority: 1, minInterval: 0.8)

        // Outcomes
        case .success:
            // Duolingo "correct": two taps, the second higher and brighter.
            HapticSpec(beats: [T(0, 0.55, 0.45), T(0.09, 1.0, 0.85)],
                       fallback: [.init(kind: .success)], priority: 2, minInterval: 0.25)
        case .checkOff:
            HapticSpec(beats: [T(0, 0.65, 0.7), T(0.045, 0.4, 1.0)],
                       fallback: [.init(kind: .rigid, intensity: 0.8), .init(delay: 0.045, kind: .light, intensity: 0.4)],
                       priority: 1, minInterval: 0.08)
        case .celebrate:
            // ~0.65 s: a rising drum roll (rumble + accelerating taps) → a big hit → a bright tail that fades out.
            HapticSpec(beats: [
                C(0, 0.26, 0.15, 0.25, to: 0.55),
                T(0.00, 0.30, 0.40), T(0.10, 0.42, 0.50), T(0.17, 0.55, 0.60), T(0.22, 0.68, 0.70),
                T(0.28, 1.00, 0.85),
                C(0.28, 0.12, 0.5, 0.2, to: 0.05),
                T(0.42, 0.55, 1.0), T(0.50, 0.38, 1.0), T(0.58, 0.24, 1.0), T(0.65, 0.14, 1.0),
            ], fallback: [
                .init(kind: .soft, intensity: 0.4), .init(delay: 0.12, kind: .light, intensity: 0.6),
                .init(delay: 0.22, kind: .light, intensity: 0.8), .init(delay: 0.28, kind: .success),
                .init(delay: 0.46, kind: .rigid, intensity: 0.4), .init(delay: 0.58, kind: .rigid, intensity: 0.25),
            ], priority: 3, minInterval: 1.0)
        case .warning:
            HapticSpec(beats: [T(0, 0.7, 0.4), T(0.14, 0.7, 0.4)],
                       fallback: [.init(kind: .warning)], priority: 2, minInterval: 0.5)
        case .error:
            // Duolingo "wrong": dull, soft, low. A thump with a short fading buzz, then a weaker second.
            HapticSpec(beats: [T(0, 0.7, 0.15), C(0, 0.16, 0.5, 0.05, to: 0.1), T(0.13, 0.45, 0.1)],
                       fallback: [.init(kind: .error)], priority: 2, minInterval: 0.5)

        // Ambient
        case .tick:
            HapticSpec(beats: [T(0, 0.28, 0.95)], fallback: [.init(kind: .selection)], priority: 0, minInterval: 0.09)
        case .progress(let f):
            HapticSpec(beats: [T(0, 0.25 + 0.5 * Float(f.clamped01), 0.5 + 0.5 * Float(f.clamped01))],
                       fallback: [.init(kind: .light, intensity: CGFloat(0.35 + 0.5 * f.clamped01))], priority: 0, minInterval: 0.06)
        case .streamStart:
            HapticSpec(beats: [C(0, 0.14, 0.05, 0.2, to: 0.3)], fallback: [.init(kind: .soft, intensity: 0.35)],
                       priority: 0, minInterval: 1.5)
        case .messageArrived:
            HapticSpec(beats: [T(0, 0.38, 0.3), T(0.05, 0.18, 0.6)], fallback: [.init(kind: .soft, intensity: 0.5)],
                       priority: 0, minInterval: 0.6)
        case .cardLanded:
            // A soft "thunk" as a block snaps in.
            HapticSpec(beats: [T(0, 0.5, 0.45), C(0.005, 0.04, 0.22, 0.1, to: 0)],
                       fallback: [.init(kind: .soft, intensity: 0.6)], priority: 0, minInterval: 0.06)

        // Voice
        case .recordStart:
            HapticSpec(beats: [C(0, 0.09, 0.2, 0.3, to: 0.6), T(0.09, 0.8, 0.6)],
                       fallback: [.init(kind: .medium)], priority: 1, minInterval: 0.3)
        case .recordSend:
            HapticSpec(beats: [T(0, 0.75, 0.8), T(0.06, 0.3, 1.0)],
                       fallback: [.init(kind: .rigid, intensity: 0.8)], priority: 1, minInterval: 0.3)
        case .recordCancel:
            HapticSpec(beats: [T(0, 0.55, 0.3), T(0.09, 0.3, 0.15)],
                       fallback: [.init(kind: .soft, intensity: 0.6), .init(delay: 0.09, kind: .soft, intensity: 0.3)],
                       priority: 1, minInterval: 0.3)
        }
    }
}

// MARK: - SwiftUI conveniences

extension View {
    /// Play `haptic` whenever `trigger` changes. `.haptic(.select, trigger: tab)`.
    func haptic<T: Equatable>(_ haptic: Haptic, trigger: T) -> some View {
        onChange(of: trigger) { _, _ in HapticEngine.shared.play(haptic) }
    }

    /// Play `haptic` when `trigger` changes and `condition(old, new)` holds.
    /// `.haptic(.swipeThreshold, trigger: armed) { _, new in new != nil }`.
    func haptic<T: Equatable>(_ haptic: Haptic, trigger: T, when condition: @escaping (T, T) -> Bool) -> some View {
        onChange(of: trigger) { old, new in if condition(old, new) { HapticEngine.shared.play(haptic) } }
    }

    /// Choose the haptic from the change (return nil for none).
    /// `.haptic(trigger: isOn) { _, on in on ? .toggleOn : .toggleOff }`.
    func haptic<T: Equatable>(trigger: T, _ pick: @escaping (T, T) -> Haptic?) -> some View {
        onChange(of: trigger) { old, new in if let h = pick(old, new) { HapticEngine.shared.play(h) } }
    }
}

/// A physical-feeling button: soft `press` on finger down, crisp `release` on finger up, with a small squish.
/// Duolingo-style. Use for primary / sticker buttons; leave list rows and nav links alone.
/// Note: `release` also plays if the finger slides off and cancels. Keep it on buttons, not in fast-scrolling rows.
struct HapticButtonStyle: ButtonStyle {
    var scale: CGFloat = 0.96
    var press: Haptic? = .press
    var release: Haptic? = .release

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? scale : 1)
            .animation(.spring(response: 0.22, dampingFraction: 0.6), value: configuration.isPressed)
            .onChange(of: configuration.isPressed) { _, pressed in
                if let h = pressed ? press : release { HapticEngine.shared.play(h) }
            }
    }
}

extension ButtonStyle where Self == HapticButtonStyle {
    /// `.buttonStyle(.haptic)`
    static var haptic: HapticButtonStyle { HapticButtonStyle() }
}

/// Assemble `count` things one by one: each step runs inside `animation` and plays `haptic`, `stagger` apart.
/// Great for GenUI blocks landing or checklist rows appearing.
///
///     await withHapticSequence(count: blocks.count) { i in shown.append(blocks[i]) }
///     Haptic.celebrate.play()
@MainActor
func withHapticSequence(
    count: Int,
    stagger: TimeInterval = 0.09,
    haptic: Haptic = .cardLanded,
    animation: Animation? = .spring(response: 0.42, dampingFraction: 0.78),
    _ step: (Int) -> Void
) async {
    guard count > 0 else { return }
    for i in 0..<count {
        if i > 0 { try? await Task.sleep(for: .seconds(stagger)) }
        if Task.isCancelled { return }
        withAnimation(animation) { step(i) }
        HapticEngine.shared.play(haptic)
    }
}
