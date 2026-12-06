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

    var isListening: Bool { isActive && !isReleased }

    private var closing = false
    private var deactivating: Task<Void, Never>?
    private var engine: AVAudioEngine?
    private var setup: Task<Void, Never>?
    private var clip: VoiceClipWriter?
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
        holdID += 1
        let currentHold = holdID
        setup = Task {
            do {
                try await begin(hold: currentHold)
            } catch {
                guard self.holdID == currentHold else { return }
                self.error = error.localizedDescription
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
            if let recorded = clip?.close() { try? FileManager.default.removeItem(at: recorded.url) }
            clip = nil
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

        guard let recorded else { return nil }
        guard !cancelled, recorded.seconds > 0.3 else {
            try? FileManager.default.removeItem(at: recorded.url)
            return nil
        }
        return VoiceClip(url: recorded.url)
    }

    /// Speech-to-text for a clip returned by `finish()`; deletes the clip afterwards.
    func transcribe(_ clip: VoiceClip) async -> String? {
        defer { try? FileManager.default.removeItem(at: clip.url) }
        return await transcribe(clip.url)
    }

    /// Doubao first; Apple's recognizer only if the server can't be reached.
    private func transcribe(_ url: URL) async -> String? {
        if let cloudTranscribe, let data = try? Data(contentsOf: url) {
            do {
                let text = try await cloudTranscribe(data).trimmingCharacters(in: .whitespacesAndNewlines)
                return text.isEmpty ? nil : text
            } catch {
                print("[VoiceInput] Doubao transcription failed, using on-device: \(error.localizedDescription)")
            }
        }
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
    let url: URL
}

private enum VoiceInputError: LocalizedError {
    case noMicrophone
    case recording

    var errorDescription: String? {
        switch self {
        case .noMicrophone: return "请在系统设置中开启麦克风权限"
        case .recording: return "无法启动录音，请重试"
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
    private let url: URL
    private var file: AVAudioFile?
    private let converter: AVAudioConverter?
    private let format: AVAudioFormat
    private let lock = NSLock()
    private var frames: AVAudioFrameCount = 0

    init?(from micFormat: AVAudioFormat) {
        // 16 kHz mono 16-bit wav: Doubao's Seed-ASR streaming endpoint only takes PCM.
        let wav: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: 16_000,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
        ]
        let base = FileManager.default.temporaryDirectory.appending(path: "naiwa-voice-\(UUID().uuidString)")
        let open = { (settings: [String: Any], ext: String) -> (URL, AVAudioFile)? in
            let url = base.appendingPathExtension(ext)
            return (try? AVAudioFile(forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)).map { (url, $0) }
        }
        guard let (url, file) = open(wav, "wav") else { return nil }
        self.url = url
        self.file = file
        format = file.processingFormat
        converter = micFormat == format ? nil : AVAudioConverter(from: micFormat, to: format)
        converter?.primeMethod = .none
    }

    func write(_ buffer: AVAudioPCMBuffer) {
        lock.withLock {
            guard let file, let converted = convert(buffer), (try? file.write(from: converted)) != nil else { return }
            frames += converted.frameLength
        }
    }

    func close() -> (url: URL, seconds: Double) {
        lock.withLock {
            if #available(iOS 18.0, *) {
                file?.close()
            }
            file = nil
            return (url, Double(frames) / 16_000)
        }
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
