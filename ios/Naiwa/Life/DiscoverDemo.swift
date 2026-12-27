import SwiftUI

/// Sample content for 发现, switched on in 设置 → 演示. Nothing here touches the network.
enum DiscoverDemo {
    static let storageKey = "naiwaDiscoverDemo"

    struct Item: Identifiable, Hashable {
        var pick: Pick
        var source: DiscoverSource
        /// Why Naiwa put it in front of you.
        var reason: String
        var minutes: Int
        var id: String { pick.id }
        /// Bundled photo, if the asset exists.
        var cover: UIImage? { pick.photo.flatMap { UIImage(named: $0) } }
    }

    static var items: [Item] {
        func item(_ id: String, _ source: DiscoverSource, _ emoji: String, _ title: LocalizedStringResource, hoursAgo: Double,
                  minutes: Int, reason: LocalizedStringResource, link: String? = nil, _ note: LocalizedStringResource) -> Item {
            Item(pick: Pick(id: "demo:" + id, title: String(localized: title), note: String(localized: note), topic: source.title, minutes: minutes,
                            date: Date().addingTimeInterval(-hoursAgo * 3600), source: link, photo: "cover-" + id, emoji: emoji),
                 source: source, reason: String(localized: reason), minutes: minutes)
        }
        return [
            item("brief", .naiwa, "🗞", "AI 早报：今天值得看的三件事", hoursAgo: 1.5, minutes: 3,
                 reason: "你每天 8:30 的定时任务", """
                 ## 今天的三件事

                 1. **端侧模型又快了一倍**：新一代手机芯片跑 8B 模型做到每秒 40 token，离线语音助手开始变得可用。
                 2. **开源 Agent 框架合并**：两个主流项目宣布共用一套工具协议，插件可以互通。
                 3. **AI 搜索开始标注来源可信度**：结果旁会显示「一手来源」「转述」等标签。

                 > 奶蛙的看法：第 1 条和你在做的语音输入最相关，值得花五分钟读原文。
                 """),
            item("weekend", .naiwa, "🗺️", "周末去哪：湾区三个好去处", hoursAgo: 20, minutes: 4,
                 reason: "每周五的定时任务，开放时间已核实", """
                 周六晴，最高 19°C，适合出门。

                 - **Point Reyes 灯塔**：周六 10:00–16:30 开放，建议上午去，下午风大。
                 - **Ferry Building 农夫市集**：周六 8:00–14:00，早点去能买到刚出炉的酸面包。
                 - **Muir Woods**：需要提前预约停车，周末名额通常周四就满了。
                 """),
            item("airpods", .naiwa, "🎧", "留意：AirPods Pro 降价了", hoursAgo: 5, minutes: 1,
                 reason: "你问过哪里买最便宜", """
                 目前最低 **$189**，比上周低 $30。

                 - 官方渠道仍是原价
                 - 两家大型零售商同时降价，库存充足
                 - 历史最低是 $179，出现在去年黑五

                 如果不急，可以等等；要买的话现在已经是不错的价格。
                 """),
            item("brunch", .xiaohongshu, "🥞", "Mission 区五家早午餐，本地人私藏", hoursAgo: 3, minutes: 4,
                 reason: "你喜欢冰燕麦拿铁，这几家都有", """
                 一位在旧金山住了六年的博主整理的清单，评论区 2000+ 收藏。

                 1. 街角那家排队最长的松饼店：周末 9 点前去不用等
                 2. 带小院子的咖啡馆：燕麦拿铁是招牌
                 3. 墨西哥式早餐卷：分量大，两个人分一份刚好

                 奶蛙核对过：五家里有四家周末营业到 15:00。
                 """),
            item("sfmoma", .events, "🎨", "SFMOMA 周六夜场：免费入场与现场 DJ", hoursAgo: 8, minutes: 2,
                 reason: "你问过 SFMOMA 周六几点开门", link: "https://www.sfmoma.org", """
                 本周六 18:00–21:00 夜场，湾区居民免费，需提前在官网领票。

                 - 五楼新展首周开放
                 - 中庭有现场 DJ 和小食摊
                 - 地铁 Montgomery 站步行 6 分钟
                 """),
            item("otters", .events, "🦦", "蒙特雷水族馆：海獭喂食时间", hoursAgo: 2, minutes: 1,
                 reason: "你明天去蒙特雷", """
                 明天的喂食场次：**10:30、13:30、15:30**。

                 按你 8:30 出发、10:30 前后到的安排，正好赶上第一场。建议先去海獭区，再逛开放海洋馆。
                 """),
            item("focus", .podcast, "🎙️", "《慢慢来》第 112 期：为什么我们越来越难专注", hoursAgo: 10, minutes: 48,
                 reason: "你最近收藏了三篇关于注意力的文章", """
                 48 分钟，两位主持人聊注意力和手机。

                 **奶蛙帮你听过的要点**
                 - 「专注」不是意志力问题，而是环境设计问题
                 - 把通知分成「需要我」和「告诉我」两类
                 - 第 31 分钟有一个很实用的「单任务早晨」做法
                 """),
            item("reading", .podcast, "📚", "《通勤十五分钟》：给忙碌的人的读书法", hoursAgo: 30, minutes: 16,
                 reason: "适合你的通勤时长", """
                 一期刚好一段通勤的长度。

                 核心方法：**先读目录和结论，再决定要不要读完**。主持人每周读三本书，但只精读其中一本。
                 """),
            item("weekly", .newsletter, "📬", "产品周报：本周五个值得看的发布", hoursAgo: 14, minutes: 5,
                 reason: "来自你的 Gmail，奶蛙已提炼要点", """
                 你订阅的周报，原文 3200 字，这里是要点：

                 1. 一款笔记应用上线了「每日回顾」，和奶蛙的发现页思路很像
                 2. 两个日历应用加入了自然语言排程
                 3. 一家初创公司开放了个人数据导出接口

                 原邮件在你的收件箱里，搜「产品周报」即可。
                 """),
            item("glass", .youtube, "🎬", "10 分钟看懂 Liquid Glass 设计语言", hoursAgo: 26, minutes: 10,
                 reason: "和你在做的 iOS 项目相关", link: "https://www.youtube.com", """
                 一位设计师拆解新系统的玻璃材质：什么时候该用、什么时候会伤可读性。

                 - 2:10 玻璃只放在「浮在内容上方」的控件
                 - 5:40 文字放在玻璃上时如何保证对比度
                 - 8:15 常见错误：给整页背景加玻璃
                 """),
            item("pension", .wechat, "💰", "一篇讲清楚：个人养老金值不值得开", hoursAgo: 36, minutes: 7,
                 reason: "你上个月问过税务相关的问题", """
                 作者用三个不同收入档的例子算了一遍账。

                 - 年收入越高，抵税效果越明显
                 - 资金要到退休才能取出，流动性是最大代价
                 - 先开户不存钱也可以，年底再决定是否存入
                 """),
            item("ledger", .jike, "⚡", "有人分享了自己的 AI 记账工作流", hoursAgo: 6, minutes: 2,
                 reason: "你关注的「效率工具」圈子里热度最高", """
                 截图发给 AI，自动识别金额、分类，每周日生成一份花销小结。

                 评论里有人补充：配合快捷指令，拍完小票不用打开任何应用。
                 """),
            item("localfirst", .rss, "🧩", "本地优先软件的十年：我们学到了什么", hoursAgo: 12, minutes: 12,
                 reason: "来自你订阅的技术博客", """
                 作者回顾了十年来「数据先存在自己设备上」的实践。

                 - 同步冲突比想象中少，难的是权限和分享
                 - 用户最在意的是「离线也能用」，而不是架构本身
                 - 下一步：端侧 AI 让本地数据更有价值
                 """),
            item("commute", .rss, "📱", "用快捷指令把通勤时间变成播客时间", hoursAgo: 40, minutes: 6,
                 reason: "来自你订阅的数码刊物", """
                 一个自动化：连上车载蓝牙时，自动播放稍后再听列表里最短的一期。

                 文末附了可以直接导入的快捷指令。
                 """),
        ]
    }
}

/// Where a Discover item came from.
enum DiscoverSource: String, CaseIterable, Identifiable, Hashable {
    case naiwa, xiaohongshu, events, podcast, newsletter, youtube, wechat, jike, rss

    var id: String { rawValue }

    var title: String {
        switch self {
        case .naiwa: String(localized: "奶蛙定时")
        case .xiaohongshu: String(localized: "小红书")
        case .events: String(localized: "同城活动")
        case .podcast: String(localized: "播客")
        case .newsletter: String(localized: "邮件简报")
        case .youtube: "YouTube"
        case .wechat: String(localized: "公众号")
        case .jike: String(localized: "即刻")
        case .rss: "RSS"
        }
    }

    var symbol: String {
        switch self {
        case .naiwa: "clock.arrow.circlepath"
        case .xiaohongshu: "heart.text.square"
        case .events: "ticket"
        case .podcast: "headphones"
        case .newsletter: "envelope.open"
        case .youtube: "play.rectangle"
        case .wechat: "text.bubble"
        case .jike: "bolt"
        case .rss: "dot.radiowaves.up.forward"
        }
    }

    var color: Color {
        switch self {
        case .naiwa: StickerTheme.naiwaDeep
        case .xiaohongshu: Color(hex: 0xFF2E4D)
        case .events: StickerTheme.emerald
        case .podcast: Color(hex: 0x9B5CF6)
        case .newsletter: Color(hex: 0x3B82F6)
        case .youtube: Color(hex: 0xE62117)
        case .wechat: Color(hex: 0x07C160)
        case .jike: Color(hex: 0xF5B800)
        case .rss: Color(hex: 0xF97316)
        }
    }
}

/// 发现 filled with sample data: a source filter, then either a swipeable card deck or a feed.
struct DiscoverDemoView: View {
    let cardMode: Bool
    @Environment(LifeStore.self) private var life
    @Environment(\.colorScheme) private var scheme
    @State private var source: DiscoverSource?
    /// Swiped-away cards, most recent last, so the last one can be undone.
    @State private var swiped: [String] = []
    @State private var opened: Pick?
    @State private var topDrag: CGSize = .zero

    private let all = DiscoverDemo.items
    private var palette: NaiwaPalette { NaiwaPalette(scheme) }
    private var filtered: [DiscoverDemo.Item] {
        all.filter { source == nil || $0.source == source }
    }
    private var deck: [DiscoverDemo.Item] { filtered.filter { !swiped.contains($0.id) } }

    var body: some View {
        VStack(spacing: 0) {
            chips
            if cardMode {
                cards.transition(.opacity)
            } else {
                feed.transition(.opacity)
            }
        }
        .navigationDestination(item: $opened) { PickDetail(pick: $0) }
    }

    // MARK: Source filter

    private var chips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                chip(nil)
                ForEach(DiscoverSource.allCases) { chip($0) }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 2)
        }
        .padding(.bottom, 12)
    }

    private func chip(_ value: DiscoverSource?) -> some View {
        let selected = source == value
        return Button {
            withAnimation(.snappy) { source = selected ? nil : value }
        } label: {
            HStack(spacing: 5) {
                if let value {
                    Image(systemName: value.symbol)
                        .font(.system(size: 10.5, weight: .bold))
                        .foregroundStyle(selected ? palette.onInk : value.color)
                }
                Text(value?.title ?? String(localized: "全部"))
            }
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(selected ? palette.onInk : palette.ink.opacity(0.8))
            .padding(.horizontal, 11)
            .frame(height: 30)
            .background(Capsule().fill(selected ? palette.ink : palette.subtleFill))
        }
        .buttonStyle(.plain)
        .sensoryFeedback(.selection, trigger: selected)
    }

    // MARK: Cards

    /// Full-height photo cards with the buttons floating over their bottom edge, Tinder style.
    private var cards: some View {
        ZStack(alignment: .bottom) {
            if deck.isEmpty {
                finished.frame(maxHeight: .infinity)
            } else {
                ForEach(Array(deck.prefix(2).enumerated().reversed()), id: \.element.id) { index, item in
                    SwipeCard(item: item, depth: index, drag: index == 0 ? $topDrag : .constant(.zero),
                              lift: index == 1 ? min(1, Double(abs(topDrag.width) + max(0, -topDrag.height)) / 160) : 0) { direction in
                        decide(item, direction)
                    } onOpen: {
                        opened = item.pick
                    }
                }
                actionRow.padding(.bottom, 18)
            }
        }
        .padding(.horizontal, 10)
        .padding(.bottom, 8)
    }

    /// How far the top card is toward each decision, 0…1, so its button can light up.
    private var progress: (left: Double, right: Double, up: Double) {
        (min(1, max(0, -topDrag.width / 110)), min(1, max(0, topDrag.width / 110)), min(1, max(0, -topDrag.height / 130)))
    }

    private var actionRow: some View {
        HStack(spacing: 16) {
            DeckButton(symbol: "arrow.uturn.backward", size: 46, tint: Color(hex: 0xF5B700), label: "撤回") {
                withAnimation(.snappy) { _ = swiped.popLast() }
            }
            .disabled(swiped.isEmpty)
            .opacity(swiped.isEmpty ? 0.45 : 1)
            DeckButton(symbol: "xmark", size: 62, tint: SwipeCard.skipColor, label: "跳过", lit: progress.left) {
                if let top = deck.first { decide(top, .left) }
            }
            DeckButton(symbol: "bubble.left.fill", size: 46, tint: SwipeCard.chatColor, label: "和奶蛙聊聊", lit: progress.up) {
                if let top = deck.first { decide(top, .up) }
            }
            DeckButton(symbol: "heart.fill", size: 62, tint: SwipeCard.likeColor, label: "喜欢", lit: progress.right) {
                if let top = deck.first { decide(top, .right) }
            }
            DeckButton(symbol: "arrow.up.right", size: 46, tint: Color(hex: 0xA78BFA), label: "查看全文") {
                if let top = deck.first { opened = top.pick }
            }
        }
    }

    private var finished: some View {
        VStack(spacing: 12) {
            Image("NaiwaIdlePhone").resizable().scaledToFit().frame(height: 130)
            Text("这一摞看完了").font(.system(size: 20, weight: .bold)).foregroundStyle(palette.ink)
            Text("你喜欢的，奶蛙会多找一些类似的。")
                .font(.system(size: 15)).foregroundStyle(palette.softInk).multilineTextAlignment(.center)
            Button("再看一遍") { withAnimation(.snappy) { swiped.removeAll { id in filtered.contains { $0.id == id } } } }
                .buttonStyle(NaiwaSecondaryButton())
                .frame(maxWidth: 200)
                .padding(.top, 6)
        }
        .padding(.horizontal, 20)
    }

    private func decide(_ item: DiscoverDemo.Item, _ direction: SwipeCard.Direction) {
        topDrag = .zero
        withAnimation(.snappy) { swiped.append(item.id) }
        switch direction {
        case .right: life.setLiked(item.pick, true)
        case .up: life.discuss(String(localized: "想聊聊「\(item.pick.title)」：") + "\n" + String(item.pick.shareText.prefix(3000)))
        case .left: break
        }
    }

    // MARK: Feed

    private var feed: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                ForEach(filtered.sorted { $0.pick.date > $1.pick.date }) { item in
                    Button { opened = item.pick } label: { FeedCard(item: item) }
                        .buttonStyle(PressScale(amount: 0.98))
                        .contextMenu {
                            Button { life.setLiked(item.pick, !life.liked(item.pick)) } label: {
                                Label(life.liked(item.pick) ? "取消喜欢" : "喜欢",
                                      systemImage: life.liked(item.pick) ? "heart.slash" : "heart")
                            }
                            Button { life.toggleSaved(item.pick) } label: {
                                Label(life.saved(item.pick) ? "取消收藏" : "加入收藏",
                                      systemImage: life.saved(item.pick) ? "bookmark.slash" : "bookmark")
                            }
                            Button { life.discuss(String(localized: "想聊聊「\(item.pick.title)」：") + "\n" + String(item.pick.shareText.prefix(3000))) } label: {
                                Label("和奶蛙聊聊", systemImage: "bubble.left")
                            }
                        }
                }
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 28)
        }
    }
}

/// Shrinks a little while pressed.
struct PressScale: ButtonStyle {
    var amount: CGFloat = 0.92
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? amount : 1)
            .animation(.snappy(duration: 0.18), value: configuration.isPressed)
    }
}

/// Small colored label naming where an item came from.
struct SourceBadge: View {
    let source: DiscoverSource
    var onCard = false
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: source.symbol).font(.system(size: 10, weight: .bold))
            Text(source.title).font(.system(size: 12, weight: .semibold))
        }
        .foregroundStyle(source.color)
        .padding(.horizontal, 8)
        .frame(height: 22)
        .background(Capsule().fill(onCard ? AnyShapeStyle(.regularMaterial) : AnyShapeStyle(source.color.opacity(0.12))))
    }
}

/// Round button floating over the deck. Fills with its color as the card is dragged toward it.
struct DeckButton: View {
    let symbol: String
    let size: CGFloat
    let tint: Color
    let label: LocalizedStringKey
    var lit: Double = 0
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size * 0.4, weight: .heavy))
                .foregroundStyle(lit > 0.5 ? .white : tint)
                .frame(width: size, height: size)
                .background(Circle().fill(.ultraThinMaterial.opacity(1 - lit)))
                .background(Circle().fill(Color.black.opacity(0.35 * (1 - lit))))
                .background(Circle().fill(tint.opacity(lit)))
                .overlay(Circle().stroke(tint.opacity(0.9), lineWidth: 1.5))
                .scaleEffect(1 + lit * 0.12)
                .environment(\.colorScheme, .dark)
        }
        .buttonStyle(PressScale(amount: 0.88))
        .accessibilityLabel(label)
        .animation(.snappy(duration: 0.15), value: lit)
    }
}

/// One full-bleed photo card. Drag right to like, left to skip, up to discuss; tap to read.
struct SwipeCard: View {
    enum Direction { case left, right, up }

    static let likeColor = Color(hex: 0x1FD18A)
    static let skipColor = Color(hex: 0xFF4D6D)
    static let chatColor = Color(hex: 0x3BA3FF)

    let item: DiscoverDemo.Item
    /// 0 is the top card.
    let depth: Int
    @Binding var drag: CGSize
    /// For the card underneath: how far the top card has been dragged away, 0…1.
    var lift: Double = 0
    let onSwipe: (Direction) -> Void
    let onOpen: () -> Void

    @State private var leaving: Direction?
    private let threshold: CGFloat = 110

    var body: some View {
        card
            .scaleEffect(depth == 0 ? 1 : 0.94 + 0.06 * lift)
            .offset(offset)
            .rotationEffect(.degrees(Double(offset.width) / 18), anchor: UnitPoint(x: 0.5, y: 1.4))
            .allowsHitTesting(depth == 0)
            .gesture(depth == 0 ? dragGesture : nil)
            .onTapGesture { onOpen() }
            .animation(.snappy, value: depth)
            .sensoryFeedback(.impact(weight: .medium), trigger: leaving != nil)
            .accessibilityElement(children: .combine)
            .accessibilityAction(named: "喜欢") { onSwipe(.right) }
            .accessibilityAction(named: "跳过") { onSwipe(.left) }
            .accessibilityAction(named: "和奶蛙聊聊") { onSwipe(.up) }
    }

    private var offset: CGSize {
        guard depth == 0 else { return .zero }
        switch leaving {
        case .left: return CGSize(width: -800, height: drag.height + 80)
        case .right: return CGSize(width: 800, height: drag.height + 80)
        case .up: return CGSize(width: drag.width, height: -1100)
        case nil: return drag
        }
    }

    private var dragGesture: some Gesture {
        DragGesture()
            .onChanged { drag = $0.translation }
            .onEnded { value in
                let t = value.predictedEndTranslation
                let direction: Direction? =
                    t.width > threshold * 1.5 || value.translation.width > threshold ? .right
                    : t.width < -threshold * 1.5 || value.translation.width < -threshold ? .left
                    : value.translation.height < -threshold * 1.2 ? .up
                    : nil
                guard let direction else {
                    withAnimation(.spring(response: 0.4, dampingFraction: 0.65)) { drag = .zero }
                    return
                }
                withAnimation(.easeIn(duration: 0.25)) { leaving = direction }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.22) { onSwipe(direction) }
            }
    }

    private var card: some View {
        let shape = RoundedRectangle(cornerRadius: 22, style: .continuous)
        return Color.clear
            .overlay { photo }
            .overlay {
                // Dark fade so white text reads on any photo.
                LinearGradient(stops: [
                    .init(color: .clear, location: 0.35),
                    .init(color: .black.opacity(0.55), location: 0.62),
                    .init(color: .black.opacity(0.9), location: 1),
                ], startPoint: .top, endPoint: .bottom)
            }
            .overlay(alignment: .top) {
                LinearGradient(colors: [.black.opacity(0.35), .clear], startPoint: .top, endPoint: .bottom).frame(height: 90)
            }
            .overlay(alignment: .bottomLeading) { caption }
            .overlay(alignment: .topLeading) {
                SourceBadge(source: item.source, onCard: true).environment(\.colorScheme, .dark).padding(16)
            }
            .overlay(alignment: .topLeading) {
                stamp("喜欢", Self.likeColor, -14).opacity(Double(drag.width / threshold) * 1.4).padding(.top, 60).padding(.leading, 24)
            }
            .overlay(alignment: .topTrailing) {
                stamp("跳过", Self.skipColor, 14).opacity(Double(-drag.width / threshold) * 1.4).padding(.top, 60).padding(.trailing, 24)
            }
            .overlay {
                stamp("聊聊", Self.chatColor, 0).opacity(Double(-drag.height / threshold) * 1.4 - 0.3)
            }
            .clipShape(shape)
            .shadow(color: .black.opacity(depth == 0 ? 0.18 : 0.06), radius: depth == 0 ? 16 : 6, y: 6)
    }

    @ViewBuilder private var photo: some View {
        if let cover = item.cover {
            Image(uiImage: cover).resizable().scaledToFill()
        } else {
            ZStack {
                LinearGradient(colors: [item.source.color, item.source.color.opacity(0.55)], startPoint: .topLeading, endPoint: .bottomTrailing)
                Text(item.pick.emoji ?? "✨").font(.system(size: 110))
            }
        }
    }

    /// Title and details over the photo, clear of the floating buttons.
    private var caption: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(item.pick.title)
                .font(.system(size: 27, weight: .heavy))
                .lineLimit(3)
                .fixedSize(horizontal: false, vertical: true)
                .shadow(color: .black.opacity(0.25), radius: 6, y: 2)
            HStack(spacing: 10) {
                Label(item.pick.date.formatted(.relative(presentation: .named)), systemImage: "clock")
                Label(item.minutes <= 2 ? "1 分钟读完" : "\(item.minutes) 分钟", systemImage: item.source == .podcast ? "headphones" : "book")
            }
            .font(.system(size: 13.5, weight: .semibold))
            .foregroundStyle(.white.opacity(0.85))
            Text(item.pick.preview)
                .font(.system(size: 15))
                .foregroundStyle(.white.opacity(0.85))
                .lineSpacing(3)
                .lineLimit(2)
            HStack(spacing: 7) {
                Image("NaiwaLogo").resizable().frame(width: 18, height: 18).clipShape(.rect(cornerRadius: 5))
                Text(item.reason).font(.system(size: 13, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.8)
            }
            .padding(.leading, 5).padding(.trailing, 10).frame(height: 28)
            .background(Capsule().fill(.white.opacity(0.18)))
            .padding(.top, 2)
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 18)
        .padding(.bottom, 104)
    }

    private func stamp(_ text: LocalizedStringKey, _ color: Color, _ angle: Double) -> some View {
        Text(text)
            .font(.system(size: 40, weight: .black))
            .tracking(4)
            .foregroundStyle(color)
            .padding(.horizontal, 14).padding(.vertical, 2)
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(color, lineWidth: 4.5))
            .rotationEffect(.degrees(angle))
            .allowsHitTesting(false)
    }
}


/// A demo item in the feed: source, time, title, preview and Naiwa's reason.
private struct FeedCard: View {
    let item: DiscoverDemo.Item
    @Environment(LifeStore.self) private var life
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let palette = NaiwaPalette(scheme)
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                SourceBadge(source: item.source)
                Text(item.pick.date, format: .relative(presentation: .named))
                    .font(.system(size: 12.5)).foregroundStyle(palette.softInk).lineLimit(1)
                Spacer(minLength: 4)
                if life.liked(item.pick) {
                    Image(systemName: "heart.fill").font(.system(size: 12)).foregroundStyle(SwipeCard.likeColor)
                }
            }
            HStack(alignment: .top, spacing: 14) {
                VStack(alignment: .leading, spacing: 5) {
                    Text(item.pick.title).font(.system(size: 16.5, weight: .semibold)).foregroundStyle(palette.ink).lineLimit(2)
                    Text(item.pick.preview).font(.system(size: 14)).foregroundStyle(palette.softInk).lineSpacing(2).lineLimit(2)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Group {
                    if let cover = item.cover {
                        Image(uiImage: cover).resizable().scaledToFill()
                    } else {
                        Text(item.pick.emoji ?? "✨").font(.system(size: 30))
                    }
                }
                .frame(width: 72, height: 72)
                .background(
                    LinearGradient(colors: [item.source.color.opacity(0.25), item.source.color.opacity(0.08)],
                                   startPoint: .topLeading, endPoint: .bottomTrailing)
                )
                .clipShape(.rect(cornerRadius: 16, style: .continuous))
            }
            HStack(spacing: 6) {
                Image("NaiwaLogo").resizable().frame(width: 16, height: 16).clipShape(.rect(cornerRadius: 4.5))
                Text(item.reason).font(.system(size: 12.5, weight: .medium)).foregroundStyle(palette.ink.opacity(0.6)).lineLimit(1)
            }
        }
        .padding(16)
        .background(palette.card, in: .rect(cornerRadius: 22, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).stroke(palette.stroke))
    }
}
