import SwiftUI

/// What Naiwa suggests doing, in three steps: the plan; tap for why it fits you; then the posts you saved.
struct SuggestionCards: View {
    @Bindable var store: AgentStore
    let events: [ToolEvent]
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let palette = NaiwaPalette(scheme)
        ForEach(events.filter { $0.suggestion != nil }) { event in
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array((event.suggestion?.picks ?? []).enumerated()), id: \.offset) { index, pick in
                    if index > 0 { Rectangle().fill(palette.stroke).frame(height: 1).padding(.horizontal, 14) }
                    row(pick, id: "\(event.id)#\(index)", isMain: index == 0, palette)
                }
            }
            .background(palette.subtleFill, in: .rect(cornerRadius: 16, style: .continuous))
        }
    }

    private func row(_ pick: Suggestion.Option, id: String, isMain: Bool, _ palette: NaiwaPalette) -> some View {
        let open = store.openSuggestion == id
        return VStack(alignment: .leading, spacing: 12) {
            Button {
                withAnimation(.snappy(duration: 0.28)) { store.openSuggestion = open ? nil : id }
            } label: {
                HStack(alignment: .top, spacing: 10) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(pick.title)
                            .font(isMain ? .headline : .subheadline.weight(.semibold))
                            .foregroundStyle(palette.ink)
                        HStack(spacing: 6) {
                            if pick.offbeat == true {
                                Text("冷门")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(palette.ink)
                                    .padding(.horizontal, 6).padding(.vertical, 2)
                                    .background(StickerTheme.butter.opacity(palette.isDark ? 0.25 : 0.55), in: .capsule)
                            }
                            if !pick.when.isEmpty { Text(pick.when).font(.footnote).foregroundStyle(palette.softInk) }
                        }
                        if isMain || open {
                            Text(pick.line).font(.subheadline).foregroundStyle(palette.ink).padding(.top, 2)
                        }
                    }
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    Image(systemName: "chevron.down")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(palette.softInk.opacity(0.7))
                        .rotationEffect(.degrees(open ? 180 : 0))
                        .padding(.top, 4)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint(open ? "收起" : "看看为什么适合你")

            if open {
                VStack(alignment: .leading, spacing: 10) {
                    if !pick.why.isEmpty {
                        Text(pick.why).font(.subheadline).foregroundStyle(palette.softInk)
                    }
                    ForEach(Array(pick.saved.enumerated()), id: \.offset) { _, item in source(item, icon: "bookmark", palette) }
                    if let page = pick.source { source(page, icon: "globe", palette) }
                }
                .transition(.opacity)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(.horizontal, 14).padding(.vertical, 12)
    }

    /// A saved item or a page found for the plan; one with a link opens it.
    @ViewBuilder private func source(_ item: Suggestion.Source, icon: String, _ palette: NaiwaPalette) -> some View {
        let label = HStack(spacing: 8) {
            Image(systemName: icon).font(.footnote).foregroundStyle(palette.softInk).frame(width: 18)
            VStack(alignment: .leading, spacing: 1) {
                Text(item.title).font(.footnote.weight(.semibold)).foregroundStyle(palette.ink).lineLimit(2)
                // Gemini's search links go through a Google address; their title is already the site.
                if let host = item.link?.host, host != "vertexaisearch.cloud.google.com" { Text(host.replacingOccurrences(of: "www.", with: "")).font(.caption).foregroundStyle(palette.softInk).lineLimit(1) }
            }
            .multilineTextAlignment(.leading)
            Spacer(minLength: 4)
            if item.link != nil { Image(systemName: "arrow.up.right").font(.caption.weight(.semibold)).foregroundStyle(palette.softInk) }
        }
        .frame(minHeight: 32)
        .contentShape(Rectangle())
        if let link = item.link {
            Link(destination: link) { label }.accessibilityHint("打开原文")
        } else {
            label
        }
    }
}

// MARK: - Sending 收藏 to the Mac

extension CloudAgentClient {
    /// The Mac's copy becomes this set. Words and links only: photos stay on the phone.
    func putSaved(_ picks: [Pick]) async throws {
        struct Item: Encodable { let id, title, note, savedAt: String; let url, place: String? }
        struct Reply: Decodable { let ok: Bool }
        let dates = ISO8601DateFormatter()
        let items = picks.sorted { $0.date > $1.date }.prefix(500).map {
            Item(id: $0.id, title: String($0.title.prefix(200)), note: String($0.note.prefix(2000)), savedAt: dates.string(from: $0.date),
                 url: $0.link?.absoluteString, place: $0.place)
        }
        let _: Reply = try await send(makeRequest(path: "/api/saved", method: "PUT", body: JSONEncoder().encode(["items": items])))
    }
}

// MARK: - Demo

enum SuggestionDemo {
    private static func link(_ page: String) -> String { "https://en.wikipedia.org/wiki/" + page }
    private static let print = String(localized: "两小时做一张蓝晒")
    private static let riso = String(localized: "孔版印刷的颜色为什么好看")
    private static let books = String(localized: "旧书市集怎么逛")
    private static let towers = String(localized: "城市里还剩几座老水塔")
    private static let coffee = String(localized: "想学会冲一杯不苦的咖啡")

    static var saved: [Pick] {
        func pick(_ id: String, _ title: String, _ note: String, days: Double, _ page: String? = nil) -> Pick {
            Pick(id: "demo:saved:" + id, title: title, note: note, topic: "收藏", date: Date().addingTimeInterval(-days * 86400), source: page.map(link))
        }
        return [
            pick("print", print, String(localized: "不用暗房，有太阳和水就行。晒好要晾一会儿。"), days: 3, "Cyanotype"),
            pick("coffee", coffee, String(localized: "先从水温和研磨粗细试起。"), days: 10),
            pick("riso", riso, String(localized: "一次只印一个颜色，叠出来的误差反而好看。"), days: 38, "Risograph"),
            pick("books", books, String(localized: "早点去，先翻版权页，再看书脊。"), days: 64, "Flea_market"),
            pick("towers", towers, String(localized: "把还在的几座连起来，刚好是一条散步路线。"), days: 126, "Water_tower"),
        ]
    }

    static let question = String(localized: "我有一天空闲，告诉我该干嘛？")
    static let reply = String(localized: "去晒一张蓝晒，晾干的时候逛旧书市集。\n\n你收的东西里有三条都跟纸和手工有关，前后隔了两个月，自己可能没发现。")

    static var event: ToolEvent {
        func source(_ title: String, _ page: String? = nil) -> Suggestion.Source { .init(title: title, url: page.map(link)) }
        return ToolEvent(id: "tool_suggest", name: "recommend", label: "", status: "done", detail: "", color: .butter, suggestion: Suggestion(picks: [
            .init(title: String(localized: "晒一张蓝晒，再给它淘本旧书"), when: String(localized: "上午十点到下午三点"),
                  line: String(localized: "趁上午太阳好先晒图，晾着的时候去旧书市集，挑一本配得上它的书夹进去。"),
                  why: String(localized: "「两小时做一张蓝晒」和「孔版印刷的颜色为什么好看」都是手工印东西，「旧书市集怎么逛」正好给这张图找个去处。"),
                  saved: [source(print, "Cyanotype"), source(riso, "Risograph"), source(books, "Flea_market")]),
            .init(title: String(localized: "沿着老水塔走一圈"), when: String(localized: "傍晚，两小时"),
                  line: String(localized: "从最近的一座开始，走到天黑，每座拍一张。"),
                  why: String(localized: "「城市里还剩几座老水塔」是你四个月前收的。这条路线不用订票，也很少有人专门去走。"),
                  offbeat: true, saved: [source(towers, "Water_tower")]),
            .init(title: String(localized: "在家练到一杯不苦的咖啡"), when: String(localized: "下雨就选这个"),
                  line: String(localized: "同一包豆子冲四杯，每杯只改一个变量。"),
                  why: String(localized: "你记过「想学会冲一杯不苦的咖啡」，缺的正好是一段不被打断的时间。"),
                  saved: [source(coffee)]),
        ]))
    }
}
