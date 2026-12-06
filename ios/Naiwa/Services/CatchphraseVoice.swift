import AVFoundation
import UIKit

/// Plays Naiwa's catchphrase voice clip when a new reply contains one ("嘎嘎滴辣虾", "安迪").
/// Each reply plays at most once; replies that arrive while the app is in the background
/// play when the user opens it.
@MainActor
final class CatchphraseVoice {
    static let shared = CatchphraseVoice()

    /// Phrase → .caf files in Resources/Sounds; one is picked at random each time.
    /// The worker picks push sounds from the same files (worker/src/push.ts); keep the two lists in sync.
    private let clips: [(phrase: String, files: [String])] = [
        ("嘎嘎滴辣虾", ["naiwa_gaga"]),
        ("安迪", ["naiwa_andy"]),
    ]

    private var player: AVAudioPlayer?

    /// Call whenever `messages` is replaced with the server copy.
    func playIfNeeded(messages: [ChatMessage], userID: String) {
        // Audio can't play in the background; leave the reply unhandled so it plays on open.
        guard UIApplication.shared.applicationState == .active else { return }

        let replies = messages.filter { $0.role == "assistant" && !$0.id.hasPrefix("tmp_") && !$0.content.isEmpty }
        guard let newest = replies.last else { return }

        let key = "naiwa.voice.lastHandled.\(userID)"
        let defaults = UserDefaults.standard
        let lastHandled = defaults.string(forKey: key)
        defaults.set(newest.id, forKey: key)

        // First launch on this phone: don't replay old history.
        guard let lastHandled else { return }
        if lastHandled == newest.id { return }

        // Replies since the last handled one (only the newest if that one scrolled out of history).
        let unseen: ArraySlice<ChatMessage>
        if let idx = replies.firstIndex(where: { $0.id == lastHandled }) {
            unseen = replies[(idx + 1)...]
        } else {
            unseen = replies.suffix(1)
        }
        // Play one clip: the latest catchphrase among the unseen replies.
        for message in unseen.reversed() {
            if let file = clip(for: message.content) {
                play(file)
                return
            }
        }
    }

    private func clip(for text: String) -> String? {
        // Whichever phrase appears last in the text wins.
        let hits = clips.compactMap { entry -> (String.Index, [String])? in
            text.range(of: entry.phrase, options: .backwards).map { ($0.lowerBound, entry.files) }
        }
        return hits.max(by: { $0.0 < $1.0 })?.1.randomElement()
    }

    private func play(_ file: String) {
        guard let url = Bundle.main.url(forResource: file, withExtension: "caf") else { return }
        do {
            // Ambient: obeys the silent switch and mixes with whatever else is playing.
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.ambient)
            try session.setActive(true)
            let player = try AVAudioPlayer(contentsOf: url)
            player.play()
            self.player = player
        } catch {
            print("Catchphrase voice failed: \(error.localizedDescription)")
        }
    }
}
