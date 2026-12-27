@preconcurrency import AVFoundation
import Speech
import SwiftUI

/// Hold-to-talk voice recorder with real-time audio level metering
/// and Apple Speech recognition (supporting Chinese & English automatically).
@MainActor
@Observable
final class VoiceInput {
    private(set) var isActive = false
    private(set) var inputFrame: CGRect = .zero
    private(set) var level: Double = 0
    var isCancelling = false
    private(set) var error: String?
    private(set) var isReleased = false
    /// Live Doubao transcript of the current hold, updated as the user speaks (empty when the
    /// streaming path is unavailable). Show it in the composer / overlay while holding.
    private(set) var transcript = ""

    var isListening: Bool { isActive && !isReleased }

    private var closing = false
    private var deactivating: Task<Void, Never>?
    private var engine: AVAudioEngine?
    private var setup: Task<Void, Never>?
    private var clip: VoiceClipWriter?
    private var stream: VoiceStream?
    private var holdID = 0

    /// Cloud speech-to-text (Doubao Seed-ASR through the Naiwa worker), set by the chat screen.
    /// When it fails (bad connection, server down) the clip is recognized on device instead.
    var cloudTranscribe: ((Data) async throws -> String)?

    func start(frame: CGRect = .zero) {
        guard !isActive || (isReleased && !closing) else { return }
        isActive = true
        isReleased = false
        inputFrame = frame
        level = 0
        isCancelling = false
        error = nil
        transcript = ""
        holdID += 1
        let currentHold = holdID
        setup = Task {
            do {
                try await begin(hold: currentHold)
            } catch {
                guard self.holdID == currentHold else { return }
                self.error = error.localizedDescription
                stream?.cancel()
                stream = nil
                stopAudio()
            }
        }
    }

    /// Ends the hold. Returns the recorded clip right away (recognition happens separately in
    /// `transcribe(_:)`), or nil when the hold was cancelled, too short, or failed to record.
    func finish() async -> VoiceClip? {
        guard isActive, !isReleased else { return nil }

        if engine == nil, error == nil {
            holdID += 1
            stream?.cancel()
            stream = nil
            setup = nil
            isCancelling = false
            isActive = false
            return nil
        }

        let cancelled = isCancelling || error != nil
        if cancelled, error == nil {
            holdID += 1
            setup = nil
            if engine != nil { stopAudio() }
            _ = clip?.close()
            clip = nil
            stream?.cancel()
            stream = nil
            isCancelling = false
            isActive = false
            return nil
        }

        if !cancelled { isReleased = true }

        let currentHold = holdID
        closing = true
        await setup?.value
        stopAudio()
        let recorded = clip?.close()
        clip = nil
        let stream = self.stream
        self.stream = nil
        setup = nil
        closing = false

        if error != nil, self.holdID == currentHold {
            try? await Task.sleep(for: .seconds(1.2))
        }
        if self.holdID == currentHold {
            isActive = false
            error = nil
            isReleased = false
        }

        guard let recorded else {
            stream?.cancel()
            return nil
        }
        guard !cancelled, recorded.seconds > 0.3 else {
            stream?.cancel()
            return nil
        }
        // Doubao already has nearly all of the audio; ask for the final pass right away.
        stream?.end()
        return VoiceClip(pcm: recorded.pcm, stream: stream)
    }

    /// Speech-to-text for a clip returned by `finish()`.
    func transcribe(_ clip: VoiceClip) async -> String? {
        // Streamed live: the final text is usually back within ~0.5 s of release.
        if let stream = clip.stream, let text = await stream.result() {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
        return await transcribe(wav: VoiceClipWriter.wav(pcm: clip.pcm))
    }

    /// Fallback when the live stream failed: the whole clip to Doubao, then Apple's recognizer (which needs a
    /// file, the only time the clip touches the disk).
    private func transcribe(wav: Data) async -> String? {
        if let cloudTranscribe {
            do {
                let text = try await cloudTranscribe(wav).trimmingCharacters(in: .whitespacesAndNewlines)
                return text.isEmpty ? nil : text
            } catch {
                print("[VoiceInput] Doubao transcription failed, using on-device: \(error.localizedDescription)")
            }
        }
        let url = FileManager.default.temporaryDirectory.appending(path: "naiwa-voice-\(UUID().uuidString).wav")
        guard (try? wav.write(to: url)) != nil else { return nil }
        defer { try? FileManager.default.removeItem(at: url) }
        return await OnDeviceVoiceSpeech.transcribe(url: url)
    }

    private func begin(hold: Int) async throws {
        let prompting = AVAudioApplication.shared.recordPermission == .undetermined || OnDeviceVoiceSpeech.isUndetermined
        guard await AVAudioApplication.requestRecordPermission() else {
            throw VoiceInputError.noMicrophone
        }
        if OnDeviceVoiceSpeech.isUndetermined {
            _ = await OnDeviceVoiceSpeech.requestAccess()
        }
        if prompting {
            guard self.holdID == hold else { return }
            self.holdID += 1
            setup = nil
            isCancelling = false
            isActive = false
            return
        }
        guard isActive, self.holdID == hold else { return }

        await deactivating?.value
        guard isActive, self.holdID == hold else { return }

        try await Task.detached(priority: .userInitiated) {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playAndRecord, mode: .spokenAudio, options: [.duckOthers, .defaultToSpeaker, .allowBluetoothHFP])
            try? session.setAllowHapticsAndSystemSoundsDuringRecording(true)
            try session.setActive(true)
        }.value

        guard isActive, self.holdID == hold else {
            if !isActive { stopAudio() }
            return
        }

        let engine = AVAudioEngine()
        let input = engine.inputNode
        let micFormat = input.outputFormat(forBus: 0)
        guard let writer = VoiceClipWriter(from: micFormat) else {
            throw VoiceInputError.recording
        }
        self.clip = writer
        let stream = VoiceStream.open { [weak self] text in
            Task { @MainActor in
                guard let self, self.holdID == hold, self.isActive else { return }
                self.transcript = text
            }
        }
        self.stream = stream
        if let stream { writer.onPCM = { stream.send($0) } }
        input.installTap(onBus: 0, bufferSize: 2048, format: micFormat, block: Self.makeTap(writer: writer, voice: self))
        engine.prepare()
        try engine.start()
        self.engine = engine
    }

    nonisolated private static func makeTap(writer: VoiceClipWriter, voice: VoiceInput) -> AVAudioNodeTapBlock {
        { [weak voice] buffer, _ in
            let level = VoiceClipWriter.level(of: buffer)
            writer.write(buffer)
            Task { @MainActor in voice?.hear(level) }
        }
    }

    private func hear(_ newLevel: Double) {
        guard engine != nil else { return }
        level = newLevel > level ? level * 0.3 + newLevel * 0.7 : level * 0.8 + newLevel * 0.2
    }

    private func stopAudio() {
        engine?.inputNode.removeTap(onBus: 0)
        engine?.stop()
        engine = nil
        level = 0
        deactivating = Task.detached(priority: .utility) {
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
    }
}

/// A finished hold-to-talk recording waiting to be recognized.
struct VoiceClip: Sendable {
    /// The hold's audio as 16 kHz mono s16le PCM, kept in memory (~32 KB a second): recording never needs
    /// free disk space, so a nearly full phone can still talk.
    let pcm: Data
    /// The live Doubao session that heard this clip, if streaming worked.
    var stream: VoiceStream? = nil
}

/// Live Doubao Seed-ASR over the worker's `/api/voice/stream` WebSocket: 16 kHz mono s16le PCM
/// goes up as the user speaks, `{type: partial|final|error, text}` JSON comes back.
final class VoiceStream: @unchecked Sendable {
    private let task: URLSessionWebSocketTask
    private let onPartial: @Sendable (String) -> Void
    private let lock = NSLock()
    private var buffer = Data()
    private var ended = false
    private var finalText: String?
    private var failed = false
    private var waiters: [CheckedContinuation<String?, Never>] = []

    /// nil when there is no signed-in server session to stream to.
    static func open(onPartial: @escaping @Sendable (String) -> Void) -> VoiceStream? {
        let defaults = UserDefaults.standard
        if defaults.string(forKey: "naiwaDemo") != nil { return nil }
        // Same server and session the app's AgentStore uses.
        var token = KeychainHelper.read(account: "cloud-session-token") ?? ""
        #if DEBUG
        if let debug = defaults.string(forKey: "naiwaSessionToken"), !debug.isEmpty { token = debug }
        #endif
        let saved = defaults.string(forKey: "naiwa.serverURL")
        let base = (saved.flatMap { $0.isEmpty || $0.contains("127.0.0.1") ? nil : $0 })
            ?? (Bundle.main.object(forInfoDictionaryKey: "NaiwaCloudURL") as? String) ?? ""
        guard !token.isEmpty, token != "demo",
              var request = try? CloudAgentClient(baseURL: base, sessionToken: token).makeRequest(path: "/api/voice/stream"),
              let url = request.url,
              var parts = URLComponents(url: url, resolvingAgainstBaseURL: false)
        else { return nil }
        parts.scheme = parts.scheme == "http" ? "ws" : "wss"
        request.url = parts.url
        request.timeoutInterval = 10
        return VoiceStream(request: request, onPartial: onPartial)
    }

    private init(request: URLRequest, onPartial: @escaping @Sendable (String) -> Void) {
        task = URLSession.shared.webSocketTask(with: request)
        self.onPartial = onPartial
        task.resume()
        receive()
    }

    /// Audio from the mic tap; sent in ~100 ms packets.
    func send(_ pcm: Data) {
        let packet: Data? = lock.withLock {
            guard !ended, !failed else { return nil }
            buffer.append(pcm)
            guard buffer.count >= 3200 else { return nil }
            defer { buffer = Data() }
            return buffer
        }
        if let packet { task.send(.data(packet)) { [weak self] in if $0 != nil { self?.fail() } } }
    }

    /// Done speaking: flush and ask for the final transcript.
    func end() {
        let rest: Data? = lock.withLock {
            guard !ended else { return nil }
            ended = true
            defer { buffer = Data() }
            return buffer
        }
        guard let rest else { return }
        if !rest.isEmpty { task.send(.data(rest)) { _ in } }
        task.send(.string("end")) { [weak self] in if $0 != nil { self?.fail() } }
    }

    func cancel() {
        lock.withLock { ended = true }
        task.cancel(with: .normalClosure, reason: nil)
        fail()
    }

    /// The final transcript, or nil when streaming failed (the caller falls back).
    func result(timeout: Duration = .seconds(5)) async -> String? {
        let timer = Task { [weak self] in
            try? await Task.sleep(for: timeout)
            if !Task.isCancelled { self?.fail() }
        }
        defer { timer.cancel() }
        return await withCheckedContinuation { continuation in
            let done: (String?)? = lock.withLock {
                if let finalText { return .some(finalText) }
                if failed { return .some(nil) }
                waiters.append(continuation)
                return nil
            }
            if let done { continuation.resume(returning: done) }
        }
    }

    private func receive() {
        task.receive { [weak self] result in
            guard let self else { return }
            switch result {
            case .failure:
                self.fail()
            case .success(let message):
                guard case .string(let json) = message,
                      let data = json.data(using: .utf8),
                      let event = try? JSONDecoder().decode(Event.self, from: data)
                else { return self.receive() }
                switch event.type {
                case "partial":
                    if let text = event.text { self.onPartial(text) }
                    self.receive()
                case "final":
                    if let text = event.text { self.onPartial(text) }
                    self.settle(event.text ?? "")
                    self.task.cancel(with: .normalClosure, reason: nil)
                default:
                    print("[VoiceStream] \(event.error ?? "error")")
                    self.fail()
                }
            }
        }
    }

    private struct Event: Decodable {
        let type: String
        let text: String?
        let error: String?
    }

    private func settle(_ text: String) {
        let waiting = lock.withLock {
            guard finalText == nil, !failed else { return [CheckedContinuation<String?, Never>]() }
            finalText = text
            defer { waiters = [] }
            return waiters
        }
        waiting.forEach { $0.resume(returning: text) }
    }

    private func fail() {
        let waiting = lock.withLock {
            guard finalText == nil, !failed else { return [CheckedContinuation<String?, Never>]() }
            failed = true
            defer { waiters = [] }
            return waiters
        }
        if !waiting.isEmpty { task.cancel(with: .goingAway, reason: nil) }
        waiting.forEach { $0.resume(returning: nil) }
    }
}

private enum VoiceInputError: LocalizedError {
    case noMicrophone
    case recording

    var errorDescription: String? {
        switch self {
        case .noMicrophone: return String(localized: "去系统设置里打开麦克风")
        case .recording: return String(localized: "没录上，再试一次")
        }
    }
}

private enum OnDeviceVoiceSpeech {
    static var isAuthorized: Bool { SFSpeechRecognizer.authorizationStatus() == .authorized }
    static var isUndetermined: Bool { SFSpeechRecognizer.authorizationStatus() == .notDetermined }

    static func requestAccess() async -> Bool {
        await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { status in
                continuation.resume(returning: status == .authorized)
            }
        }
    }

    static func transcribe(url: URL) async -> String? {
        guard isAuthorized else { return nil }
        let preferred = Locale.preferredLanguages.first ?? Locale.current.identifier
        let isChinese = preferred.lowercased().hasPrefix("zh")
        let locale = Locale(identifier: isChinese ? "zh-CN" : preferred)
        guard let recognizer = SFSpeechRecognizer(locale: locale) ?? SFSpeechRecognizer(),
              recognizer.isAvailable
        else { return nil }

        let request = SFSpeechURLRecognitionRequest(url: url)
        request.shouldReportPartialResults = true
        request.addsPunctuation = true
        request.requiresOnDeviceRecognition = false

        let session = RecognitionSession(separator: isChinese ? "" : " ")
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                session.start(recognizer: recognizer, request: request, continuation: continuation)
            }
        } onCancel: {
            session.cancel()
        }
    }

    private final class RecognitionSession: @unchecked Sendable {
        private let lock = NSLock()
        private var task: SFSpeechRecognitionTask?
        private var continuation: CheckedContinuation<String?, Never>?
        private var cancelled = false
        private let separator: String
        private var finished: [String] = []
        private var current = ""

        init(separator: String) { self.separator = separator }

        func start(recognizer: SFSpeechRecognizer, request: SFSpeechURLRecognitionRequest, continuation: CheckedContinuation<String?, Never>) {
            let proceed = lock.withLock {
                if !cancelled { self.continuation = continuation }
                return !cancelled
            }
            guard proceed else { return continuation.resume(returning: nil) }

            let task = recognizer.recognitionTask(with: request) { [weak self] result, error in
                guard let self else { return }
                if let result {
                    let text = self.receive(result)
                    if result.isFinal { self.finish(text) }
                } else if error != nil {
                    self.finish(self.lock.withLock { self.joined() })
                }
            }

            let cancelledMeanwhile = lock.withLock {
                self.task = task
                return cancelled
            }
            if cancelledMeanwhile { task.cancel() }
        }

        private func receive(_ result: SFSpeechRecognitionResult) -> String? {
            let text = result.bestTranscription.formattedString.trimmingCharacters(in: .whitespacesAndNewlines)
            return lock.withLock {
                if result.speechRecognitionMetadata != nil || result.isFinal {
                    if !text.isEmpty, text != finished.last { close(text) }
                    current = ""
                } else {
                    if !current.isEmpty, text.count * 2 < current.count, !current.hasPrefix(text.prefix(2)) {
                        close(current)
                    }
                    current = text
                }
                return joined()
            }
        }

        private func close(_ stretch: String) {
            let before = finished.joined(separator: separator)
            if !before.isEmpty, stretch.hasPrefix(before) {
                finished = [stretch]
            } else {
                finished.append(stretch)
            }
        }

        private func joined() -> String? {
            let text = (finished + [current]).filter { !$0.isEmpty }.joined(separator: separator)
            return text.isEmpty ? nil : text
        }

        func cancel() {
            let task = lock.withLock {
                cancelled = true
                return self.task
            }
            task?.cancel()
            finish(nil)
        }

        private func finish(_ text: String?) {
            let continuation = lock.withLock {
                defer { self.continuation = nil }
                return self.continuation
            }
            continuation?.resume(returning: text)
        }
    }
}

private final class VoiceClipWriter: @unchecked Sendable {
    private let converter: AVAudioConverter?
    private let format: AVAudioFormat
    private let lock = NSLock()
    private var frames: AVAudioFrameCount = 0
    /// The whole hold so far, 16 kHz mono s16le. In memory, not a file: a phone with no free space
    /// used to fail here before a word was heard (「没录上」).
    private var pcm = Data()
    /// Each converted chunk as 16 kHz mono s16le, for live streaming. Set before the tap starts.
    var onPCM: (@Sendable (Data) -> Void)?

    init?(from micFormat: AVAudioFormat) {
        // 16 kHz mono: Doubao's Seed-ASR streaming endpoint only takes PCM at this rate.
        guard let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false) else { return nil }
        self.format = format
        if micFormat == format {
            converter = nil
        } else {
            guard let converter = AVAudioConverter(from: micFormat, to: format) else { return nil }
            converter.primeMethod = .none
            self.converter = converter
        }
        pcm.reserveCapacity(16_000 * 2 * 30)
    }

    func write(_ buffer: AVAudioPCMBuffer) {
        lock.withLock {
            guard let converted = convert(buffer), let samples = converted.floatChannelData?[0] else { return }
            let count = Int(converted.frameLength)
            guard count > 0 else { return }
            frames += converted.frameLength
            var chunk = Data(count: count * 2)
            chunk.withUnsafeMutableBytes { raw in
                let out = raw.bindMemory(to: Int16.self)
                for i in 0..<count { out[i] = Int16(max(-1, min(1, samples[i])) * 32767).littleEndian }
            }
            pcm.append(chunk)
            onPCM?(chunk)
        }
    }

    func close() -> (pcm: Data, seconds: Double) {
        lock.withLock { (pcm, Double(frames) / 16_000) }
    }

    /// 16 kHz mono s16le PCM as a .wav file's bytes (44-byte RIFF header), for the upload fallback.
    static func wav(pcm: Data) -> Data {
        var out = Data(capacity: 44 + pcm.count)
        func u32(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { out.append(contentsOf: $0) } }
        func u16(_ v: UInt16) { withUnsafeBytes(of: v.littleEndian) { out.append(contentsOf: $0) } }
        out.append(contentsOf: Array("RIFF".utf8)); u32(UInt32(36 + pcm.count)); out.append(contentsOf: Array("WAVE".utf8))
        out.append(contentsOf: Array("fmt ".utf8)); u32(16); u16(1); u16(1); u32(16_000); u32(32_000); u16(2); u16(16)
        out.append(contentsOf: Array("data".utf8)); u32(UInt32(pcm.count))
        out.append(pcm)
        return out
    }

    private func convert(_ buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        guard let converter else { return buffer }
        let ratio = format.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount((Double(buffer.frameLength) * ratio).rounded(.up))
        guard let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else { return nil }
        nonisolated(unsafe) var consumed = false
        var error: NSError?
        converter.convert(to: output, error: &error) { _, status in
            if consumed {
                status.pointee = .noDataNow
                return nil
            }
            consumed = true
            status.pointee = .haveData
            return buffer
        }
        return error == nil ? output : nil
    }

    static func level(of buffer: AVAudioPCMBuffer) -> Double {
        guard let samples = buffer.floatChannelData?[0], buffer.frameLength > 0 else { return 0 }
        let count = Int(buffer.frameLength)
        var sum: Float = 0
        for i in 0..<count { sum += samples[i] * samples[i] }
        let db = 20 * log10(max(sqrt(sum / Float(count)), 1e-6))
        return Double(min(max((db + 50) / 50, 0), 1))
    }
}
