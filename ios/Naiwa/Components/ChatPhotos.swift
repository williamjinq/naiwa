import PDFKit
import Photos
import PhotosUI
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Photos in the 1:1 chat: the camera, the system picker and the newest library photos under 「+」,
/// up to `limit` per message, each sent as a JPEG no longer than 1600 px on its long side.
enum ChatPhotoKit {
    static let limit = 9

    /// Small enough to send, still readable: long side at most 1600 px, JPEG quality 0.8.
    static func jpeg(_ image: UIImage) -> Data? {
        let longest = max(image.size.width, image.size.height)
        let scale = min(1, 1600 / max(longest, 1))
        let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        let resized = UIGraphicsImageRenderer(size: size, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: size))
        }
        return resized.jpegData(compressionQuality: 0.8)
    }

    /// What `/api/chat/stream` takes in `images`.
    static func dataURL(_ jpeg: Data) -> String {
        "data:image/jpeg;base64,\(jpeg.base64EncodedString())"
    }

    static var hasCamera: Bool { UIImagePickerController.isSourceTypeAvailable(.camera) }
}

/// A photo waiting above the composer. `assetID` is the library photo it came from, so tapping that
/// photo in the panel again takes it back out.
struct PendingChatPhoto: Identifiable, Hashable {
    let id = UUID()
    let jpeg: Data
    var assetID: String? = nil
}

/// The colours the chat's composer already uses, handed to the photo views.
struct ChatPhotoStyle {
    var ink: Color
    var softInk: Color
    var tileFill: Color
    var accent: Color
    var placeholder: Color
}

// MARK: - Camera

/// The system camera, full screen. Returns the picture, or nil if cancelled.
struct ChatCameraPicker: UIViewControllerRepresentable {
    let onPick: (UIImage?) -> Void

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ picker: UIImagePickerController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(onPick: onPick) }

    final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        let onPick: (UIImage?) -> Void
        init(onPick: @escaping (UIImage?) -> Void) { self.onPick = onPick }

        func imagePickerController(_ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            onPick(info[.originalImage] as? UIImage)
        }

        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) { onPick(nil) }
    }
}

// MARK: - Pending strip

/// The photos and documents about to be sent, above the composer, each with an × to take it out.
struct PendingPhotoTray: View {
    @Binding var photos: [PendingChatPhoto]
    @Binding var files: [PendingChatFile]
    let style: ChatPhotoStyle

    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                ForEach(photos) { photo in
                    style.placeholder
                        .frame(width: 64, height: 64)
                        .overlay {
                            if let image = UIImage(data: photo.jpeg) {
                                Image(uiImage: image).resizable().scaledToFill()
                            }
                        }
                        .clipShape(.rect(cornerRadius: 14, style: .continuous))
                        .overlay(alignment: .topTrailing) {
                            removeButton(String(localized: "移除照片")) { photos.removeAll { $0.id == photo.id } }
                                .padding(4)
                        }
                        .transition(.scale.combined(with: .opacity))
                }
                ForEach(files) { file in
                    HStack(spacing: 8) {
                        Image(systemName: ChatFileKit.symbol(for: file.mime))
                            .font(.system(size: 18, weight: .medium))
                            .foregroundStyle(style.accent)
                            .frame(width: 24)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(file.name)
                                .font(.system(size: 13.5, weight: .medium))
                                .foregroundStyle(style.ink)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Text(ChatFileKit.caption(mime: file.mime, chars: file.meta.chars))
                                .font(.system(size: 11.5))
                                .foregroundStyle(style.softInk)
                                .lineLimit(1)
                                .minimumScaleFactor(0.8)
                        }
                        .frame(maxWidth: 132, alignment: .leading)
                        removeButton(String(localized: "移除文件")) { files.removeAll { $0.id == file.id } }
                    }
                    .padding(.leading, 10)
                    .padding(.trailing, 8)
                    .frame(height: 64)
                    .background(style.tileFill, in: .rect(cornerRadius: 14, style: .continuous))
                    .transition(.scale.combined(with: .opacity))
                }
            }
            .padding(.horizontal, 4)
        }
        .scrollIndicators(.hidden)
    }

    private func removeButton(_ label: String, remove: @escaping () -> Void) -> some View {
        Button {
            Haptic.tap.play()
            withAnimation(.snappy) { remove() }
        } label: {
            Image(systemName: "xmark")
                .font(.system(size: 9, weight: .heavy))
                .foregroundStyle(.white)
                .frame(width: 20, height: 20)
                .background(.black.opacity(0.55), in: .circle)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }
}

// MARK: - The 「+」 panel

/// Under 「+」, where the keyboard would be: 相机 / 相册 / 文件 tiles, then the newest library photos in a
/// four-column grid that loads more as you scroll (tap one to add it, again to take it back).
struct ChatAttachPanel: View {
    @Binding var photos: [PendingChatPhoto]
    let style: ChatPhotoStyle
    /// The panel stays mounted once opened; each open re-reads the library.
    let isOpen: Bool
    /// Room left for documents; the 文件 tile is dimmed at 0 unless photos still fit.
    let fileRoom: Int
    let openCamera: () -> Void
    let openFiles: () -> Void

    @State private var picked: [PhotosPickerItem] = []
    @State private var library = RecentLibraryPhotos()

    private var room: Int { ChatPhotoKit.limit - photos.count }

    var body: some View {
        VStack(spacing: 10) {
            HStack(spacing: 8) {
                Button(action: openCamera) { tile(String(localized: "相机"), symbol: "camera") }
                    .buttonStyle(.plain)
                    .disabled(room <= 0 || !ChatPhotoKit.hasCamera)
                    .opacity(room <= 0 || !ChatPhotoKit.hasCamera ? 0.45 : 1)
                PhotosPicker(selection: $picked, maxSelectionCount: max(room, 1), matching: .images) {
                    tile(String(localized: "相册"), symbol: "photo")
                }
                .buttonStyle(.plain)
                .disabled(room <= 0)
                .opacity(room <= 0 ? 0.45 : 1)
                Button(action: openFiles) { tile(String(localized: "文件"), symbol: "paperclip") }
                    .buttonStyle(.plain)
                    .disabled(fileRoom <= 0 && room <= 0)
                    .opacity(fileRoom <= 0 && room <= 0 ? 0.45 : 1)
            }

            recent
                .frame(maxHeight: .infinity, alignment: .top)
        }
        .task(id: isOpen) { if isOpen { await library.load() } }
        .task(id: picked) {
            guard !picked.isEmpty else { return }
            for item in picked.prefix(max(room, 0)) {
                if let data = try? await item.loadTransferable(type: Data.self),
                   let image = UIImage(data: data), let jpeg = ChatPhotoKit.jpeg(image) {
                    withAnimation(.snappy) { photos.append(PendingChatPhoto(jpeg: jpeg, assetID: item.itemIdentifier)) }
                }
            }
            picked = []
        }
    }

    private func tile(_ title: String, symbol: String) -> some View {
        VStack(spacing: 7) {
            Image(systemName: symbol)
                .font(.system(size: 22, weight: .medium))
                .frame(height: 26)
            Text(title)
                .font(.system(size: 13.5, weight: .medium))
        }
        .foregroundStyle(style.ink)
        .frame(maxWidth: .infinity)
        .frame(height: 80)
        .background(style.tileFill, in: .rect(cornerRadius: 16, style: .continuous))
        .contentShape(.rect(cornerRadius: 16, style: .continuous))
    }

    @ViewBuilder
    private var recent: some View {
        switch library.access {
        case .authorized, .limited:
            if library.count == 0 {
                note(String(localized: "相册里还没有照片"))
            } else {
                ScrollView {
                    VStack(spacing: 8) {
                        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 4), spacing: 6) {
                            ForEach(0..<library.shown, id: \.self) { index in
                                cell(index)
                                    .onAppear { if index >= library.shown - 8 { library.showMore() } }
                            }
                        }
                        if library.access == .limited {
                            Button(action: openSettings) {
                                Text("只显示你允许访问的照片 · 去设置")
                                    .font(.system(size: 12.5))
                                    .foregroundStyle(style.softInk)
                            }
                            .buttonStyle(.plain)
                            .padding(.vertical, 4)
                        }
                    }
                    .padding(.bottom, 8)
                }
                .scrollIndicators(.hidden)
                .clipShape(.rect(cornerRadius: 12, style: .continuous))
            }
        case .denied, .restricted:
            Button(action: openSettings) {
                note(String(localized: "在设置里允许访问照片，这里会显示最近的照片"))
            }
            .buttonStyle(.plain)
        default:
            Color.clear
        }
    }

    @ViewBuilder
    private func cell(_ index: Int) -> some View {
        if let asset = library.asset(at: index) {
            RecentLibraryCell(
                asset: asset, manager: library.manager, style: style,
                order: photos.firstIndex { $0.assetID == asset.localIdentifier }
            ) { toggle(asset) }
            // Positions shift when a new photo comes in: the cell belongs to the photo, not the slot.
            .id(asset.localIdentifier)
        } else {
            // DEBUG `-naiwaChatPhotoTiles`: grey stand-ins, for screenshots without a photo library.
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(style.placeholder)
                .aspectRatio(1, contentMode: .fit)
        }
    }

    private func note(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 14))
            .foregroundStyle(style.softInk)
            .multilineTextAlignment(.center)
            .padding(.horizontal, 20)
            .frame(maxWidth: .infinity)
            .frame(height: 96)
            .background(style.tileFill.opacity(0.6), in: .rect(cornerRadius: 14, style: .continuous))
    }

    private func openSettings() {
        if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
    }

    /// Already waiting: take it out. Otherwise add it, if there's room.
    private func toggle(_ asset: PHAsset) {
        Haptic.tap.play()
        if let index = photos.firstIndex(where: { $0.assetID == asset.localIdentifier }) {
            _ = withAnimation(.snappy) { photos.remove(at: index) }
            return
        }
        guard room > 0 else { return }
        Task {
            guard let image = await library.fullImage(asset), let jpeg = ChatPhotoKit.jpeg(image) else { return }
            guard photos.count < ChatPhotoKit.limit else { return }
            withAnimation(.snappy) { photos.append(PendingChatPhoto(jpeg: jpeg, assetID: asset.localIdentifier)) }
        }
    }
}

private struct RecentLibraryCell: View {
    let asset: PHAsset
    let manager: PHCachingImageManager
    let style: ChatPhotoStyle
    /// Its place among the waiting photos, or nil.
    let order: Int?
    let action: () -> Void

    @State private var thumbnail: UIImage?

    var body: some View {
        Button(action: action) {
            Rectangle()
                .fill(style.placeholder)
                .aspectRatio(1, contentMode: .fit)
                .overlay {
                    if let thumbnail {
                        Image(uiImage: thumbnail).resizable().scaledToFill()
                    }
                }
                .clipShape(.rect(cornerRadius: 12, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(style.accent, lineWidth: order == nil ? 0 : 3)
                }
                .overlay(alignment: .topTrailing) {
                    if let order {
                        Text("\(order + 1)")
                            .font(.system(size: 12, weight: .bold))
                            .foregroundStyle(.white)
                            .frame(width: 22, height: 22)
                            .background(style.accent, in: .circle)
                            .padding(5)
                    }
                }
                .contentShape(.rect(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(.plain)
        .animation(.snappy(duration: 0.2), value: order)
        .task(id: asset.localIdentifier) {
            let options = PHImageRequestOptions()
            options.deliveryMode = .opportunistic
            options.isNetworkAccessAllowed = true
            manager.requestImage(for: asset, targetSize: CGSize(width: 280, height: 280), contentMode: .aspectFill, options: options) { image, _ in
                if let image { thumbnail = image }
            }
        }
    }
}

/// The newest photos in the library (images only), once access is given (all or limited). The fetch is
/// lazy; the grid shows `shown` of them and asks for more as it nears the end.
@MainActor @Observable
final class RecentLibraryPhotos {
    private(set) var access = PHPhotoLibrary.authorizationStatus(for: .readWrite)
    /// Photos in the library (or stand-in tiles in the DEBUG placeholder mode).
    private(set) var count = 0
    /// How many the grid lays out so far.
    private(set) var shown = 0
    private var result: PHFetchResult<PHAsset>?
    /// `result` runs oldest first (the album's own order), so the grid reads it from the end.
    private var newestLast = false
    @ObservationIgnored private var observer: LibraryObserver?
    /// Made on first use: creating it touches the library, which can ask for access by itself.
    @ObservationIgnored lazy var manager = PHCachingImageManager()

    static let page = 60

    func load() async {
        #if DEBUG
        // `-naiwaChatPhotoTiles 1`: no library access asked for; grey tiles stand in (simulator screenshots).
        if UserDefaults.standard.bool(forKey: "naiwaChatPhotoTiles") {
            access = .authorized
            count = 40
            shown = 40
            return
        }
        #endif
        if access == .notDetermined {
            access = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        }
        guard access == .authorized || access == .limited else { return }
        if observer == nil {
            observer = LibraryObserver { [weak self] change in
                Task { @MainActor in self?.libraryChanged(change) }
            }
        }
        fetch()
    }

    /// Newest added first, as in the Photos app: a picture saved today shows on top even if it was
    /// taken years ago. The 最近项目 album keeps that order by itself when no sort is asked for.
    private func fetch() {
        let options = PHFetchOptions()
        let album = PHAssetCollection.fetchAssetCollections(
            with: .smartAlbum, subtype: .smartAlbumUserLibrary, options: nil).firstObject
        if let album {
            options.predicate = NSPredicate(format: "mediaType == %d", PHAssetMediaType.image.rawValue)
            show(PHAsset.fetchAssets(in: album, options: options), newestLast: true)
        } else {
            options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
            show(PHAsset.fetchAssets(with: .image, options: options), newestLast: false)
        }
    }

    private func show(_ fetched: PHFetchResult<PHAsset>, newestLast: Bool) {
        result = fetched
        self.newestLast = newestLast
        count = fetched.count
        // Keeps what's already laid out, so a change doesn't throw the scroll back.
        shown = min(fetched.count, max(shown, Self.page))
    }

    /// A photo was taken, saved or deleted while the app is running.
    private func libraryChanged(_ change: PHChange) {
        guard let result, let details = change.changeDetails(for: result) else { return }
        show(details.fetchResultAfterChanges, newestLast: newestLast)
    }

    func showMore() {
        guard shown < count else { return }
        shown = min(count, shown + Self.page)
    }

    func asset(at index: Int) -> PHAsset? {
        guard let result, index < result.count else { return nil }
        return result.object(at: newestLast ? result.count - 1 - index : index)
    }

    /// Big enough to send; may come down from iCloud.
    func fullImage(_ asset: PHAsset) async -> UIImage? {
        let options = PHImageRequestOptions()
        options.deliveryMode = .highQualityFormat
        options.isNetworkAccessAllowed = true
        return await withCheckedContinuation { continuation in
            manager.requestImage(for: asset, targetSize: CGSize(width: 1600, height: 1600), contentMode: .aspectFit, options: options) { image, _ in
                continuation.resume(returning: image)
            }
        }
    }
}

/// Forwards photo library changes; they arrive on a background queue.
private final class LibraryObserver: NSObject, PHPhotoLibraryChangeObserver {
    private let onChange: @Sendable (PHChange) -> Void

    init(onChange: @escaping @Sendable (PHChange) -> Void) {
        self.onChange = onChange
        super.init()
        PHPhotoLibrary.shared().register(self)
    }

    deinit { PHPhotoLibrary.shared().unregisterChangeObserver(self) }

    func photoLibraryDidChange(_ changeInstance: PHChange) { onChange(changeInstance) }
}

// MARK: - Pasting pictures

extension View {
    /// Lets the text field this is put on take pictures from 粘贴 (and ⌘V); text pastes as before.
    func pastesImages(_ onPaste: @escaping (UIImage) -> Void) -> some View {
        background { ImagePasteHook(onPaste: onPaste).accessibilityHidden(true) }
    }
}

/// SwiftUI's `TextField` only offers 粘贴 for text, whatever paste configuration it's given. This finds
/// the `UITextView` behind a multi-line one and answers for pictures itself (see `ImagePaste`).
private struct ImagePasteHook: UIViewRepresentable {
    let onPaste: (UIImage) -> Void

    func makeUIView(context: Context) -> Probe {
        let probe = Probe()
        probe.isUserInteractionEnabled = false
        return probe
    }

    func updateUIView(_ probe: Probe, context: Context) {
        probe.handler.onPaste = onPaste
        probe.attach()
    }

    final class Probe: UIView {
        let handler = ImagePaste.Handler()

        override func didMoveToWindow() {
            super.didMoveToWindow()
            attach()
        }

        /// Next turn, once SwiftUI has put the text view in place.
        func attach() {
            DispatchQueue.main.async { [weak self] in
                guard let self, window != nil, let textView = nearestTextView() else { return }
                ImagePaste.install(handler, on: textView)
            }
        }

        private func nearestTextView() -> UITextView? {
            var ancestor = superview
            while let view = ancestor {
                if let found = Self.textView(in: view) { return found }
                ancestor = view.superview
            }
            return nil
        }

        private static func textView(in view: UIView) -> UITextView? {
            if let textView = view as? UITextView { return textView }
            for child in view.subviews {
                if let found = textView(in: child) { return found }
            }
            return nil
        }
    }
}

/// Wraps `canPerformAction` and `paste` on the text view's class, once per class. Only a text view
/// holding a handler behaves differently; every other one goes straight to the original.
@MainActor
private enum ImagePaste {
    final class Handler {
        var onPaste: (UIImage) -> Void = { _ in }
    }

    private static var key: UInt8 = 0
    private static var wrapped: Set<ObjectIdentifier> = []

    static func install(_ handler: Handler, on textView: UITextView) {
        objc_setAssociatedObject(textView, &key, handler, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        guard let cls = object_getClass(textView), wrapped.insert(ObjectIdentifier(cls)).inserted else { return }
        wrapCanPerform(cls)
        wrapPaste(cls)
    }

    private static func handler(of view: UIView) -> Handler? {
        objc_getAssociatedObject(view, &key) as? Handler
    }

    private static func wrapCanPerform(_ cls: AnyClass) {
        let selector = #selector(UIResponder.canPerformAction(_:withSender:))
        guard let method = class_getInstanceMethod(cls, selector) else { return }
        typealias Original = @convention(c) (UIView, Selector, Selector, Any?) -> Bool
        let original = unsafeBitCast(method_getImplementation(method), to: Original.self)
        let block: @convention(block) (UIView, Selector, Any?) -> Bool = { view, action, sender in
            // `hasImages` only looks at the types, so it doesn't bring up the paste permission alert.
            if action == #selector(UIResponderStandardEditActions.paste(_:)),
               handler(of: view) != nil, UIPasteboard.general.hasImages { return true }
            return original(view, selector, action, sender)
        }
        class_replaceMethod(cls, selector, imp_implementationWithBlock(block), method_getTypeEncoding(method))
    }

    private static func wrapPaste(_ cls: AnyClass) {
        let selector = #selector(UIResponderStandardEditActions.paste(_:))
        guard let method = class_getInstanceMethod(cls, selector) else { return }
        typealias Original = @convention(c) (UIView, Selector, Any?) -> Void
        let original = unsafeBitCast(method_getImplementation(method), to: Original.self)
        let block: @convention(block) (UIView, Any?) -> Void = { view, sender in
            guard let handler = handler(of: view), UIPasteboard.general.hasImages else {
                return original(view, selector, sender)
            }
            let pictures = UIPasteboard.general.itemProviders.filter(isPicture)
            guard !pictures.isEmpty else { return original(view, selector, sender) }
            Task { @MainActor in
                // One after another, so they land in the order they were copied.
                for provider in pictures {
                    if let image = await load(provider) { handler.onPaste(image) }
                }
            }
        }
        class_replaceMethod(cls, selector, imp_implementationWithBlock(block), method_getTypeEncoding(method))
    }

    private static func load(_ provider: NSItemProvider) async -> UIImage? {
        await withCheckedContinuation { continuation in
            _ = provider.loadObject(ofClass: UIImage.self) { object, _ in
                continuation.resume(returning: object as? UIImage)
            }
        }
    }

    /// Types come best first: a picture that also carries its link is a picture, while words copied
    /// with a rendered preview stay words.
    private static func isPicture(_ provider: NSItemProvider) -> Bool {
        guard provider.canLoadObject(ofClass: UIImage.self) else { return false }
        let types = provider.registeredTypeIdentifiers.compactMap { UTType($0) }
        guard let image = types.firstIndex(where: { $0.conforms(to: .image) }),
              let text = types.firstIndex(where: { $0.conforms(to: .text) }) else { return true }
        return image < text
    }
}

// MARK: - Documents

/// Documents in the 1:1 chat (文件 under 「+」): images go in as photos; PDFs and text files go as their
/// text, at most `limit` per message and `maxChars` characters each.
enum ChatFileKit {
    static let limit = 3
    static let maxChars = 20_000

    /// What the document picker offers: images, PDF, plain text, markdown, CSV and JSON.
    static var allowedTypes: [UTType] {
        var types: [UTType] = [.image, .pdf, .plainText, .commaSeparatedText, .json]
        if let markdown = UTType("net.daringfireball.markdown") { types.append(markdown) }
        types.append(UTType(filenameExtension: "md", conformingTo: .plainText) ?? .plainText)
        return types
    }

    /// What one picked file became.
    enum Picked {
        case photo(Data)
        case file(PendingChatFile)
    }

    enum ReadError: Error { case unreadable, empty }

    /// Reads a picked file (with its security scope opened for the read). Images come back as a JPEG.
    static func read(_ url: URL) throws -> Picked {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }

        let type = (try? url.resourceValues(forKeys: [.contentTypeKey]).contentType)
            ?? UTType(filenameExtension: url.pathExtension) ?? .data
        let name = url.lastPathComponent

        if type.conforms(to: .image) {
            guard let data = try? Data(contentsOf: url), let image = UIImage(data: data),
                  let jpeg = ChatPhotoKit.jpeg(image) else { throw ReadError.unreadable }
            return .photo(jpeg)
        }
        if type.conforms(to: .pdf) {
            guard let document = PDFDocument(url: url) else { throw ReadError.unreadable }
            var text = ""
            for index in 0..<document.pageCount {
                guard text.count < maxChars else { break }
                if let page = document.page(at: index)?.string, !page.isEmpty {
                    text += (text.isEmpty ? "" : "\n\n") + page
                }
            }
            return .file(PendingChatFile(name: name, mime: "application/pdf", text: capped(text)))
        }
        guard let data = try? Data(contentsOf: url) else { throw ReadError.unreadable }
        let text = String(data: data, encoding: .utf8)
            ?? String(data: data, encoding: gb18030)
            ?? String(decoding: data, as: UTF8.self)
        return .file(PendingChatFile(name: name, mime: mime(for: type, ext: url.pathExtension), text: capped(text)))
    }

    private static let gb18030 = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(
        CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)))

    /// At most `maxChars` Unicode code points, the way the server counts them.
    private static func capped(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.unicodeScalars.count > maxChars else { return trimmed }
        var scalars = String.UnicodeScalarView()
        scalars.append(contentsOf: trimmed.unicodeScalars.prefix(maxChars))
        return String(scalars)
    }

    /// The server takes names up to 120 characters on one line: line breaks become spaces, and a long
    /// name loses its middle (the extension stays).
    static let maxNameLength = 120

    static func sendableName(_ raw: String) -> String {
        let flat = raw.components(separatedBy: .newlines).joined(separator: " ")
            .trimmingCharacters(in: .whitespaces)
        let name = flat.isEmpty ? (AppLanguage.isChinese ? "文件" : "File") : flat
        guard name.count > maxNameLength else { return name }
        let ext = (name as NSString).pathExtension
        let suffix = ext.isEmpty || ext.count > 10 ? "" : "." + ext
        let stem = String(name.dropLast(suffix.count))
        let room = maxNameLength - suffix.count - 1   // 1 for the ellipsis
        let head = stem.prefix(room - room / 2)
        let tail = stem.suffix(room / 2)
        return head + "…" + tail + suffix
    }

    private static func mime(for type: UTType, ext: String) -> String {
        switch ext.lowercased() {
        case "md", "markdown": return "text/markdown"
        case "csv": return "text/csv"
        case "json": return "application/json"
        case "txt": return "text/plain"
        default: break
        }
        if type.conforms(to: .json) { return "application/json" }
        if type.conforms(to: .commaSeparatedText) { return "text/csv" }
        return type.preferredMIMEType ?? "text/plain"
    }

    static func symbol(for mime: String) -> String {
        switch mime {
        case "application/pdf": return "doc.richtext"
        case "text/csv": return "tablecells"
        case "application/json": return "curlybraces"
        default: return "doc.text"
        }
    }

    /// 「PDF · 1.2 万字」, 「CSV · 860 字」.
    static func caption(mime: String, chars: Int) -> String {
        let kind: String
        switch mime {
        case "application/pdf": kind = "PDF"
        case "text/markdown": kind = "Markdown"
        case "text/csv": kind = "CSV"
        case "application/json": kind = "JSON"
        default: kind = String(localized: "文本")
        }
        let size: String
        if chars >= 10_000, AppLanguage.isChinese {
            size = String(format: "%.1f 万字", Double(chars) / 10_000).replacingOccurrences(of: ".0 万", with: " 万")
        } else {
            size = String(localized: "\(chars) 字")
        }
        return "\(kind) · \(size)"
    }
}

/// A document waiting above the composer: its text goes with the message, its metadata stays on the bubble.
struct PendingChatFile: Identifiable, Hashable {
    let id = UUID()
    let name: String
    let mime: String
    let text: String

    init(name: String, mime: String, text: String) {
        self.name = ChatFileKit.sendableName(name)
        self.mime = mime
        self.text = text
    }

    /// `chars` in code points, as the server counts and echoes it.
    var meta: ChatFileMeta { ChatFileMeta(name: name, mime: mime, chars: text.unicodeScalars.count) }
}

/// The documents on one of your messages, one compact card each, above the words.
struct ChatMessageFiles: View {
    let files: [ChatFileMeta]
    let style: ChatPhotoStyle

    var body: some View {
        VStack(alignment: .trailing, spacing: 6) {
            ForEach(Array(files.enumerated()), id: \.offset) { _, file in
                HStack(spacing: 10) {
                    Image(systemName: ChatFileKit.symbol(for: file.mime))
                        .font(.system(size: 20, weight: .medium))
                        .foregroundStyle(style.accent)
                        .frame(width: 34, height: 34)
                        .background(style.accent.opacity(0.12), in: .rect(cornerRadius: 9, style: .continuous))
                    VStack(alignment: .leading, spacing: 2) {
                        Text(file.name)
                            .font(.system(size: 14.5, weight: .medium))
                            .foregroundStyle(style.ink)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Text(ChatFileKit.caption(mime: file.mime, chars: file.chars))
                            .font(.system(size: 12))
                            .foregroundStyle(style.softInk)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .frame(maxWidth: 240, alignment: .leading)
                .background(style.tileFill, in: .rect(cornerRadius: 14, style: .continuous))
                .accessibilityElement(children: .combine)
            }
        }
    }
}

// MARK: - Authenticated images

/// Chat photos live behind the session token (`/api/chat/images/...`), so AsyncImage can't load them.
/// Loads with the client's base URL and `Authorization` header and keeps them in memory.
@MainActor
final class ChatImageLoader {
    static let shared = ChatImageLoader()
    private let cache = NSCache<NSString, UIImage>()
    private var inFlight: [String: Task<UIImage?, Never>] = [:]

    init() { cache.countLimit = 120 }

    func cached(_ path: String) -> UIImage? { cache.object(forKey: path as NSString) }

    /// The photos just sent, under the paths the server gave them, so the bubble doesn't reload them.
    func prime(paths: [String], with jpegs: [Data]) {
        for (path, data) in zip(paths, jpegs) where cached(path) == nil {
            if let image = UIImage(data: data) { cache.setObject(image, forKey: path as NSString) }
        }
    }

    func image(_ path: String, client: CloudAgentClient) async -> UIImage? {
        if let hit = cached(path) { return hit }
        if let running = inFlight[path] { return await running.value }
        let task = Task<UIImage?, Never> {
            guard let request = Self.request(path, client: client),
                  let (data, response) = try? await URLSession.shared.data(for: request),
                  (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
            return UIImage(data: data)
        }
        inFlight[path] = task
        let image = await task.value
        inFlight[path] = nil
        if let image { cache.setObject(image, forKey: path as NSString) }
        return image
    }

    private static func request(_ path: String, client: CloudAgentClient) -> URLRequest? {
        if path.hasPrefix("http://") || path.hasPrefix("https://") {
            guard let url = URL(string: path) else { return nil }
            var request = URLRequest(url: url)
            // The token only goes to our own server.
            if url.host == URL(string: client.baseURL)?.host, !client.sessionToken.isEmpty {
                request.setValue("Bearer \(client.sessionToken)", forHTTPHeaderField: "Authorization")
            }
            return request
        }
        return try? client.makeRequest(path: path.hasPrefix("/") ? path : "/\(path)")
    }
}

/// One photo from the server, loaded with the session token.
struct AuthedChatImage: View {
    let path: String
    let client: CloudAgentClient
    let placeholder: Color

    @State private var image: UIImage?

    var body: some View {
        placeholder
            .overlay {
                if let image = image ?? ChatImageLoader.shared.cached(path) {
                    Image(uiImage: image).resizable().scaledToFill()
                } else {
                    ProgressView().controlSize(.small)
                }
            }
            .task(id: path) {
                if image == nil { image = await ChatImageLoader.shared.image(path, client: client) }
            }
    }
}

// MARK: - In the bubble

/// The photos on one of your messages: the local JPEGs while it's being sent (and after), else the
/// server's. One shows large; several sit in a two-column grid. Tap one to see it full screen.
struct ChatMessagePhotos: View {
    let local: [Data]
    let paths: [String]
    let client: CloudAgentClient
    let placeholder: Color

    @State private var viewing: ViewerTarget?

    private var count: Int { local.isEmpty ? paths.count : local.count }

    var body: some View {
        let side: CGFloat = count == 1 ? 180 : 104
        let columns = Array(repeating: GridItem(.fixed(side), spacing: 6), count: min(count, 2))
        LazyVGrid(columns: columns, alignment: .trailing, spacing: 6) {
            ForEach(0..<count, id: \.self) { index in
                Button { viewing = ViewerTarget(index: index) } label: {
                    cell(index)
                        .frame(width: side, height: side)
                        .clipShape(.rect(cornerRadius: 16, style: .continuous))
                        .contentShape(.rect(cornerRadius: 16, style: .continuous))
                }
                .buttonStyle(.plain)
            }
        }
        .fixedSize()
        .fullScreenCover(item: $viewing) { target in
            ChatPhotoViewer(count: count, start: target.index) { index in cell(index, fit: true) }
        }
    }

    @ViewBuilder
    private func cell(_ index: Int, fit: Bool = false) -> some View {
        if local.indices.contains(index), let image = UIImage(data: local[index]) {
            if fit {
                Image(uiImage: image).resizable().scaledToFit()
            } else {
                placeholder.overlay { Image(uiImage: image).resizable().scaledToFill() }
            }
        } else if paths.indices.contains(index) {
            if fit {
                ViewerRemoteImage(path: paths[index], client: client)
            } else {
                AuthedChatImage(path: paths[index], client: client, placeholder: placeholder)
            }
        } else {
            placeholder
        }
    }

    private struct ViewerTarget: Identifiable {
        let index: Int
        var id: Int { index }
    }
}

private struct ViewerRemoteImage: View {
    let path: String
    let client: CloudAgentClient
    @State private var image: UIImage?

    var body: some View {
        Group {
            if let image = image ?? ChatImageLoader.shared.cached(path) {
                Image(uiImage: image).resizable().scaledToFit()
            } else {
                ProgressView().tint(.white)
            }
        }
        .task(id: path) {
            if image == nil { image = await ChatImageLoader.shared.image(path, client: client) }
        }
    }
}

/// Full screen, swipe between the message's photos, tap or × to close.
private struct ChatPhotoViewer<Content: View>: View {
    let count: Int
    let start: Int
    @ViewBuilder let content: (Int) -> Content

    @Environment(\.dismiss) private var dismiss
    @State private var page = 0

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Color.black.ignoresSafeArea()
            TabView(selection: $page) {
                ForEach(0..<count, id: \.self) { index in
                    content(index)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .tag(index)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: count > 1 ? .automatic : .never))
            .ignoresSafeArea()
            .onTapGesture { dismiss() }
            Button { dismiss() } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 36, height: 36)
                    .background(.white.opacity(0.18), in: .circle)
            }
            .padding(16)
            .accessibilityLabel("关闭")
        }
        .onAppear { page = start }
    }
}
