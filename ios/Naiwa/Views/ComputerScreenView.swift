import SwiftUI
import UIKit

// MARK: - Full screen live view + takeover

/// The task's browser, full screen, like an in-app browser. The Mac's browser is a phone sized to this very
/// screen, so its page shows 1:1: taps, swipes and the iPhone keyboard work on it directly when the user has it.
struct ComputerScreenView: View {
    @Bindable var store: AgentStore
    let taskID: String
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase

    @State private var frame: UIImage?
    @State private var meta: LiveFrameMeta?
    @State private var etag: String?
    @State private var closed = false
    @State private var handingBack = false
    /// Bumped after input, so the next frame comes right away instead of on the next tick.
    @State private var nudge = 0
    /// The finger's drag, shown on the current picture right away (points); cleared by the next frame.
    @State private var drag: CGSize = .zero
    @State private var swiping = false
    @State private var lastTap: Date = .distantPast
    @State private var ripples: [Ripple] = []
    @State private var choosing: Choice?
    @State private var keyboard = KeyboardState()
    @State private var keyboardHeight: CGFloat = 0
    @State private var pageFrame: CGRect = .zero
    @State private var sentViewport: CGSize?
    @State private var sawTakeoverFrame = false
    @State private var queue = InputQueue()
    @State private var doneCount = 0

    private var computer: TaskComputer? { store.task(taskID)?.computer }
    private var isYours: Bool { (computer?.needsYou ?? false) && !closed }
    /// Frames from the bridge (phone pages). Without meta it's an older computer's whole desktop.
    private var isLive: Bool { meta?.viewport != nil }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            VStack(spacing: 0) {
                topBar
                pageArea
                bottomBar
            }
            .ignoresSafeArea(.keyboard)

            // Rides on the keyboard: what's being typed, into which field.
            VStack {
                Spacer()
                if keyboard.active && isYours {
                    ComposeStrip(keyboard: keyboard, onEdit: typeEdit, onDeleteEmpty: { sendKey("backspace") }, onReturn: { sendKey("enter") }) {
                        keyboard.active = false
                    }
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
        }
        .preferredColorScheme(.dark)
        .animation(.spring(response: 0.4, dampingFraction: 0.85), value: isYours)
        .animation(.spring(response: 0.3, dampingFraction: 0.9), value: keyboard.active)
        .sensoryFeedback(.success, trigger: doneCount)
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillChangeFrameNotification)) { note in
            guard let end = note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect else { return }
            let screen = UIScreen.main.bounds.height
            withAnimation(.easeOut(duration: 0.25)) { keyboardHeight = max(0, screen - end.minY) }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
            withAnimation(.easeOut(duration: 0.25)) { keyboardHeight = 0 }
        }
        .onChange(of: meta) { old, new in focusChanged(from: old?.focus, to: new?.focus) }
        .onChange(of: isYours) { _, yours in
            if !yours { keyboard.active = false }
        }
        .sheet(item: $choosing) { choice in
            ChoicePicker(choice: choice) { index in
                choosing = nil
                send(["type": "choose", "x": choice.x, "y": choice.y, "index": index])
            }
            .presentationDetents([.medium, .large])
        }
        .task(id: "\(scenePhase == .active)-\(nudge)") {
            guard scenePhase == .active else { return }
            if nudge > 0 { try? await Task.sleep(for: .milliseconds(250)) }
            while !Task.isCancelled && !closed {
                if !swiping { await fetchFrame() }
                try? await Task.sleep(for: .seconds(isYours ? 0.35 : 1.0))
            }
        }
    }

    // MARK: Frames

    private func fetchFrame() async {
        switch await store.screenFrame(taskID, etag: etag) {
        case .image(let image, let newMeta, let newEtag)?:
            guard !swiping else { return }
            frame = image
            meta = newMeta
            etag = newEtag
            drag = .zero
        case .unchanged(let newMeta)?:
            if newMeta != meta { meta = newMeta }
            // A swipe that didn't move the page (already at the top): let the picture settle back.
            if !swiping && drag != .zero { withAnimation(.spring(response: 0.3)) { drag = .zero } }
        case .closed?:
            withAnimation { closed = true }
            keyboard.active = false
        case nil:
            break
        }
    }

    /// Raises the keyboard when a tap lands in a field (or the agent handed over with a code field waiting),
    /// lowers it when the page lets go of focus, and starts fresh when focus moves to another field.
    private func focusChanged(from old: LiveFrameMeta.Focus?, to new: LiveFrameMeta.Focus?) {
        guard isYours else { return }
        let firstLook = !sawTakeoverFrame
        sawTakeoverFrame = true
        guard let new else {
            if keyboard.active && Date().timeIntervalSince(lastTap) > 0.8 { keyboard.active = false }
            return
        }
        if old?.kind != new.kind || old?.label != new.label || old?.rect?.prefix(2) != new.rect?.prefix(2) {
            keyboard.field = new
            keyboard.resetToken += 1
        }
        let tappedIn = Date().timeIntervalSince(lastTap) < 3
        if !keyboard.active && (tappedIn || (firstLook && new.kind == "code")) {
            keyboard.field = new
            keyboard.active = true
        }
    }

    // MARK: Layout

    private var topBar: some View {
        HStack(spacing: 10) {
            Button {
                dismiss()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 34, height: 34)
                    .background(Circle().fill(.white.opacity(0.14)))
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("关闭")

            VStack(spacing: 1) {
                HStack(spacing: 4) {
                    if meta?.isSecure == true {
                        Image(systemName: "lock.fill").font(.system(size: 10, weight: .semibold))
                    }
                    Text(meta?.host ?? store.task(taskID)?.title ?? String(localized: "Mac 的浏览器"))
                        .font(.system(size: 14, weight: .semibold))
                        .lineLimit(1)
                }
                .foregroundStyle(.white)
                if let title = meta?.title, !title.isEmpty {
                    Text(title)
                        .font(.system(size: 11))
                        .foregroundStyle(.white.opacity(0.55))
                        .lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity)

            HStack(spacing: 6) {
                Circle().fill(isYours ? StickerTheme.naiwaYellow : closed ? Color.gray : Color(hex: 0xFF453A)).frame(width: 7, height: 7)
                Text(closed ? "已关闭" : isYours ? "你在操作" : "Naiwa 在操作")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.85))
                    .lineLimit(1)
                    .fixedSize()
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(Capsule().fill(.white.opacity(0.12)))
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .overlay(alignment: .bottom) {
            if meta?.loading == true && !closed { LoadingLine() }
        }
    }

    private var pageArea: some View {
        GeometryReader { geo in
            ZStack(alignment: .top) {
                if let frame {
                    if isLive {
                        livePage(frame, size: geo.size)
                    } else {
                        Image(uiImage: frame)
                            .resizable()
                            .scaledToFit()
                            .frame(width: geo.size.width, height: geo.size.height)
                            .contentShape(Rectangle())
                            .onTapGesture(coordinateSpace: .local) { p in legacyTap(p, in: geo.size, image: frame) }
                    }
                } else if !closed {
                    ProgressView().tint(.white).frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                ForEach(ripples) { RippleView(ripple: $0) }
                if closed { closedNotice.frame(maxWidth: .infinity, maxHeight: .infinity) }
            }
            .frame(width: geo.size.width, height: geo.size.height, alignment: .top)
            .clipped()
            .onAppear { pageFrame = geo.frame(in: .global) }
            .onChange(of: geo.size) { _, _ in pageFrame = geo.frame(in: .global) }
            // The page takes this exact size, so its page shows 1:1.
            .task(id: "\(Int(geo.size.width))x\(Int(geo.size.height))-\(isLive)") {
                await sendViewport(geo.size)
            }
        }
    }

    /// Page points per CSS pixel (1 once the viewport matches this screen).
    private func pageScale(_ width: CGFloat) -> CGFloat {
        guard let vw = meta?.viewport?.first, vw > 0 else { return 1 }
        return width / vw
    }

    /// How far the page slides up so the field being typed in stays above the keyboard.
    private var keyboardLift: CGFloat {
        guard keyboard.active, keyboardHeight > 0, let rect = meta?.focus?.rect, rect.count == 4 else { return 0 }
        let scale = pageScale(pageFrame.width)
        let fieldBottom = pageFrame.minY + CGFloat(rect[1] + rect[3]) * scale
        let visibleBottom = UIScreen.main.bounds.height - keyboardHeight - ComposeStrip.height - 12
        return max(0, fieldBottom - visibleBottom)
    }

    private func livePage(_ image: UIImage, size: CGSize) -> some View {
        let height = image.size.height / max(image.size.width, 1) * size.width
        let lift = keyboardLift
        return Image(uiImage: image)
            .resizable()
            .interpolation(.high)
            .frame(width: size.width, height: height)
            .offset(x: drag.width, y: drag.height - lift)
            .animation(.easeOut(duration: 0.25), value: lift)
            .frame(width: size.width, height: size.height, alignment: .top)
            .contentShape(Rectangle())
            .gesture(swipeGesture(size: size, lift: lift), including: isYours ? .all : .none)
            .simultaneousGesture(tapGesture(size: size, lift: lift), including: isYours ? .all : .none)
    }

    private func tapGesture(size: CGSize, lift: CGFloat) -> some Gesture {
        SpatialTapGesture(coordinateSpace: .local).onEnded { value in
            let scale = pageScale(size.width)
            let p = CGPoint(x: value.location.x / scale, y: (value.location.y + lift) / scale)
            Haptics.tap()
            lastTap = Date()
            addRipple(at: value.location)
            tap(at: p)
        }
    }

    private func swipeGesture(size: CGSize, lift: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 10, coordinateSpace: .local)
            .onChanged { value in
                // Vertical pages mostly: follow the finger, sideways only when it clearly means it.
                let t = value.translation
                drag = abs(t.width) > abs(t.height) * 1.5 ? CGSize(width: t.width, height: 0) : CGSize(width: 0, height: t.height)
            }
            .onEnded { value in
                let scale = pageScale(size.width)
                let horizontal = drag.width != 0
                let t = value.translation
                let v = value.velocity
                let body: [String: Any] = [
                    "type": "swipe",
                    "x": value.startLocation.x / scale,
                    "y": (value.startLocation.y + lift) / scale,
                    "dx": horizontal ? t.width / scale : 0,
                    "dy": horizontal ? 0 : t.height / scale,
                    "velocity": (horizontal ? abs(v.width) : abs(v.height)) / scale,
                ]
                swiping = true
                queue.enqueue {
                    _ = try? await store.client.computerInput(taskID: taskID, body)
                    swiping = false
                    nudge += 1
                }
            }
    }

    private func legacyTap(_ p: CGPoint, in size: CGSize, image: UIImage) {
        guard isYours, image.size.width > 0 else { return }
        let fit = min(size.width / image.size.width, size.height / image.size.height)
        let origin = CGPoint(x: (size.width - image.size.width * fit) / 2, y: (size.height - image.size.height * fit) / 2)
        let px = CGPoint(x: (p.x - origin.x) / fit, y: (p.y - origin.y) / fit)
        guard px.x >= 0, px.y >= 0, px.x <= image.size.width, px.y <= image.size.height else { return }
        Haptics.tap()
        addRipple(at: p)
        send(["type": "tap", "x": px.x, "y": px.y])
    }

    @ViewBuilder
    private var bottomBar: some View {
        if isYours {
            VStack(spacing: 10) {
                if let reason = computer?.takeoverReason {
                    Text(reason)
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(.white)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: .infinity)
                }
                HStack(spacing: 8) {
                    toolButton("chevron.backward", label: String(localized: "后退"), enabled: isLive && meta?.canGoBack == true) { send(["type": "back"]) }
                    toolButton("arrow.clockwise", label: String(localized: "刷新"), enabled: isLive) { send(["type": "reload"]) }
                    toolButton(keyboard.active ? "keyboard.chevron.compact.down" : "keyboard", label: String(localized: "键盘"), enabled: true) {
                        if !keyboard.active { keyboard.field = meta?.focus ?? keyboard.field }
                        keyboard.active.toggle()
                    }
                    Button {
                        handBack()
                    } label: {
                        HStack(spacing: 6) {
                            if handingBack { ProgressView().tint(.black) } else { Image(systemName: "checkmark") }
                            Text(handingBack ? "保存登录…" : "好了，交还")
                        }
                        .font(.system(size: 15.5, weight: .semibold))
                        .foregroundStyle(Color(hex: 0x1C1B1F))
                        .frame(maxWidth: .infinity)
                        .frame(height: 44)
                        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(StickerTheme.naiwaYellow))
                    }
                    .disabled(handingBack)
                    .layoutPriority(1)
                }
            }
            .padding(.horizontal, 14)
            .padding(.top, 12)
            .padding(.bottom, 6)
            .background(Color(hex: 0x1B1B1E).ignoresSafeArea(edges: .bottom))
            .transition(.move(edge: .bottom).combined(with: .opacity))
        } else if !closed {
            Text("Naiwa 正在操作，这里只能看")
                .font(.system(size: 13))
                .foregroundStyle(.white.opacity(0.55))
                .padding(.vertical, 12)
        }
    }

    private func toolButton(_ symbol: String, label: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button {
            Haptics.select()
            action()
        } label: {
            Image(systemName: symbol)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(.white.opacity(enabled ? 1 : 0.3))
                .frame(width: 44, height: 44)
                .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(.white.opacity(0.1)))
        }
        .disabled(!enabled)
        .accessibilityLabel(label)
    }

    private var closedNotice: some View {
        VStack(spacing: 10) {
            Image(systemName: "power")
                .font(.system(size: 26, weight: .medium))
                .foregroundStyle(.white.opacity(0.7))
            Text("任务结束，浏览器已经关了")
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(.white)
            Text("登录留在你的 Mac 上，下次任务还能用")
                .font(.system(size: 12.5))
                .foregroundStyle(.white.opacity(0.55))
        }
        .padding(24)
        .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(.black.opacity(0.7)))
    }

    // MARK: Input

    private func addRipple(at point: CGPoint) {
        let ripple = Ripple(point: point)
        ripples.append(ripple)
        Task {
            try? await Task.sleep(for: .milliseconds(500))
            ripples.removeAll { $0.id == ripple.id }
        }
    }

    private func tap(at p: CGPoint) {
        queue.enqueue {
            if store.isDemo { return }
            do {
                let result = try await store.client.computerInput(taskID: taskID, ["type": "tap", "x": p.x, "y": p.y])
                if let select = result.select {
                    choosing = Choice(x: p.x, y: p.y, select: select)
                }
            } catch {
                store.bannerNotice = error.localizedDescription
            }
            nudge += 1
        }
    }

    /// The keyboard's change to what's typed: delete `deletions` characters, then insert `insert`.
    private func typeEdit(deletions: Int, insert: String) {
        if deletions > 0 { send(["type": "key", "key": "backspace", "count": deletions]) }
        if !insert.isEmpty { send(["type": "text", "text": insert]) }
    }

    private func sendKey(_ key: String) {
        send(["type": "key", "key": key])
    }

    /// In order: typing must land as typed.
    private func send(_ body: [String: Any]) {
        queue.enqueue {
            if store.isDemo { return }
            do {
                try await store.client.computerInput(taskID: taskID, body)
            } catch {
                store.bannerNotice = error.localizedDescription
            }
            nudge += 1
        }
    }

    private func sendViewport(_ size: CGSize) async {
        guard isLive, !closed, size.width > 100, size.height > 200, keyboardHeight == 0 else { return }
        let target = CGSize(width: size.width.rounded(), height: size.height.rounded())
        guard sentViewport != target else { return }
        // Settle first: the bottom bar animates in and out.
        try? await Task.sleep(for: .milliseconds(400))
        guard !Task.isCancelled else { return }
        sentViewport = target
        if store.isDemo { return }
        _ = try? await store.client.computerInput(taskID: taskID, ["type": "viewport", "width": target.width, "height": target.height])
        nudge += 1
    }

    private func handBack() {
        keyboard.active = false
        handingBack = true
        Task {
            let ok = await store.handBackComputer(taskID)
            handingBack = false
            if ok {
                doneCount += 1
                try? await Task.sleep(for: .milliseconds(250))
                dismiss()
            }
        }
    }
}

// MARK: - Pieces

/// Sends one request after another, in the order they were made.
@MainActor
private final class InputQueue {
    private var tail: Task<Void, Never>?

    func enqueue(_ op: @escaping @MainActor () async -> Void) {
        let previous = tail
        tail = Task { @MainActor in
            await previous?.value
            await op()
        }
    }
}

@Observable
private final class KeyboardState {
    var active = false
    /// The page field being typed into (decides the keyboard: digits, password, SMS code…).
    var field: LiveFrameMeta.Focus?
    /// Bumped when focus moves to another field: start from an empty line.
    var resetToken = 0
}

private struct Ripple: Identifiable {
    let id = UUID()
    let point: CGPoint
}

private struct RippleView: View {
    let ripple: Ripple
    @State private var on = false

    var body: some View {
        Circle()
            .fill(StickerTheme.naiwaYellow.opacity(0.35))
            .overlay(Circle().strokeBorder(StickerTheme.naiwaYellow, lineWidth: 2))
            .frame(width: 32, height: 32)
            .scaleEffect(on ? 1.6 : 0.4)
            .opacity(on ? 0 : 1)
            .position(ripple.point)
            .allowsHitTesting(false)
            .onAppear { withAnimation(.easeOut(duration: 0.45)) { on = true } }
    }
}

private struct LoadingLine: View {
    @State private var phase = false

    var body: some View {
        GeometryReader { geo in
            Capsule()
                .fill(StickerTheme.naiwaYellow)
                .frame(width: geo.size.width * 0.3, height: 2)
                .offset(x: phase ? geo.size.width : -geo.size.width * 0.3)
                .onAppear { withAnimation(.easeInOut(duration: 1.1).repeatForever(autoreverses: false)) { phase = true } }
        }
        .frame(height: 2)
        .allowsHitTesting(false)
    }
}

private struct Choice: Identifiable {
    let id = UUID()
    let x: Double
    let y: Double
    let select: LiveSelect
}

/// The options of a <select> on the page, as a native list.
private struct ChoicePicker: View {
    let choice: Choice
    let onPick: (Int) -> Void

    var body: some View {
        NavigationStack {
            List(Array(choice.select.options.enumerated()), id: \.offset) { index, option in
                Button {
                    Haptics.select()
                    onPick(index)
                } label: {
                    HStack {
                        Text(option.isEmpty ? "—" : option).foregroundStyle(.primary)
                        Spacer()
                        if index == choice.select.selected {
                            Image(systemName: "checkmark").foregroundStyle(StickerTheme.naiwaYellow)
                        }
                    }
                }
            }
            .navigationTitle("选择")
            .navigationBarTitleDisplayMode(.inline)
        }
    }
}

/// The line above the keyboard: which field is being typed into, and what's typed (pinyin and all) before it
/// goes to the page. Its text field is a proxy: every committed change is sent as backspaces + new text.
private struct ComposeStrip: View {
    static let height: CGFloat = 56

    let keyboard: KeyboardState
    let onEdit: (Int, String) -> Void
    let onDeleteEmpty: () -> Void
    let onReturn: () -> Void
    let onDone: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            ProxyField(keyboard: keyboard, onEdit: onEdit, onDeleteEmpty: onDeleteEmpty, onReturn: onReturn)
                .frame(height: 40)
                .padding(.horizontal, 12)
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(.white.opacity(0.1)))
            Button("完成", action: onDone)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(StickerTheme.naiwaYellow)
        }
        .padding(.horizontal, 12)
        .frame(height: Self.height)
        .background(Color(hex: 0x1B1B1E))
    }
}

private struct ProxyField: UIViewRepresentable {
    let keyboard: KeyboardState
    let onEdit: (Int, String) -> Void
    let onDeleteEmpty: () -> Void
    let onReturn: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> Field {
        let field = Field()
        field.textColor = .white
        field.tintColor = UIColor(StickerTheme.naiwaYellow)
        field.font = .systemFont(ofSize: 16)
        field.delegate = context.coordinator
        field.addTarget(context.coordinator, action: #selector(Coordinator.changed(_:)), for: .editingChanged)
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return field
    }

    func updateUIView(_ field: Field, context: Context) {
        let c = context.coordinator
        c.onEdit = onEdit
        c.onReturn = onReturn
        field.onDeleteEmpty = onDeleteEmpty
        if c.resetToken != keyboard.resetToken {
            c.resetToken = keyboard.resetToken
            field.text = ""
            c.sent = ""
        }
        let kind = keyboard.field?.kind ?? "text"
        if c.kind != kind {
            c.kind = kind
            Self.apply(kind, to: field)
            field.text = ""
            c.sent = ""
            if field.isFirstResponder { field.reloadInputViews() }
        }
        let label = keyboard.field?.label.flatMap { $0.isEmpty ? nil : $0 } ?? String(localized: "打字到网页里")
        field.attributedPlaceholder = NSAttributedString(string: label, attributes: [.foregroundColor: UIColor.white.withAlphaComponent(0.4)])
        if keyboard.active && !field.isFirstResponder {
            DispatchQueue.main.async { field.becomeFirstResponder() }
        }
    }

    static func dismantleUIView(_ field: Field, coordinator: Coordinator) {
        field.resignFirstResponder()
    }

    /// The keyboard that suits the page's field. SMS codes and saved passwords autofill as on any iPhone form.
    private static func apply(_ kind: String, to field: UITextField) {
        field.isSecureTextEntry = kind == "password"
        field.autocorrectionType = kind == "text" || kind == "multiline" || kind == "search" ? .default : .no
        field.autocapitalizationType = .none
        field.spellCheckingType = .no
        field.returnKeyType = kind == "search" ? .search : kind == "multiline" ? .default : .go
        switch kind {
        case "password":
            field.keyboardType = .asciiCapable
            field.textContentType = .password
        case "code":
            field.keyboardType = .asciiCapable
            field.textContentType = .oneTimeCode
        case "tel":
            field.keyboardType = .phonePad
            field.textContentType = .telephoneNumber
        case "email":
            field.keyboardType = .emailAddress
            field.textContentType = .emailAddress
        case "number":
            field.keyboardType = .decimalPad
            field.textContentType = nil
        default:
            field.keyboardType = .default
            field.textContentType = nil
        }
    }

    final class Field: UITextField {
        var onDeleteEmpty: (() -> Void)?

        override func deleteBackward() {
            // Nothing typed here yet: the page field may still have text of its own.
            if (text ?? "").isEmpty { onDeleteEmpty?() }
            super.deleteBackward()
        }
    }

    final class Coordinator: NSObject, UITextFieldDelegate {
        var onEdit: (Int, String) -> Void = { _, _ in }
        var onReturn: () -> Void = {}
        var sent = ""
        var kind: String?
        var resetToken = -1

        @objc func changed(_ field: UITextField) {
            // Pinyin still being composed stays here until a character is chosen.
            guard field.markedTextRange == nil else { return }
            let now = field.text ?? ""
            guard now != sent else { return }
            let old = Array(sent)
            let new = Array(now)
            var common = 0
            while common < old.count, common < new.count, old[common] == new[common] { common += 1 }
            onEdit(old.count - common, String(new[common...]))
            sent = now
        }

        func textFieldShouldReturn(_ textField: UITextField) -> Bool {
            onReturn()
            return false
        }
    }
}
