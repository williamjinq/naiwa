import SwiftUI

/// 留意: everything that needs you as a stack of cards, most pressing first. Approvals and tasks that stopped to ask,
/// then what the patrol, routines and tasks noticed. Swiping a card up only puts it away; what still needs an answer
/// waits under the stack and keeps counting on the tab.
struct NoticesView: View {
    @Bindable var store: AgentStore
    @Binding var path: NavigationPath
    @Environment(LifeStore.self) private var life
    @Environment(\.colorScheme) private var scheme
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var phase
    @State private var notices = NoticeStore.shared
    @State private var toast: NoticeToast?
    @State private var openTask: TaskSheetTarget?
    @State private var takeover: TaskSheetTarget?
    @State private var leaving: URL?
    /// Questions answered here, until the task picks the answer up (by card id).
    @State private var answered: Set<String> = []
    /// Replies typed but not sent yet, by card id.
    @State private var drafts: [String: String] = [:]
    /// Approvals that ran and failed while this page was open: the card stays to say so.
    @State private var failedApprovals: [String] = []
    /// Approvals and questions put away for now, by card id. Only this phone, only until the app restarts.
    @State private var deferred: Set<String> = []
    /// The card being looked at stays in front while others arrive, so a button never changes under the finger.
    @State private var front: String?
    @State private var returning: String?
    @State private var refreshing = false

    enum Page: Hashable { case handled, quiet }

    private var palette: NaiwaPalette { NaiwaPalette(scheme) }

    /// Approvals and questions, put away or not.
    private var decisions: [NoticeDeckItem] {
        store.pendingApprovals.map { .approval(id: $0.id, failed: false) } + NoticeStore.waitingTasks(store).map { .task($0) }
    }
    private var items: [NoticeDeckItem] {
        let failed: [NoticeDeckItem] = failedApprovals.filter { store.actions[$0]?.status == "failed" }.map { .approval(id: $0, failed: true) }
        var all = failed + decisions.filter { !deferred.contains($0.id) } + notices.open.map { .notice($0) }
        if let i = all.firstIndex(where: { $0.id == front }), i > 0 { all.insert(all.remove(at: i), at: 0) }
        return all
    }
    /// Put away and still waiting for an answer.
    private var deferredCount: Int { decisions.filter { deferred.contains($0.id) && !answered.contains($0.id) }.count }

    var body: some View {
        NavigationStack(path: $path) {
            page
                .background(palette.canvas.ignoresSafeArea())
                .navigationTitle("留意")
                // The bar would draw its title over a card on its way up; `titleRow` sits behind the cards instead.
                .toolbar(.hidden, for: .navigationBar)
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
        .onChange(of: items.map(\.id), initial: true) { _, ids in
            if front.map(ids.contains) != true { front = ids.first }
        }
        .onChange(of: phase) { _, new in if new == .background { front = nil } }
        .onDisappear {
            failedApprovals = []
            front = nil
        }
        .sheet(item: $openTask) { TaskDetailSheet(store: store, taskID: $0.id) }
        .fullScreenCover(item: $takeover) { ComputerScreenView(store: store, taskID: $0.id) }
        .confirmationDialog("打开 \(leaving?.host() ?? "")？", isPresented: Binding(get: { leaving != nil }, set: { if !$0 { leaving = nil } }),
                            titleVisibility: .visible, presenting: leaving) { url in
            Button("打开") { openURL(url) }
        } message: { Text($0.absoluteString.prefix(200)) }
    }

    // MARK: Page

    private var titleRow: some View {
        HStack {
            Text("留意").font(.largeTitle.bold()).foregroundStyle(palette.ink).accessibilityAddTraits(.isHeader)
            Spacer(minLength: 0)
            NavigationLink(value: Page.handled) {
                Image(systemName: "clock.arrow.circlepath")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(palette.ink)
                    .frame(width: 44, height: 44)
                    .background(palette.card, in: Circle())
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("已处理")
        }
    }

    private var page: some View {
        VStack(alignment: .leading, spacing: 12) {
            titleRow
            if !notices.unsupported {
                PatrolRow(notices: notices, refreshing: refreshing, refresh: refresh, openQuiet: { path.append(Page.quiet) }, say: say)
            }
            if let error = notices.loadError { offlineRow(error) }
            if items.isEmpty { nothingLeft } else { deck }
        }
        .padding(.horizontal, 18)
        .padding(.top, 6)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private var deck: some View {
        VStack(spacing: 10) {
            NoticeDeck(items: items, returning: returning, canLeave: canLeave, open: open, refresh: refresh, onLeave: left) { item, moves in
                face(item, moves)
            }
            hint
        }
        .padding(.bottom, 12)
    }

    @ViewBuilder private func face(_ item: NoticeDeckItem, _ moves: NoticeCardMoves) -> some View {
        switch item {
        case .approval(let id, let failed):
            ApprovalNoticeCard(store: store, actionID: id, failed: failed, moves: moves) { openTask = TaskSheetTarget(id: $0) }
        case .task(let task):
            WaitingTaskCard(store: store, task: task, answered: answered.contains(item.id), draft: draft(item.id), moves: moves) {
                answered.insert(item.id)
            } open: {
                openTask = TaskSheetTarget(id: task.id)
            } takeOver: {
                takeover = TaskSheetTarget(id: task.id)
            }
        case .notice(let notice):
            NoticeCard(notice: notice, client: store.client, moves: moves) { act(notice) } ask: { ask(notice) }
        }
    }

    private func draft(_ id: String) -> Binding<String> {
        Binding(get: { drafts[id] ?? "" }, set: { drafts[id] = $0 })
    }

    /// Under the stack: what a swipe does, how many are behind, and the way back to what was put off.
    private var hint: some View {
        VStack(spacing: 2) {
            Group {
                if items.count > 1 { Text("上滑收起 · 后面还有 \(items.count - 1) 件") } else { Text("上滑收起 · 最后一件了") }
            }
            .font(.footnote)
            .foregroundStyle(palette.softInk)
            if deferredCount > 0 {
                Button(action: bringBack) {
                    Text("先放着 \(deferredCount) 件，拿回来")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(palette.ink)
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("notice_bring_back")
            }
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: Nothing in the stack

    private var nothingLeft: some View {
        ScrollView {
            if deferredCount > 0 { putOff } else if notices.loaded { empty } else if notices.loadError == nil {
                ProgressView().frame(maxWidth: .infinity).padding(.top, 120)
            }
        }
        .refreshable { await reload() }
    }

    private var putOff: some View {
        VStack(spacing: 10) {
            Image("NaiwaIdlePhone").resizable().scaledToFit().frame(height: 140).accessibilityHidden(true)
            Text("还有 \(deferredCount) 件等你决定").font(.title3.bold()).foregroundStyle(palette.ink)
            Text("你先放着的，没有替你批准、拒绝或回答。")
                .font(.subheadline).foregroundStyle(palette.softInk).multilineTextAlignment(.center)
            Button(action: bringBack) {
                Text("拿回来")
                    .font(.body.weight(.semibold)).foregroundStyle(palette.onInk)
                    .padding(.horizontal, 28).frame(minHeight: 48)
                    .background(palette.ink, in: Capsule()).contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .padding(.top, 10)
            .accessibilityIdentifier("notice_bring_back")
        }
        .padding(.horizontal, 20)
        .padding(.top, 56)
        .frame(maxWidth: .infinity)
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

    /// Only fills the composer; the user finishes the question and sends it.
    private func ask(_ notice: Notice) {
        Haptics.tap()
        notices.used(notice)
        life.discuss(notice.question)
    }

    private func say(_ text: String) { toast = NoticeToast(text: text) }

    // MARK: The stack's moves

    /// A decision on its way stays in view until it's in.
    private func canLeave(_ item: NoticeDeckItem) -> Bool {
        guard case .approval(let id, _) = item else { return true }
        return store.decidingActions[id] == nil
    }

    /// Tapping a card opens the task it's about. A notice only acts through its buttons: a stray tap must start nothing.
    private func open(_ item: NoticeDeckItem) {
        switch item {
        case .approval(let id, _): if let root = store.actions[id]?.rootTaskId { openTask = TaskSheetTarget(id: root) }
        case .task(let task): openTask = TaskSheetTarget(id: task.id)
        case .notice: break
        }
    }

    /// The card is off the stack. Approvals and questions are only put off; nothing is decided here.
    private func left(_ item: NoticeDeckItem, _ exit: NoticeExit) {
        returning = nil
        switch item {
        case .approval(let id, true):
            failedApprovals.removeAll { $0 == id }
            putAway(String(localized: "收起来了")) { failedApprovals.append(id); comeBack(item.id) }
        case .approval, .task:
            deferred.insert(item.id)
            putAway(answered.contains(item.id) ? String(localized: "收起来了") : String(localized: "先放着，还等你决定")) {
                deferred.remove(item.id)
                comeBack(item.id)
            }
        case .notice(let notice):
            switch exit {
            case .putAway: decide(notice, .dismissed, receipt: String(localized: "收起来了"))
            case .done: decide(notice, .done)
            case .muted: decide(notice, .muted)
            }
        }
    }

    private func putAway(_ receipt: String, undo: @escaping () -> Void) {
        toast = NoticeToast(text: receipt, undo: undo)
        AccessibilityNotification.Announcement(receipt).post()
    }

    /// An undone card returns to the front, from where it went.
    private func comeBack(_ id: String) {
        returning = id
        front = id
    }

    private func bringBack() {
        Haptic.undo.play()
        front = decisions.first { deferred.contains($0.id) }?.id
        returning = front
        deferred = []
    }

    private func refresh() {
        guard !refreshing else { return }
        refreshing = true
        Task {
            await reload()
            refreshing = false
        }
    }

    private func reload() async {
        await store.loadTasks()
        await store.loadActions()
        await notices.load()
    }

    private func decide(_ notice: Notice, _ outcome: Notice.Status, receipt: String? = nil) {
        putAway(receipt ?? outcome.receipt(notice)) {
            comeBack(NoticeDeckItem.notice(notice).id)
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
    let refreshing: Bool
    let refresh: () -> Void
    let openQuiet: () -> Void
    let say: (String) -> Void
    @Environment(\.colorScheme) private var scheme

    private var running: Bool { notices.isScanning || notices.scan?.running == true }

    var body: some View {
        let palette = NaiwaPalette(scheme)
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 10) {
                if running || refreshing { ProgressView().controlSize(.small) }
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
                    Button(action: refresh) { Label("刷新", systemImage: "arrow.clockwise") }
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
