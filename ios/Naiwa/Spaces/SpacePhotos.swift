import CoreImage
import ImageIO
import PhotosUI
import UniformTypeIdentifiers
import Vision
import WebKit

/// The photos spaces use, by id. The Mac keeps them; this keeps the ones this account's spaces mention on disk, so a
/// space opens complete without the Mac.
@MainActor final class SpacePhotos {
    static let shared = SpacePhotos()

    /// Who to thank for a photo that isn't the user's own.
    struct Credit: Codable, Hashable { var title, author, licence, licenceUrl, page: String? }
    struct Garment: Codable { var name = "", category = "", color = "" }

    /// Set with the account; nil when signed out or in the demo.
    var folder: URL? {
        didSet {
            if let folder { try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
            loading = [:]
        }
    }
    var client: () -> CloudAgentClient? = { nil }
    var isDemo = false
    /// What was added in the demo: gone with the app.
    private var demo: [String: Data] = [:]
    private var loading: [String: Task<Data?, Never>] = [:]

    nonisolated static func ids(in text: String) -> [String] {
        let found = text.matches(of: /img_[a-z0-9]{10}(?![A-Za-z0-9_])/).map { String($0.output) }
        return found.reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
    }
    private static func isID(_ id: String) -> Bool { id.wholeMatch(of: /img_[a-z0-9]{10}/) != nil }

    func data(_ id: String) async -> Data? {
        guard Self.isID(id) else { return nil }
        if isDemo {
            return demo[id] ?? ["jpg", "webp"].lazy.compactMap { Bundle.main.url(forResource: id, withExtension: $0) }.first.flatMap { try? Data(contentsOf: $0) }
        }
        guard let folder else { return nil }
        if let kept = try? Data(contentsOf: folder.appendingPathComponent(id)) { return kept }
        if let already = loading[id] { return await already.value }
        let client = client()
        let task = Task { () -> Data? in
            guard let client, let (data, credit) = try? await client.fetchImage(id) else { return nil }
            Self.write(data, folder.appendingPathComponent(id))
            if let credit { Self.write(credit, folder.appendingPathComponent(id + ".credit")) }
            return data
        }
        loading[id] = task
        let data = await task.value
        loading[id] = nil
        return data
    }

    func credits(_ ids: [String]) async -> [Credit] {
        if isDemo {
            guard let url = Bundle.main.url(forResource: "SpaceDemoCredits", withExtension: "json"), let data = try? Data(contentsOf: url),
                  let all = try? JSONDecoder().decode([String: Credit].self, from: data) else { return [] }
            return ids.compactMap { all[$0] }
        }
        guard let folder else { return [] }
        var list: [Credit] = []
        for id in ids {
            // The credit comes with the photo.
            guard await data(id) != nil, let kept = try? Data(contentsOf: folder.appendingPathComponent(id + ".credit")),
                  let credit = try? JSONDecoder().decode(Credit.self, from: kept), !list.contains(credit) else { continue }
            list.append(credit)
        }
        return list
    }

    /// Keeps a photo the user picked: on the Mac first, which gives it its id.
    func add(_ data: Data, type: String) async throws -> String {
        if isDemo {
            let id = "img_" + String((0 ..< 10).map { _ in "abcdefghijklmnopqrstuvwxyz0123456789".randomElement()! })
            demo[id] = data
            return id
        }
        guard let client = client(), let folder else { throw CloudClientError.invalidURL }
        let id = try await client.uploadImage(data, type: type)
        Self.write(data, folder.appendingPathComponent(id))
        return id
    }

    /// What the user's own model makes of a garment; empty when it can't say (or there is none).
    func describe(_ id: String, categories: [String]) async -> Garment {
        guard !isDemo, let client = client() else { return Garment() }
        return (try? await client.describeGarment(id, categories: categories)) ?? Garment()
    }

    /// Drops photos no space mentions any more.
    func prune(keeping ids: Set<String>) {
        guard let folder, let files = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey]) else { return }
        for file in files where !ids.contains(file.deletingPathExtension().lastPathComponent) {
            // One just added may not be in its space yet.
            let changed = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
            if Date().timeIntervalSince(changed) > 86_400 { try? FileManager.default.removeItem(at: file) }
        }
    }

    private static func write(_ data: Data, _ file: URL) {
        try? data.write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }
}

extension CloudAgentClient {
    /// The file, and its credit as JSON when it has one.
    func fetchImage(_ id: String) async throws -> (Data, Data?) {
        try await Self.simulateFailureIfNeeded()
        let (data, response) = try await URLSession.shared.data(for: makeRequest(path: "/api/images/\(id)"))
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else { throw CloudClientError.httpError((response as? HTTPURLResponse)?.statusCode ?? 0, "") }
        return (data, http.value(forHTTPHeaderField: "X-Naiwa-Credit")?.removingPercentEncoding.map { Data($0.utf8) })
    }

    func uploadImage(_ data: Data, type: String) async throws -> String {
        struct R: Decodable { struct Image: Decodable { let id: String }; let image: Image }
        var request = try makeRequest(path: "/api/images?scope=space", method: "POST", body: data)
        request.setValue(type, forHTTPHeaderField: "Content-Type")
        request.timeoutInterval = 60
        let r: R = try await send(request)
        return r.image.id
    }

    func describeGarment(_ id: String, categories: [String]) async throws -> SpacePhotos.Garment {
        var request = try makeRequest(path: "/api/images/\(id)/describe", method: "POST", body: JSONEncoder().encode(["categories": categories]))
        request.timeoutInterval = 90
        return try await send(request)
    }
}

/// Hands a page the photos it names (`naiwa-image://i/<id>`). It answers from the store above and nowhere else, so the
/// page still has no network.
@MainActor final class SpacePhotoScheme: NSObject, WKURLSchemeHandler {
    static let name = "naiwa-image"
    private var running: Set<ObjectIdentifier> = []

    func webView(_ webView: WKWebView, start task: WKURLSchemeTask) {
        let key = ObjectIdentifier(task)
        running.insert(key)
        Task {
            let url = task.request.url
            let data = await SpacePhotos.shared.data(url?.lastPathComponent ?? "")
            // Answering a load WebKit has given up on is an exception.
            guard running.remove(key) != nil else { return }
            guard let url, let data, let type = Self.type(data) else { return task.didFailWithError(URLError(.fileDoesNotExist)) }
            task.didReceive(URLResponse(url: url, mimeType: type, expectedContentLength: data.count, textEncodingName: nil))
            task.didReceive(data)
            task.didFinish()
        }
    }

    func webView(_ webView: WKWebView, stop task: WKURLSchemeTask) { running.remove(ObjectIdentifier(task)) }

    private static func type(_ data: Data) -> String? {
        let head = [UInt8](data.prefix(12))
        if head.starts(with: [0xFF, 0xD8]) { return "image/jpeg" }
        if head.starts(with: [0x89, 0x50, 0x4E, 0x47]) { return "image/png" }
        if head.count == 12, head[8...] == [0x57, 0x45, 0x42, 0x50] { return "image/webp" }
        return nil
    }
}

/// Lifts what's in front off its background, on the phone.
enum SpaceCutout {
    struct Picture: Sendable { let data: Data; let type: String }

    /// The cut-out as a see-through PNG, or the photo itself when nothing stands out (or `cutout` is off).
    static func make(_ original: Data, cutout: Bool) async -> Picture? {
        await Task.detached(priority: .userInitiated) {
            // Upright, small, and without where it was taken.
            guard let source = CGImageSourceCreateWithData(original as CFData, nil),
                  let photo = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                      kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                      kCGImageSourceThumbnailMaxPixelSize: 1600,
                  ] as CFDictionary) else { return nil }
            if cutout, let lifted = lift(photo), let png = encode(lifted, as: .png) { return Picture(data: png, type: "image/png") }
            return encode(photo, as: .jpeg).map { Picture(data: $0, type: "image/jpeg") }
        }.value
    }

    private static func lift(_ photo: CGImage) -> CGImage? {
        let request = VNGenerateForegroundInstanceMaskRequest()
        let handler = VNImageRequestHandler(cgImage: photo)
        guard (try? handler.perform([request])) != nil, let found = request.results?.first, !found.allInstances.isEmpty,
              let buffer = try? found.generateMaskedImage(ofInstances: found.allInstances, from: handler, croppedToInstancesExtent: true) else { return nil }
        let image = CIImage(cvPixelBuffer: buffer)
        // A speck is not a garment.
        guard image.extent.width > 60, image.extent.height > 60 else { return nil }
        let scale = min(1, 900 / max(image.extent.width, image.extent.height))
        let small = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        return CIContext().createCGImage(small, from: small.extent.integral)
    }

    private static func encode(_ image: CGImage, as type: UTType) -> Data? {
        let out = NSMutableData()
        guard let to = CGImageDestinationCreateWithData(out, type.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(to, image, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
        return CGImageDestinationFinalize(to) ? out as Data : nil
    }
}

/// The system's camera or photo picker, for a page that asked for photos. The page only ever gets what was picked here.
@MainActor final class SpacePhotoPicker: NSObject, PHPickerViewControllerDelegate, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
    private var done: (([Data]) -> Void)?
    /// The pickers hold their delegate weakly.
    private var me: SpacePhotoPicker?

    /// Asks where from (when there is a camera), then for the photos. Calls back once; empty when cancelled.
    func start(max: Int, present: @escaping (UIViewController) -> Bool, done: @escaping ([Data]) -> Void) {
        self.done = done
        me = self
        func show(_ picker: UIViewController) { if !present(picker) { finish([]) } }
        let library = { [self] in
            var config = PHPickerConfiguration()
            config.filter = .images
            config.selectionLimit = max
            config.preferredAssetRepresentationMode = .compatible
            let picker = PHPickerViewController(configuration: config)
            picker.delegate = self
            picker.presentationController?.delegate = self
            show(picker)
        }
        guard ChatPhotoKit.hasCamera else { return library() }
        let ask = UIAlertController(title: nil, message: nil, preferredStyle: .actionSheet)
        ask.addAction(UIAlertAction(title: String(localized: "拍一张"), style: .default) { [self] _ in
            let camera = UIImagePickerController()
            camera.sourceType = .camera
            camera.delegate = self
            show(camera)
        })
        ask.addAction(UIAlertAction(title: String(localized: "从相册里选"), style: .default) { _ in library() })
        ask.addAction(UIAlertAction(title: String(localized: "取消"), style: .cancel) { [self] _ in finish([]) })
        show(ask)
    }

    private func finish(_ photos: [Data]) {
        done?(photos)
        done = nil
        me = nil
    }

    func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
        picker.dismiss(animated: true)
        Task {
            var photos: [Data] = []
            for item in results.map(\.itemProvider) {
                let data = await withCheckedContinuation { (go: CheckedContinuation<Data?, Never>) in
                    _ = item.loadDataRepresentation(for: .image) { data, _ in go.resume(returning: data) }
                }
                if let data { photos.append(data) }
            }
            finish(photos)
        }
    }

    func imagePickerController(_ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
        picker.dismiss(animated: true)
        finish((info[.originalImage] as? UIImage).flatMap { $0.jpegData(compressionQuality: 0.9) }.map { [$0] } ?? [])
    }

    func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
        picker.dismiss(animated: true)
        finish([])
    }
}

extension SpacePhotoPicker: UIAdaptivePresentationControllerDelegate {
    func presentationControllerDidDismiss(_ controller: UIPresentationController) { finish([]) }
}
