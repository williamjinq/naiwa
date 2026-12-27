import UIKit
import Social
import UniformTypeIdentifiers

final class ShareController: SLComposeServiceViewController {
    private var clip = SharedQueue(title: "", body: "")
    private var photo: Data?
    private var ready = false

    override func viewDidLoad() {
        super.viewDidLoad()
        title = String(localized: "收进奶蛙")
        placeholder = String(localized: "想去、喜欢这个配色，还是下次再读？")
        // Read providers while the host is active. Post only needs to commit a local file.
        Task { @MainActor in
            await prepareClip()
            ready = true
            validateContent()
        }
    }

    override func isContentValid() -> Bool {
        ready && (photo != nil || clip.url != nil || !clip.body.isEmpty || !(contentText ?? "").isEmpty)
    }

    private func readImage(_ provider: NSItemProvider) async -> Data? {
        await withCheckedContinuation { continuation in
            provider.loadDataRepresentation(forTypeIdentifier: UTType.image.identifier) { data, _ in
                continuation.resume(returning: data)
            }
        }
    }

    private func prepareClip() async {
        let inputs = extensionContext?.inputItems.compactMap { $0 as? NSExtensionItem } ?? []
        clip.title = inputs.first?.attributedTitle?.string ?? ""
        for provider in inputs.flatMap({ $0.attachments ?? [] }) {
            if provider.hasItemConformingToTypeIdentifier(UTType.url.identifier),
               let url = try? await provider.loadItem(forTypeIdentifier: UTType.url.identifier) as? URL,
               ["https", "http"].contains(url.scheme ?? "") {
                clip.url = url.absoluteString
            } else if provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier),
                      let value = try? await provider.loadItem(forTypeIdentifier: UTType.plainText.identifier) as? String {
                clip.body = value
            } else if provider.hasItemConformingToTypeIdentifier(UTType.image.identifier),
                      let data = await readImage(provider), let pic = UIImage(data: data) {
                photo = pic.preparingThumbnail(of: CGSize(width: 1400, height: 1400))?.jpegData(compressionQuality: 0.82)
            }
        }
    }

    override func didSelectPost() {
        let text = (contentText ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if !text.isEmpty && !clip.body.contains(text) {
            clip.body = [text, clip.body].filter { !$0.isEmpty }.joined(separator: "\n")
        }
        if clip.title.isEmpty { clip.title = String(clip.body.prefix(48)) }
        if clip.title.isEmpty { clip.title = clip.url ?? String(localized: "照片灵感") }
        do {
            try clip.write(image: photo)
            extensionContext?.completeRequest(returningItems: [])
        } catch {
            extensionContext?.cancelRequest(withError: error)
        }
    }
}
