import SwiftUI

/// Identifies a task whose detail sheet is open.
struct TaskSheetTarget: Identifiable, Hashable {
    let id: String
}

// MARK: - Task card (in a chat bubble)

/// Live card for a background task the chat agent started or reported on. Tap to open its detail.
struct TaskCards: View {
    @Bindable var store: AgentStore
    let events: [ToolEvent]
    let onOpen: (String) -> Void

    var body: some View {
        // One card per task, even if several events mention it.
        let ids = events.compactMap(\.taskId).reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
        if !ids.isEmpty {
            VStack(spacing: 8) {
                ForEach(ids, id: \.self) { id in
                    TaskCard(task: store.task(id), fallbackTitle: events.first { $0.taskId == id }?.detail ?? "后台任务") {
                        onOpen(id)
                    }
                }
            }
        }
    }
}

private struct TaskCard: View {
    let task: AgentTask?
    let fallbackTitle: String
    let onTap: () -> Void
    @Environment(\.colorScheme) private var colorScheme

    private var palette: NaiwaPalette { NaiwaPalette(colorScheme) }

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: 12) {
                TaskStatusIcon(status: task?.status ?? "queued")
                    .frame(width: 30, height: 30)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(task?.title ?? fallbackTitle)
                            .font(.system(size: 14.5, weight: .semibold))
                            .foregroundStyle(palette.ink)
                            .lineLimit(1)
                        Spacer(minLength: 4)
                        Text(task?.statusText ?? "后台任务")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(palette.softInk)
                    }
                    Text(task?.oneLiner ?? "点开看进度")
                        .font(.system(size: 13))
                        .foregroundStyle(palette.softInk)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                        .contentTransition(.opacity)
                }
                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(palette.softInk.opacity(0.7))
            }
            .padding(12)
            .background(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(palette.subtleFill)
            )
            .animation(.easeInOut(duration: 0.25), value: task?.oneLiner)
        }
        .buttonStyle(.plain)
    }
}

struct TaskStatusIcon: View {
    let status: String
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let palette = NaiwaPalette(colorScheme)
        ZStack {
            Circle().fill(tint.opacity(0.18))
            switch status {
            case "queued", "running":
                ProgressView()
                    .controlSize(.small)
                    .tint(palette.ink)
            default:
                Image(systemName: symbol)
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(tint)
            }
        }
    }

    private var symbol: String {
        switch status {
        case "waiting_approval": return "hand.raised.fill"
        case "waiting_input": return "questionmark"
        case "done": return "checkmark"
        case "failed": return "exclamationmark"
        case "cancelled": return "stop.fill"
        default: return "ellipsis"
        }
    }

    private var tint: Color {
        switch status {
        case "done": return Color(hex: 0x3BBF7F)
        case "failed": return Color(hex: 0xFF6B57)
        case "waiting_approval", "waiting_input": return Color(hex: 0xE0A000)
        case "cancelled": return Color.gray
        default: return Color(hex: 0x5AC8FA)
        }
    }
}

// MARK: - Task detail

struct TaskDetailView: View {
    @Bindable var store: AgentStore
    let taskID: String
    @Environment(\.colorScheme) private var colorScheme
    @State private var draft = ""
    @State private var sending = false
    @State private var showBrief = false
    @State private var confirmCancel = false
    @FocusState private var inputFocused: Bool

    private var palette: NaiwaPalette { NaiwaPalette(colorScheme) }
    private var task: AgentTask? { store.task(taskID) }
    private var steps: [TaskStep] { store.taskSteps[taskID] ?? [] }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if let task {
                    header(task)
                    if let computer = task.computer, computer.isOpen {
                        ComputerLiveCard(store: store, taskID: task.id, computer: computer)
                    }
                    // A takeover request shows as the screen card's own button, not as a question.
                    if task.status == "waiting_input", let q = task.question, !(task.computer?.needsYou ?? false) {
                        callout(icon: "questionmark.bubble.fill", title: "它在问你", text: q)
                    }
                    // A sub-task's approvals, which the sub-task's own timeline holds: approve from here too.
                    let subApprovals = store.pendingApprovals(for: task).filter { $0.taskId != task.id }
                    if !subApprovals.isEmpty {
                        VStack(spacing: 10) {
                            ForEach(subApprovals) { action in
                                ApprovalCard(store: store, actionID: action.id, showsSource: true)
                            }
                        }
                    }
                    if let error = task.error, task.status == "failed" {
                        callout(icon: "exclamationmark.triangle.fill", title: "没做成", text: error)
                    }
                    if let result = task.result, !result.isEmpty {
                        resultCard(result)
                    }
                    TaskFilesSection(store: store, taskID: task.id, refreshKey: "\(task.status)-\(steps.count)")
                    subtasks
                    timeline
                } else {
                    ProgressView().frame(maxWidth: .infinity).padding(.top, 60)
                }
            }
            .padding(.horizontal, 18)
            .padding(.bottom, 24)
        }
        .scrollDismissesKeyboard(.interactively)
        .background(palette.canvas.ignoresSafeArea())
        .safeAreaInset(edge: .bottom) {
            if task?.isActive ?? false { composer }
        }
        .navigationTitle(task.map { $0.origin == "routine" ? "⏰ \($0.title)" : $0.title } ?? "任务")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if task?.isActive ?? false {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("停止", role: .destructive) { confirmCancel = true }
                        .foregroundStyle(Color(hex: 0xFF6B57))
                }
            }
        }
        .confirmationDialog("停止这个任务？", isPresented: $confirmCancel, titleVisibility: .visible) {
            Button("停止任务", role: .destructive) { Haptics.thud(); Task { await store.cancelTask(taskID) } }
        }
        .task { await store.loadTask(taskID) }
    }

    private func header(_ task: AgentTask) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                TaskStatusIcon(status: task.status).frame(width: 28, height: 28)
                Text(task.statusText)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(palette.ink)
                if task.isActive, !(task.computer?.needsYou ?? false), let note = task.progressNote {
                    Text(note)
                        .font(.system(size: 13))
                        .foregroundStyle(palette.softInk)
                        .lineLimit(1)
                }
                Spacer()
            }
            Button {
                withAnimation(.easeInOut(duration: 0.2)) { showBrief.toggle() }
            } label: {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("任务说明")
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(palette.softInk)
                        Image(systemName: showBrief ? "chevron.up" : "chevron.down")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(palette.softInk)
                        Spacer()
                        Text(ISO8601Parser.shortTime(task.createdAt))
                            .font(.system(size: 12))
                            .foregroundStyle(palette.softInk)
                    }
                    Text(task.brief)
                        .font(.system(size: 13.5))
                        .foregroundStyle(palette.ink.opacity(0.85))
                        .lineLimit(showBrief ? nil : 2)
                        .multilineTextAlignment(.leading)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(12)
                .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(palette.subtleFill))
            }
            .buttonStyle(.plain)
        }
        .padding(.top, 8)
    }

    private func callout(icon: String, title: String, text: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(title, systemImage: icon)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Color(hex: 0xC97D00))
            Text(text)
                .font(.system(size: 15))
                .foregroundStyle(palette.ink)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(palette.userBubble.opacity(0.6)))
    }

    private func resultCard(_ result: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("结果")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(palette.softInk)
                Spacer()
                Button {
                    UIPasteboard.general.string = result
                } label: {
                    Image(systemName: "doc.on.doc")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(palette.softInk)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("复制结果")
            }
            MarkdownMessageView(raw: result, baseSize: 15.5, textColor: palette.ink, secondaryColor: palette.softInk)
                .tint(Color(hex: 0x5AC8FA))
                .textSelection(.enabled)
        }
        .padding(16)
        .background(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .fill(palette.card)
                .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).stroke(palette.stroke, lineWidth: 0.5))
        )
    }

    @ViewBuilder
    private var subtasks: some View {
        let children = store.taskChildren[taskID] ?? []
        if !children.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text("子任务 · 并行")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(palette.softInk)
                ForEach(children) { child in
                    NavigationLink(value: TaskSheetTarget(id: child.id)) {
                        HStack(spacing: 10) {
                            TaskStatusIcon(status: child.status).frame(width: 24, height: 24)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(child.title)
                                    .font(.system(size: 14, weight: .semibold))
                                    .foregroundStyle(palette.ink)
                                Text(child.oneLiner)
                                    .font(.system(size: 12.5))
                                    .foregroundStyle(palette.softInk)
                                    .lineLimit(1)
                            }
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(palette.softInk.opacity(0.7))
                        }
                        .padding(10)
                        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(palette.subtleFill))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    @ViewBuilder
    private var timeline: some View {
        if !steps.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                Text("过程")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(palette.softInk)
                    .padding(.bottom, 10)
                ForEach(Array(steps.enumerated()), id: \.element.id) { index, step in
                    stepRow(step, isLast: index == steps.count - 1)
                }
            }
        }
    }

    private func stepRow(_ step: TaskStep, isLast: Bool) -> some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(spacing: 0) {
                Image(systemName: stepSymbol(step))
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(stepTint(step))
                    .frame(width: 24, height: 24)
                    .background(Circle().fill(stepTint(step).opacity(0.15)))
                if !isLast {
                    Rectangle().fill(palette.stroke).frame(width: 1.5).frame(maxHeight: .infinity)
                }
            }
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(step.label)
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(palette.ink)
                    Spacer()
                    Text(ISO8601Parser.shortTime(step.createdAt))
                        .font(.system(size: 11.5))
                        .foregroundStyle(palette.softInk)
                }
                if !step.detail.isEmpty {
                    Text(step.detail)
                        .font(.system(size: 13))
                        .foregroundStyle(palette.softInk)
                        .lineLimit(step.kind == "steer" || step.kind == "note" ? 6 : 2)
                }
                if step.status == "awaiting", let actionId = step.actionId {
                    ApprovalCards(store: store, events: [
                        ToolEvent(id: step.id, name: step.name ?? "", label: step.label, status: "awaiting", detail: step.detail, color: step.color ?? .butter, actionId: actionId, taskId: step.taskId),
                    ])
                    .padding(.top, 4)
                }
            }
            .padding(.bottom, 16)
        }
    }

    private func stepSymbol(_ step: TaskStep) -> String {
        switch step.kind {
        case "steer": return "person.fill"
        case "note": return "text.bubble"
        case "approval": return step.status == "done" ? "checkmark" : "xmark"
        default:
            switch step.status {
            case "error": return "exclamationmark"
            case "awaiting": return "hand.raised.fill"
            default: return "wrench.and.screwdriver.fill"
            }
        }
    }

    private func stepTint(_ step: TaskStep) -> Color {
        if step.status == "error" { return Color(hex: 0xFF6B57) }
        if step.status == "awaiting" { return Color(hex: 0xE0A000) }
        switch step.kind {
        case "steer": return Color(hex: 0xC97D00)
        case "approval": return Color(hex: 0x3BBF7F)
        case "note": return palette.softInk
        default: return Color(hex: 0x3A7BFF)
        }
    }

    private var composer: some View {
        HStack(spacing: 10) {
            TextField(task?.status == "waiting_input" ? "回复它的问题…" : "补充给这个任务…", text: $draft, axis: .vertical)
                .lineLimit(1...4)
                .focused($inputFocused)
                .font(.system(size: 15.5))
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(Capsule().fill(palette.card))
                .overlay(Capsule().stroke(palette.stroke, lineWidth: 1))
            Button {
                let text = draft
                sending = true
                Haptics.tap()
                Task {
                    if await store.sendToTask(taskID, text: text) { draft = "" }
                    sending = false
                }
            } label: {
                Image(systemName: "arrow.up")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(palette.onInk)
                    .frame(width: 38, height: 38)
                    .background(Circle().fill(palette.ink))
            }
            .buttonStyle(.plain)
            .disabled(sending || draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            .opacity(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? 0.4 : 1)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.ultraThinMaterial)
    }
}

/// Detail of one task, in its own sheet (from a chat card).
struct TaskDetailSheet: View {
    @Bindable var store: AgentStore
    let taskID: String
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            TaskDetailView(store: store, taskID: taskID)
                .navigationDestination(for: TaskSheetTarget.self) { target in
                    TaskDetailView(store: store, taskID: target.id)
                }
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        Button("完成") { dismiss() }
                    }
                }
        }
    }
}

// MARK: - Task row (Profile → 任务)

/// One background task in the Profile's 任务 tab. Tap to open its detail.
struct TaskListRow: View {
    let task: AgentTask
    /// When it finished (shown instead of the status once it's over).
    let timeLabel: String
    let onTap: () -> Void
    @Environment(\.colorScheme) private var colorScheme

    private var palette: NaiwaPalette { NaiwaPalette(colorScheme) }
    private var needsYou: Bool { task.status == "waiting_input" || task.status == "waiting_approval" }

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: 12) {
                TaskStatusIcon(status: task.status).frame(width: 30, height: 30)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(task.title)
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(palette.ink)
                            .lineLimit(1)
                        if task.origin == "routine" {
                            Image(systemName: "clock")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(palette.softInk)
                        }
                        Spacer(minLength: 4)
                        Text(task.isActive ? task.statusText : timeLabel)
                            .font(.system(size: 12, weight: needsYou ? .semibold : .medium))
                            .foregroundStyle(needsYou ? palette.ink : palette.softInk)
                    }
                    Text(task.oneLiner)
                        .font(.system(size: 13))
                        .foregroundStyle(palette.softInk)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                }
                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(palette.softInk.opacity(0.7))
            }
            .padding(.vertical, 12)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
