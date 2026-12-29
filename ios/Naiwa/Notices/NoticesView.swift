import SwiftUI

/// 留意: everything that needs you, most pressing first. Approvals and tasks that stopped to ask, then what the
/// patrol, routines and tasks noticed.
struct NoticesView: View {
    @Bindable var store: AgentStore
    @Binding var path: NavigationPath
    @Environment(LifeStore.self) private var life
    @Environment(\.colorScheme) private var scheme
    @Environment(\.openURL) private var openURL
    @State private var notices = NoticeStore.shared
    @State private var toast: NoticeToast?
    @State private var openTask: TaskSheetTarget?
    @State private var takeover: TaskSheetTarget?
    @State private var leaving: URL?
    /// Questions answered here, until the task picks the answer up ("<task id>|<question>").
    @State private var answered: Set<String> = []
    /// Approvals that ran and failed while this page was open: the card stays to say so.
    @State private var failedApprovals: [String] = []

    enum Page: Hashable { case handled, quiet }

    private var palette: NaiwaPalette { NaiwaPalette(scheme) }
    private var approvals: [String] {
        failedApprovals.filter { store.actions[$0]?.status == "failed" } + store.pendingApprovals.map(\.id)
    }
    private var waiting: [AgentTask] { NoticeStore.waitingTasks(store) }
    private var isEmpty: Bool { approvals.isEmpty && waiting.isEmpty && notices.open.isEmpty }

    var body: some View {
        NavigationStack(path: $path) {
            List {
                Group {
                    if !notices.unsupported { PatrolRow(notices: notices, openQuiet: { path.append(Page.quiet) }, say: say) }
                    if let error = notices.loadError { offlineRow(error) }
                    if isEmpty {
                        if notices.loaded { empty } else if notices.loadError == nil {
                            ProgressView().frame(maxWidth: .infinity).padding(.top, 120)
                        }
                    }
                    if !approvals.isEmpty || !waiting.isEmpty { heading("等你处理") }
                    ForEach(approvals, id: \.self) { id in
                        ApprovalCard(store: store, actionID: id, showsSource: true) { openTask = TaskSheetTarget(id: $0) }
                            .background(palette.card, in: .rect(cornerRadius: 16, style: .continuous))
                    }
                    ForEach(waiting) { task in
                        let key = "\(task.id)|\(task.question ?? "")"
                        WaitingTaskCard(store: store, task: task, answered: answered.contains(key)) {
                            answered.insert(key)
                        } open: {
                            openTask = TaskSheetTarget(id: task.id)
                        } takeOver: {
                            takeover = TaskSheetTarget(id: task.id)
                        }
                    }
                    if !notices.open.isEmpty { heading("奶蛙留意到") }
                    ForEach(notices.open) { notice in
                        NoticeCard(notice: notice, act: { act(notice) }, decide: { decide(notice, $0) })
                            .swipeActions(edge: .trailing) {
                                Button { decide(notice, .dismissed) } label: { Label("不用管", systemImage: "xmark") }.tint(.gray)
                                if !notice.topic.isEmpty {
                                    Button { decide(notice, .muted) } label: { Label("少提这类", systemImage: "bell.slash") }.tint(.orange)
                                }
                            }
                            .swipeActions(edge: .leading) {
                                Button { decide(notice, .done) } label: { Label("知道了", systemImage: "checkmark") }.tint(.green)
                            }
                    }
                }
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
                .listRowInsets(EdgeInsets(top: 6, leading: 18, bottom: 6, trailing: 18))
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .scrollDismissesKeyboard(.interactively)
            .background(palette.canvas.ignoresSafeArea())
            .animation(.snappy, value: notices.open.map(\.id))
            .animation(.snappy, value: approvals)
            .animation(.snappy, value: waiting.map(\.id))
            .refreshable {
                await store.loadTasks()
                await store.loadActions()
                await notices.load()
            }
            .navigationTitle("留意")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    NavigationLink(value: Page.handled) { Image(systemName: "clock.arrow.circlepath") }
                        .accessibilityLabel("已处理")
                }
            }
            .navigationDestination(for: Page.self) { page in
                switch page {
                case .handled: HandledNoticesView(notices: notices)
                case .quiet: QuietTopicsView(notices: notices)
                }
            }
        }
        .noticeToast($toast, bottom: 12)
        .onChange(of: store.pendingApprovals.map(\.id)) { old, new in
            failedApprovals += old.filter { !new.contains($0) && !failedApprovals.contains($0) && store.actions[$0]?.status == "failed" }
        }
        .onDisappear { failedApprovals = [] }
        .sheet(item: $openTask) { TaskDetailSheet(store: store, taskID: $0.id) }
        .fullScreenCover(item: $takeover) { ComputerScreenView(store: store, taskID: $0.id) }
        .confirmationDialog("打开 \(leaving?.host() ?? "")？", isPresented: Binding(get: { leaving != nil }, set: { if !$0 { leaving = nil } }),
                            titleVisibility: .visible, presenting: leaving) { url in
            Button("打开") { openURL(url) }
        } message: { Text($0.absoluteString.prefix(200)) }
    }

    private func heading(_ text: LocalizedStringKey) -> some View {
        Text(text)
            .font(.footnote.weight(.semibold))
            .foregroundStyle(palette.softInk)
            .padding(.top, 10)
            .accessibilityAddTraits(.isHeader)
    }

    private func offlineRow(_ error: String) -> some View {
        Label(notices.loaded ? String(localized: "\(error)。先看上次的内容。") : error, systemImage: "wifi.exclamationmark")
            .font(.subheadline)
            .foregroundStyle(palette.softInk)
    }

    private var empty: some View {
        VStack(spacing: 10) {
            Image("NaiwaIdlePhone").resizable().scaledToFit().frame(height: 140).accessibilityHidden(true)
            Text("没有要你操心的事").font(.title3.bold()).foregroundStyle(palette.ink)
            Text("要你点头的操作、任务里的问题，还有奶蛙从日历、邮件和提醒里发现的事，会出现在这里。")
                .font(.subheadline)
                .foregroundStyle(palette.softInk)
                .multilineTextAlignment(.center)
        }
        .padding(.horizontal, 20)
        .padding(.top, 56)
        .frame(maxWidth: .infinity)
    }

    private func act(_ notice: Notice) {
        guard let action = notice.action else { return }
        Haptics.tap()
        notices.used(notice)
        switch action.kind {
        case "chat": life.discuss(action.value)
        case "space": life.openSpace(action.value)
        case "task": openTask = TaskSheetTarget(id: action.value)
        default:
            guard let url = URL(string: action.value), ["http", "https"].contains(url.scheme?.lowercased() ?? ""), url.host() != nil else {
                return say(String(localized: "这个链接打不开"))
            }
            leaving = url
        }
    }

    private func say(_ text: String) { toast = NoticeToast(text: text) }

    private func decide(_ notice: Notice, _ outcome: Notice.Status) {
        Haptics.select()
        toast = NoticeToast(text: outcome.receipt(notice)) {
            Task { if let failure = await notices.decide(notice, .open) { Haptics.error(); say(String(localized: "没撤销成：\(failure)")) } }
        }
        Task {
            if let failure = await notices.decide(notice, outcome) {
                Haptics.error()
                say(String(localized: "没记下来：\(failure)"))
            }
        }
    }
}

private extension Notice.Status {
    func receipt(_ notice: Notice) -> String {
        switch self {
        case .open: return String(localized: "放回来了")
        case .done: return String(localized: "知道了")
        case .dismissed: return String(localized: "不管它了")
        case .muted: return String(localized: "以后少提「\(notice.topic)」")
        }
    }

    var past: String {
        switch self {
        case .open: return ""
        case .done: return String(localized: "知道了")
        case .dismissed: return String(localized: "没管")
        case .muted: return String(localized: "已少提这类")
        }
    }
}

// MARK: - Patrol

/// When Naiwa last looked around, 现在看一遍, and how often it does it by itself.
private struct PatrolRow: View {
    let notices: NoticeStore
    let openQuiet: () -> Void
    let say: (String) -> Void
    @Environment(\.colorScheme) private var scheme

    private var running: Bool { notices.isScanning || notices.scan?.running == true }

    var body: some View {
        let palette = NaiwaPalette(scheme)
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 10) {
                if running { ProgressView().controlSize(.small) }
                Text(status).font(.subheadline).foregroundStyle(palette.softInk)
                Spacer(minLength: 0)
                Button {
                    Haptics.tap()
                    Task { if let failure = await notices.scanNow() { Haptics.error(); say(String(localized: "没能开始：\(failure)")) } }
                } label: {
                    Text("现在看一遍")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(palette.ink)
                        .padding(.horizontal, 14)
                        .frame(minHeight: 36)
                        .background(palette.subtleFill, in: Capsule())
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .disabled(running || notices.scan == nil)
                .opacity(running ? 0.4 : 1)
                Menu {
                    Section("自动巡查 · 每次会用你的模型") {
                        ForEach(NoticeScan.Every.allCases, id: \.self) { every in
                            Button {
                                Task { if let failure = await notices.setEvery(every) { Haptics.error(); say(String(localized: "没改成：\(failure)")) } }
                            } label: {
                                if notices.scan?.every == every { Label(every.title, systemImage: "checkmark") } else { Text(every.title) }
                            }
                        }
                    }
                    Button(action: openQuiet) { Label("少提的话题", systemImage: "bell.slash") }
                } label: {
                    Image(systemName: "slider.horizontal.3")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(palette.ink)
                        .frame(minWidth: 36, minHeight: 36)
                        .background(palette.subtleFill, in: Circle())
                        .contentShape(Circle())
                }
                .disabled(notices.scan == nil)
                .accessibilityLabel("巡查设置")
            }
            if !running, let error = notices.scan?.error {
                Label("上次没看成：\(error)", systemImage: "exclamationmark.circle").font(.footnote).foregroundStyle(.red)
            }
        }
        .animation(.snappy, value: running)
    }

    private var status: String {
        if running { return String(localized: "奶蛙正在看一遍…") }
        guard let scan = notices.scan else { return String(localized: "日历、邮件和提醒，奶蛙会替你看") }
        if let checked = NoticeTime.checked(scan.lastAt) { return checked }
        return scan.every == .off ? String(localized: "自动巡查关着") : String(localized: "奶蛙还没看过，到点会自己看")
    }
}

// MARK: - Cards

private struct NoticeCard: View {
    let notice: Notice
    let act: () -> Void
    let decide: (Notice.Status) -> Void
    @Environment(\.colorScheme) private var scheme
    @State private var expanded = false

    var body: some View {
        let palette = NaiwaPalette(scheme)
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                if notice.isUrgent {
                    Text("要紧")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(palette.onUserBubble)
                        .padding(.horizontal, 8).padding(.vertical, 3)
                        .background(StickerTheme.naiwaYellow, in: Capsule())
                }
                Text([notice.source, NoticeTime.ago(notice.createdAt)].filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(.footnote).foregroundStyle(palette.softInk)
                Spacer(minLength: 0)
                Menu {
                    Button { decide(.dismissed) } label: { Label("不用管", systemImage: "xmark") }
                    if !notice.topic.isEmpty {
                        Button { decide(.muted) } label: { Label("少提「\(notice.topic)」", systemImage: "bell.slash") }
                    }
                } label: {
                    Image(systemName: "ellipsis").font(.subheadline.weight(.semibold)).foregroundStyle(palette.softInk)
                        .frame(width: 44, height: 32, alignment: .trailing).contentShape(Rectangle())
                }
                .accessibilityLabel("更多")
            }
            Text(notice.title)
                .font(.headline).foregroundStyle(palette.ink)
                .fixedSize(horizontal: false, vertical: true)
            if !notice.body.isEmpty {
                Text(notice.body)
                    .font(.subheadline).foregroundStyle(palette.ink.opacity(0.8))
                    .lineLimit(expanded ? nil : 3)
                    .contentShape(Rectangle())
                    .onTapGesture { withAnimation(.snappy) { expanded.toggle() } }
            }
            if let due = NoticeTime.due(notice.dueAt) {
                HStack(spacing: 6) { Image(systemName: "calendar"); Text(due.text) }
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(due.late ? Color.red : palette.softInk)
            }
            CardButtons {
                if let action = notice.action { NoticeButton(title: action.label, filled: true, action: act) }
                NoticeButton(title: String(localized: "知道了"), filled: notice.action == nil) { decide(.done) }
            }
            .padding(.top, 2)
        }
        .noticeCard(palette)
    }
}

/// A task that stopped to ask: answer it right here, or take over the browser.
private struct WaitingTaskCard: View {
    @Bindable var store: AgentStore
    let task: AgentTask
    let answered: Bool
    let onAnswered: () -> Void
    let open: () -> Void
    let takeOver: () -> Void
    @Environment(\.colorScheme) private var scheme
    @State private var reply = ""
    @State private var sending = false
    @State private var failure: String?

    private var needsHands: Bool { task.computer?.needsYou == true }

    var body: some View {
        let palette = NaiwaPalette(scheme)
        VStack(alignment: .leading, spacing: 10) {
            Button(action: open) {
                HStack(spacing: 4) {
                    Image(systemName: "list.bullet.clipboard")
                    Text("任务「\(task.title)」").lineLimit(1)
                    Image(systemName: "chevron.right").imageScale(.small)
                    Spacer(minLength: 0)
                }
                .font(.footnote.weight(.medium)).foregroundStyle(palette.softInk)
                .frame(minHeight: 32).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            Text(needsHands ? (task.computer?.takeoverReason ?? String(localized: "需要你接手浏览器")) : (task.question ?? String(localized: "等你回复")))
                .font(.headline).foregroundStyle(palette.ink)
                .fixedSize(horizontal: false, vertical: true)
            if needsHands {
                CardButtons { NoticeButton(title: String(localized: "去接手"), filled: true, action: takeOver) }
            } else if answered {
                HStack(spacing: 6) { Image(systemName: "checkmark"); Text("回复了，奶蛙接着做") }.font(.subheadline).foregroundStyle(palette.softInk)
            } else {
                HStack(alignment: .bottom, spacing: 8) {
                    TextField("回复", text: $reply, axis: .vertical)
                        .lineLimit(1 ... 5)
                        .font(.body)
                        .padding(.horizontal, 14).padding(.vertical, 10)
                        .background(palette.subtleFill, in: .rect(cornerRadius: 20, style: .continuous))
                    Button { Task { await send() } } label: {
                        Group {
                            if sending { ProgressView().tint(palette.onInk) } else { Image(systemName: "arrow.up").font(.body.weight(.bold)) }
                        }
                        .foregroundStyle(palette.onInk)
                        .frame(width: 42, height: 42)
                        .background(palette.ink.opacity(blank ? 0.3 : 1), in: Circle())
                    }
                    .buttonStyle(.plain)
                    .disabled(blank || sending)
                    .accessibilityLabel("发送回复")
                }
            }
            if let failure { Text(failure).font(.footnote).foregroundStyle(.red) }
        }
        .noticeCard(palette)
    }

    private var blank: Bool { reply.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    private func send() async {
        sending = true
        defer { sending = false }
        failure = await store.sendToTask(task.id, text: reply)
        if failure == nil { Haptics.success(); onAnswered() } else { Haptics.error() }
    }
}

/// Buttons side by side, stacked when large text doesn't fit.
private struct CardButtons<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) { content }
            VStack(alignment: .leading, spacing: 8) { content }
        }
    }
}

private struct NoticeButton: View {
    let title: String
    let filled: Bool
    let action: () -> Void
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let palette = NaiwaPalette(scheme)
        Button(action: action) {
            Text(title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(filled ? palette.onInk : palette.ink)
                .padding(.horizontal, 16)
                .frame(minHeight: 40)
                .background(filled ? palette.ink : palette.subtleFill, in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}

private extension View {
    func noticeCard(_ palette: NaiwaPalette) -> some View {
        padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(palette.card, in: .rect(cornerRadius: 20, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(palette.stroke))
    }
}

// MARK: - Handled

struct HandledNoticesView: View {
    let notices: NoticeStore
    @Environment(\.colorScheme) private var scheme
    @State private var toast: NoticeToast?

    var body: some View {
        List(notices.handled) { notice in
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(notice.title).font(.body.weight(.medium))
                    Text("\(notice.status.past) · \(NoticeTime.ago(notice.decidedAt ?? notice.createdAt))")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                Button("放回去") {
                    Haptics.select()
                    Task {
                        if let failure = await notices.decide(notice, .open) { Haptics.error(); toast = NoticeToast(text: String(localized: "没放回去：\(failure)")) }
                    }
                }
                .font(.subheadline)
                .buttonStyle(.borderless)
            }
            .padding(.vertical, 4)
        }
        .animation(.snappy, value: notices.handled.map(\.id))
        .overlay {
            if notices.handled.isEmpty {
                ContentUnavailableView("还没有处理过的", systemImage: "checkmark.circle", description: Text("点过「知道了」或「不用管」的会留在这里，可以放回去。"))
            }
        }
        .noticeToast($toast, bottom: 12)
        .navigationTitle("已处理")
        .navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: - Quieted topics

/// What comes up less and why, each with a way back.
struct QuietTopicsView: View {
    let notices: NoticeStore
    @State private var toast: NoticeToast?

    var body: some View {
        List {
            if !notices.quiet.isEmpty {
                Section {
                    ForEach(notices.quiet) { topic in
                        HStack(spacing: 12) {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(topic.topic).font(.body.weight(.medium))
                                Text(topic.reason).font(.footnote).foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 0)
                            Button("恢复") {
                                Haptics.select()
                                Task {
                                    if let failure = await notices.welcome(topic) { Haptics.error(); toast = NoticeToast(text: String(localized: "没恢复成：\(failure)")) }
                                }
                            }
                            .font(.subheadline)
                            .buttonStyle(.borderless)
                        }
                        .padding(.vertical, 4)
                    }
                } footer: {
                    Text("你总不理的话题，奶蛙会自己少提；处理过一次就恢复。付款失败、账号安全和快到期的事，不会因为没理就少提。")
                }
            }
        }
        .animation(.snappy, value: notices.quiet)
        .overlay {
            if notices.quiet.isEmpty {
                ContentUnavailableView("没有少提的话题", systemImage: "bell", description: Text("连着几次都没理的话题，奶蛙会自己少提，并列在这里。"))
            }
        }
        .noticeToast($toast, bottom: 12)
        .navigationTitle("少提的话题")
        .navigationBarTitleDisplayMode(.inline)
        .task { await notices.load() }
    }
}

// MARK: - Toast

struct NoticeToast: Identifiable {
    let id = UUID()
    let text: String
    var undo: (() -> Void)?
}

private struct NoticeToastModifier: ViewModifier {
    @Binding var toast: NoticeToast?
    let bottom: CGFloat
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        content
            .overlay(alignment: .bottom) {
                if let toast {
                    let palette = NaiwaPalette(scheme)
                    HStack(spacing: 14) {
                        Text(toast.text).font(.subheadline).lineLimit(3).padding(.vertical, 10)
                        if let undo = toast.undo {
                            Button("撤回") { self.toast = nil; Haptics.select(); undo() }
                                .font(.subheadline.weight(.bold))
                                .frame(minHeight: 44)
                                .contentShape(Rectangle())
                        }
                    }
                    .foregroundStyle(palette.onInk)
                    .padding(.horizontal, 18)
                    .frame(minHeight: 46)
                    .background(palette.ink, in: .rect(cornerRadius: 23, style: .continuous))
                    .padding(.horizontal, 20)
                    .padding(.bottom, bottom)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                    .id(toast.id)
                }
            }
            .animation(.snappy, value: toast?.id)
            .task(id: toast?.id) {
                guard toast != nil else { return }
                try? await Task.sleep(for: .seconds(5))
                if !Task.isCancelled { toast = nil }
            }
    }
}

extension View {
    func noticeToast(_ toast: Binding<NoticeToast?>, bottom: CGFloat) -> some View {
        modifier(NoticeToastModifier(toast: toast, bottom: bottom))
    }
}
