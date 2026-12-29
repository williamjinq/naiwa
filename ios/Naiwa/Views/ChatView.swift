import SwiftUI
import UIKit

/// Muse-inspired focused single-screen chat with floating Liquid Glass header,
/// dashed-border suggestion rows, live SSE streaming, and hold-to-talk voice input.
struct ChatView: View {
    @Environment(LifeStore.self) private var life
    @Bindable var store: AgentStore
    @State private var voice = VoiceInput()
    @State private var draft = ""
    @State private var spaceText: SheetTarget?
    /// Set when the newline comes from the send button's long-press menu, so the return-key interception lets it through.
    @State private var allowNextNewline = false
    @State private var voiceMode = false
    /// The open Profile sheet and the tab it opens on.
    @State private var profileSheet: ProfileTab?
    @State private var showInspirationSheet = false
    /// Long-pressed bubble showing the reaction bar + action menu.
    @State private var pressedMessage: PressedMessage?
    /// Message being quoted by the next send ("回复").
    @State private var replyTarget: ChatMessage?
    @State private var reactionPickerTarget: SheetTarget?
    @State private var selectTextTarget: SheetTarget?
    /// Background task opened from a chat card.
    @State private var openTask: TaskSheetTarget?
    @State private var confirmClearChat = false
    @FocusState private var isInputFocused: Bool
    /// Photos waiting above the composer (see Components/ChatPhotos.swift), and the 「+」 panel.
    @State private var pendingPhotos: [PendingChatPhoto] = []
    /// Documents picked under 文件, waiting next to the photos (text extracted, see `ChatFileKit`).
    @State private var pendingFiles: [PendingChatFile] = []
    @State private var showsAttachPanel = false
    /// The open panel's height from the screen's bottom edge, fixed when it opens.
    @State private var panelHeight: CGFloat = 340
    @State private var panelMounted = false
    @State private var showsCamera = false
    @State private var showsFileImporter = false
    /// The screen's full height (safe areas included, so the keyboard doesn't change it): sizes the 「+」 panel.
    @State private var screenHeight: CGFloat = 0

    // 消息电梯 — feed position and the jump-to-latest button.
    /// Follow new content (sending, streaming, keyboard). Any drag lets go; landing back at the bottom re-pins.
    @State private var pinnedToBottom = true
    @State private var feedPosition = FeedPosition()
    @State private var scrollPhaseIsUser = false
    /// Naiwa's messages that arrived while you were reading history, oldest first.
    @State private var unseenReplyIDs: [String] = []
    /// The jump's own animation is running; phase/position updates must not unpin it midway.
    @State private var jumpInFlight = false
    @State private var jumpTaps = 0
    /// Briefly outlined after jumping to it from the profile's file list.
    @State private var highlightedMessageID: String?
    @State private var feedScroller = ScrollerRef()

    @Environment(\.colorScheme) private var colorScheme

    private let starterOptions = [
        String(localized: "帮我记住我喜欢喝冰燕麦拿铁"),
        String(localized: "看看我 Mac 的下载文件夹里都有什么"),
        String(localized: "每天早上帮我整理今日三件要事"),
    ]

    // MARK: - Palette (shared app-wide via NaiwaPalette)

    private var palette: NaiwaPalette { NaiwaPalette(colorScheme) }
    private var canvasBg: Color { palette.canvas }
    private var assistantCardBg: Color { palette.card }
    private var userCardBg: Color { palette.userBubble }
    private var onUserBubble: Color { palette.onUserBubble }
    private var primaryText: Color { palette.ink }
    private var secondaryText: Color { palette.softInk }
    private var cardStroke: Color { palette.stroke }
    private var accentMark: Color { StickerTheme.naiwaYellow }
    /// Links on a white (or dark) bubble: readable on both, unlike the old sky blue.
    private var linkColor: Color { palette.link }
    private var dashedStroke: Color { palette.dashed }

    private func acceptDraft() {
        guard !life.draft.isEmpty else { return }
        draft += (draft.isEmpty ? "" : "\n") + life.draft
        life.draft = ""
    }
    private var isHoldingVoice: Bool {
        voice.isListening
    }

    /// Composer rule: idle capsule takes hold-to-talk directly; editing only when keyboard is up or draft is non-empty.
    private var isEditing: Bool {
        !voiceMode && (isInputFocused || !draft.isEmpty)
    }

    var body: some View {
        ZStack(alignment: .top) {
            canvasBg.ignoresSafeArea()

            // Messages scroll all the way down *under* the floating glass composer. The 「+」 panel hangs
            // under the composer, and opening it lifts feed + composer + panel as one block (a plain
            // offset: the feed's scroll geometry doesn't change, so nothing re-pins or jumps afterwards).
            // The lift is `panelHeight` above the screen's bottom edge, less what the tab bar or the
            // keyboard already holds: worked out from the safe area in the same layout pass, it moves on
            // whichever curve moved that (the panel's or the keyboard's), so swapping the two keeps still.
            GeometryReader { geo in
                let lift = showsAttachPanel ? max(0, panelHeight - geo.safeAreaInsets.bottom) : 0
                messageFeed
                    // Counter to the lift, so the fade under the header stays put on screen.
                    .mask { topFadeMask.offset(y: lift) }
                    .safeAreaInset(edge: .bottom, spacing: 0) {
                        VStack(spacing: 8) {
                            if let replyTarget {
                                replyStrip(replyTarget)
                                    .transition(.move(edge: .bottom).combined(with: .opacity))
                            }
                            if hasPendingAttachments {
                                PendingPhotoTray(photos: $pendingPhotos, files: $pendingFiles, style: photoStyle)
                                    .transition(.move(edge: .bottom).combined(with: .opacity))
                            }
                            composerBar
                        }
                        .padding(.horizontal, 14)
                        .padding(.top, 8)
                        .padding(.bottom, 10)
                        .background(alignment: .bottom) { bottomBlurScrim }
                        .overlay(alignment: .bottom) {
                            // Hangs from under the composer down to the screen's edge.
                            // Mounted from the first open on and never inserted in the same update
                            // as an open: an inserted view would land at its final spot instead of
                            // riding the block's lift. Closed, it's see-through and out of touch.
                            Color.clear.frame(height: 0).overlay(alignment: .top) {
                                if panelMounted {
                                    attachPanel
                                        .opacity(showsAttachPanel ? 1 : 0)
                                        .allowsHitTesting(showsAttachPanel)
                                        .accessibilityHidden(!showsAttachPanel)
                                }
                            }
                        }
                        .animation(.spring(response: 0.35, dampingFraction: 0.85), value: replyTarget?.id)
                        .animation(.snappy(duration: 0.2), value: hasPendingAttachments)
                    }
                    .offset(y: -lift)
            }
            // The panel covers the tab bar the way the keyboard does: the bar fades out but keeps its
            // place, so the bottom safe area never changes in a later, unanimated pass.
            .background { TabBarFader(hidden: showsAttachPanel) }

            // Floating Muse-style top chrome with subtle top scrim.
            floatingTopChrome

            // Offline / server trouble: pinned under the header, not at the top of the history where nobody sees it.
            if let notice = store.bannerNotice, !notice.isEmpty {
                connectionBanner(notice)
                    .padding(.horizontal, 16)
                    .padding(.top, 106)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .animation(.snappy(duration: 0.3), value: store.bannerNotice)
        .onGeometryChange(for: CGFloat.self) { proxy in
            proxy.size.height + proxy.safeAreaInsets.top + proxy.safeAreaInsets.bottom
        } action: { height in
            screenHeight = height
        }
        // Hold-to-talk glow and the long-press menu sit above everything, the native tab bar included.
        .windowOverlay(interactive: false) { VoiceOverlay(voice: voice) }
        .windowOverlay(interactive: pressedMessage != nil) {
            messageActionOverlay.environment(store).environment(life)
        }
        .agentEventHaptics(store, chatInFront: profileSheet == nil && !showInspirationSheet
            && reactionPickerTarget == nil && openTask == nil && selectTextTarget == nil)
        .confirmationDialog("清空所有对话记录？", isPresented: $confirmClearChat, titleVisibility: .visible) {
            Button("清空对话", role: .destructive) {
                Haptic.thud.play()
                Task { await store.clearChat() }
            }
        }
        .sheet(item: $spaceText) { target in
            SpaceComposer(input: target.text) { outcome in
                switch outcome {
                case .building: life.notice = String(localized: "在做了，好了会出现在「空间」里。")
                case .created(let space): life.openSpace(space.id)
                }
            }
        }
        .sheet(item: $profileSheet) { initialTab in
            NaiwaProfileSheet(store: store, initialTab: initialTab)
                .presentationDetents([.large])
                .presentationDragIndicator(.visible)
                .presentationCornerRadius(32)
        }
        .sheet(isPresented: $showInspirationSheet) {
            NaiwaInspirationSheet { query in
                // Fills the composer to edit or send, rather than sending straight away.
                showInspirationSheet = false
                voiceMode = false
                draft = query
                Task { @MainActor in
                    try? await Task.sleep(for: .seconds(0.45))
                    isInputFocused = true
                }
            }
            .presentationDetents([.large])
            .presentationDragIndicator(.visible)
            .presentationCornerRadius(32)
        }
        .sheet(item: $reactionPickerTarget) { target in
            ReactionPickerSheet(current: currentReactions(target.id, part: target.part)) { emoji in
                react(emoji, on: target.id, part: target.part)
            }
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
            .presentationCornerRadius(32)
        }
        .sheet(item: $openTask) { target in
            TaskDetailSheet(store: store, taskID: target.id)
                .presentationDetents([.large])
                .presentationDragIndicator(.visible)
                .presentationCornerRadius(32)
        }
        .sheet(item: $selectTextTarget) { target in
            SelectableTextSheet(text: target.text)
                .presentationDetents([.large])
                .presentationCornerRadius(32)
        }
        .task {
            voice.cloudTranscribe = { [store] wav in try await store.transcribeVoice(wav) }
            #if DEBUG
            if store.isDemo {
                switch UserDefaults.standard.string(forKey: "naiwaDemoTab") {
                case "tasks", "devices": profileSheet = .tasks
                case let tab? where tab == "about" || tab.hasPrefix("doc:"): profileSheet = .about
                case "approvals": profileSheet = .approvals
                case "connectors": profileSheet = .connectors
                case let tab? where tab.hasPrefix("task:"): openTask = TaskSheetTarget(id: String(tab.dropFirst(5)))
                default: break
                }
                await debugChatHooks()
            }
            // `-naiwaAutoSend <text>` sends one message after launch, for testing on the simulator.
            if let text = UserDefaults.standard.string(forKey: "naiwaAutoSend"), !text.isEmpty {
                try? await Task.sleep(for: .seconds(2))
                send(text)
            }
            #endif
        }
        .onAppear {
            if draft.isEmpty { draft = ChatDraft.load(store.currentUser?.id) }
            acceptDraft()
        }
        .onChange(of: draft) { _, text in ChatDraft.save(text, for: store.currentUser?.id) }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { note in
            guard let frame = note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect else { return }
            Self.keyboardHeight = frame.height
        }
        .onChange(of: life.draft) { _, _ in acceptDraft() }
        .onChange(of: isInputFocused) { _, focused in
            if focused {
                voiceMode = false
                // The keyboard replaces the 「+」 panel: it rises over it, then the panel goes.
                if showsAttachPanel { Task { await panelGaveWayToKeyboard() } }
            }
        }
        .fullScreenCover(isPresented: $showsCamera) {
            ChatCameraPicker { image in
                showsCamera = false
                guard let image, let jpeg = ChatPhotoKit.jpeg(image), pendingPhotos.count < ChatPhotoKit.limit else { return }
                withAnimation(.snappy) { pendingPhotos.append(PendingChatPhoto(jpeg: jpeg)) }
            }
            .ignoresSafeArea()
        }
        .fileImporter(isPresented: $showsFileImporter, allowedContentTypes: ChatFileKit.allowedTypes,
                      allowsMultipleSelection: true) { result in
            guard case .success(let urls) = result else { return }
            addPickedFiles(urls)
        }
    }

    /// Progressive blur + tint behind the composer: transparent at the top, frosted toward the
    /// home indicator, so messages fade softly under the input instead of a hard black cut.
    private var bottomBlurScrim: some View {
        let fade = LinearGradient(
            stops: [
                .init(color: .clear, location: 0),
                .init(color: .black.opacity(0.55), location: 0.6),
                .init(color: .black.opacity(0.85), location: 1),
            ],
            startPoint: .top,
            endPoint: .bottom
        )

        return ZStack {
            Rectangle().fill(.ultraThinMaterial)
            LinearGradient(
                colors: [canvasBg.opacity(0), canvasBg.opacity(colorScheme == .dark ? 0.25 : 0.2)],
                startPoint: .top,
                endPoint: .bottom
            )
        }
        .mask(fade)
        .padding(.top, -24)
        .ignoresSafeArea(edges: .bottom)
        .allowsHitTesting(false)
    }

    private func connectionBanner(_ notice: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "wifi.exclamationmark")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(accentMark)
            Text(notice)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(secondaryText)
                .lineLimit(3)
            Spacer(minLength: 8)
            Button("重试") {
                Task { await store.refresh() }
            }
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(primaryText)
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(Rectangle())
        }
        .padding(.leading, 14)
        .padding(.trailing, 6)
        .background(assistantCardBg, in: Capsule())
        .overlay(Capsule().strokeBorder(cardStroke, lineWidth: 0.5))
        .shadow(color: .black.opacity(0.06), radius: 10, y: 3)
    }

    // MARK: - Floating Top Chrome (Muse signature layout)

    private var showsActivityPill: Bool { !store.activeTasks.isEmpty || !store.pendingApprovals.isEmpty }

    private var floatingTopChrome: some View {
        ZStack(alignment: .top) {
            ZStack(alignment: .top) {
                // Dead-center Naiwa avatar (app-icon squircle) + glass name pill below → opens Profile.
                // The pill must not overlap: the logo's eyes sit at the bottom edge.
                Button {
                    isInputFocused = false
                    profileSheet = .about
                } label: {
                VStack(spacing: 6) {
                    Image("NaiwaLogo")
                        .resizable()
                        .scaledToFill()
                        .frame(width: 56, height: 56)
                        .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 13, style: .continuous).stroke(cardStroke, lineWidth: 1))
                        .shadow(color: Color.black.opacity(colorScheme == .dark ? 0.55 : 0.14), radius: 10, x: 0, y: 4)
                        .modifier(AgentWorkingBob(working: AgentActivity.live(store) != nil))

                    // The live status sits here, by the avatar: 「奶蛙 · 在搜索…」.
                    AgentStatusPill(store: store, background: NamePillBackground(colorScheme: colorScheme),
                                    primary: primaryText, secondary: secondaryText)
                }
                .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(AgentActivity.live(store).map { Text("\(store.agentName)的主页，\($0)") } ?? Text("\(store.agentName)的主页"))
                .frame(maxWidth: .infinity)

                // Symmetric left/right controls overlaid so center avatar stays strictly centered
                HStack(alignment: .top) {
                    // Only while tasks are going or approvals wait: opens Profile → 审批 (if anything
                    // waits for approval) or 任务.
                    ZStack(alignment: .leading) {
                        if showsActivityPill {
                            ActiveTasksPill(running: store.activeTasks.count, waiting: store.waitingOnUserCount, colorScheme: colorScheme) {
                                isInputFocused = false
                                profileSheet = store.pendingApprovals.isEmpty ? .tasks : .approvals
                            }
                            .transition(.scale(scale: 0.6, anchor: .leading).combined(with: .opacity))
                        }
                    }
                    .frame(height: 44)
                    .animation(.spring(response: 0.4, dampingFraction: 0.75), value: showsActivityPill)

                    Spacer()

                    Button {
                        isInputFocused = false
                        showInspirationSheet = true
                    } label: {
                        BulbGlyph()
                            .stroke(primaryText, style: StrokeStyle(lineWidth: 1.7, lineCap: .round, lineJoin: .round))
                            .frame(width: 16, height: 22)
                            .frame(width: 44, height: 44)
                            .modifier(MuseGlassCircleModifier(colorScheme: colorScheme))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("灵感")
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 4)
        }
    }

    /// The header has no backdrop: the feed itself fades out toward the top of the screen, so bubbles
    /// dissolve before they reach the avatar and its name instead of colliding with them.
    private var topFadeMask: some View {
        VStack(spacing: 0) {
            LinearGradient(
                stops: [
                    .init(color: .clear, location: 0),
                    .init(color: .clear, location: 0.4),
                    .init(color: .black.opacity(0.15), location: 0.65),
                    .init(color: .black, location: 1),
                ],
                startPoint: .top,
                endPoint: .bottom
            )
            .frame(height: 190)
            Color.black
        }
        .ignoresSafeArea()
    }

    // MARK: - Message Feed

    private var messageFeed: some View {
        ScrollViewReader { proxy in
            ScrollView(showsIndicators: false) {
                feedContent(proxy: proxy)
            }
            // Room beneath the floating avatar header: the mascot and its name pill end ~92 pt down,
            // so the first message (and its day line) starts clear of them and of most of the backdrop's fade.
            .safeAreaPadding(.top, store.bannerNotice?.isEmpty == false ? 162 : 110)
            .modifier(StartAtBottom())
            .scrollDismissesKeyboard(.interactively)
            .onTapGesture {
                isInputFocused = false
                setAttachPanel(false)
            }
            .modifier(FeedScrollTracking(
                onPosition: { position in feedPositionChanged(position, proxy: proxy) },
                onPhase: { phase in scrollPhaseChanged(phase, proxy: proxy) }
            ))
            // A message was sent or arrived. Yours always brings you down; Naiwa's only if you were already
            // following — otherwise the jump button shows instead of yanking you out of history.
            .onChange(of: store.messages.count) { old, new in messageCountChanged(from: old, to: new, proxy: proxy) }
            // Follow the reply as it streams in — unless you scrolled up to read.
            // (Tool events count too: task and approval cards land without new text.)
            .onChange(of: lastMessageSize) { _, _ in
                guard store.isStreaming, pinnedToBottom else { return }
                proxy.scrollTo("bottom", anchor: .bottom)
            }
            // A turn just failed: its 重试 chip lands under the last bubble, so bring it above the composer.
            .onChange(of: store.failedTurns.count) { old, new in
                guard new > old, pinnedToBottom else { return }
                withAnimation(.easeOut(duration: 0.3)) { proxy.scrollTo("bottom", anchor: .bottom) }
            }
            .onAppear {
                proxy.scrollTo("bottom", anchor: .bottom)
            }
            // The profile's file list asked to show where a file was sent.
            .task(id: store.jumpToMessageID) { await jumpToRequestedMessage(proxy: proxy) }
            .overlay(alignment: .bottom) {
                if showsJumpButton {
                    JumpToLatestButton(colorScheme: colorScheme) {
                        jumpToLatest(proxy: proxy)
                    }
                    .padding(.bottom, 10)
                    .transition(.scale(scale: 0.5, anchor: .bottom).combined(with: .opacity))
                }
            }
            .animation(.spring(response: 0.35, dampingFraction: 0.78), value: showsJumpButton)
            .haptic(.tap, trigger: jumpTaps)
            #if DEBUG
            .task { await demoElevator(proxy: proxy) }
            #endif
        }
    }

    // The feed in pieces: as one expression it took the compiler over ten seconds, and older Xcodes gave up.

    private func feedContent(proxy: ScrollViewProxy) -> some View {
        // Eager, not Lazy: a LazyVStack only estimates rows it hasn't drawn, so scrolling to the
        // bottom landed short or long and the feed jumped (a gap under the header) as rows came
        // in with their real heights. History is capped server-side, so laying it all out is cheap.
        VStack(alignment: .leading, spacing: 14) {
            ForEach(Array(store.messages.enumerated()), id: \.element.id) { index, msg in
                feedRow(msg, at: index)
            }

            // Signed in but the history hasn't landed yet (a slow first load, quiet retries on a
            // cellular cold start): 奶蛙 is "typing", not an empty chat. The banner takes over only
            // once the retries have run out.
            if awaitingHistory {
                feedLoadingBubble
            }

            // Muse-style dashed-border quick action card until the first question is asked.
            if !awaitingHistory && !store.messages.contains(where: { $0.role == "user" }) && !store.isStreaming {
                museQuickActionCard
            }

            Color.clear
                .frame(height: 12)
                .id("bottom")
        }
        .padding(.horizontal, 16)
        .background(ScrollerGrabber(ref: feedScroller))
        // A card landing is laid out a beat after its event arrives; once the turn ends, make sure
        // the last card sits above the composer instead of peeking out under it.
        .onChange(of: store.isStreaming) { _, streaming in turnStreamingChanged(streaming, proxy: proxy) }
        // The keyboard comes up to write: go to the latest message along with it.
        .onChange(of: isInputFocused) { _, focused in if focused { bringToLatest(proxy: proxy) } }
    }

    @ViewBuilder private func feedRow(_ msg: ChatMessage, at index: Int) -> some View {
        if let day = daySeparator(at: index) {
            Text(day)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(secondaryText)
                .frame(maxWidth: .infinity)
                .padding(.top, index == 0 ? 0 : 6)
        }
        messageCard(msg)
            .overlay {
                if highlightedMessageID == msg.id {
                    RoundedRectangle(cornerRadius: 22, style: .continuous)
                        .strokeBorder(accentMark, lineWidth: 2.5)
                        .padding(-3)
                        .transition(.opacity)
                        .allowsHitTesting(false)
                }
            }
            .id(msg.id)
    }

    /// Grows as the last reply streams in or a card lands in it.
    private var lastMessageSize: Int {
        guard let last = store.messages.last else { return 0 }
        return last.content.count + 100_000 * last.toolEvents.count
    }

    private func messageCountChanged(from old: Int, to new: Int, proxy: ScrollViewProxy) {
        guard new > old else {
            unseenReplyIDs.removeAll { id in !store.messages.contains { $0.id == id } }
            return
        }
        let added = store.messages.suffix(new - old)
        if pinnedToBottom || added.contains(where: \.isUser) {
            pinnedToBottom = true
            unseenReplyIDs = []
            withAnimation(.easeOut(duration: 0.3)) {
                proxy.scrollTo("bottom", anchor: .bottom)
            }
        } else {
            unseenReplyIDs += added.filter { !$0.isUser }.map(\.id)
            if added.contains(where: { !$0.isUser }) { Haptic.messageArrived.play() }
        }
    }

    private func jumpToRequestedMessage(proxy: ScrollViewProxy) async {
        guard let id = store.jumpToMessageID else { return }
        try? await Task.sleep(for: .seconds(0.45)) // let the sheet get out of the way
        store.jumpToMessageID = nil
        guard store.messages.contains(where: { $0.id == id }) else { return }
        feedScroller.stopMomentum()
        pinnedToBottom = false
        withAnimation(.spring(response: 0.45, dampingFraction: 0.9)) {
            proxy.scrollTo(id, anchor: .center)
        }
        withAnimation(.easeOut(duration: 0.2)) { highlightedMessageID = id }
        try? await Task.sleep(for: .seconds(1.8))
        withAnimation(.easeOut(duration: 0.5)) { highlightedMessageID = nil }
    }

    /// Signed in, nothing on screen yet, and the first load is still going.
    private var awaitingHistory: Bool {
        !store.isDemo && store.messages.isEmpty && store.bannerNotice == nil && !store.isConnected
    }

    private var feedLoadingBubble: some View {
        HStack {
            bubbleChrome(isUser: false) {
                TypingDotsView(color: secondaryText)
                    .padding(.vertical, 5)
                    .padding(.horizontal, 2)
            }
            Spacer(minLength: 28)
        }
        .transition(.opacity)
        .accessibilityLabel("正在加载")
    }

    // MARK: - Day separators

    /// "昨天 11:40" / "今天 09:36" above the first message of each day.
    private func daySeparator(at index: Int) -> String? {
        let messages = store.messages
        guard messages.indices.contains(index), let date = ISO8601Parser.parse(messages[index].createdAt) else { return nil }
        if index > 0, let prev = ISO8601Parser.parse(messages[index - 1].createdAt),
           Calendar.current.isDate(prev, inSameDayAs: date) { return nil }
        return ISO8601Parser.dayAndTime(date)
    }

    // MARK: - 消息电梯

    private var showsJumpButton: Bool {
        !pinnedToBottom && pressedMessage == nil && (feedPosition.isFar || (feedPosition.isAway && !unseenReplyIDs.isEmpty))
    }

    private func feedPositionChanged(_ position: FeedPosition, proxy: ScrollViewProxy) {
        let old = feedPosition
        feedPosition = position
        // While you're scrolling nothing is decided; that happens once it comes to rest (scrollPhaseChanged).
        if !scrollPhaseIsUser, position.isNearBottom, !old.isNearBottom { pinnedToBottom = true }
        if pinnedToBottom { unseenReplyIDs = [] }
        // Whatever changed the height (a message, a card landing late, the keyboard, the reply strip):
        // following means the latest message stays in view.
        if old.contentHeight != position.contentHeight || old.visibleHeight != position.visibleHeight {
            followLatest(proxy: proxy)
        }
    }

    /// Eases down to the latest message if the feed is following and has fallen behind.
    private func followLatest(proxy: ScrollViewProxy) {
        guard pinnedToBottom, !scrollPhaseIsUser, !feedPosition.isAtBottom else { return }
        withAnimation(.smooth(duration: 0.25)) { proxy.scrollTo("bottom", anchor: .bottom) }
    }

    private func turnStreamingChanged(_ streaming: Bool, proxy: ScrollViewProxy) {
        guard !streaming, pinnedToBottom else { return }
        withAnimation(.easeOut(duration: 0.3)) { proxy.scrollTo("bottom", anchor: .bottom) }
    }

    private func scrollPhaseChanged(_ phase: FeedScrollPhase, proxy: ScrollViewProxy) {
        let isUser = phase != .idle
        var caughtUnderFinger = false
        if phase == .dragging && !scrollPhaseIsUser {
            // You grabbed the feed (even mid-jump): stop following until you land back at the bottom.
            feedScroller.touchBegan(following: pinnedToBottom && !jumpInFlight)
            jumpInFlight = false
            pinnedToBottom = false
        } else if !isUser && scrollPhaseIsUser && !jumpInFlight {
            let stayed = feedScroller.stillFollowing()
            pinnedToBottom = stayed || feedPosition.isNearBottom
            if pinnedToBottom { unseenReplyIDs = [] }
            caughtUnderFinger = stayed
        }
        // A fling the jump just cut short can still report one last "coasting"; that's not you.
        scrollPhaseIsUser = isUser && !(jumpInFlight && phase == .coasting)
        // Whatever arrived while your finger was down. A small nudge up is left where you put it.
        if caughtUnderFinger { followLatest(proxy: proxy) }
    }

    /// Straight to the bottom, starting this instant: any fling still coasting is stopped first so the
    /// jump animation doesn't have to fight the momentum (or wait for it).
    private func jumpToLatest(proxy: ScrollViewProxy) {
        jumpTaps += 1
        bringToLatest(proxy: proxy)
    }

    private func bringToLatest(proxy: ScrollViewProxy) {
        feedScroller.stopMomentum()
        jumpInFlight = true
        scrollPhaseIsUser = false
        pinnedToBottom = true
        unseenReplyIDs = []
        withAnimation(.spring(response: 0.42, dampingFraction: 0.9)) {
            proxy.scrollTo("bottom", anchor: .bottom)
        }
        // Lazy rows far above are only estimated; settle exactly once the real heights are in.
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(0.5))
            guard jumpInFlight else { return }
            jumpInFlight = false
            if pinnedToBottom { proxy.scrollTo("bottom", anchor: .bottom) }
        }
    }

    #if DEBUG
    /// `-naiwaChatFocus 1` raises the keyboard; `-naiwaChatStream 1` streams a fake reply, for testing the feed's anchoring.
    private func debugChatHooks() async {
        let defaults = UserDefaults.standard
        // `-naiwaChatInspire 1` opens the 💡 prompt sheet.
        if defaults.bool(forKey: "naiwaChatInspire") { showInspirationSheet = true }
        if defaults.bool(forKey: "naiwaChatFocus") {
            try? await Task.sleep(for: .seconds(1.2))
            isInputFocused = true
            // `-naiwaChatFocus 2` lowers it again, to see where the feed settles.
            if defaults.integer(forKey: "naiwaChatFocus") == 2 {
                try? await Task.sleep(for: .seconds(1.5))
                isInputFocused = false
            }
        }
        // `-naiwaChatPhotos 1` opens the 「+」 panel; `2` also fills the tray above the composer.
        let photos = defaults.integer(forKey: "naiwaChatPhotos")
        // `3` opens and closes the panel a few times; `4` also switches panel ⇄ keyboard (motion QA).
        if photos >= 3 {
            try? await Task.sleep(for: .seconds(2.5))
            for _ in 0..<3 {
                setAttachPanel(true)
                try? await Task.sleep(for: .seconds(1.5))
                if photos == 4 {
                    isInputFocused = true
                    try? await Task.sleep(for: .seconds(1.5))
                    setAttachPanel(true)
                    try? await Task.sleep(for: .seconds(1.5))
                }
                setAttachPanel(false)
                try? await Task.sleep(for: .seconds(1.5))
            }
            return
        }
        if photos > 0 {
            try? await Task.sleep(for: .seconds(1.2))
            setAttachPanel(true)
            if photos >= 2 {
                pendingFiles = [PendingChatFile(name: String(localized: "五日行程-最终版.pdf"), mime: "application/pdf",
                                                text: String(repeating: "行程", count: 6_200))]
                // A full tray (the per-message limit), each a different hue.
                pendingPhotos = (0..<ChatPhotoKit.limit).compactMap { i in
                    let sample = UIGraphicsImageRenderer(size: CGSize(width: 600, height: 600)).image { ctx in
                        UIColor(hue: CGFloat(i) / CGFloat(ChatPhotoKit.limit), saturation: 0.35, brightness: 0.98, alpha: 1).setFill()
                        ctx.fill(CGRect(x: 0, y: 0, width: 600, height: 600))
                        UIColor(hue: CGFloat(i) / CGFloat(ChatPhotoKit.limit), saturation: 0.7, brightness: 0.9, alpha: 1).setFill()
                        ctx.cgContext.fillEllipse(in: CGRect(x: 150, y: 150, width: 300, height: 300))
                    }
                    return ChatPhotoKit.jpeg(sample).map { PendingChatPhoto(jpeg: $0) }
                }
            }
        }
        guard defaults.bool(forKey: "naiwaChatStream") else { return }
        try? await Task.sleep(for: .seconds(3))
        let stamp = ISO8601DateFormatter().string(from: Date())
        store.messages.append(ChatMessage(id: "dbg_u", role: "user", content: String(localized: "附近还有安静点的咖啡店吗"), toolEvents: [], createdAt: stamp))
        store.isStreaming = true
        store.messages.append(ChatMessage(id: "dbg_a", role: "assistant", content: "", toolEvents: [], createdAt: stamp))
        let reply = String(localized: "有的。你收藏过两家：\n\n1. 衡山路上的一家浅烘手冲，靠窗有四个位子，下午三点后人少。\n2. 武康路尽头那家，老洋房二楼，适合坐一下午。\n\n要我把第一家加进周六的路线吗？")
        try? await Task.sleep(for: .seconds(0.8))
        for end in stride(from: 3, through: reply.count, by: 3) {
            guard let i = store.messages.lastIndex(where: { $0.id == "dbg_a" }) else { return }
            store.messages[i].content = String(reply.prefix(end))
            try? await Task.sleep(for: .milliseconds(120))
        }
        if let i = store.messages.lastIndex(where: { $0.id == "dbg_a" }) { store.messages[i].content = reply }
        store.isStreaming = false
    }

    /// `-naiwaDemoElevator away` scrolls up and drops in a reply, for screenshots of the jump button.
    private func demoElevator(proxy: ScrollViewProxy) async {
        guard store.isDemo, UserDefaults.standard.string(forKey: "naiwaDemoElevator") == "away",
              let early = store.messages.dropFirst(2).first else { return }
        try? await Task.sleep(for: .seconds(1))
        pinnedToBottom = false
        proxy.scrollTo(early.id, anchor: .top)
        try? await Task.sleep(for: .seconds(0.5))
        store.messages.append(ChatMessage(id: "demo_new", role: "assistant", content: String(localized: "查到了，周六 SFMOMA 有免费开放日。"), toolEvents: [], createdAt: ISO8601DateFormatter().string(from: Date())))
    }
    #endif

    private func messageCard(_ msg: ChatMessage) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            messageRow(msg)
            // The turn failed: 重试 right under the bubble that says so.
            if store.failedTurns[msg.id] != nil { ChatTurnRetryButton { Task { await store.retryFailedTurn(msg.id) } } }
        }
    }

    private func messageRow(_ msg: ChatMessage) -> some View {
        let isUser = msg.role == "user"

        return HStack {
            if isUser { Spacer(minLength: 42) }

            messageBubble(msg)
                .overlay(alignment: isUser ? .bottomLeading : .bottomTrailing) {
                    // A split reply wears it on its last bubble instead (see `splitBubble`).
                    if !isSplitReply(msg) { reactionBadge(msg) }
                }
                .modifier(MessageLongPress(isEnabled: canShowActions(msg) && !isSplitReply(msg)) { frame in
                    isInputFocused = false
                    pressedMessage = PressedMessage(id: msg.id, frame: frame)
                })
                .modifier(MessageAccessibility(
                    isEnabled: canShowActions(msg) && !isSplitReply(msg), actions: actions(for: msg),
                    onReact: isUser || msg.id.hasPrefix("tmp_") ? nil : { reactionPickerTarget = SheetTarget(id: msg.id, text: "") }
                ))
                // The lifted copy in the overlay stands in for it meanwhile.
                .opacity(pressedMessage?.id == msg.id && pressedMessage?.part == nil ? 0 : 1)

            if !isUser { Spacer(minLength: 28) }
        }
        .padding(.bottom, msg.reactions.isEmpty ? 0 : 14)
        .animation(.spring(response: 0.4, dampingFraction: 0.7), value: msg.reactions.isEmpty)
    }

    /// The reactions at a bubble's bottom corner. On your message they're 奶蛙's (in its card colour);
    /// on 奶蛙's reply they're yours (in your bubble colour), pinned to the trailing corner.
    /// `emojis`: one bubble's share of a split reply's reactions (see `AgentStore.reactions(on:part:of:)`).
    @ViewBuilder
    private func reactionBadge(_ msg: ChatMessage, emojis: [String]? = nil) -> some View {
        let emojis = emojis ?? msg.reactions
        if !emojis.isEmpty {
            ReactionBadge(emojis: emojis, fill: msg.isUser ? assistantCardBg : userCardBg, ring: canvasBg)
                .offset(x: msg.isUser ? -6 : 6, y: 17)
                .transition(.scale(scale: 0.2, anchor: msg.isUser ? .leading : .trailing).combined(with: .opacity))
        }
    }

    private func replyBubbles(_ msg: ChatMessage) -> [String] {
        msg.isUser ? [] : ReplyParts.parse(msg.content).bubbles
    }

    private func isSplitReply(_ msg: ChatMessage) -> Bool {
        replyBubbles(msg).count > 1
    }

    /// Naiwa's reply as one or more bubbles (one per paragraph); yours is always one.
    /// A split reply's bubbles are long-pressed one at a time, like separate texts.
    @ViewBuilder
    private func messageBubble(_ msg: ChatMessage) -> some View {
        let bubbles = replyBubbles(msg)
        if bubbles.count > 1 {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(Array(bubbles.enumerated()), id: \.offset) { index, text in
                    splitBubble(msg, text: text, isLast: index == bubbles.count - 1)
                        .overlay(alignment: .bottomTrailing) {
                            // Each bubble wears the emoji you put on it, like separate texts.
                            reactionBadge(msg, emojis: store.reactions(on: msg, part: index, of: bubbles.count))
                        }
                        .modifier(MessageLongPress(isEnabled: canShowActions(msg)) { frame in
                            isInputFocused = false
                            pressedMessage = PressedMessage(id: msg.id, frame: frame, part: index)
                        })
                        .modifier(MessageAccessibility(
                            isEnabled: canShowActions(msg), actions: actions(for: msg, part: index),
                            onReact: msg.id.hasPrefix("tmp_") ? nil : { reactionPickerTarget = SheetTarget(id: msg.id, text: "", part: index) }
                        ))
                        .opacity(pressedMessage?.id == msg.id && pressedMessage?.part == index ? 0 : 1)
                }
            }
        } else if let photos = messagePhotos(msg) {
            // Photos above your words; a photo-only message has no text bubble (unless it's a voice one still being heard).
            VStack(alignment: .trailing, spacing: 6) {
                ChatMessagePhotos(local: photos.local, paths: photos.paths, client: store.client, placeholder: palette.subtleFill)
                if let files = messageFiles(msg) { ChatMessageFiles(files: files, style: photoStyle) }
                if !msg.content.isEmpty || msg.id == store.transcribingMessageID || msg.id == store.unheardMessageID {
                    bubbleChrome(isUser: true) { singleBubbleContent(msg, text: msg.content) }
                }
            }
        } else if let files = messageFiles(msg) {
            // Documents above your words, like photos; a files-only message has no text bubble.
            VStack(alignment: .trailing, spacing: 6) {
                ChatMessageFiles(files: files, style: photoStyle)
                if !msg.content.isEmpty || msg.id == store.transcribingMessageID || msg.id == store.unheardMessageID {
                    bubbleChrome(isUser: true) { singleBubbleContent(msg, text: msg.content) }
                }
            }
        } else {
            bubbleChrome(isUser: msg.isUser) { singleBubbleContent(msg, text: msg.isUser ? msg.content : (bubbles.first ?? "")) }
        }
    }

    private func splitBubble(_ msg: ChatMessage, text: String, isLast: Bool) -> some View {
        bubbleChrome(isUser: false) {
            VStack(alignment: .leading, spacing: 10) {
                MarkdownMessageView(raw: text, baseSize: 16.5, textColor: primaryText, secondaryColor: secondaryText)
                    .tint(linkColor)
                if isLast { replyCards(msg) }
            }
        }
    }

    @ViewBuilder
    private func replyCards(_ msg: ChatMessage) -> some View {
        TaskCards(store: store, events: msg.toolEvents) { id in
            isInputFocused = false
            openTask = TaskSheetTarget(id: id)
        }
        SuggestionCards(store: store, events: msg.toolEvents)
        SpaceCards(events: msg.toolEvents)
        ConnectorSuggestionCards(store: store, events: msg.toolEvents)
        ApprovalCards(store: store, events: msg.toolEvents)
        AttachmentCards(store: store, message: msg)
    }

    private func bubbleChrome<Content: View>(isUser: Bool, @ViewBuilder _ content: () -> Content) -> some View {
        content()
            .padding(.horizontal, 16)
            .padding(.vertical, 13)
            .background(
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .fill(isUser ? userCardBg : assistantCardBg)
                    .overlay(
                        RoundedRectangle(cornerRadius: 20, style: .continuous)
                            .stroke(isUser ? Color.clear : cardStroke, lineWidth: 0.5)
                    )
            )
    }

    @ViewBuilder
    private func singleBubbleContent(_ msg: ChatMessage, text: String) -> some View {
        let isUser = msg.role == "user"

        VStack(alignment: .leading, spacing: 10) {
            if text.isEmpty && !isUser && store.isStreaming {
                TypingDotsView(color: secondaryText)
                    .padding(.vertical, 5)
                    .padding(.horizontal, 2)
            } else if text.isEmpty && !isUser {
                TypingDotsView(color: secondaryText)
                    .padding(.vertical, 5)
                    .padding(.horizontal, 2)
            } else if msg.content.isEmpty && !isUser {
                Text("这条没回上来，再发一次？")
                    .font(.system(size: 15))
                    .foregroundStyle(secondaryText)
            } else if isUser && msg.id == store.transcribingMessageID {
                VoiceTranscribingIndicator(color: onUserBubble.opacity(0.55))
                    .padding(.vertical, 5)
                    .padding(.horizontal, 2)
            } else if isUser && msg.id == store.unheardMessageID {
                Label("没听清，再说一次？", systemImage: "waveform.slash")
                    .font(.system(size: 15))
                    .foregroundStyle(onUserBubble.opacity(0.55))
            } else if isUser {
                let parts = MessageQuote.split(msg.content)
                if let quote = parts.quote {
                    HStack(spacing: 8) {
                        RoundedRectangle(cornerRadius: 1.5)
                            .fill(onUserBubble.opacity(0.3))
                            .frame(width: 3)
                        Text(quote)
                            .font(.system(size: 14))
                            .foregroundStyle(onUserBubble.opacity(0.6))
                            .lineLimit(2)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                }
                // Plain text hugs its content, so a short message gets a short bubble
                // (MarkdownMessageView fills the available width).
                Text(parts.body)
                    .font(.system(size: 16.5))
                    .foregroundStyle(onUserBubble)
                    .lineSpacing(4.5)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                MarkdownMessageView(
                    raw: text,
                    baseSize: 16.5,
                    textColor: primaryText,
                    secondaryColor: secondaryText
                )
                .tint(linkColor)
            }
            if !isUser { replyCards(msg) }
        }
    }

    // MARK: - Long-press actions & reactions

    /// Your reaction on 奶蛙's reply. The worker runs a reaction turn.
    /// `part`: the bubble of a split reply it went on; it shows there, and the turn is about that line.
    private func react(_ emoji: String, on id: String, part: Int? = nil) {
        if let part, let msg = store.messages.first(where: { $0.id == id }) {
            let bubbles = replyBubbles(msg)
            if bubbles.count > 1, bubbles.indices.contains(part) {
                // Already on another bubble (or still on one after this): only the placement changes.
                guard store.notePartReaction(emoji, on: id, part: part, of: bubbles.count) else { return }
                store.reactionPartHint[id] = (part, bubbles[part])
            }
        }
        store.toggleReaction(emoji, on: id)
    }

    /// The emoji already on the pressed bubble (or the whole reply), for the picker's selected state.
    private func currentReactions(_ id: String, part: Int?) -> [String] {
        guard let msg = store.messages.first(where: { $0.id == id }) else { return [] }
        let bubbles = replyBubbles(msg)
        guard let part, bubbles.count > 1 else { return msg.reactions }
        return store.reactions(on: msg, part: part, of: bubbles.count)
    }

    private func canShowActions(_ msg: ChatMessage) -> Bool {
        !msg.content.isEmpty && msg.id != store.transcribingMessageID && msg.id != store.unheardMessageID
    }

    @ViewBuilder
    private var messageActionOverlay: some View {
        if let pressed = pressedMessage, let msg = store.messages.first(where: { $0.id == pressed.id }) {
            let isUser = msg.role == "user"
            MessageActionOverlay(
                pressed: pressed,
                isUser: isUser,
                currentReactions: currentReactions(msg.id, part: pressed.part),
                // Reactions go on Naiwa's saved replies; your own messages get Naiwa's reactions.
                showsReactions: !isUser && !msg.id.hasPrefix("tmp_"),
                actions: actions(for: msg, part: pressed.part),
                onReact: { emoji in react(emoji, on: msg.id, part: pressed.part) },
                onMoreReactions: { reactionPickerTarget = SheetTarget(id: msg.id, text: "", part: pressed.part) },
                onDismiss: { pressedMessage = nil }
            ) {
                let bubbles = replyBubbles(msg)
                if let part = pressed.part, bubbles.indices.contains(part) {
                    splitBubble(msg, text: bubbles[part], isLast: part == bubbles.count - 1)
                } else {
                    messageBubble(msg)
                }
            }
            .zIndex(10)
        }
    }

    /// `part` narrows copy/select/share/reply to one bubble of a split reply.
    private func actions(for msg: ChatMessage, part: Int? = nil) -> [MessageAction] {
        let bubbles = replyBubbles(msg)
        let body: String
        if let part, bubbles.indices.contains(part) {
            body = bubbles[part]
        } else {
            body = msg.role == "user" ? MessageQuote.split(msg.content).body : ReplyParts.parse(msg.content).plainText
        }
        var quoted = msg
        if part != nil { quoted.content = body }
        var list = [
            MessageAction(title: String(localized: "回复"), systemImage: "arrowshape.turn.up.left") {
                replyTarget = quoted
                voiceMode = false
                isInputFocused = true
            },
            MessageAction(title: String(localized: "复制"), systemImage: "doc.on.doc") {
                UIPasteboard.general.string = body
            },
        ]
        if msg.role == "user" {
            list.append(MessageAction(title: String(localized: "编辑"), systemImage: "pencil") {
                draft = body
                voiceMode = false
                isInputFocused = true
            })
        } else {
            list.append(MessageAction(title: String(localized: "选择"), systemImage: "crop") {
                selectTextTarget = SheetTarget(id: msg.id, text: body)
            })
        }
        list.append(MessageAction(title: String(localized: "整理成空间"), systemImage: "square.grid.2x2") {
            spaceText = SheetTarget(id: msg.id, text: body)
        })
        list.append(MessageAction(title: String(localized: "分享"), systemImage: "square.and.arrow.up") {
            ShareSheet.present(body)
        })
        return list
    }

    private func replyStrip(_ target: ChatMessage) -> some View {
        HStack(spacing: 10) {
            RoundedRectangle(cornerRadius: 1.5)
                .fill(accentMark)
                .frame(width: 3, height: 30)
            VStack(alignment: .leading, spacing: 2) {
                Text(target.role == "user" ? String(localized: "回复 自己") : String(localized: "回复 \(store.settings.personaName)"))
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(secondaryText)
                Text(MessageQuote.snippet(of: target.isUser ? MessageQuote.split(target.content).body : ReplyParts.parse(target.content).plainText, limit: 80))
                    .font(.system(size: 14))
                    .foregroundStyle(primaryText)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
            Button {
                replyTarget = nil
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(secondaryText)
                    .frame(width: 26, height: 26)
                    .background(Circle().fill(palette.subtleFill))
                    .frame(width: 44, height: 44)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("取消回复")
        }
        .padding(.leading, 14)
        .padding(.trailing, 4)
        .padding(.vertical, 2)
        .modifier(GlassShape(shape: RoundedRectangle(cornerRadius: 18, style: .continuous), colorScheme: colorScheme))
    }

    private var museQuickActionCard: some View {
        HStack {
            VStack(alignment: .leading, spacing: 12) {
                Text("想先试哪件？")
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(primaryText)

                VStack(spacing: 10) {
                    ForEach(starterOptions, id: \.self) { option in
                        Button {
                            send(option)
                        } label: {
                            Text(option)
                                .font(.system(size: 15, weight: .regular))
                                .foregroundStyle(primaryText)
                                .multilineTextAlignment(.leading)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 14)
                                .padding(.vertical, 12)
                                .overlay(
                                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                                        .stroke(dashedStroke, style: StrokeStyle(lineWidth: 1, dash: [3.5, 3.5]))
                                )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .padding(16)
            .background(
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .fill(assistantCardBg)
                    .overlay(
                        RoundedRectangle(cornerRadius: 20, style: .continuous)
                            .stroke(cardStroke, lineWidth: 0.5)
                    )
            )

            Spacer(minLength: 28)
        }
    }

    // MARK: - Bottom Composer + Hold-to-Talk

    private var composerPlaceholder: String {
        return isEditing ? String(localized: "发消息") : String(localized: "发消息… 或按住说话")
    }

    private var hasDraftText: Bool { !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    private var composerBar: some View {
        let shape = RoundedRectangle(cornerRadius: 26, style: .continuous)

        return HStack(spacing: 8) {
            // Left "+": the panel with 相机 / 相册 / recent photos.
            Button {
                Haptic.tap.play()
                setAttachPanel(!showsAttachPanel)
            } label: {
                Image(systemName: "plus")
                    .font(.system(size: 20, weight: .regular))
                    .foregroundStyle(primaryText)
                    .rotationEffect(.degrees(showsAttachPanel ? 45 : 0))
                    .frame(width: 44, height: 44)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(showsAttachPanel ? "收起" : "照片和文件")
            .opacity(isHoldingVoice ? 0 : 1)

            // Center: idle capsule takes hold-to-talk directly, tap focuses keyboard
            ZStack {
                TextField(
                    composerPlaceholder,
                    text: $draft,
                    axis: .vertical
                )
                .font(.system(size: 16.5))
                .foregroundStyle(primaryText)
                .lineLimit(1...4)
                .focused($isInputFocused)
                .submitLabel(.send)
                .pastesImages(addPastedImage)
                // Return key sends; a real newline only comes from the send button's long-press menu
                .onChange(of: draft) { oldValue, newValue in
                    guard newValue.count == oldValue.count + 1,
                          newValue.filter({ $0 == "\n" }).count == oldValue.filter({ $0 == "\n" }).count + 1
                    else { return }
                    if allowNextNewline {
                        allowNextNewline = false
                        return
                    }
                    draft = oldValue
                    send(oldValue)
                }
                .padding(.vertical, 10)
                // Idle, the whole capsule takes touches so a hold isn't eaten by the text field
                .allowsHitTesting(isEditing)
                .opacity(voiceMode || isHoldingVoice ? 0 : 1)

                // Same size as the placeholder it replaces, so switching modes doesn't read as a font jump.
                Text("按住说话")
                    .font(.system(size: 16.5, weight: .medium))
                    .foregroundStyle(primaryText)
                    .frame(maxWidth: .infinity)
                    .allowsHitTesting(false)
                    .opacity(voiceMode && !isHoldingVoice ? 1 : 0)
            }

            // Right: waveform ⇄ keyboard unless typing; Send when there's text or photos (photos keep the
            // toggle too, so you can still talk about them).
            if !(hasDraftText && !voiceMode) {
                Button {
                    Haptic.select.play()
                    withAnimation(.snappy(duration: 0.25)) {
                        if voiceMode {
                            voiceMode = false
                            isInputFocused = true
                        } else {
                            isInputFocused = false
                            voiceMode = true
                        }
                    }
                } label: {
                    Image(systemName: voiceMode ? "keyboard" : "mic")
                        .contentTransition(.symbolEffect(.replace))
                        .font(.system(size: 18, weight: .medium))
                        .foregroundStyle(primaryText)
                        .frame(width: 44, height: 44)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(voiceMode ? "切换到键盘" : "切换到按住说话")
                .opacity(isHoldingVoice ? 0 : 1)
            }
            if (hasDraftText && !voiceMode) || hasPendingAttachments {
                Button {
                    send(draft)
                } label: {
                    Image(systemName: "arrow.up")
                        .font(.system(size: 16, weight: .bold))
                        .foregroundStyle(colorScheme == .dark ? Color.black : Color.white)
                        .frame(width: 34, height: 34)
                        .background(Circle().fill(primaryText))
                        .frame(width: 44, height: 44)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("发送")
                .contextMenu {
                    Button {
                        allowNextNewline = true
                        draft += "\n"
                        isInputFocused = true
                    } label: {
                        Label("换行", systemImage: "return")
                    }
                }
                .opacity(isHoldingVoice ? 0 : 1)
                .transition(.scale.combined(with: .opacity))
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .frame(minHeight: 52)
        // Liquid Glass composer; while holding it melts into the VoiceOverlay glow + live waveform
        .modifier(MuseGlassComposerModifier(colorScheme: colorScheme, isHidden: isHoldingVoice))
        .contentShape(shape)
        .onTapGesture {
            if !isEditing && !voiceMode {
                isInputFocused = true
            }
        }
        .holdToTalk(voice: voice, isEnabled: !isEditing && store.transcribingMessageID == nil) { clip in
            sendVoice(clip)
        }
        .animation(.snappy(duration: 0.2), value: draft.isEmpty)
        .animation(.snappy(duration: 0.2), value: hasPendingAttachments)
        .animation(.snappy(duration: 0.2), value: voiceMode)
        .animation(.snappy(duration: 0.18), value: isHoldingVoice)
    }

    // MARK: - Photos

    private var photoStyle: ChatPhotoStyle {
        ChatPhotoStyle(
            ink: primaryText,
            softInk: secondaryText,
            tileFill: palette.subtleFill,
            accent: accentMark,
            placeholder: palette.subtleFill
        )
    }

    /// One curve for the panel opening and closing, close to the keyboard's own: the feed, the composer
    /// and the panel move in it as one block (see the lift in `body`).
    private static let panelMotion = Animation.spring(response: 0.34, dampingFraction: 1)

    private func setAttachPanel(_ shown: Bool) {
        guard showsAttachPanel != shown else { return }
        if shown {
            panelHeight = preferredPanelHeight
            if !panelMounted {
                // Lay it out (closed) first, then open it from there on the next turn.
                panelMounted = true
                DispatchQueue.main.async { setAttachPanel(true) }
                return
            }
        }
        withAnimation(Self.panelMotion) {
            if shown {
                isInputFocused = false
                voiceMode = false
            }
            showsAttachPanel = shown
        }
    }

    /// The keyboard took over from the open panel: it slid up over the panel, which only now goes,
    /// unanimated, hidden under it. The composer doesn't move, as it sits on whichever is higher.
    private func panelGaveWayToKeyboard() async {
        try? await Task.sleep(for: .seconds(0.5))
        guard isInputFocused, showsAttachPanel else { return }
        var quiet = Transaction()
        quiet.disablesAnimations = true
        withTransaction(quiet) { showsAttachPanel = false }
    }

    private var hasPendingAttachments: Bool { !pendingPhotos.isEmpty || !pendingFiles.isEmpty }

    /// Height of the last keyboard, so the panel stands exactly where it does and swapping the two
    /// doesn't move the composer (as in Doubao / WeChat).
    @MainActor private static var keyboardHeight: CGFloat = 0

    /// From the screen's bottom edge to just under the composer: the keyboard's height once one has
    /// been up, else about 40% of the screen.
    private var preferredPanelHeight: CGFloat {
        if Self.keyboardHeight >= 240 { return Self.keyboardHeight }
        guard screenHeight > 0 else { return 340 }
        return min(max(screenHeight * 0.4, 290), 460)
    }

    /// Under the composer, where the keyboard would be: 相机 / 相册 / 文件, then the newest photos, down
    /// past the home indicator to the screen's edge.
    private var attachPanel: some View {
        ChatAttachPanel(
            photos: $pendingPhotos,
            style: photoStyle,
            isOpen: showsAttachPanel,
            fileRoom: ChatFileKit.limit - pendingFiles.count,
            openCamera: {
                guard pendingPhotos.count < ChatPhotoKit.limit else { return }
                isInputFocused = false
                showsCamera = true
            },
            openFiles: {
                isInputFocused = false
                showsFileImporter = true
            }
        )
        .padding(.horizontal, 14)
        .frame(height: panelHeight, alignment: .top)
        .background(alignment: .top) { canvasBg }
    }

    /// 粘贴 in the composer: a copied picture joins the waiting photos.
    private func addPastedImage(_ image: UIImage) {
        guard pendingPhotos.count < ChatPhotoKit.limit else {
            life.notice = String(localized: "每条消息最多 \(ChatPhotoKit.limit) 张照片。")
            return
        }
        guard let jpeg = ChatPhotoKit.jpeg(image) else { return }
        withAnimation(.snappy) { pendingPhotos.append(PendingChatPhoto(jpeg: jpeg)) }
    }

    /// Picked under 文件: images join the photos (same limit and JPEG), PDFs and text files are read
    /// into their text. Past the limits the rest is skipped, with a note.
    private func addPickedFiles(_ urls: [URL]) {
        var skipped = 0
        var unreadable = 0
        for url in urls {
            switch try? ChatFileKit.read(url) {
            case .photo(let jpeg)?:
                guard pendingPhotos.count < ChatPhotoKit.limit else { skipped += 1; continue }
                withAnimation(.snappy) { pendingPhotos.append(PendingChatPhoto(jpeg: jpeg)) }
            case .file(let file)?:
                guard pendingFiles.count < ChatFileKit.limit else { skipped += 1; continue }
                guard !file.text.isEmpty else { unreadable += 1; continue }
                withAnimation(.snappy) { pendingFiles.append(file) }
            case nil:
                unreadable += 1
            }
        }
        if skipped > 0 {
            life.notice = String(localized: "每条消息最多 \(ChatPhotoKit.limit) 张照片、\(ChatFileKit.limit) 个文件。")
        } else if unreadable > 0 {
            life.notice = String(localized: "有 \(unreadable) 个文件读不出文字，没有加上。")
        }
    }

    /// Your message's documents: the server's list, else what was picked on this phone (in flight).
    private func messageFiles(_ msg: ChatMessage) -> [ChatFileMeta]? {
        guard msg.isUser else { return nil }
        if let files = msg.files, !files.isEmpty { return files }
        if let local = store.localFiles[msg.id], !local.isEmpty { return local }
        return nil
    }

    /// Your message's photos: the JPEGs sent from this phone if they're still here, else the server's.
    private func messagePhotos(_ msg: ChatMessage) -> (local: [Data], paths: [String])? {
        guard msg.isUser else { return nil }
        let local = store.localImages[msg.id] ?? []
        let paths = msg.images ?? []
        return local.isEmpty && paths.isEmpty ? nil : (local, paths)
    }

    /// Released hold-to-talk: the bubble goes out right away and shows a loading state until recognized.
    private func sendVoice(_ clip: VoiceClip) {
        let typed = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        let quote = replyTarget.map(MessageQuote.block(for:)) ?? ""
        let images = pendingPhotos.map(\.jpeg)
        let files = pendingFiles
        draft = ""
        replyTarget = nil
        pendingPhotos = []
        pendingFiles = []
        setAttachPanel(false)
        isInputFocused = false
        Task {
            await store.sendVoice(images: images, files: files) { [voice] in
                guard let spoken = await voice.transcribe(clip)?.trimmingCharacters(in: .whitespacesAndNewlines),
                      !spoken.isEmpty else { return nil }
                return quote + (typed.isEmpty ? spoken : "\(typed) \(spoken)")
            }
        }
    }

    /// Sends the words with whatever photos and files are waiting; with those the words may be empty.
    private func send(_ raw: String) {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let images = pendingPhotos.map(\.jpeg)
        let files = pendingFiles
        guard !text.isEmpty || !images.isEmpty || !files.isEmpty else { return }
        let quote = text.isEmpty ? "" : replyTarget.map(MessageQuote.block(for:)) ?? ""
        draft = ""
        if !text.isEmpty { replyTarget = nil }
        pendingPhotos = []
        pendingFiles = []
        setAttachPanel(false)
        // The keyboard stays up (if it was), so you can keep talking; tap the feed or drag it to put it away.
        Haptic.tap.play()
        Task {
            await store.sendChat(quote + text, images: images, files: files)
        }
    }
}

/// What's typed but not sent, kept across launches.
private enum ChatDraft {
    private static let key = "naiwa.chatDraft"

    static func load(_ user: String?) -> String {
        guard let user, let saved = UserDefaults.standard.dictionary(forKey: key), saved["user"] as? String == user else { return "" }
        return saved["text"] as? String ?? ""
    }

    static func save(_ text: String, for user: String?) {
        guard let user, !text.isEmpty else { return UserDefaults.standard.removeObject(forKey: key) }
        UserDefaults.standard.set(["user": user, "text": text], forKey: key)
    }
}

// MARK: - Muse Glass & Glyph Helpers

/// Opens the feed on the latest message without a visible jump; short chats still sit at the top.
private struct StartAtBottom: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 18.0, *) {
            // .sizeChanges: when the composer grows (the 「+」 panel, the keyboard, the reply strip) the
            // feed stays on its latest message within the same animation, instead of chasing it afterwards.
            content
                .defaultScrollAnchor(.bottom, for: .initialOffset)
                .defaultScrollAnchor(.bottom, for: .sizeChanges)
        } else {
            content
        }
    }
}

/// Fades the enclosing tab bar out and back without hiding it: `.toolbar(.hidden, for: .tabBar)`
/// also shrinks the bottom safe area, in a later UIKit pass off the panel's curve, which made the
/// composer and the feed jump at the end. A transparent bar keeps its place (and lets touches through).
private struct TabBarFader: UIViewRepresentable {
    let hidden: Bool

    func makeUIView(context: Context) -> FaderView { FaderView() }

    func updateUIView(_ view: FaderView, context: Context) {
        view.barHidden = hidden
    }

    static func dismantleUIView(_ view: FaderView, coordinator: ()) {
        view.barHidden = false
    }

    final class FaderView: UIView {
        var barHidden = false {
            didSet { if barHidden != oldValue { apply(animated: true) } }
        }

        override init(frame: CGRect) {
            super.init(frame: frame)
            isUserInteractionEnabled = false
        }

        required init?(coder: NSCoder) { fatalError() }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            // Leaving the screen (another tab, a pushed view) never leaves the bar invisible.
            if window == nil { tabBar?.alpha = 1; tabBar?.isUserInteractionEnabled = true } else { apply(animated: false) }
        }

        private var tabBar: UITabBar? {
            var responder: UIResponder? = self
            while let current = responder {
                if let controller = current as? UITabBarController { return controller.tabBar }
                responder = current.next
            }
            return nil
        }

        private func apply(animated: Bool) {
            guard let bar = tabBar else { return }
            bar.isUserInteractionEnabled = !barHidden
            let alpha: CGFloat = barHidden ? 0 : 1
            guard animated else { bar.alpha = alpha; return }
            UIView.animate(withDuration: barHidden ? 0.18 : 0.28, delay: barHidden ? 0 : 0.06, options: [.beginFromCurrentState, .allowUserInteraction]) {
                bar.alpha = alpha
            }
        }
    }
}

private struct TypingDotsView: View {
    let color: Color

    var body: some View {
        TimelineView(.animation) { timeline in
            let t = timeline.date.timeIntervalSinceReferenceDate
            HStack(spacing: 6) {
                ForEach(0..<3, id: \.self) { index in
                    let phase = (t * 3.6 - Double(index) * 0.55)
                    let pulse = (sin(phase) + 1) * 0.5
                    Circle()
                        .fill(color.opacity(0.32 + 0.68 * pulse))
                        .frame(width: 7, height: 7)
                        .scaleEffect(0.82 + 0.24 * pulse)
                }
            }
        }
    }
}

/// Loading state inside a just-sent voice bubble while its clip is being recognized: the same
/// three dots as a reply loading, no voice-specific animation.
private struct VoiceTranscribingIndicator: View {
    let color: Color

    var body: some View {
        TypingDotsView(color: color)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("正在识别语音")
    }
}

/// Hand-drawn line lightbulb: round glass, tapered neck, two base rings and a small glint,
/// stroked at the same weight as the rest of the top chrome.
private struct BulbGlyph: Shape {
    func path(in rect: CGRect) -> Path {
        let w = rect.width, h = rect.height
        let r = w * 0.47
        let c = CGPoint(x: rect.midX, y: rect.minY + r + h * 0.02)
        func pt(_ deg: Double, _ radius: CGFloat) -> CGPoint {
            let a = deg * .pi / 180
            return CGPoint(x: c.x + radius * CGFloat(cos(a)), y: c.y + radius * CGFloat(sin(a)))
        }

        var p = Path()
        let neckY = rect.minY + h * 0.70
        p.move(to: CGPoint(x: rect.minX + w * 0.33, y: neckY))
        for deg in stride(from: 130.0, through: 410.0, by: 5) { p.addLine(to: pt(deg, r)) }
        p.addLine(to: CGPoint(x: rect.minX + w * 0.67, y: neckY))

        p.move(to: CGPoint(x: rect.minX + w * 0.32, y: rect.minY + h * 0.82))
        p.addLine(to: CGPoint(x: rect.minX + w * 0.68, y: rect.minY + h * 0.82))
        p.move(to: CGPoint(x: rect.minX + w * 0.40, y: rect.maxY - 0.9))
        p.addLine(to: CGPoint(x: rect.minX + w * 0.60, y: rect.maxY - 0.9))

        p.move(to: pt(195, r * 0.55))
        for deg in stride(from: 195.0, through: 245.0, by: 5) { p.addLine(to: pt(deg, r * 0.55)) }
        return p
    }
}

private struct MuseGlassCircleModifier: ViewModifier {
    let colorScheme: ColorScheme

    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content
                .glassEffect(.regular.interactive(), in: .circle)
                .contentShape(Circle())
        } else {
            content
                .background(
                    Circle()
                        .fill(colorScheme == .dark ? Color(hex: 0x1E1E22).opacity(0.92) : Color.white.opacity(0.92))
                        .overlay(Circle().stroke(colorScheme == .dark ? Color.white.opacity(0.12) : Color.black.opacity(0.08), lineWidth: 0.8))
                )
        }
    }
}

private struct MuseGlassCapsuleModifier: ViewModifier {
    let colorScheme: ColorScheme

    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content
                .glassEffect(.regular.interactive(), in: .capsule)
                .contentShape(Capsule())
        } else {
            content
                .background(
                    Capsule()
                        .fill(colorScheme == .dark ? Color(hex: 0x1B1B1E).opacity(0.95) : Color.white.opacity(0.95))
                        .overlay(Capsule().stroke(colorScheme == .dark ? Color.white.opacity(0.12) : Color.black.opacity(0.08), lineWidth: 0.8))
                )
        }
    }
}

/// Glass background for the multi-line composer. Uses `.identity` glass while hidden so the
/// material fades out cleanly during hold-to-talk instead of swapping to an opaque card.
/// The name pill under the avatar.
private struct NamePillBackground: ViewModifier {
    let colorScheme: ColorScheme

    func body(content: Content) -> some View {
        content.modifier(MuseGlassCapsuleModifier(colorScheme: colorScheme))
    }
}

private struct MuseGlassComposerModifier: ViewModifier {
    let colorScheme: ColorScheme
    let isHidden: Bool

    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: 26, style: .continuous)
    }

    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content
                .glassEffect(isHidden ? .identity : .regular.interactive(), in: shape)
        } else {
            content
                .background(
                    shape
                        .fill(colorScheme == .dark ? Color(hex: 0x1B1B1E).opacity(0.95) : Color.white.opacity(0.95))
                        .overlay(shape.stroke(colorScheme == .dark ? Color.white.opacity(0.12) : Color.black.opacity(0.08), lineWidth: 0.8))
                        .opacity(isHidden ? 0 : 1)
                )
        }
    }
}

// MARK: - Profile Sheet (tap the center avatar / name pill)

/// Tab bar glyph at our own size. The tab bar re-applies its own symbol configuration to SF Symbols
/// (ignoring the point size and forcing `.fill`), so the symbol is rasterized into a template bitmap.
enum TabGlyph {
    static func image(_ name: String, weight: UIImage.SymbolWeight) -> UIImage {
        let config = UIImage.SymbolConfiguration(pointSize: 18, weight: weight)
        guard let symbol = UIImage(systemName: name, withConfiguration: config)?
            .withTintColor(.black, renderingMode: .alwaysOriginal) else { return UIImage() }
        let renderer = UIGraphicsImageRenderer(size: symbol.size)
        return renderer.image { _ in symbol.draw(at: .zero) }
            .withRenderingMode(.alwaysTemplate)
    }
}

/// Top tabs inside a profile bottom tab.
enum ProfileSubTab: Hashable {
    case profile, memories
    case tasks, routines, files, devices
    case pending, history, allowed
}

struct SubTab: Identifiable {
    let tab: ProfileSubTab
    let title: String
    var count: Int? = nil
    var id: ProfileSubTab { tab }
    init(_ tab: ProfileSubTab, _ title: String, count: Int? = nil) {
        self.tab = tab
        self.title = title
        self.count = count
    }
}

/// Pill-style top tabs.
struct SubTabBar: View {
    @Binding var selection: ProfileSubTab
    let tabs: [SubTab]
    @Environment(\.colorScheme) private var colorScheme
    @Namespace private var pill

    var body: some View {
        let palette = NaiwaPalette(colorScheme)
        HStack(spacing: 6) {
            ForEach(tabs) { item in
                let on = item.tab == selection
                Button {
                    guard selection != item.tab else { return }
                    Haptics.select()
                    selection = item.tab
                } label: {
                    HStack(spacing: 4) {
                        Text(item.title).lineLimit(1).minimumScaleFactor(0.8)
                        if let count = item.count, count > 0 {
                            Text("\(count)").monospacedDigit().opacity(0.6)
                        }
                    }
                    .font(.system(size: 14, weight: on ? .semibold : .medium))
                    .foregroundStyle(on ? palette.canvas : palette.softInk)
                    // Only the pill slides. Animating the label's weight/colour makes SwiftUI redraw
                    // interpolated glyphs on the CPU every frame of the switch.
                    .animation(nil, value: on)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 7)
                    .background {
                        if on {
                            Capsule().fill(palette.ink).matchedGeometryEffect(id: "pill", in: pill)
                        } else {
                            Capsule().fill(palette.subtleFill)
                        }
                    }
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        .animation(.snappy(duration: 0.25), value: selection)
    }
}

/// The pages under a `SubTabBar`. Every page you've opened stays built and only the selected one is
/// shown, so a switch only flips visibility: no view tree, UISwitch, menu or text layout is rebuilt
/// (that rebuild, not data loading, was the lag). The other pages are built in the background shortly
/// after the bar appears, one at a time, so even the first switch is instant.
///
/// Takes the selection as a binding and reads it only inside each slot, so a switch re-renders the
/// slots, not the view that owns the pages (or the store-driven sections inside them).
struct SubTabPages<Content: View>: View {
    @Binding var selection: ProfileSubTab
    let tabs: [ProfileSubTab]
    @ViewBuilder let content: (ProfileSubTab) -> Content

    var body: some View {
        ZStack(alignment: .topLeading) {
            ForEach(Array(tabs.enumerated()), id: \.element) { index, tab in
                SubTabSlot(selection: $selection, tab: tab, warmAfter: .milliseconds(600 + 150 * index), content: content(tab))
            }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }
}

private struct SubTabSlot<Content: View>: View {
    @Binding var selection: ProfileSubTab
    let tab: ProfileSubTab
    /// When to build this page if it hasn't been shown yet (after the sheet has settled).
    let warmAfter: Duration
    let content: Content
    @State private var built = false

    var body: some View {
        let on = selection == tab
        ZStack(alignment: .topLeading) {
            if on || built {
                content
                    .opacity(on ? 1 : 0)
                    .animation(on ? .easeOut(duration: 0.18) : nil, value: on)
                    // Hidden pages take no height, so the scroll view sizes to the shown page.
                    .frame(height: on ? nil : 0, alignment: .top)
                    .allowsHitTesting(on)
                    .accessibilityHidden(!on)
            }
        }
        .onChange(of: on, initial: true) { _, now in if now { built = true } }
        .task {
            guard !built else { return }
            try? await Task.sleep(for: warmAfter)
            built = true
        }
    }
}

enum ProfileTab: Hashable, Identifiable {
    case about, tasks, approvals, connectors, settings
    var id: Self { self }
}

/// One page of what the agent keeps: 关于你 (profile + memories), 任务 (background tasks + routines), 审批 (write
/// actions), 连接器 or 设置. The app's tabs and 我的 embed it; the chat opens single pages as a sheet.
struct NaiwaProfileSheet: View {
    @Bindable var store: AgentStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme

    @State private var tab: ProfileTab
    /// Shows one page with no avatar header, tab bar or close button.
    private let embedded: Bool
    @State private var showAllRuns = false
    @State private var confirmClear = false
    @State private var confirmSignOut = false
    @State private var dreamResult: DreamResult?
    @State private var memoryEditor: MemoryEditorTarget?
    @State private var editingRoutine: Routine?
    @State private var creatingRoutine = false
    /// A 定时 action that didn't go through (deleting offline), shown over this sheet rather than the chat behind it.
    @State private var routineNotice: String?
    @State private var openTask: TaskSheetTarget?
    @State private var showAllFinished = false
    @State private var showAllFinishedRoutines = false
    @State private var showAllDecisions = false
    @State private var aboutSub: ProfileSubTab = .profile
    @State private var showModelSettings = false
    @AppStorage(AppAppearance.storageKey) private var appearance = AppAppearance.system.rawValue
    @AppStorage(DiscoverDemo.storageKey) private var discoverDemo = false
    @State private var tasksSub: ProfileSubTab = .tasks
    @State private var approvalsSub: ProfileSubTab = .pending

    private var isDark: Bool { colorScheme == .dark }
    private var palette: NaiwaPalette { NaiwaPalette(colorScheme) }
    private var canvasBg: Color { palette.canvas }
    private var ink: Color { palette.ink }
    private var softInk: Color { palette.softInk }
    private var cardBg: Color { palette.card }
    private var cardStroke: Color { palette.stroke }
    private var dashedStroke: Color { palette.dashed }
    private var subtleFill: Color { palette.subtleFill }

    init(store: AgentStore, initialTab: ProfileTab = .about, embedded: Bool = false) {
        self.store = store
        self.embedded = embedded
        _tab = State(initialValue: initialTab)
        #if DEBUG
        if store.isDemo, UserDefaults.standard.string(forKey: "naiwaDemoTab") == "devices" { _tasksSub = State(initialValue: .devices) }
        #endif
    }

    private var sortedMemories: [MemoryCard] {
        store.memories.sorted { ($0.pinned ? 0 : 1, $1.updatedAt) < ($1.pinned ? 0 : 1, $0.updatedAt) }
    }

    /// One page of the sheet. Embedded pages (bottom tabs, pushed rows in 我的) skip the avatar header.
    @ViewBuilder private func page(_ target: ProfileTab) -> some View {
        switch target {
        case .about:
            subTabPage(selection: $aboutSub, tabs: [
                SubTab(.profile, String(localized: "资料")),
                SubTab(.memories, String(localized: "记忆"), count: store.memories.count),
            ]) { sub in
                switch sub {
                case .memories: memoriesSection
                default:
                    profileSection
                    PersonalInfoSection(store: store)
                }
            }
        case .tasks:
            subTabPage(selection: $tasksSub, tabs: [
                SubTab(.tasks, String(localized: "任务"), count: activeTasks.isEmpty ? nil : activeTasks.count),
                SubTab(.routines, String(localized: "定时"), count: upcomingRoutines.isEmpty ? nil : upcomingRoutines.count),
                SubTab(.files, String(localized: "文件")),
                SubTab(.devices, String(localized: "设备")),
            ]) { sub in
                switch sub {
                case .routines: routinesSection
                case .files:
                    FilesHistorySection(store: store) { messageID in
                        store.jumpToMessageID = messageID
                        dismiss()
                    } onOpenTask: { taskID in
                        openTask = TaskSheetTarget(id: taskID)
                    }
                case .devices: AgentDevicesSection(store: store) { openTask = TaskSheetTarget(id: $0) }
                default:
                    if !activeTasks.isEmpty { activeTasksSection }
                    if !finishedTasks.isEmpty {
                        finishedTasksSection
                    } else if !store.runs.isEmpty {
                        runsSection
                    }
                    if activeTasks.isEmpty && finishedTasks.isEmpty && store.runs.isEmpty {
                        emptyCard(String(localized: "还没有任务"), hint: String(localized: "让 \(store.agentName) 查资料、比价、整理文件，进度都在这看"))
                    }
                }
            }
        case .approvals:
            subTabPage(selection: $approvalsSub, tabs: [
                SubTab(.pending, String(localized: "待确认"), count: store.pendingApprovals.isEmpty ? nil : store.pendingApprovals.count),
                SubTab(.history, String(localized: "历史")),
                SubTab(.allowed, String(localized: "始终允许"), count: store.alwaysAllowed.isEmpty ? nil : store.alwaysAllowed.count),
            ]) { sub in
                switch sub {
                case .history:
                    if store.approvalHistory.isEmpty {
                        emptyCard(String(localized: "还没有审批记录"), hint: String(localized: "你同意或拒绝过的操作会留在这里"))
                    } else {
                        approvalHistorySection
                    }
                case .allowed:
                    if store.alwaysAllowed.isEmpty {
                        emptyCard(String(localized: "没有始终允许的操作"), hint: String(localized: "确认时选「始终允许」，同类事不再问你"))
                    } else {
                        alwaysAllowedSection
                    }
                default: pendingApprovalsSection
                }
            }
        case .connectors:
            ConnectorsTab(store: store) { header }
                .background { canvasBg.ignoresSafeArea() }
        case .settings:
            tabPage {
                settingsSection
                accountActions
            }
        }
    }

    var body: some View {
        Group {
            page(tab)
        }
        .tint(ink)
        .sensoryFeedback(.selection, trigger: tab)
        .overlay(alignment: .topTrailing) { if !embedded { closeButton } }
        .background { canvasBg.ignoresSafeArea() }
        .task {
            // Embedded pages (the app's own tabs) appear on every tab switch; the sheet catches up once instead.
            guard !embedded else { return }
            await store.refresh()
            await store.loadActions()
        }
        .animation(.snappy, value: store.routines)
        .animation(.snappy, value: store.memories)
        .animation(.snappy, value: showAllRuns)
        .animation(.snappy, value: store.tasks)
        .animation(.snappy, value: showAllFinished)
        .animation(.snappy, value: store.actions)
        .animation(.snappy, value: showAllDecisions)
        .sheet(item: $openTask) { target in
            TaskDetailSheet(store: store, taskID: target.id)
                .presentationDetents([.large])
                .presentationDragIndicator(.visible)
                .presentationCornerRadius(32)
        }
        .sheet(item: $memoryEditor) { target in
            MemoryEditorSheet(store: store, target: target)
                .presentationDetents([.medium, .large])
        }
        .sheet(item: $editingRoutine) { RoutineEditSheet(store: store, routine: $0) }
        .sheet(isPresented: $creatingRoutine) { RoutineCreateSheet(store: store) }
        .overlay(alignment: .bottom) {
            if let routineNotice {
                routineNoticeToast(routineNotice)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.snappy(duration: 0.3), value: routineNotice)
        .task(id: routineNotice) {
            guard routineNotice != nil else { return }
            try? await Task.sleep(for: .seconds(3))
            routineNotice = nil
        }
        .sheet(isPresented: $showModelSettings) { ModelSettingsSheet(store: store) }
        .confirmationDialog("清空所有对话记录？", isPresented: $confirmClear, titleVisibility: .visible) {
            Button("清空对话", role: .destructive) { Haptics.thud(); Task { await store.clearChat() } }
        }
        .confirmationDialog("确定退出登录？", isPresented: $confirmSignOut, titleVisibility: .visible) {
            Button("退出登录", role: .destructive) {
                Haptics.thud()
                Task {
                    dismiss()
                    await store.signOut()
                }
            }
        }
    }

    /// A bottom tab with its own row of top tabs. The avatar header scrolls away; the row pins to the
    /// top so you can switch even deep into a long list.
    private func subTabPage<Content: View>(
        selection: Binding<ProfileSubTab>,
        tabs: [SubTab],
        @ViewBuilder content: @escaping (ProfileSubTab) -> Content
    ) -> some View {
        ScrollView(showsIndicators: false) {
            LazyVStack(alignment: .leading, spacing: 0, pinnedViews: [.sectionHeaders]) {
                header
                    .padding(.horizontal, 18)
                    .padding(.top, embedded ? 0 : 36)
                    .padding(.bottom, embedded ? 0 : 16)
                Section {
                    SubTabPages(selection: selection, tabs: tabs.map(\.tab)) { sub in
                        VStack(alignment: .leading, spacing: 28) { content(sub) }
                            .padding(.horizontal, 18)
                            .padding(.top, 12)
                            .padding(.bottom, 32)
                    }
                } header: {
                    SubTabBar(selection: selection, tabs: tabs)
                        .padding(.horizontal, 18)
                        .padding(.trailing, embedded ? 0 : 36) // clear of the close button when pinned
                        .padding(.vertical, 8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(canvasBg)
                }
            }
        }
        .background { canvasBg.ignoresSafeArea() }
    }

    /// One scrollable tab, always topped by the Naiwa avatar header.
    private func tabPage<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 28) {
                header
                content()
            }
            .padding(.horizontal, 18)
            .padding(.top, embedded ? 8 : 36)
            .padding(.bottom, 32)
        }
        .background { canvasBg.ignoresSafeArea() }
    }



    private var closeButton: some View {
        Button { dismiss() } label: {
            Image(systemName: "xmark")
                .font(.system(size: 12, weight: .bold))
                .foregroundStyle(softInk)
                .frame(width: 30, height: 30)
                .background(Circle().fill(.ultraThinMaterial))
                .background(Circle().fill(isDark ? Color.white.opacity(0.1) : Color.black.opacity(0.05)))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("关闭")
        .padding(.top, 20)
        .padding(.trailing, 18)
    }

    // MARK: Header

    @ViewBuilder private var header: some View {
        if !embedded { avatarHeader }
    }

    private var avatarHeader: some View {
        VStack(spacing: 10) {
            Image("NaiwaLogo")
                .resizable()
                .scaledToFill()
                .frame(width: 80, height: 80)
                .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(cardStroke, lineWidth: 1))
                .shadow(color: .black.opacity(isDark ? 0.55 : 0.14), radius: 10, x: 0, y: 4)

            Text(store.agentName)
                .font(.system(size: 22, weight: .semibold))
                .foregroundStyle(ink)
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: Profile (dreamed overnight)

    private var profileSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            sectionTitle(String(localized: "\(store.agentName) 眼中的你"), count: nil)

            VStack(alignment: .leading, spacing: 12) {
                if let profile = store.memoryProfile?.trimmingCharacters(in: .whitespacesAndNewlines), !profile.isEmpty {
                    Text(profile)
                        .font(.system(size: 14.5, weight: .regular))
                        .foregroundStyle(ink.opacity(0.85))
                        .lineSpacing(3)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                } else {
                    Text("还没有画像，多聊几句，\(store.agentName) 就慢慢了解你了。")
                        .font(.system(size: 13.5, weight: .regular))
                        .foregroundStyle(softInk)
                        .fixedSize(horizontal: false, vertical: true)
                }

                HStack(spacing: 8) {
                    Text(store.lastDreamAt.map { String(localized: "每晚自动整理 · 上次 \(dreamLabel($0))") } ?? String(localized: "每晚自动整理记忆"))
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(softInk)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)

                    Spacer(minLength: 4)

                    Button {
                        Haptics.tap(); Task { dreamResult = await store.dreamNow(); if dreamResult != nil { Haptics.success() } }
                    } label: {
                        HStack(spacing: 5) {
                            if store.isDreaming {
                                ProgressView().controlSize(.mini).tint(ink)
                            } else {
                                Image(systemName: "tray.full").font(.system(size: 11, weight: .bold))
                            }
                            Text(store.isDreaming ? "整理中…" : "现在整理")
                                .font(.system(size: 13, weight: .semibold))
                        }
                        .foregroundStyle(ink)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .background(Capsule().fill(subtleFill))
                    }
                    .buttonStyle(.plain)
                    .disabled(store.isDreaming)
                }

                if let result = dreamResult {
                    Text(dreamResultText(result))
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(softInk)
                        .fixedSize(horizontal: false, vertical: true)
                        .transition(.opacity)
                }
            }
            .padding(16)
            .background(card)
        }
        .animation(.snappy, value: store.memoryProfile)
        .animation(.snappy, value: store.isDreaming)
    }

    private func dreamResultText(_ result: DreamResult) -> String {
        guard result.ran else {
            if result.reason == "nothing new" { return String(localized: "没有新对话，记忆已经是最新的。") }
            let reason = result.reason ?? String(localized: "未知原因")
            return String(localized: "这次没能整理：\(reason)")
        }
        var parts: [String] = []
        if result.updated > 0 { parts.append(String(localized: "更新 \(result.updated) 条")) }
        if result.deleted > 0 { parts.append(String(localized: "清理 \(result.deleted) 条")) }
        if result.created > 0 { parts.append(String(localized: "新增 \(result.created) 条")) }
        let counts = parts.isEmpty ? String(localized: "记忆无需改动") : parts.joined(separator: AppLanguage.isChinese ? "，" : ", ")
        if let summary = result.summary, !summary.isEmpty { return AppLanguage.isChinese ? "\(counts)。\(summary)" : "\(counts). \(summary)" }
        return counts
    }

    private func dreamLabel(_ date: Date) -> String {
        let cal = Calendar.current
        return cal.isDateInToday(date) || cal.isDateInYesterday(date) ? ISO8601Parser.dayAndTime(date) : ISO8601Parser.monthDay.string(from: date)
    }

    // MARK: Routines

    /// Routines that will still run (recurring, or one-time not yet fired).
    private var upcomingRoutines: [Routine] {
        store.routines.filter { !$0.isFinished }.sorted { $0.nextRunAt < $1.nextRunAt }
    }

    /// One-time routines that already ran, newest first.
    private var finishedRoutines: [Routine] {
        store.routines.filter(\.isFinished).sorted { ($0.lastRunAt ?? "") > ($1.lastRunAt ?? "") }
    }

    private var routinesSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                sectionTitle(String(localized: "定时任务"), count: nil)
                Spacer()
                newRoutineButton
            }

            if upcomingRoutines.isEmpty {
                emptyCard(
                    finishedRoutines.isEmpty ? String(localized: "还没有定时任务") : String(localized: "没有开着的定时任务"),
                    hint: String(localized: "点「新建」，或在聊天里说「每天 8 点看天气」")
                )
            } else {
                ForEach(upcomingRoutines) { routine in
                    routineCard(routine)
                }
            }

            if !finishedRoutines.isEmpty {
                finishedRoutinesSection
                    .padding(.top, 8)
            }
        }
        .animation(.snappy, value: showAllFinishedRoutines)
    }

    private var finishedRoutinesSection: some View {
        let visible = showAllFinishedRoutines ? finishedRoutines : Array(finishedRoutines.prefix(3))
        return VStack(alignment: .leading, spacing: 12) {
            sectionTitle(String(localized: "已完成"), count: nil)
            VStack(spacing: 0) {
                ForEach(Array(visible.enumerated()), id: \.element.id) { index, routine in
                    if index > 0 { Divider() }
                    finishedRoutineRow(routine)
                }
                if finishedRoutines.count > 3 {
                    Divider()
                    Button {
                        showAllFinishedRoutines.toggle()
                    } label: {
                        Text(showAllFinishedRoutines ? "收起" : "查看全部 \(finishedRoutines.count) 条")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(softInk)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 10)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 2)
            .background(card)
        }
    }

    private func finishedRoutineRow(_ routine: Routine) -> some View {
        let isRunning = store.runningRoutineID == routine.id
        return HStack(alignment: .center, spacing: 10) {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(softInk.opacity(0.7))

            VStack(alignment: .leading, spacing: 2) {
                Text(routine.name)
                    .font(.system(size: 14.5, weight: .medium))
                    .foregroundStyle(ink.opacity(0.7))
                    .lineLimit(1)
                Text(finishedRoutineSubtitle(routine))
                    .font(.system(size: 12, weight: .regular))
                    .foregroundStyle(softInk)
                    .lineLimit(1)
            }

            Spacer(minLength: 4)

            if isRunning {
                ProgressView().controlSize(.mini).tint(softInk)
            }

            Menu {
                Button {
                    Haptics.tap()
                    report { await store.runRoutineNow(routine) }
                } label: {
                    Label("再运行一次", systemImage: "play")
                }
                .disabled(isRunning)
                Button(role: .destructive) {
                    Haptics.thud()
                    deleteRoutine(routine)
                } label: {
                    Label("删除", systemImage: "trash")
                }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(softInk)
                    .frame(width: 30, height: 28)
            }
        }
        .padding(.vertical, 11)
    }

    private func finishedRoutineSubtitle(_ routine: Routine) -> String {
        let when = routine.lastRunAt.map { String(localized: "完成于 \(dateLabel($0))") } ?? String(localized: "已完成")
        guard let output = routine.lastOutput?.trimmingCharacters(in: .whitespacesAndNewlines), !output.isEmpty else { return when }
        return "\(when) · \(output.replacingOccurrences(of: "\n", with: " "))"
    }

    private func routineCard(_ routine: Routine) -> some View {
        let isRunning = store.runningRoutineID == routine.id

        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(routine.name)
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(ink)
                        .lineLimit(1)
                    Text(routineStatus(routine))
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(softInk)
                        .lineLimit(1)
                }

                Spacer(minLength: 4)

                Toggle("", isOn: Binding(
                    get: { routine.enabled },
                    set: { _ in Haptics.select(); report { await store.toggleRoutine(routine) } }
                ))
                .labelsHidden()
                .tint(palette.accent)
            }

            Text(routine.prompt)
                .font(.system(size: 14, weight: .regular))
                .foregroundStyle(ink.opacity(0.8))
                .lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)

            if let output = routine.lastOutput, !output.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text(routine.lastRunAt.map { String(localized: "上次结果 · \(dateLabel($0))") } ?? String(localized: "上次结果"))
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(softInk)
                    Text(output)
                        .font(.system(size: 13, weight: .regular))
                        .foregroundStyle(ink.opacity(0.75))
                        .lineLimit(4)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
                .background(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(subtleFill)
                )
            }

            HStack(spacing: 8) {
                Button {
                    Haptics.tap()
                    report { await store.runRoutineNow(routine) }
                } label: {
                    HStack(spacing: 5) {
                        if isRunning {
                            ProgressView().controlSize(.mini).tint(ink)
                        } else {
                            Image(systemName: "play.fill").font(.system(size: 10, weight: .black))
                        }
                        Text(isRunning ? "在跑…" : "跑一次")
                            .font(.system(size: 13, weight: .semibold))
                    }
                    .foregroundStyle(ink)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .background(Capsule().fill(subtleFill))
                }
                .buttonStyle(.plain)
                .disabled(isRunning)

                Spacer()

                Menu {
                    Button { editingRoutine = routine } label: {
                        Label("编辑", systemImage: "pencil")
                    }
                    Button(role: .destructive) {
                        Haptics.thud()
                        deleteRoutine(routine)
                    } label: {
                        Label("删除定时任务", systemImage: "trash")
                    }
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(softInk)
                        .frame(width: 32, height: 28)
                }
                .accessibilityLabel("更多")
            }
        }
        .padding(16)
        .background(card)
        .opacity(routine.enabled ? 1 : 0.65)
    }

    private var newRoutineButton: some View {
        Button {
            Haptics.tap()
            creatingRoutine = true
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "plus").font(.system(size: 11, weight: .bold))
                Text("新建").font(.system(size: 13, weight: .semibold))
            }
            .foregroundStyle(ink)
            .padding(.horizontal, 11)
            .padding(.vertical, 6)
            .background(Capsule().fill(subtleFill))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("新建定时任务")
    }

    /// Keeps the row until the server agrees.
    private func deleteRoutine(_ routine: Routine) {
        report { await store.deleteRoutine(routine.id) }
    }

    /// Runs a 定时 action; if it didn't go through, says so here in the sheet.
    private func report(_ action: @escaping () async -> String?) {
        Task {
            if let message = await action() {
                Haptics.error()
                routineNotice = message
            }
        }
    }

    private func routineNoticeToast(_ text: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.circle")
                .font(.system(size: 14, weight: .semibold))
            Text(text)
                .font(.system(size: 14, weight: .medium))
                .lineLimit(3)
        }
        .foregroundStyle(palette.canvas)
        .padding(.horizontal, 16)
        .padding(.vertical, 11)
        .background(Capsule().fill(ink))
        .padding(.horizontal, 24)
        .padding(.bottom, 12)
        .onTapGesture { routineNotice = nil }
        .accessibilityAddTraits(.isStaticText)
    }

    private func routineStatus(_ routine: Routine) -> String {
        let kind = routine.isOneTime ? String(localized: "单次") : routine.scheduleLabel
        if !routine.enabled { return kind + " · " + String(localized: "已暂停") }
        if routine.isOneTime { return "\(kind) · \(dateLabel(routine.nextRunAt)) · \(relativeFuture(routine.minutesUntilNextRun))" }
        return "\(routine.scheduleLabel) · \(relativeFuture(routine.minutesUntilNextRun))"
    }

    // MARK: Background tasks

    private var activeTasks: [AgentTask] { store.activeTasks }
    private var finishedTasks: [AgentTask] { store.tasks.filter { !$0.isActive } }

    private var activeTasksSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            sectionTitle(String(localized: "在做"), count: activeTasks.count)
            taskList(activeTasks)
        }
    }

    private var finishedTasksSection: some View {
        let visible = showAllFinished ? finishedTasks : Array(finishedTasks.prefix(5))
        return VStack(alignment: .leading, spacing: 12) {
            sectionTitle(String(localized: "最近完成"), count: nil)
            VStack(spacing: 0) {
                taskRows(visible)
                if finishedTasks.count > 5 {
                    Divider()
                    Button {
                        showAllFinished.toggle()
                    } label: {
                        Text(showAllFinished ? "收起" : "查看全部 \(finishedTasks.count) 条")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(softInk)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 10)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 2)
            .background(card)
        }
    }

    private func taskList(_ tasks: [AgentTask]) -> some View {
        VStack(spacing: 0) { taskRows(tasks) }
            .padding(.horizontal, 14)
            .padding(.vertical, 2)
            .background(card)
    }

    @ViewBuilder
    private func taskRows(_ tasks: [AgentTask]) -> some View {
        ForEach(Array(tasks.enumerated()), id: \.element.id) { index, task in
            if index > 0 { Divider() }
            TaskListRow(task: task, timeLabel: dateLabel(task.finishedAt ?? task.createdAt)) {
                openTask = TaskSheetTarget(id: task.id)
            }
        }
    }

    // MARK: Approvals

    private var pendingApprovalsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            sectionTitle(String(localized: "待你确认"), count: store.pendingApprovals.isEmpty ? nil : store.pendingApprovals.count)
            if store.pendingApprovals.isEmpty {
                emptyCard(String(localized: "没有要确认的事"), hint: String(localized: "\(store.agentName) 要替你发邮件、建日程，或者在 Mac 上执行沙箱外的命令时，会先停下来在这里等你点头"))
            } else {
                ForEach(store.pendingApprovals) { action in
                    ApprovalCard(store: store, actionID: action.id, showsSource: true) { taskID in
                        openTask = TaskSheetTarget(id: taskID)
                    }
                }
            }
        }
    }

    private var approvalHistorySection: some View {
        let all = store.approvalHistory
        let visible = showAllDecisions ? all : Array(all.prefix(8))
        return VStack(alignment: .leading, spacing: 12) {
            sectionTitle(String(localized: "审批记录"), count: nil)
            VStack(spacing: 0) {
                ForEach(Array(visible.enumerated()), id: \.element.id) { index, action in
                    if index > 0 { Divider() }
                    decisionRow(action)
                }
                if all.count > 8 {
                    Divider()
                    Button {
                        showAllDecisions.toggle()
                    } label: {
                        Text(showAllDecisions ? "收起" : "查看全部 \(all.count) 条")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(softInk)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 10)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 2)
            .background(card)
        }
    }

    private func decisionRow(_ action: PendingAction) -> some View {
        let (icon, tint, word): (String, Color, String) = switch action.status {
        case "approved": ("checkmark.circle.fill", Color(hex: 0x3BBF7F), String(localized: "同意了"))
        case "denied": ("xmark.circle.fill", softInk, String(localized: "没同意"))
        default: ("exclamationmark.triangle.fill", Color(hex: 0xE5484D), String(localized: "没成功"))
        }
        let title = action.taskTitle ?? ""
        let source = action.taskId == nil ? String(localized: "聊天里") : action.isFromSubtask ? String(localized: "子任务「\(title)」") : String(localized: "任务「\(title)」")

        return HStack(alignment: .top, spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 18))
                .foregroundStyle(tint)
                .frame(width: 24)
                .padding(.top, 1)
            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    Text(action.label)
                        .font(.system(size: 14.5, weight: .semibold))
                        .foregroundStyle(ink)
                        .lineLimit(1)
                    Spacer(minLength: 6)
                    Text(word)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(action.status == "approved" ? softInk : tint)
                }
                Text(action.summary)
                    .font(.system(size: 13))
                    .foregroundStyle(ink.opacity(0.72))
                    .lineLimit(2)
                Text("\(source) · \(dateLabel(action.decidedAt ?? action.createdAt))")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(softInk)
                    .lineLimit(1)
            }
        }
        .padding(.vertical, 12)
        .contentShape(Rectangle())
        .onTapGesture {
            if let root = action.rootTaskId { openTask = TaskSheetTarget(id: root) }
        }
    }

    private var alwaysAllowedSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            sectionTitle(String(localized: "始终允许"), count: nil)
            VStack(spacing: 0) {
                ForEach(Array(store.alwaysAllowed.enumerated()), id: \.element) { index, key in
                    if index > 0 { Divider() }
                    HStack {
                        Text(store.alwaysAllowLabel(key))
                            .font(.system(size: 14.5, weight: .medium))
                            .foregroundStyle(ink)
                            .lineLimit(1)
                        Spacer()
                        Button("撤销") { Task { await store.revokeAlwaysAllow(key) } }
                            .font(.system(size: 13.5, weight: .semibold))
                            .foregroundStyle(softInk)
                    }
                    .padding(.vertical, 13)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 2)
            .background(card)
            Text("这些操作不再弹确认卡片，直接执行。发邮件始终需要确认。")
                .font(.system(size: 12))
                .foregroundStyle(softInk)
                .padding(.leading, 4)
        }
    }

    // MARK: Runs

    private var runsSection: some View {
        let visible = showAllRuns ? store.runs : Array(store.runs.prefix(3))

        return VStack(alignment: .leading, spacing: 12) {
            sectionTitle(String(localized: "最近运行"), count: nil)

            VStack(spacing: 0) {
                ForEach(Array(visible.enumerated()), id: \.element.id) { index, run in
                    if index > 0 { Divider() }
                    HStack(alignment: .top, spacing: 12) {
                        VStack(alignment: .leading, spacing: 3) {
                            HStack {
                                Text(run.routineName)
                                    .font(.system(size: 14.5, weight: .semibold))
                                    .foregroundStyle(ink)
                                    .lineLimit(1)
                                Spacer()
                                Text(dateLabel(run.startedAt))
                                    .font(.system(size: 11.5, weight: .medium))
                                    .foregroundStyle(softInk)
                            }
                            Text(run.summary.isEmpty ? run.output : run.summary)
                                .font(.system(size: 13, weight: .regular))
                                .foregroundStyle(ink.opacity(0.72))
                                .lineLimit(3)
                            if run.status == "running" {
                                Text("在跑")
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(softInk)
                            } else if run.status != "success" && run.status != "done" && run.status != "completed" {
                                Text(run.status == "failed" ? String(localized: "没跑成") : run.status)
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(Color.red)
                            }
                        }
                    }
                    .padding(.vertical, 12)
                }

                if store.runs.count > 3 {
                    Button {
                        showAllRuns.toggle()
                    } label: {
                        Text(showAllRuns ? "收起" : "查看全部 \(store.runs.count) 条")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(softInk)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 10)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 2)
            .background(card)
        }
    }

    // MARK: Memories

    private var memoriesSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                sectionTitle(String(localized: "\(store.agentName) 记住的事"), count: nil)
                Spacer()
                Button {
                    memoryEditor = .new
                } label: {
                    Label("添加", systemImage: "plus")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(softInk)
                }
                .buttonStyle(.plain)
            }

            if store.memories.isEmpty {
                emptyCard(String(localized: "还没有记忆"), hint: String(localized: "聊天里说「帮我记住…」，就会记在这"))
            } else {
                ForEach(sortedMemories) { mem in
                    memoryCard(mem)
                }
            }
        }
    }

    private func memoryCard(_ mem: MemoryCard) -> some View {
        return HStack(alignment: .top, spacing: 0) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Text(mem.kind.badgeLabel)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(softInk)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(Capsule().fill(subtleFill))
                    if mem.pinned {
                        Image(systemName: "pin.fill")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(softInk)
                    }
                    Spacer()
                    Text(dateLabel(mem.updatedAt))
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(softInk)
                    Menu {
                        memoryActions(mem)
                    } label: {
                        Image(systemName: "ellipsis")
                            .font(.system(size: 13, weight: .bold))
                            .foregroundStyle(softInk)
                            .frame(width: 28, height: 22)
                    }
                }

                Text(mem.title)
                    .font(.system(size: 15.5, weight: .semibold))
                    .foregroundStyle(ink)
                    .fixedSize(horizontal: false, vertical: true)

                if !mem.content.isEmpty && mem.content != mem.title {
                    Text(mem.content)
                        .font(.system(size: 13.5, weight: .regular))
                        .foregroundStyle(ink.opacity(0.75))
                        .lineSpacing(2)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }
            }
        }
        .padding(14)
        .background(card)
        .contentShape(Rectangle())
        .onTapGesture { memoryEditor = .edit(mem) }
        .contextMenu {
            Button {
                UIPasteboard.general.string = mem.content.isEmpty ? mem.title : mem.content
            } label: {
                Label("复制", systemImage: "doc.on.doc")
            }
            memoryActions(mem)
        }
    }

    @ViewBuilder
    private func memoryActions(_ mem: MemoryCard) -> some View {
        Button {
            memoryEditor = .edit(mem)
        } label: {
            Label("编辑", systemImage: "pencil")
        }
        Button {
            Task { await store.updateMemory(mem.id, pinned: !mem.pinned) }
        } label: {
            Label(mem.pinned ? "取消置顶" : "置顶", systemImage: mem.pinned ? "pin.slash" : "pin")
        }
        Button(role: .destructive) {
            Haptics.thud()
            Task { await store.deleteMemory(mem.id) }
        } label: {
            Label("删除记忆", systemImage: "trash")
        }
    }

    // MARK: Settings & account

    private var settingsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            sectionTitle(String(localized: "账号与模型"), count: nil)

            VStack(spacing: 0) {
                infoRow(String(localized: "当前账号"), store.currentUser?.displayName ?? String(localized: "奶蛙用户"))
                if let email = store.currentUser?.email, !email.isEmpty {
                    Divider()
                    infoRow(String(localized: "邮箱"), email)
                }
                Divider()
                Button { showModelSettings = true } label: {
                    HStack(spacing: 8) {
                        infoRow(String(localized: "模型"), modelSummary)
                        Image(systemName: "chevron.right")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(softInk)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                Divider()
                infoRow(String(localized: "时区"), store.settings.timezone)
            }
            .padding(.horizontal, 16)
            .background(card)

            sectionTitle(String(localized: "外观"), count: nil)
                .padding(.top, 8)

            appearancePicker

            sectionTitle(String(localized: "演示"), count: nil)
                .padding(.top, 8)

            VStack(alignment: .leading, spacing: 6) {
                Toggle(isOn: $discoverDemo.animation(.snappy)) {
                    Text("发现页演示数据").font(.system(size: 15, weight: .medium)).foregroundStyle(ink)
                }
                .tint(palette.accent)
                Text("用示例卡片体验「报告与订阅」，不影响真实数据。")
                    .font(.system(size: 12.5))
                    .foregroundStyle(softInk)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(16)
            .background(card)
        }
    }

    /// "这台 Mac 的默认模型" or "自带 · <model>".
    private var modelSummary: String {
        switch store.agentMode {
        case .openai, .anthropic, .gemini: return String(localized: "自带 · \(store.settings.model)")
        case .demo: return String(localized: "演示模式")
        case .cloud: return String(localized: "Mac 上的默认模型")
        }
    }

    private var appearancePicker: some View {
        HStack(spacing: 8) {
            ForEach(AppAppearance.allCases) { option in
                let selected = appearance == option.rawValue
                Button {
                    appearance = option.rawValue
                    option.apply()
                } label: {
                    VStack(spacing: 6) {
                        Image(systemName: option.symbol)
                            .font(.system(size: 17, weight: .semibold))
                        Text(option.title)
                            .font(.system(size: 13, weight: .semibold))
                    }
                    .foregroundStyle(selected ? ink : softInk)
                    .frame(maxWidth: .infinity)
                    .frame(height: 64)
                    .background(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .fill(selected ? ink.opacity(0.08) : Color.clear)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .stroke(selected ? ink.opacity(0.35) : Color.clear, lineWidth: 1)
                    )
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(8)
        .background(card)
        .sensoryFeedback(.selection, trigger: appearance)
    }

    private var accountActions: some View {
        VStack(spacing: 10) {
            actionButton(String(localized: "清空对话"), icon: "bubble.left.and.text.bubble.right", color: ink) { confirmClear = true }
            actionButton(String(localized: "退出登录"), icon: "rectangle.portrait.and.arrow.right", color: .red) { confirmSignOut = true }
        }
    }

    // MARK: Building blocks

    private var card: some View {
        RoundedRectangle(cornerRadius: 20, style: .continuous)
            .fill(cardBg)
            .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).stroke(cardStroke, lineWidth: 0.5))
    }

    private func sectionTitle(_ title: String, count: Int?) -> some View {
        HStack(spacing: 6) {
            Text(title)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(ink)
            if let count {
                Text("\(count)")
                    .font(.system(size: 13, weight: .medium).monospacedDigit())
                    .foregroundStyle(softInk)
            }
        }
        .padding(.leading, 4)
    }

    private func emptyCard(_ title: String, hint: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(ink)
            Text(hint)
                .font(.system(size: 13, weight: .regular))
                .foregroundStyle(softInk)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .overlay(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .stroke(dashedStroke, style: StrokeStyle(lineWidth: 1, dash: [3.5, 3.5]))
        )
    }

    private func infoRow(_ label: String, _ value: String) -> some View {
        HStack(spacing: 12) {
            Text(label)
                .font(.system(size: 14.5, weight: .medium))
                .foregroundStyle(softInk)
            Spacer()
            Text(value)
                .font(.system(size: 14.5, weight: .semibold))
                .foregroundStyle(ink)
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .padding(.vertical, 13)
    }

    private func actionButton(_ title: String, icon: String, color: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: icon).font(.system(size: 14, weight: .semibold))
                Text(title).font(.system(size: 15, weight: .semibold))
            }
            .foregroundStyle(color)
            .frame(maxWidth: .infinity)
            .frame(height: 50)
            .background(card)
        }
        .buttonStyle(.plain)
    }

    private func relativeFuture(_ minutes: Int) -> String {
        if minutes <= 0 { return String(localized: "即将运行") }
        if minutes < 60 { return String(localized: "\(minutes) 分钟后") }
        if minutes < 60 * 24 { return String(localized: "\(minutes / 60) 小时后") }
        return String(localized: "\(minutes / (60 * 24)) 天后")
    }

    private func dateLabel(_ raw: String) -> String {
        guard let date = ISO8601Parser.parse(raw) else { return "" }
        return ISO8601Parser.dayAndTime(date)
    }
}

// MARK: - Inspiration Sheet (right lightbulb button)

/// Full-screen, editorial prompt gallery (editorial feel): big headline,
/// emoji category tabs, and roomy prompt rows each led by a die-cut sticker emoji.
private struct NaiwaInspirationSheet: View {
    let onPick: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme

    @State private var selected: String? = nil
    @State private var picked = 0
    @State private var appeared = false

    private struct Prompt: Hashable {
        let emoji: String
        let text: String
    }

    private struct Group: Identifiable {
        let title: String
        let emoji: String
        let tint: StickerColorToken
        let prompts: [Prompt]
        var id: String { title }
    }

    private let groups: [Group] = [
        Group(title: String(localized: "记住"), emoji: "🧠", tint: .lilac, prompts: [
            Prompt(emoji: "🧋", text: String(localized: "帮我记住我喜欢喝冰燕麦拿铁")),
            Prompt(emoji: "🥜", text: String(localized: "记一下：我对花生过敏")),
            Prompt(emoji: "🪞", text: String(localized: "你都记得关于我的哪些事？")),
        ]),
        Group(title: String(localized: "搜索"), emoji: "🔎", tint: .sky, prompts: [
            Prompt(emoji: "🌉", text: String(localized: "搜一下旧金山周末有什么好玩的")),
            Prompt(emoji: "🛸", text: String(localized: "最近有什么值得看的科幻电影？")),
            Prompt(emoji: "🌦️", text: String(localized: "帮我查一下明天的天气")),
        ]),
        Group(title: String(localized: "计划"), emoji: "🗓️", tint: .mint, prompts: [
            Prompt(emoji: "☀️", text: String(localized: "每天早上帮我整理今日三件要事")),
            Prompt(emoji: "🧳", text: String(localized: "帮我规划一个周末两天的短途旅行")),
            Prompt(emoji: "📌", text: String(localized: "每周五提醒我复盘这周的工作")),
        ]),
        Group(title: String(localized: "写作"), emoji: "✍️", tint: .blush, prompts: [
            Prompt(emoji: "🤒", text: String(localized: "帮我写一条请假的消息给老板")),
            Prompt(emoji: "💬", text: String(localized: "把这段话改得更口语一点")),
            Prompt(emoji: "🎂", text: String(localized: "给朋友写一段生日祝福")),
        ]),
    ]

    private var palette: NaiwaPalette { NaiwaPalette(colorScheme) }

    private var visibleGroups: [Group] {
        groups.filter { selected == nil || $0.title == selected }
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 0) {
                    topBar
                        .padding(.bottom, 28)
                    headline
                        .padding(.bottom, 22)
                    tabs
                        .padding(.bottom, 26)

                    VStack(alignment: .leading, spacing: 30) {
                        ForEach(Array(visibleGroups.enumerated()), id: \.element.id) { gi, group in
                            groupSection(group, groupIndex: gi)
                                .transition(.opacity.combined(with: .move(edge: .bottom)))
                        }
                    }

                    Color.clear.frame(height: 110)
                }
                .padding(.horizontal, 20)
                .padding(.top, 18)
            }

            bottomFade
            surpriseButton
                .padding(.bottom, 18)
        }
        .background { palette.canvas.ignoresSafeArea() }
        .sensoryFeedback(.selection, trigger: selected)
        .sensoryFeedback(.impact(weight: .light), trigger: picked)
        .animation(.spring(response: 0.42, dampingFraction: 0.86), value: selected)
        .onAppear {
            withAnimation(.spring(response: 0.6, dampingFraction: 0.85).delay(0.05)) { appeared = true }
        }
    }

    // MARK: Top bar & headline

    private var topBar: some View {
        HStack {
            HStack(spacing: 6) {
                Text("💡").font(.system(size: 13))
                Text("灵感")
                    .font(.system(size: 13, weight: .semibold))
                    .tracking(0.5)
            }
            .foregroundStyle(palette.softInk)
            .padding(.horizontal, 12)
            .frame(height: 30)
            .background(Capsule().fill(palette.subtleFill))

            Spacer()

            Button { dismiss() } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(palette.ink)
                    .frame(width: 38, height: 38)
                    .modifier(MuseGlassCircleModifier(colorScheme: colorScheme))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("关闭")
        }
    }

    private var headline: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("不知道问什么？\n挑一个试试")
                .font(.system(size: 34, weight: .bold))
                .tracking(-0.6)
                .lineSpacing(2)
                .foregroundStyle(palette.ink)
                .fixedSize(horizontal: false, vertical: true)
            Text("挑一个，或者随便来一个。")
                .font(.system(size: 15))
                .foregroundStyle(palette.softInk)
        }
        .opacity(appeared ? 1 : 0)
        .offset(y: appeared ? 0 : 12)
    }

    // MARK: Category tabs

    private var tabs: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                tab(title: String(localized: "全部"), emoji: "🗂", isOn: selected == nil) { selected = nil }
                ForEach(groups) { g in
                    tab(title: g.title, emoji: g.emoji, isOn: selected == g.title) {
                        selected = selected == g.title ? nil : g.title
                    }
                }
            }
        }
        .scrollClipDisabled()
        .opacity(appeared ? 1 : 0)
    }

    private func tab(title: String, emoji: String, isOn: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Text(emoji).font(.system(size: 15))
                Text(title).font(.system(size: 15, weight: .semibold))
            }
            .foregroundStyle(isOn ? palette.onInk : palette.ink)
            .padding(.leading, 12)
            .padding(.trailing, 15)
            .frame(height: 38)
            .background(Capsule().fill(isOn ? palette.ink : palette.card))
            .overlay(Capsule().stroke(isOn ? Color.clear : palette.stroke, lineWidth: 0.8))
        }
        .buttonStyle(InspirationPressStyle())
    }

    // MARK: Prompt rows

    private func groupSection(_ group: Group, groupIndex: Int) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Circle()
                    .fill(StickerTheme.color(for: group.tint))
                    .frame(width: 7, height: 7)
                Text(group.title)
                    .font(.system(size: 13, weight: .semibold))
                    .tracking(1)
                    .foregroundStyle(palette.softInk)
            }
            .padding(.leading, 4)

            VStack(spacing: 10) {
                ForEach(Array(group.prompts.enumerated()), id: \.element) { index, prompt in
                    promptRow(prompt, tint: group.tint, seed: groupIndex * 10 + index)
                        .opacity(appeared ? 1 : 0)
                        .offset(y: appeared ? 0 : 18)
                        .animation(
                            .spring(response: 0.55, dampingFraction: 0.82)
                                .delay(0.08 + Double(groupIndex * 3 + index) * 0.035),
                            value: appeared
                        )
                }
            }
        }
    }

    private func promptRow(_ prompt: Prompt, tint: StickerColorToken, seed: Int) -> some View {
        Button {
            picked += 1
            onPick(prompt.text)
        } label: {
            HStack(spacing: 14) {
                EmojiSticker(emoji: prompt.emoji, tint: tint, seed: seed, isDark: palette.isDark)

                Text(prompt.text)
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(palette.ink)
                    .multilineTextAlignment(.leading)
                    .lineSpacing(2)
                    .frame(maxWidth: .infinity, alignment: .leading)

                Image(systemName: "arrow.up.right")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(palette.softInk)
                    .frame(width: 28, height: 28)
                    .background(Circle().fill(palette.subtleFill))
            }
            .padding(.leading, 12)
            .padding(.trailing, 14)
            .padding(.vertical, 12)
            .background(
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .fill(palette.card)
                    .shadow(color: .black.opacity(palette.isDark ? 0 : 0.035), radius: 10, x: 0, y: 4)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .stroke(palette.stroke, lineWidth: 0.8)
            )
            .contentShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        }
        .buttonStyle(InspirationPressStyle())
    }

    // MARK: Surprise me

    private var bottomFade: some View {
        LinearGradient(
            colors: [palette.canvas.opacity(0), palette.canvas.opacity(0.95), palette.canvas],
            startPoint: .top,
            endPoint: .bottom
        )
        .frame(height: 120)
        .ignoresSafeArea(edges: .bottom)
        .allowsHitTesting(false)
    }

    private var surpriseButton: some View {
        Button {
            if let random = groups.flatMap(\.prompts).randomElement() {
                picked += 1
                onPick(random.text)
            }
        } label: {
            HStack(spacing: 8) {
                Text("🎲").font(.system(size: 17))
                Text("随便来一个")
                    .font(.system(size: 16, weight: .semibold))
            }
            .foregroundStyle(palette.onInk)
            .padding(.horizontal, 26)
            .frame(height: 52)
            .background(Capsule().fill(palette.ink))
            .shadow(color: Color.black.opacity(palette.isDark ? 0.4 : 0.18), radius: 14, x: 0, y: 8)
        }
        .buttonStyle(InspirationPressStyle())
    }
}

/// A die-cut sticker: emoji with a thick white outline and soft drop shadow,
/// sitting slightly tilted on a pastel tile.
private struct EmojiSticker: View {
    let emoji: String
    let tint: StickerColorToken
    let seed: Int
    let isDark: Bool

    /// Deterministic small tilt per row so the list feels hand-placed, not random on every render.
    private var tilt: Double {
        let angles: [Double] = [-8, 5, -3, 7, -6, 3, -5, 8, -2, 6]
        return angles[abs(seed) % angles.count]
    }

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(StickerTheme.color(for: tint).opacity(isDark ? 0.22 : 0.38))

            DieCutEmoji(emoji: emoji, size: 26, outline: 2.4, tilt: tilt)
                .shadow(color: .black.opacity(isDark ? 0.45 : 0.18), radius: 2.5, x: 0, y: 1.5)
        }
        .frame(width: 48, height: 48)
        .accessibilityHidden(true)
    }
}

/// Renders an emoji with a smooth white die-cut border.
/// The glyph is stamped around a circle inside an offscreen layer, then the layer
/// is flood-filled white via `.sourceIn`, so the outline keeps the glyph's
/// anti-aliased alpha instead of the jagged edges hard 0-radius shadows produce.
/// Rotation happens inside the Canvas so the tilt is rasterized once, crisply.
struct DieCutEmoji: View {
    let emoji: String
    var size: CGFloat = 26
    var outline: CGFloat = 2.4
    var tilt: Double = 0

    private static let stamps: [CGSize] = (0..<24).map { i in
        let a = Double(i) / 24 * 2 * .pi
        return CGSize(width: cos(a), height: sin(a))
    }

    var body: some View {
        let side = size * 1.5 + outline * 2
        Canvas { ctx, canvasSize in
            guard let glyph = ctx.resolveSymbol(id: 0) else { return }
            ctx.translateBy(x: canvasSize.width / 2, y: canvasSize.height / 2)
            ctx.rotate(by: .degrees(tilt))

            ctx.drawLayer { layer in
                for r in [outline, outline * 0.5] {
                    for d in Self.stamps {
                        layer.draw(glyph, at: CGPoint(x: d.width * r, y: d.height * r), anchor: .center)
                    }
                }
                layer.blendMode = .sourceIn
                layer.fill(
                    Path(CGRect(x: -canvasSize.width, y: -canvasSize.height,
                                width: canvasSize.width * 2, height: canvasSize.height * 2)),
                    with: .color(.white)
                )
            }
            ctx.draw(glyph, at: .zero, anchor: .center)
        } symbols: {
            Text(emoji)
                .font(.system(size: size))
                .tag(0)
        }
        .frame(width: side, height: side)
    }
}

private struct InspirationPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .opacity(configuration.isPressed ? 0.9 : 1)
            .animation(.spring(response: 0.25, dampingFraction: 0.7), value: configuration.isPressed)
    }
}

// MARK: - Markdown Rendering

/// Lightweight block-level Markdown renderer for chat bubbles.
/// Handles headings, bullet / ordered lists, block quotes, fenced code,
/// horizontal rules, and inline styles (incl. CJK-adjacent `**bold**`
/// that CommonMark's flanking rules reject).
struct MarkdownMessageView: View {
    let raw: String
    var baseSize: CGFloat = 16.5
    var textColor: Color = .primary
    var secondaryColor: Color = .secondary

    private enum Block {
        case paragraph(String)
        case heading(level: Int, text: String)
        case bullet(indent: Int, marker: String, text: String)
        case quote(String)
        case code(String)
        case rule
        /// A markdown table, shown as one small card per row (a phone is too narrow for a real grid).
        case table(header: [String], rows: [[String]])
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(Self.parse(raw).enumerated()), id: \.offset) { _, block in
                view(for: block)
            }
        }
    }

    @ViewBuilder
    private func view(for block: Block) -> some View {
        switch block {
        case .paragraph(let text):
            inline(text, size: baseSize)
                .lineSpacing(4.5)
                .fixedSize(horizontal: false, vertical: true)
        case .heading(let level, let text):
            inline(text, size: baseSize + CGFloat(max(0, 4 - level)) * 1.5, weight: .bold)
                .padding(.top, 2)
                .fixedSize(horizontal: false, vertical: true)
        case .bullet(let indent, let marker, let text):
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(marker)
                    .font(.system(size: baseSize, weight: .semibold))
                    .foregroundStyle(secondaryColor)
                    .frame(minWidth: 12, alignment: .leading)
                inline(text, size: baseSize)
                    .lineSpacing(4.5)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.leading, CGFloat(indent) * 14)
        case .quote(let text):
            HStack(alignment: .top, spacing: 10) {
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(secondaryColor.opacity(0.5))
                    .frame(width: 3)
                inline(text, size: baseSize, color: secondaryColor)
                    .lineSpacing(4.5)
                    .fixedSize(horizontal: false, vertical: true)
            }
        case .code(let code):
            ScrollView(.horizontal, showsIndicators: false) {
                Text(code)
                    .font(.system(size: baseSize - 2.5, design: .monospaced))
                    .foregroundStyle(textColor)
                    .padding(10)
            }
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(secondaryColor.opacity(0.12))
            )
        case .rule:
            Rectangle()
                .fill(secondaryColor.opacity(0.3))
                .frame(height: 0.5)
                .padding(.vertical, 4)
        case .table(let header, let rows):
            tableView(header: header, rows: rows)
        }
    }

    /// Each row leads with its first cell; the other cells follow as 「列名　内容」 lines.
    private func tableView(header: [String], rows: [[String]]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(rows.enumerated()), id: \.offset) { index, row in
                VStack(alignment: .leading, spacing: 4) {
                    if let first = row.first, !first.isEmpty {
                        inline(first, size: baseSize - 0.5, weight: .semibold)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    ForEach(Array(row.dropFirst().enumerated()), id: \.offset) { col, cell in
                        if !cell.isEmpty {
                            HStack(alignment: .firstTextBaseline, spacing: 8) {
                                let name = header.indices.contains(col + 1) ? header[col + 1] : ""
                                if !name.isEmpty {
                                    inline(name, size: baseSize - 2.5, color: secondaryColor)
                                        .frame(minWidth: 36, alignment: .leading)
                                        .fixedSize()
                                }
                                inline(cell, size: baseSize - 1)
                                    .lineSpacing(3)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 9)
                .overlay(alignment: .top) {
                    if index > 0 { Rectangle().fill(secondaryColor.opacity(0.2)).frame(height: 0.5) }
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 2)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(secondaryColor.opacity(0.08))
        )
    }

    /// `| a | b |` → ["a", "b"]; nil for a line that isn't a table row.
    private static func tableCells(_ line: String) -> [String]? {
        guard line.hasPrefix("|"), line.count > 1 else { return nil }
        var body = Substring(line.dropFirst())
        if body.hasSuffix("|") { body = body.dropLast() }
        return body.split(separator: "|", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces) }
    }

    private static func isTableSeparator(_ cells: [String]) -> Bool {
        !cells.isEmpty && cells.allSatisfy { cell in
            !cell.isEmpty && cell.allSatisfy { $0 == "-" || $0 == ":" || $0 == " " } && cell.contains("-")
        }
    }

    private func inline(_ text: String, size: CGFloat, weight: Font.Weight = .regular, color: Color? = nil) -> Text {
        Text(Self.inlineAttributed(text, size: size, weight: weight))
            .font(.system(size: size, weight: weight))
            .foregroundColor(color ?? textColor)
    }

    // MARK: Inline

    static func inlineAttributed(_ text: String, size: CGFloat, weight: Font.Weight) -> AttributedString {
        var attr = (try? AttributedString(
            markdown: text,
            options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace, failurePolicy: .returnPartiallyParsedIfPossible)
        )) ?? AttributedString(text)

        // CommonMark won't close `**注意：**这里` etc. Fix any leftover pairs manually.
        applyLeftoverBold(&attr)

        // Resolve intents to concrete fonts so the outer .font() can't flatten them.
        for run in attr.runs {
            guard let intent = run.inlinePresentationIntent else { continue }
            let bold = intent.contains(.stronglyEmphasized)
            let italic = intent.contains(.emphasized)
            var font: Font
            if intent.contains(.code) {
                font = .system(size: size - 1.5, weight: bold ? .semibold : weight, design: .monospaced)
                attr[run.range].backgroundColor = Color.gray.opacity(0.18)
            } else {
                font = .system(size: size, weight: bold ? .bold : weight)
            }
            if italic { font = font.italic() }
            attr[run.range].font = font
            if intent.contains(.strikethrough) {
                attr[run.range].strikethroughStyle = .single
            }
        }
        return attr
    }

    private static func applyLeftoverBold(_ attr: inout AttributedString) {
        var searchStart = attr.startIndex
        while let open = attr[searchStart...].range(of: "**"),
              let close = attr[open.upperBound...].range(of: "**") {
            let inner = open.upperBound..<close.lowerBound
            let innerText = String(attr[inner].characters)
            if innerText.isEmpty || innerText.contains("\n") {
                searchStart = open.upperBound
                continue
            }
            var intent = attr[inner].inlinePresentationIntent ?? []
            intent.insert(.stronglyEmphasized)
            attr[inner].inlinePresentationIntent = intent
            attr.removeSubrange(close)
            attr.removeSubrange(open)
            searchStart = attr.startIndex
        }
    }

    // MARK: Blocks

    private static func parse(_ raw: String) -> [Block] {
        var blocks: [Block] = []
        var paragraph: [String] = []
        var codeLines: [String]? = nil

        var tableLines: [[String]] = []

        func flushParagraph() {
            if !paragraph.isEmpty {
                blocks.append(.paragraph(paragraph.joined(separator: "\n")))
                paragraph.removeAll()
            }
        }

        /// A run of `|` lines becomes a table once its second line is the `|---|` separator; otherwise
        /// (or while that line is still streaming in) it stays plain text.
        func flushTable() {
            guard !tableLines.isEmpty else { return }
            if tableLines.count >= 2, isTableSeparator(tableLines[1]) {
                let rows = tableLines.dropFirst(2).filter { !isTableSeparator($0) }
                if rows.isEmpty {
                    blocks.append(.paragraph(tableLines[0].joined(separator: " · ")))
                } else {
                    blocks.append(.table(header: tableLines[0], rows: Array(rows)))
                }
            } else {
                blocks.append(.paragraph(tableLines.map { "| " + $0.joined(separator: " | ") + " |" }.joined(separator: "\n")))
            }
            tableLines.removeAll()
        }

        for line in raw.components(separatedBy: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)

            if trimmed.hasPrefix("```") {
                if let lines = codeLines {
                    blocks.append(.code(lines.joined(separator: "\n")))
                    codeLines = nil
                } else {
                    flushTable()
                    flushParagraph()
                    codeLines = []
                }
                continue
            }
            if codeLines != nil {
                codeLines?.append(line)
                continue
            }

            if let cells = tableCells(trimmed) {
                if tableLines.isEmpty { flushParagraph() }
                tableLines.append(cells)
                continue
            }
            flushTable()

            if trimmed.isEmpty {
                flushParagraph()
                continue
            }

            if trimmed.count >= 3, Set(trimmed.replacingOccurrences(of: " ", with: "")).count == 1,
               let c = trimmed.first, "-*_".contains(c) {
                flushParagraph()
                blocks.append(.rule)
                continue
            }

            if let m = trimmed.firstMatch(of: #/^(#{1,6})\s+(.*)$/#) {
                flushParagraph()
                blocks.append(.heading(level: m.1.count, text: String(m.2)))
                continue
            }

            let indent = (line.prefix { $0 == " " || $0 == "\t" }.count) / 2

            if let m = trimmed.firstMatch(of: #/^[-*+•]\s+(.*)$/#) {
                flushParagraph()
                blocks.append(.bullet(indent: indent, marker: "•", text: String(m.1)))
                continue
            }

            if let m = trimmed.firstMatch(of: #/^(\d{1,3})[.)、]\s*(.*)$/#) {
                flushParagraph()
                blocks.append(.bullet(indent: indent, marker: "\(m.1).", text: String(m.2)))
                continue
            }

            if let m = trimmed.firstMatch(of: #/^>\s?(.*)$/#) {
                flushParagraph()
                if case .quote(let prev) = blocks.last {
                    blocks[blocks.count - 1] = .quote(prev + "\n" + String(m.1))
                } else {
                    blocks.append(.quote(String(m.1)))
                }
                continue
            }

            paragraph.append(line)
        }

        if let lines = codeLines {
            // Unclosed fence (e.g. still streaming) — render what we have.
            blocks.append(.code(lines.joined(separator: "\n")))
        }
        flushTable()
        flushParagraph()
        return blocks
    }
}

/// Identifies a message for `.sheet(item:)`.
private struct SheetTarget: Identifiable {
    let id: String
    let text: String
    /// The bubble of a split reply it's about, if any.
    var part: Int? = nil
}

// MARK: - Memory editor

private enum MemoryEditorTarget: Identifiable {
    case new
    case edit(MemoryCard)

    var id: String {
        switch self {
        case .new: return "new"
        case .edit(let mem): return mem.id
        }
    }
}

/// Add or edit one memory by hand. Pinned entries sort first and stand in for the profile until the first dream.
private struct MemoryEditorSheet: View {
    let store: AgentStore
    let target: MemoryEditorTarget
    @Environment(\.dismiss) private var dismiss

    @State private var kind: MemoryKind = .note
    @State private var title = ""
    @State private var content = ""
    @State private var pinned = false
    @State private var saving = false
    @State private var confirmDelete = false

    private var existing: MemoryCard? {
        if case .edit(let mem) = target { return mem }
        return nil
    }

    private var canSave: Bool {
        !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !saving
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("标题，比如「不吃香菜」", text: $title)
                    TextField("详细内容", text: $content, axis: .vertical)
                        .lineLimit(3...8)
                }
                Section {
                    Picker("类型", selection: $kind) {
                        ForEach(MemoryKind.allCases) { k in
                            Text(k.badgeLabel).tag(k)
                        }
                    }
                    Toggle("置顶", isOn: $pinned)
                        .sensoryFeedback(.selection, trigger: pinned)
                } footer: {
                    Text("置顶的排最前，每次聊天奶蛙都会先记住。")
                }
                if let existing {
                    Section {
                        Button("删除这条记忆", role: .destructive) { confirmDelete = true }
                    }
                    .confirmationDialog("删除「\(existing.title)」？", isPresented: $confirmDelete, titleVisibility: .visible) {
                        Button("删除", role: .destructive) {
                            Haptics.thud()
                            Task {
                                await store.deleteMemory(existing.id)
                                dismiss()
                            }
                        }
                    }
                }
            }
            .navigationTitle(existing == nil ? "添加记忆" : "编辑记忆")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") { Task { await save() } }
                        .disabled(!canSave)
                }
            }
        }
        .onAppear {
            guard let existing else { return }
            kind = existing.kind
            title = existing.title
            content = existing.content
            pinned = existing.pinned
        }
    }

    private func save() async {
        saving = true
        defer { saving = false }
        let t = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let c = content.trimmingCharacters(in: .whitespacesAndNewlines)
        if let existing {
            await store.updateMemory(existing.id, kind: kind, title: t, content: c, pinned: pinned)
        } else {
            await store.addMemory(kind: kind, title: t, content: c, color: .butter, pinned: pinned)
        }
        Haptics.success()
        dismiss()
    }
}

// MARK: - Active tasks pill (chat top-left)

private struct ActiveTasksPill: View {
    let running: Int
    let waiting: Int
    let colorScheme: ColorScheme
    let onTap: () -> Void

    private var palette: NaiwaPalette { NaiwaPalette(colorScheme) }

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: 7) {
                if waiting > 0 {
                    Circle()
                        .fill(StickerTheme.naiwaYellow)
                        .frame(width: 8, height: 8)
                    Text("\(waiting) 件等你确认")
                } else {
                    ProgressView()
                        .controlSize(.mini)
                        .tint(palette.ink)
                    Text("\(running) 个任务")
                }
            }
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(palette.ink)
            .contentTransition(.numericText())
            .padding(.horizontal, 14)
            .frame(height: 36)
            .modifier(MuseGlassCapsuleModifier(colorScheme: colorScheme))
            .padding(.top, 4)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(waiting > 0 ? "\(waiting) 件事等你处理" : "\(running) 个任务在做")
    }
}
