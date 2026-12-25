import SwiftUI

/// What Naiwa found for you: reports from recurring routines, then updates from RSS feeds.
struct DiscoverView: View {
    @Environment(LifeStore.self) private var life
    @Environment(AgentStore.self) private var store
    @Environment(\.colorScheme) private var scheme
    @State private var newRoutine = false
    @State private var showFeeds = false
    @AppStorage(DiscoverDemo.storageKey) private var demo = false
    /// `-naiwaDemoFeed 1` opens on the feed instead of the cards, for screenshots.
    @State private var cardMode = !UserDefaults.standard.bool(forKey: "naiwaDemoFeed")

    private var palette: NaiwaPalette { NaiwaPalette(scheme) }
    private var reports: [Pick] { life.reports(store.runs, routines: store.routines) }
    private var articles: [Pick] { Array(life.freshArticles.prefix(40)) }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                header
                if demo {
                    DiscoverDemoView(cardMode: cardMode)
                } else {
                    realFeed
                }
            }
            .background(palette.canvas.ignoresSafeArea())
            .toolbar(.hidden, for: .navigationBar)
            .navigationTitle("发现")
            .navigationDestination(for: Pick.self) { PickDetail(pick: $0) }
            .navigationDestination(isPresented: $showFeeds) { FeedsView() }
            .sheet(isPresented: $newRoutine) { RoutineEditor() }
            .task { await life.updateFeeds() }
        }
    }

    /// Date, title and controls in one row, in place of a navigation bar that would leave the top empty.
    private var header: some View {
        HStack(alignment: .bottom, spacing: 10) {
            VStack(alignment: .leading, spacing: 1) {
                Text(Date(), format: .dateTime.month().day().weekday(.wide))
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(palette.softInk)
                Text("发现")
                    .font(.system(size: 30, weight: .bold))
                    .foregroundStyle(palette.ink)
            }
            Spacer()
            if demo { modeSwitch }
            Menu {
                Button { newRoutine = true } label: { Label("新建定时任务", systemImage: "clock.badge.plus") }
                Button { showFeeds = true } label: { Label("管理 RSS 订阅", systemImage: "dot.radiowaves.up.forward") }
                Divider()
                Toggle(isOn: $demo.animation(.snappy)) { Label("演示数据", systemImage: "tray.full") }
            } label: {
                Image(systemName: "plus")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(palette.ink)
                    .frame(width: 36, height: 36)
                    .background(Circle().fill(palette.subtleFill))
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("添加")
        }
        .padding(.horizontal, 20)
        .padding(.top, 8)
        .padding(.bottom, 12)
    }

    /// Cards ⇄ feed, as two icons in one capsule.
    private var modeSwitch: some View {
        HStack(spacing: 2) {
            ForEach([true, false], id: \.self) { cards in
                let on = cardMode == cards
                Button {
                    withAnimation(.snappy) { cardMode = cards }
                } label: {
                    Image(systemName: cards ? "rectangle.stack" : "list.bullet")
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(on ? palette.onInk : palette.softInk)
                        .frame(width: 34, height: 32)
                        .background(Capsule().fill(on ? palette.ink : .clear))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(cards ? "卡片" : "信息流")
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        .padding(2)
        .background(Capsule().fill(palette.subtleFill))
        .sensoryFeedback(.selection, trigger: cardMode)
    }

    private var realFeed: some View {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    if MacLink.shared.reach == .offline {
                        Label("连不上你的 Mac，先看之前的内容。", systemImage: "wifi.exclamationmark")
                            .font(.system(size: 14))
                            .foregroundStyle(palette.softInk)
                    }
                    if reports.isEmpty && articles.isEmpty {
                        emptyState
                    }
                    if !reports.isEmpty {
                        sectionTitle("奶蛙替你留意")
                        ForEach(reports) { p in
                            NavigationLink(value: p) { ReportCard(pick: p) }
                                .buttonStyle(.plain)
                                .contextMenu { menu(p) }
                        }
                    }
                    if !articles.isEmpty {
                        sectionTitle("订阅更新").padding(.top, reports.isEmpty ? 0 : 12)
                        ForEach(articles) { p in
                            NavigationLink(value: p) { ArticleCard(pick: p) }
                                .buttonStyle(.plain)
                                .contextMenu { menu(p) }
                        }
                    }
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 28)
            }
            .refreshable {
                await store.refresh(announce: false)
                await life.updateFeeds(force: true)
            }
    }

    private func sectionTitle(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(palette.softInk)
            .padding(.top, 8)
    }

    @ViewBuilder private func menu(_ p: Pick) -> some View {
        Button { life.toggleSaved(p) } label: {
            Label(life.saved(p) ? "取消收藏" : "收藏", systemImage: life.saved(p) ? "bookmark.slash" : "bookmark")
        }
        Button { life.discuss("想聊聊「\(p.title)」：\n" + String(p.shareText.prefix(3000))) } label: {
            Label("和奶蛙聊聊", systemImage: "bubble.left")
        }
        Button(role: .destructive) { withAnimation { life.hide(p) } } label: { Label("不再显示", systemImage: "eye.slash") }
    }

    private var emptyState: some View {
        VStack(spacing: 14) {
            Image("NaiwaIdlePhone").resizable().scaledToFit().frame(height: 150)
            Text("这里还空着").font(.system(size: 20, weight: .bold))
            Text("让奶蛙定时替你查新闻、留意变化，或者订阅喜欢的刊物。结果都会出现在这里。")
                .font(.system(size: 15))
                .foregroundStyle(palette.softInk)
                .multilineTextAlignment(.center)
            VStack(spacing: 10) {
                Button("新建定时任务") { newRoutine = true }.buttonStyle(NaiwaPrimaryButton())
                Button("添加 RSS 订阅") { showFeeds = true }.buttonStyle(NaiwaSecondaryButton())
            }
            .padding(.top, 6)
        }
        .padding(.horizontal, 12)
        .padding(.top, 60)
        .frame(maxWidth: .infinity)
    }
}

/// A routine's latest report.
private struct ReportCard: View {
    let pick: Pick
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let palette = NaiwaPalette(scheme)
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Text(pick.emoji ?? "🗞").font(.system(size: 17))
                    .frame(width: 32, height: 32)
                    .background(StickerTheme.naiwaGlow.opacity(scheme == .dark ? 0.25 : 0.6), in: Circle())
                Text(pick.title).font(.system(size: 15, weight: .semibold)).foregroundStyle(palette.ink).lineLimit(1)
                Spacer(minLength: 8)
                Text(pick.date, format: .relative(presentation: .named))
                    .font(.system(size: 13)).foregroundStyle(palette.softInk)
            }
            Text(pick.preview)
                .font(.system(size: 15))
                .foregroundStyle(palette.ink)
                .lineSpacing(4)
                .lineLimit(5)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(16)
        .background(palette.card, in: .rect(cornerRadius: 20))
        .overlay(RoundedRectangle(cornerRadius: 20).stroke(palette.stroke))
    }
}

/// One RSS article.
private struct ArticleCard: View {
    let pick: Pick
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let palette = NaiwaPalette(scheme)
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text(pick.link?.host?.replacingOccurrences(of: "www.", with: "") ?? "RSS")
                Text("·")
                Text(pick.date, format: .relative(presentation: .named))
            }
            .font(.system(size: 13)).foregroundStyle(palette.softInk).lineLimit(1)
            Text(pick.title).font(.system(size: 16, weight: .semibold)).foregroundStyle(palette.ink).lineLimit(2)
            if !pick.preview.isEmpty {
                Text(pick.preview).font(.system(size: 14)).foregroundStyle(palette.softInk).lineLimit(2)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(palette.card, in: .rect(cornerRadius: 20))
        .overlay(RoundedRectangle(cornerRadius: 20).stroke(palette.stroke))
    }
}

/// Full view of a report, article or saved item.
struct PickDetail: View {
    let pick: Pick
    @Environment(LifeStore.self) private var life
    @Environment(\.colorScheme) private var scheme
    @State private var composer = false
    @State private var added: UUID?

    var body: some View {
        let palette = NaiwaPalette(scheme)
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack(spacing: 6) {
                    if let emoji = pick.emoji { Text(emoji) }
                    Text(pick.link?.host?.replacingOccurrences(of: "www.", with: "") ?? (pick.isReport ? "定时任务" : "收藏"))
                    Text("·")
                    Text(pick.date, format: .dateTime.month().day().hour().minute())
                }
                .font(.system(size: 13)).foregroundStyle(palette.softInk)
                Text(pick.title).font(.system(size: 26, weight: .bold)).foregroundStyle(palette.ink)
                if let img = life.image(pick.photo) {
                    Image(uiImage: img).resizable().scaledToFit().clipShape(.rect(cornerRadius: 16))
                }
                if !pick.note.isEmpty {
                    MarkdownMessageView(raw: pick.note, textColor: palette.ink, secondaryColor: palette.softInk)
                        .textSelection(.enabled)
                }
                if let url = pick.link {
                    Link(destination: url) {
                        Label("阅读原文", systemImage: "arrow.up.right").font(.system(size: 15, weight: .semibold))
                    }
                    .foregroundStyle(palette.ink)
                }
                VStack(spacing: 10) {
                    Button("和奶蛙聊聊") { life.discuss("想聊聊「\(pick.title)」：\n" + String(pick.shareText.prefix(3000))) }
                        .buttonStyle(NaiwaPrimaryButton())
                    Button("整理成空间") { composer = true }.buttonStyle(NaiwaSecondaryButton())
                    if let added {
                        NavigationLink("已保存，打开空间") { RoomDetail(id: added) }.font(.system(size: 15, weight: .semibold))
                    }
                }
                .padding(.top, 12)
            }
            .padding(20)
        }
        .background(palette.canvas.ignoresSafeArea())
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button { life.toggleSaved(pick) } label: {
                    Image(systemName: life.saved(pick) ? "bookmark.fill" : "bookmark")
                }
                .accessibilityLabel(life.saved(pick) ? "取消收藏" : "收藏")
                ShareLink(item: pick.shareText)
            }
        }
        .sheet(isPresented: $composer) {
            SpaceComposer(input: pick.title + "\n" + pick.note) { room in
                life.addRoom(room)
                added = room.id
            }
        }
    }
}

/// Schedules a recurring routine whose reports land in Discover.
struct RoutineEditor: View {
    @Environment(AgentStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var name = "AI 早报"
    @State private var prompt = "精选过去 24 小时三条重要的 AI 新闻，优先一手来源，标注日期并附原文链接。"
    @State private var weekly = false
    @State private var time = Calendar.current.date(bySettingHour: 8, minute: 30, second: 0, of: Date()) ?? Date()
    @State private var pending = false
    @State private var error = ""

    private let presets: [(String, String, String, Bool)] = [
        ("🗞", "AI 早报", "精选过去 24 小时三条重要的 AI 新闻，优先一手来源，标注日期并附原文链接。", false),
        ("🗺️", "周末去哪", "结合我所在的城市和天气，推荐本周末三个值得去的地方，核实开放时间并附来源。", true),
        ("🔭", "留意一个话题", "查找「」的最新进展，注明时间和出处。没有新进展就只回复「暂无变化」。", false),
    ]

    var body: some View {
        NavigationStack {
            Form {
                Section("从这里开始") {
                    ForEach(presets, id: \.1) { preset in
                        Button {
                            name = preset.1; prompt = preset.2; weekly = preset.3
                        } label: {
                            HStack {
                                Text(preset.0)
                                Text(preset.1).foregroundStyle(.primary)
                                Spacer()
                                if name == preset.1 { Image(systemName: "checkmark").foregroundStyle(.secondary) }
                            }
                        }
                    }
                }
                Section {
                    TextField("名称", text: $name)
                    TextField("让奶蛙留意什么", text: $prompt, axis: .vertical).lineLimit(3 ... 8)
                    Picker("频率", selection: $weekly) {
                        Text("每天").tag(false)
                        Text("每周五").tag(true)
                    }
                    DatePicker("时间", selection: $time, displayedComponents: .hourAndMinute)
                } footer: {
                    Text("到点由你 Mac 上的奶蛙执行，Mac 要开着，结果出现在「发现」里。")
                }
                if !error.isEmpty { Text(error).foregroundStyle(.red) }
            }
            .navigationTitle("新建定时任务")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") { submit() }.disabled(pending || name.isEmpty || prompt.isEmpty)
                }
            }
        }
    }

    private func submit() {
        pending = true
        let parts = Calendar.current.dateComponents([.hour, .minute], from: time)
        let label = (weekly ? "周五" : "每天") + String(format: " %02d:%02d", parts.hour ?? 8, parts.minute ?? 30)
        let emoji = presets.first { $0.1 == name }?.0 ?? "🗞"
        Task {
            defer { pending = false }
            do {
                let routine = try await store.client.createRoutine(
                    name: name, prompt: prompt, intervalMinutes: weekly ? 10080 : 1440,
                    scheduleLabel: label, emoji: emoji, color: .butter
                )
                store.routines.insert(routine, at: 0)
                dismiss()
            } catch { self.error = error.localizedDescription }
        }
    }
}
