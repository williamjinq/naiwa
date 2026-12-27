import AVFoundation
import SwiftUI
import UIKit

/// Pair with a Mac: scan the code it shows, or type the address and code.
struct PairSheet: View {
    enum Mode: String, Identifiable { case scan, manual; var id: String { rawValue } }

    @Bindable var store: AgentStore
    @State var mode: Mode
    @State private var link = MacLink.shared
    @State private var address = ""
    @State private var code = ""
    @State private var error: String?
    /// The last QR text handled, so a code that failed isn't retried every frame.
    @State private var lastScan = ""
    @State private var work: Task<Void, Never>?
    @FocusState private var focus: Field?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme

    private enum Field { case address, code }
    private var palette: NaiwaPalette { NaiwaPalette(scheme) }

    var body: some View {
        NavigationStack {
            Group {
                if mode == .scan { scanPage } else { manualPage }
            }
            .background(palette.canvas.ignoresSafeArea())
            .navigationTitle(mode == .scan ? "扫码配对" : "手动输入")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .primaryAction) {
                    Button(mode == .scan ? "手动输入" : "扫码") {
                        error = nil
                        lastScan = ""
                        withAnimation(.snappy) { mode = mode == .scan ? .manual : .scan }
                    }
                    .disabled(link.isPairing)
                }
            }
        }
        .tint(palette.ink)
        .interactiveDismissDisabled(link.isPairing)
        .sensoryFeedback(.error, trigger: error) { _, new in new != nil }
        .onDisappear { work?.cancel() }
    }

    private var scanPage: some View {
        ScrollView {
            VStack(spacing: 20) {
                QRScanner { text in scanned(text) }
                    .aspectRatio(1, contentMode: .fit)
                    .clipShape(.rect(cornerRadius: 28, style: .continuous))
                    .overlay {
                        if link.isPairing {
                            RoundedRectangle(cornerRadius: 28, style: .continuous).fill(.black.opacity(0.6))
                            VStack(spacing: 10) {
                                ProgressView().tint(.white)
                                Text("正在连接你的 Mac…").font(.subheadline.weight(.semibold)).foregroundStyle(.white)
                            }
                        }
                    }
                status
                VStack(alignment: .leading, spacing: 10) {
                    Text("二维码在哪里").font(.headline).foregroundStyle(palette.ink)
                    Text("在 Mac 的终端里运行下面这行，屏幕上就会出现二维码。")
                        .font(.subheadline).foregroundStyle(palette.softInk)
                    CommandLineCard(command: "naiwa pair")
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(20)
        }
    }

    private var manualPage: some View {
        Form {
            Section {
                TextField("地址", text: $address, prompt: Text(verbatim: "mac-mini.local"))
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .focused($focus, equals: .address)
                    .submitLabel(.next)
                    .onSubmit { focus = .code }
                TextField("配对码", text: $code)
                    .textInputAutocapitalization(.characters)
                    .autocorrectionDisabled()
                    .font(.body.monospaced())
                    .focused($focus, equals: .code)
                    .submitLabel(.go)
                    .onSubmit(submit)
            } footer: {
                Text("在 Mac 的终端运行 naiwa pair，地址和配对码会和二维码一起显示。不写端口就用 \(String(MacAddress.port))。")
            }
            Section {
                Button(action: submit) {
                    HStack {
                        Text(link.isPairing ? "正在连接你的 Mac…" : "配对").fontWeight(.semibold)
                        Spacer()
                        if link.isPairing { ProgressView() }
                    }
                }
                .disabled(link.isPairing || address.isEmpty || code.isEmpty)
            } footer: {
                if let error { Text(error).foregroundStyle(.red) }
            }
        }
        .scrollContentBackground(.hidden)
        .onAppear { focus = .address }
    }

    @ViewBuilder private var status: some View {
        if let error {
            Text(error)
                .font(.subheadline)
                .foregroundStyle(.red)
                .frame(maxWidth: .infinity, alignment: .leading)
        } else if link.isPairing {
            Text("系统询问「查找本地网络上的设备」时，请点「允许」。")
                .font(.subheadline)
                .foregroundStyle(palette.softInk)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func scanned(_ text: String) {
        guard !link.isPairing, text != lastScan else { return }
        lastScan = text
        guard let invite = PairInvite(text: text) else {
            error = String(localized: "这不是奶蛙的配对码。")
            return
        }
        Haptics.thud()
        start(invite)
    }

    private func submit() {
        guard !link.isPairing, !address.isEmpty else { return }
        // Pasting the whole naiwa://pair link into the address works too.
        guard let invite = PairInvite(text: address) ?? PairInvite(code: code, urls: MacAddress.candidates(typed: address)) else {
            error = String(localized: "地址或配对码不对。地址像 mac-mini.local 或 100.88.1.2；公网地址需要 https。")
            return
        }
        focus = nil
        start(invite)
    }

    private func start(_ invite: PairInvite) {
        error = nil
        work = Task {
            do {
                try await link.pair(invite, store: store)
                guard store.isAuthenticated else { return }
                Haptics.success()
                dismiss()
            } catch is CancellationError {
            } catch { self.error = error.localizedDescription }
        }
    }
}

/// A command to run on the Mac, with a copy button.
struct CommandLineCard: View {
    let command: String
    @State private var copied = false
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let palette = NaiwaPalette(scheme)
        Button {
            UIPasteboard.general.string = command
            Haptics.select()
            copied = true
            Task { try? await Task.sleep(for: .seconds(1.6)); copied = false }
        } label: {
            HStack {
                Text(command).font(.callout.monospaced()).foregroundStyle(palette.ink)
                Spacer()
                Image(systemName: copied ? "checkmark" : "doc.on.doc").foregroundStyle(palette.softInk)
            }
            .padding(.horizontal, 16)
            .frame(minHeight: 48)
            .background(palette.subtleFill, in: .rect(cornerRadius: 14, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(copied ? "已复制" : "复制命令 \(command)")
    }
}

// MARK: - Camera

/// The camera, reporting each QR code it sees; explains itself when there's no camera or permission.
private struct QRScanner: View {
    let onCode: (String) -> Void
    @State private var access = AVCaptureDevice.authorizationStatus(for: .video)
    @Environment(\.scenePhase) private var phase

    private var hasCamera: Bool { AVCaptureDevice.default(for: .video) != nil }

    var body: some View {
        ZStack {
            Color(hex: 0x1C1B1F)
            if !hasCamera {
                message("video.slash", "这台设备没有可用的相机，点右上角「手动输入」。")
            } else {
                switch access {
                case .authorized:
                    CameraPreview(onCode: onCode)
                    RoundedRectangle(cornerRadius: 24, style: .continuous)
                        .strokeBorder(.white.opacity(0.85), lineWidth: 3)
                        .padding(48)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                case .notDetermined:
                    ProgressView().tint(.white)
                default:
                    VStack(spacing: 14) {
                        message("video.slash", "需要相机权限才能扫码。")
                        Button("去设置打开") {
                            if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                        }
                        .buttonStyle(.borderedProminent).tint(.white).foregroundStyle(.black)
                    }
                }
            }
        }
        .task {
            guard hasCamera, access == .notDetermined else { return }
            _ = await AVCaptureDevice.requestAccess(for: .video)
            access = AVCaptureDevice.authorizationStatus(for: .video)
        }
        .onChange(of: phase) { _, _ in access = AVCaptureDevice.authorizationStatus(for: .video) }
    }

    private func message(_ symbol: String, _ text: LocalizedStringKey) -> some View {
        VStack(spacing: 12) {
            Image(systemName: symbol).font(.title)
            Text(text).font(.subheadline).multilineTextAlignment(.center)
        }
        .foregroundStyle(.white.opacity(0.85))
        .padding(28)
    }
}

private struct CameraPreview: UIViewRepresentable {
    let onCode: (String) -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> PreviewView {
        let view = PreviewView()
        view.layer.masksToBounds = true
        view.preview.videoGravity = .resizeAspectFill
        view.preview.session = context.coordinator.session
        context.coordinator.onCode = onCode
        context.coordinator.start()
        return view
    }

    func updateUIView(_: PreviewView, context: Context) { context.coordinator.onCode = onCode }
    static func dismantleUIView(_: PreviewView, coordinator: Coordinator) { coordinator.stop() }

    final class PreviewView: UIView {
        override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
        var preview: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }
    }

    final class Coordinator: NSObject, AVCaptureMetadataOutputObjectsDelegate {
        let session = AVCaptureSession()
        var onCode: ((String) -> Void)?
        private let queue = DispatchQueue(label: "naiwa.qr")

        func start() {
            queue.async { [self] in
                if session.inputs.isEmpty {
                    guard let device = AVCaptureDevice.default(for: .video), let input = try? AVCaptureDeviceInput(device: device),
                          session.canAddInput(input) else { return }
                    let output = AVCaptureMetadataOutput()
                    session.beginConfiguration()
                    session.addInput(input)
                    if session.canAddOutput(output) {
                        session.addOutput(output)
                        output.setMetadataObjectsDelegate(self, queue: .main)
                        if output.availableMetadataObjectTypes.contains(.qr) { output.metadataObjectTypes = [.qr] }
                    }
                    session.commitConfiguration()
                }
                if !session.isRunning { session.startRunning() }
            }
        }

        func stop() { queue.async { [session] in session.stopRunning() } }

        func metadataOutput(_: AVCaptureMetadataOutput, didOutput objects: [AVMetadataObject], from _: AVCaptureConnection) {
            guard let text = objects.lazy.compactMap({ ($0 as? AVMetadataMachineReadableCodeObject)?.stringValue }).first else { return }
            onCode?(text)
        }
    }
}

// MARK: - Links

/// `naiwa://pair` links opened from outside. Asked and answered in system alerts on top of whatever is
/// open: any app or page can open such a link, so it never pairs without a tap here.
@MainActor
enum PairLinkPrompt {
    static func open(_ url: URL, store: AgentStore) {
        guard url.scheme == "naiwa", url.host() == "pair" else { return }
        guard let invite = PairInvite(link: url) else {
            show(String(localized: "配对链接不完整"), String(localized: "在 Mac 上运行 naiwa pair，重新生成一个。"))
            return
        }
        let name = invite.name ?? String(localized: "这台 Mac")
        let address = MacAddress.describe(invite.urls[0]).host
        let message = store.isAuthenticated
            ? String(localized: "现在的连接会断开，之后的消息都发到这台 Mac。\n\(address)")
            : String(localized: "只连接你自己的 Mac。\n\(address)")
        let alert = UIAlertController(title: String(localized: "和「\(name)」配对？"), message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: String(localized: "取消"), style: .cancel))
        alert.addAction(UIAlertAction(title: store.isAuthenticated ? String(localized: "切换") : String(localized: "配对"), style: .default) { _ in
            Task {
                do {
                    try await MacLink.shared.pair(invite, store: store)
                    Haptics.success()
                } catch is CancellationError {
                } catch { show(String(localized: "没有配对成功"), error.localizedDescription) }
            }
        })
        present(alert)
    }

    private static func show(_ title: String, _ message: String) {
        let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: String(localized: "好"), style: .default))
        present(alert)
    }

    private static func present(_ alert: UIAlertController) {
        let window = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows).first(where: \.isKeyWindow)
        var top = window?.rootViewController
        while let next = top?.presentedViewController, !next.isBeingDismissed { top = next }
        top?.present(alert, animated: true)
    }
}
