import SwiftUI
import PhotosUI

struct CaptureView: View {
    @Environment(LifeStore.self) var life
    @Environment(\.dismiss) var dismiss
    @State var pick: Pick = .init(id: UUID().uuidString, title: "", note: "", topic: "收藏")
    @State private var image: UIImage?
    @State private var item: PhotosPickerItem?
    @State private var error: String?
    @State private var loading = false
    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("标题", text: $pick.title, axis: .vertical).accessibilityIdentifier("title")
                    TextField("粘贴链接或写几句想法", text: $pick.note, axis: .vertical).lineLimit(3 ... 10)
                    TextField("链接", text: Binding(get: { pick.source ?? "" }, set: { pick.source = $0 }))
                        .keyboardType(.URL).textInputAutocapitalization(.never)
                    PhotosPicker(selection: $item, matching: .images) { Label("选择照片", systemImage: "photo") }
                    if let img = image ?? life
                        .image(pick.photo) { Image(uiImage: img).resizable().scaledToFit().frame(maxHeight: 220) }
                }
                if let error { Text(error).foregroundStyle(.red) }
                if SharedQueue.first()?.id == pick.id { Button("丢弃这条分享", role: .destructive) { SharedQueue.remove(pick.id); dismiss() }}
            }.navigationTitle("收藏").navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() }}
                    ToolbarItem(placement: .confirmationAction) {
                        Button("保存") { save() }
                            .disabled(loading || (pick.title + pick.note + (pick.source ?? "") + (pick.place ?? ""))
                                .trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && image == nil)
                            .accessibilityIdentifier("save")
                    }
                }
        }.onAppear { if let data = SharedQueue.image(pick.id) { image = UIImage(data: data) }}
            .task(id: item) { guard let item else { return }; loading = true; defer { loading = false }
                if let d = try? await item.loadTransferable(type: Data.self),
                   let photo = UIImage(data: d) { image = photo } else { error = String(localized: "没有读到图片，请重新选择。") }
            }
    }

    func save() {
        if let address = pick.source, !address.isEmpty, pick.link == nil {
            error = String(localized: "原始链接需要以 https:// 或 http:// 开头。")
            return
        }
        if let image {
            do { pick.photo = try life.photo(image) } catch { self.error = error.localizedDescription; return }
        }
        if pick.link == nil { pick.source = (pick.title + " " + pick.note).webLinks.first?.absoluteString }
        if pick.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { pick.title = [
            String(pick.note.prefix(40)),
            pick.link?.host,
        ].compactMap { $0 }.first { !$0.isEmpty } ?? String(localized: "照片灵感") }
        life.save(pick)
        SharedQueue.remove(pick.id); dismiss()
    }
}

extension String {
    var webLinks: [URL] {
        guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else { return [] }
        return detector.matches(in: self, range: NSRange(startIndex..., in: self)).compactMap(\.url).filter { [
            "https",
            "http",
        ].contains($0.scheme ?? "") }
    }
}

struct LibraryView: View {
    @Environment(LifeStore.self) var life
    @State private var q = ""
    @State private var add = false
    @State private var edit: Pick?
    @State private var removing: Pick?
    var body: some View {
        List {
            ForEach(life.data.saved
                .filter { q.isEmpty || $0.shareText.localizedCaseInsensitiveContains(q)
                }) { p in
                    NavigationLink { PickDetail(pick: p) } label: { PickRow(pick: p) }
                        .swipeActions {
                            Button("移除") { removing = p }.tint(.red)
                            Button("编辑") {
                                edit = p
                            }.tint(.gray)
                        }
                }
        }.overlay { if life.data.saved.isEmpty { ContentUnavailableView(
            "还没有收藏",
            systemImage: "bookmark",
            description: Text("在「报告与订阅」里收藏文章和报告，或在其他 App 里用系统分享菜单选「奶蛙」。")
        ) }}
        .navigationTitle("收藏").searchable(text: $q, prompt: "搜索收藏")
        .toolbar { Button { add = true } label: { Image(systemName: "plus") }.accessibilityLabel("添加收藏") }
        .confirmationDialog("移除「\(removing?.title ?? "")」？",
                            isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
                            titleVisibility: .visible) {
            Button("移除收藏", role: .destructive) {
                if let p = removing { withAnimation { life.data.saved.removeAll { $0.id == p.id } } }
            }
        }
        .sheet(isPresented: $add) { CaptureView() }.sheet(item: $edit) { p in CaptureView(pick: p) }
    }
}

final class FeedParser: NSObject, XMLParserDelegate {
    private var text = "", title = "", link = "", note = ""
    private var published: Date?
    private let rssDate: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "EEE, dd MMM yyyy HH:mm:ss Z"
        return f
    }()

    private var inside = false
    var results: [Pick] = []
    func parser(
        _: XMLParser,
        didStartElement name: String,
        namespaceURI _: String?,
        qualifiedName _: String?,
        attributes: [String: String]
    ) {
        if name == "entry" || name == "item" { inside = true; title = ""; link = ""; note = ""; published = nil }
        if inside, name == "link", (attributes["rel"] ?? "alternate") == "alternate",
           let href = attributes["href"] { link = href }
        text = ""
    }

    func parser(_: XMLParser, foundCharacters string: String) { text += string }
    func parser(_: XMLParser, foundCDATA data: Data) { text += String(decoding: data, as: UTF8.self) }
    func parser(_: XMLParser, didEndElement name: String, namespaceURI _: String?, qualifiedName _: String?) {
        guard inside else { return }
        let clean = text.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        switch name {
        case "pubDate": published = rssDate.date(from: clean)
        case "published", "updated": published = ISO8601Parser.parse(clean)
        case "title": title = clean
        case "link": if !clean.isEmpty { link = clean }
        case "description", "summary", "content": note = String(clean.prefix(800))
        case "item", "entry":
            inside = false
            if let url = URL(string: link), ["http", "https"].contains(url.scheme ?? ""),!title.isEmpty {
                results.append(Pick(
                    id: "feed:" + link,
                    title: title,
                    note: note.isEmpty ? String(localized: "阅读原文，看看作者怎么说。") : note,
                    topic: "订阅",
                    minutes: 5,
                    date: published ?? Date(),
                    source: link,
                    intent: url.host
                ))
            }
        default: break
        }
    }

    static func read(_ source: String) async throws -> [Pick] {
        guard let url = URL(string: source), url.scheme == "https", url.host != nil else { throw URLError(.badURL) }
        let (bytes, response) = try await URLSession.shared.bytes(for: URLRequest(url: url, timeoutInterval: 12))
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        var data = Data()
        for try await b in bytes {
            if data.count >= 4_000_000 { throw URLError(.dataLengthExceedsMaximum) }; data.append(b)
        }
        let parser = XMLParser(data: data), delegate = FeedParser()
        parser.delegate = delegate; parser.shouldResolveExternalEntities = false
        guard parser.parse(),!delegate.results.isEmpty else { throw URLError(.cannotParseResponse) }
        return Array(delegate.results.prefix(8))
    }
}

extension LifeStore {
    func updateFeeds(force: Bool = false) async {
        guard !data.feeds.isEmpty, force || Date().timeIntervalSince(data.lastRead) > 3600 else { return }
        let sources = data.feeds
        var items = [Pick]()
        for source in sources {
            if var posts = try? await FeedParser.read(source) {
                for i in posts.indices {
                    posts[i].sourceFeed = source
                }
                items += posts
            } else { items += data.articles.filter { $0.sourceFeed == source }}
        }
        guard !Task.isCancelled, sources == data.feeds else { return }
        var seen = Set<String>()
        data.articles = items.filter { seen.insert($0.id).inserted }.sorted { $0.date > $1.date }
        data.lastRead = Date()
    }
}

struct FeedsView: View {
    @Environment(LifeStore.self) var life
    private let sources = [
        ("AI · Hugging Face", "https://huggingface.co/blog/feed.xml"),
        (String(localized: "数字生活 · 少数派"), "https://sspai.com/feed"),
        (String(localized: "艺术 · Colossal"), "https://www.thisiscolossal.com/feed/"),
        (String(localized: "建筑 · designboom"), "https://www.designboom.com/feed/"),
        (String(localized: "自然与人文 · Smithsonian"), "https://www.smithsonianmag.com/rss/latest_articles/")
    ]
    @State private var address = ""
    @State private var loading = false
    @State private var failure = ""
    var body: some View {
        List {
            Section("添加刊物或创作者") {
                TextField("https://… RSS 或 Atom", text: $address).textInputAutocapitalization(.never).keyboardType(.URL)
                Button { subscribe(address) } label: {
                    if loading { HStack(spacing: 8) { ProgressView(); Text("正在读取…") } } else { Text("添加订阅") }
                }.disabled(loading || address.isEmpty)
                if !failure.isEmpty { Text(failure).foregroundStyle(.red) }
            }
            Section {
                ForEach(life.data.feeds, id: \.self) { s in
                    Text(s)
                        .swipeActions {
                            Button("取消关注", role: .destructive) {
                                life.data.feeds.removeAll { $0 == s }; life.data.articles.removeAll { $0.sourceFeed == s }
                            }
                        }
                }
            } header: { if !life.data.feeds.isEmpty { Text("已订阅") } } footer: { if !life.data.feeds.isEmpty { Text("新文章会出现在「报告与订阅」里，每小时检查一次。") } }
            Section("推荐"){
                ForEach(sources, id: \.1) { source in
                    let added = life.data.feeds.contains(source.1)
                    Button { subscribe(source.1) } label: {
                        HStack {
                            Text(source.0)
                            Spacer()
                            Image(systemName: added ? "checkmark.circle.fill":"plus.circle")
                                .foregroundStyle(Color.secondary)
                        }
                    }.disabled(loading || added)
                }
            }
        }.navigationTitle("RSS 订阅").refreshable { await life.updateFeeds(force: true) }
    }

    func subscribe(_ value: String) {
        let url = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !life.data.feeds.contains(url) else { failure = String(localized: "已经关注过了"); return }
        loading = true; failure = ""
        Task {
            defer { loading = false }
            do {
                var items = try await FeedParser.read(url)
                for i in items.indices {
                    items[i].sourceFeed = url
                }
                life.data.feeds.append(url)
                let ids = Set(life.data.articles.map(\.id))
                life.data.articles.insert(contentsOf: items.filter { !ids.contains($0.id) }, at: 0)
                address = ""
                life.data.lastRead = Date()
            } catch { failure = String(localized: "没读到订阅，请检查 HTTPS 地址和网络。") }
        }
    }
}
