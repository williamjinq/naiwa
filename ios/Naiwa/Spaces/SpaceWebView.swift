import SwiftUI
import WebKit

/// Runs a space's page. The agent wrote it, maybe after reading the web, so it gets no network at all, no way to
/// navigate, and only the messages below to reach the app.
@MainActor @Observable
final class SpacePageController: NSObject {
    let spaceID: String
    @ObservationIgnored let webView: WKWebView
    /// The page is up.
    private(set) var ready = false
    /// Nothing to show: never fetched, and the Mac can't be reached.
    private(set) var failure: String?
    /// The page's own error, for 「让奶蛙修」.
    var pageError: String?
    /// The page brings its own header (a cover photo or a large title): it then goes up behind the bar.
    enum Header: String { case none, title, cover }
    private(set) var header = Header.none
    /// Photos the user just picked, being cut out and kept.
    private(set) var addingPhotos = 0
    var photoError: String?

    @ObservationIgnored var onAsk: (String) -> Void = { _ in }
    @ObservationIgnored var onOpenSpace: (String) -> Void = { _ in }
    @ObservationIgnored private var creditsShown: [String]?
    @ObservationIgnored private let store = SpaceStore.shared
    @ObservationIgnored private var page: SpacePage?
    /// The data the page is showing, as far as we know.
    @ObservationIgnored private var shown: JSONValue = .null
    @ObservationIgnored private var expectingLoad = false
    @ObservationIgnored private var lastTouch = Date.distantPast
    @ObservationIgnored private var crashes = 0
    @ObservationIgnored private var askingToOpen = false

    init(spaceID: String) {
        self.spaceID = spaceID
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.preferences.javaScriptCanOpenWindowsAutomatically = false
        config.dataDetectorTypes = []
        config.allowsInlineMediaPlayback = true
        config.setURLSchemeHandler(SpacePhotoScheme(), forURLScheme: SpacePhotoScheme.name)
        // The one network door a content rule list doesn't cover.
        config.userContentController.addUserScript(WKUserScript(
            source: "for (const k of ['RTCPeerConnection','webkitRTCPeerConnection','RTCDataChannel','WebTransport']) { try { delete window[k]; Object.defineProperty(window, k, { value: undefined }); } catch (e) {} } window.open = () => null;",
            injectionTime: .atDocumentStart, forMainFrameOnly: false))
        webView = WKWebView(frame: .zero, configuration: config)
        super.init()
        config.userContentController.add(WeakMessageHandler(self), name: "naiwa")
        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.isOpaque = false
        webView.backgroundColor = .clear
        webView.scrollView.backgroundColor = .clear
        webView.scrollView.keyboardDismissMode = .interactive
        webView.allowsLinkPreview = false
        #if DEBUG
        webView.isInspectable = true
        #endif
        let touch = UITapGestureRecognizer(target: self, action: #selector(touched))
        touch.cancelsTouchesInView = false
        touch.delegate = self
        webView.addGestureRecognizer(touch)
    }

    @objc private func touched() { lastTouch = Date() }

    /// Shows the saved copy at once, then checks the Mac for a newer one.
    func start() async {
        if page == nil, let cached = store.cachedPage(spaceID) { await load(cached) }
        await checkPage()
    }

    /// Fetches the page; reloads only when its layout changed.
    func checkPage() async {
        do {
            let fresh = try await store.fetchPage(spaceID)
            failure = nil
            if page?.marker != fresh.marker {
                pageError = nil
                await load(fresh)
            } else {
                page = fresh
                syncData()
            }
        } catch {
            if page == nil { failure = FriendlyError.message(for: error) }
        }
    }

    private func load(_ next: SpacePage) async {
        guard let rules = await Self.blockEverything() else {
            // Never run a page without the block in place.
            failure = String(localized: "这个空间暂时打不开，稍后再试")
            return
        }
        await flush()
        page = next
        shown = next.data
        ready = false
        creditsShown = nil
        let content = webView.configuration.userContentController
        content.removeAllContentRuleLists()
        content.add(rules)
        expectingLoad = true
        webView.loadHTMLString(next.html, baseURL: nil)
    }

    /// Hands the page the current data when it isn't what it's showing.
    func syncData() {
        guard ready, let now = store.space(spaceID)?.data, now != shown else { return }
        Task {
            // Anything typed in the last moment is posted first, so it's part of what goes back.
            await flush()
            guard ready, let space = store.space(spaceID), space.data != shown else { return }
            shown = space.data
            _ = try? await webView.callAsyncJavaScript("window.__naiwa && window.__naiwa.receive(JSON.parse(json), rev)",
                                                       arguments: ["json": space.data.json, "rev": space.rev], contentWorld: .page)
            await showCredits()
        }
    }

    /// Fetches every photo the space mentions, not only those on screen (it may be opened offline next), and lists
    /// whose they are at the end of the page.
    private func showCredits() async {
        guard let page, let space = store.space(spaceID) else { return }
        let ids = SpacePhotos.ids(in: space.data.json + page.html)
        guard ids != creditsShown else { return }
        creditsShown = ids
        let credits = await SpacePhotos.shared.credits(ids)
        guard ready, creditsShown == ids, let data = try? JSONEncoder().encode(credits), let json = String(data: data, encoding: .utf8) else { return }
        _ = try? await webView.callAsyncJavaScript("window.__naiwa && window.__naiwa.credits && window.__naiwa.credits(JSON.parse(json))", arguments: ["json": json], contentWorld: .page)
    }

    private struct PhotoRequest { let token: String; let max: Int; let cutout, name: Bool; let categories: [String] }

    private func pickPhotos(_ want: PhotoRequest) {
        SpacePhotoPicker().start(max: want.max) { [weak self] in self?.present($0) ?? false } done: { [weak self] photos in
            guard let self, !photos.isEmpty else { return }
            addingPhotos += photos.count
            Task { for photo in photos { await self.add(photo, want) } }
        }
    }

    private func add(_ photo: Data, _ want: PhotoRequest) async {
        guard let picture = await SpaceCutout.make(photo, cutout: want.cutout) else {
            addingPhotos -= 1
            photoError = String(localized: "这张照片打不开，换一张试试。")
            return
        }
        let id: String
        do {
            id = try await SpacePhotos.shared.add(picture.data, type: picture.type)
        } catch {
            addingPhotos -= 1
            photoError = FriendlyError.message(for: error)
            return
        }
        addingPhotos -= 1
        let key = String(UUID().uuidString.lowercased().filter { $0 != "-" }.prefix(10))
        await tell(want.token, ["key": key, "photo": id])
        guard want.name else { return }
        // Named one after another in the background; the next photo doesn't wait.
        Task {
            let said = await SpacePhotos.shared.describe(id, categories: want.categories)
            await tell(want.token, ["key": key, "name": said.name, "category": said.category, "color": said.color])
        }
    }

    private func tell(_ token: String, _ got: [String: String]) async {
        _ = try? await webView.callAsyncJavaScript("window.__naiwa && window.__naiwa.photo && window.__naiwa.photo(token, got)", arguments: ["token": token, "got": got], contentWorld: .page)
    }

    /// Posts the page's last, still-debounced edit.
    func flush() async {
        guard ready else { return }
        _ = try? await webView.callAsyncJavaScript("window.__naiwa && window.__naiwa.flush()", contentWorld: .page)
        // The message it posts is delivered on the next turn of the run loop.
        await Task.yield()
    }

    fileprivate func received(_ body: Any) {
        guard let message = body as? [String: Any], let type = message["type"] as? String else { return }
        switch type {
        case "ops":
            guard let raw = message["ops"], JSONSerialization.isValidJSONObject(raw),
                  let data = try? JSONSerialization.data(withJSONObject: raw),
                  let ops = try? JSONDecoder().decode([SpaceOp].self, from: data), !ops.isEmpty else { return }
            for op in ops { shown = op.applied(to: shown) }
            store.edit(spaceID, ops: ops)
            syncData()
        case "summary":
            if let text = message["text"] as? String { store.edit(spaceID, summary: String(text.prefix(60))) }
        case "ask":
            guard justTouched, let text = message["text"] as? String, !text.isEmpty else { return }
            onAsk(String(text.prefix(2000)))
        case "open":
            guard justTouched, let text = message["url"] as? String, let url = URL(string: text) else { return }
            confirmOpen(url)
        case "header":
            header = (message["kind"] as? String).flatMap(Header.init) ?? .none
        case "space":
            guard justTouched, let id = message["id"] as? String, store.space(id) != nil else { return }
            onOpenSpace(id)
        case "photos":
            guard justTouched, let token = message["token"] as? String else { return }
            pickPhotos(PhotoRequest(token: String(token.prefix(40)), max: min(20, max(1, message["max"] as? Int ?? 9)), cutout: message["cutout"] as? Bool ?? false,
                                    name: message["name"] as? Bool ?? false, categories: ((message["categories"] as? [String]) ?? []).prefix(20).map { String($0.prefix(40)) }))
        case "haptic":
            if message["style"] as? String == "success" { Haptics.success() } else { Haptics.select() }
        case "error":
            pageError = String((message["message"] as? String ?? "").prefix(600))
        default:
            break
        }
    }

    /// Leaving the space only ever follows a tap, never a script on its own.
    private var justTouched: Bool { Date().timeIntervalSince(lastTouch) < 3 }

    private func confirmOpen(_ url: URL) {
        guard ["http", "https"].contains(url.scheme?.lowercased() ?? ""), let host = url.host(), !askingToOpen else { return }
        askingToOpen = true
        // Apple Maps links open the app, so say which place instead of the site.
        let map = host == "maps.apple.com"
        let place = map ? URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems.flatMap { items in (items.first { $0.name == "q" } ?? items.first)?.value } : nil
        let alert = UIAlertController(title: map ? String(localized: "在「地图」里打开？") : String(localized: "用浏览器打开？"), message: map ? place : host, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: String(localized: "取消"), style: .cancel) { [weak self] _ in self?.askingToOpen = false })
        alert.addAction(UIAlertAction(title: String(localized: "打开"), style: .default) { [weak self] _ in
            self?.askingToOpen = false
            UIApplication.shared.open(url)
        })
        if !present(alert) { askingToOpen = false }
    }

    fileprivate func present(_ alert: UIViewController) -> Bool {
        guard var top = webView.window?.rootViewController else { return false }
        while let next = top.presentedViewController, !next.isBeingDismissed { top = next }
        top.present(alert, animated: true)
        return true
    }

    /// Blocks every load over any scheme that leaves the page. Compiled once.
    private static var rules: WKContentRuleList?
    private static func blockEverything() async -> WKContentRuleList? {
        if let rules { return rules }
        let json = "[" + ["^https?:", "^wss?:", "^ftp:", "^file:"].map {
            "{\"trigger\":{\"url-filter\":\"\($0)\"},\"action\":{\"type\":\"block\"}}"
        }.joined(separator: ",") + "]"
        do {
            rules = try await WKContentRuleListStore.default().compileContentRuleList(forIdentifier: "naiwa-space-offline", encodedContentRuleList: json)
        } catch { netLog.error("space rules: \(String(describing: error), privacy: .public)") }
        return rules
    }
}

/// The content controller keeps its handler forever: this one lets the page go.
private final class WeakMessageHandler: NSObject, WKScriptMessageHandler {
    weak var target: SpacePageController?
    init(_ target: SpacePageController) { self.target = target }
    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.frameInfo.isMainFrame else { return }
        target?.received(message.body)
    }
}

extension SpacePageController: WKNavigationDelegate, WKUIDelegate, UIGestureRecognizerDelegate {
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard action.targetFrame?.isMainFrame == true, let url = action.request.url, url.scheme == "about" else { return .cancel }
        if expectingLoad { expectingLoad = false; return .allow }
        // Jumping to an anchor inside the page.
        return url.fragment != nil ? .allow : .cancel
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        ready = true
        syncData()
        Task { await showCredits() }
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        ready = false
        crashes += 1
        guard crashes <= 3, let page else { pageError = String(localized: "页面一直崩溃"); return }
        Task { await load(page) }
    }

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }

    // The page's alert / confirm / prompt.
    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping () -> Void) {
        let alert = UIAlertController(title: nil, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: String(localized: "好"), style: .default) { _ in completionHandler() })
        if !present(alert) { completionHandler() }
    }

    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping (Bool) -> Void) {
        let alert = UIAlertController(title: nil, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: String(localized: "取消"), style: .cancel) { _ in completionHandler(false) })
        alert.addAction(UIAlertAction(title: String(localized: "确定"), style: .default) { _ in completionHandler(true) })
        if !present(alert) { completionHandler(false) }
    }

    func webView(_ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String, defaultText: String?, initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping (String?) -> Void) {
        let alert = UIAlertController(title: nil, message: prompt, preferredStyle: .alert)
        alert.addTextField { $0.text = defaultText }
        alert.addAction(UIAlertAction(title: String(localized: "取消"), style: .cancel) { _ in completionHandler(nil) })
        alert.addAction(UIAlertAction(title: String(localized: "确定"), style: .default) { _ in completionHandler(alert.textFields?.first?.text ?? "") })
        if !present(alert) { completionHandler(nil) }
    }
}

struct SpaceWebView: UIViewRepresentable {
    let controller: SpacePageController
    func makeUIView(context: Context) -> WKWebView { controller.webView }
    func updateUIView(_ view: WKWebView, context: Context) {}
}
