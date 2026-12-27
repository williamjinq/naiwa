import SwiftUI

/// 新建空间: describe it and 奶蛙 builds it, or start a plain checklist right away.
struct SpaceComposer: View {
    enum Outcome { case building, created(Space) }

    @State var input: String
    var done: (Outcome) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme
    @State private var busy = false
    @State private var error = ""
    @State private var draft: [Room] = []
    @FocusState private var focused: Bool

    private var clean: String { input.trimmingCharacters(in: .whitespacesAndNewlines) }
    /// Several lines read as a list already.
    private var lines: Int { clean.split(whereSeparator: \.isNewline).count }

    var body: some View {
        let palette = NaiwaPalette(scheme)
        NavigationStack(path: $draft) {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    TextField("想要个什么空间？说说用来做什么，或者贴一段计划", text: $input, axis: .vertical)
                        .lineLimit(4 ... 12)
                        .focused($focused)
                        .padding(16)
                        .background(palette.card, in: .rect(cornerRadius: 20, style: .continuous))
                        .accessibilityIdentifier("spaceInput")
                    if !error.isEmpty { Text(error).font(.footnote).foregroundStyle(.red) }
                    Button { build() } label: { if busy { ProgressView().tint(palette.onInk) } else { Text("让奶蛙做") } }
                        .buttonStyle(NaiwaPrimaryButton())
                        .disabled(clean.isEmpty || busy)
                        .opacity(clean.isEmpty ? 0.4 : 1)
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(SpaceExample.all) { example in
                                Button { input = example.prompt } label: {
                                    Label(example.title, systemImage: example.symbol)
                                        .font(.subheadline.weight(.medium)).foregroundStyle(palette.ink)
                                        .padding(.horizontal, 14).frame(minHeight: 40)
                                        .background(StickerTheme.color(for: example.color).opacity(palette.isDark ? 0.18 : 0.42), in: .capsule)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                    .scrollClipDisabled()
                    VStack(spacing: 0) {
                        if lines > 1 {
                            option("按行整理", "每一行变成一项，马上就能用", "text.line.first.and.arrowtriangle.forward") { draft = [Self.checklist(from: clean)] }
                            Divider().padding(.leading, 52)
                        }
                        option("空白清单", "自己往里加", "checklist") { create(Room(name: String(localized: "清单"), kind: "清单", steps: [])) }
                    }
                    .background(palette.card, in: .rect(cornerRadius: 20, style: .continuous))
                }
                .padding(18)
            }
            .scrollDismissesKeyboard(.interactively)
            .background(palette.canvas.ignoresSafeArea())
            .navigationTitle("新建空间")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } } }
            .navigationDestination(for: Room.self) { LinesPreview(room: $0, busy: busy, error: error, save: create) }
        }
        .onAppear { if clean.isEmpty { focused = true } }
        .interactiveDismissDisabled(busy)
    }

    private func option(_ title: LocalizedStringKey, _ line: LocalizedStringKey, _ icon: String, action: @escaping () -> Void) -> some View {
        let palette = NaiwaPalette(scheme)
        return Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: icon).font(.body.weight(.medium)).frame(width: 26)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.body.weight(.medium)).foregroundStyle(palette.ink)
                    Text(line).font(.footnote).foregroundStyle(palette.softInk)
                }
                Spacer()
            }
            .foregroundStyle(palette.ink)
            .padding(.horizontal, 14).padding(.vertical, 12)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(busy)
    }

    private func build() {
        work {
            try await SpaceStore.shared.build(clean)
            return .building
        }
    }

    private func create(_ room: Room) {
        work {
            .created(try await SpaceStore.shared.createChecklist(title: room.name, symbol: room.image, color: room.tint, items: room.steps.map(\.checklistItem)))
        }
    }

    private func work(_ job: @escaping () async throws -> Outcome) {
        busy = true; error = ""
        Task {
            defer { busy = false }
            do {
                let outcome = try await job()
                Haptics.success()
                dismiss()
                done(outcome)
            } catch { self.error = FriendlyError.message(for: error) }
        }
    }

    /// One item per line, bullets and numbers dropped; the first line names the list.
    static func checklist(from input: String) -> Room {
        let rules = [
            ("行程", ["旅行", "行程", "出发", "酒店", "游览", "机场", "景点"]),
            ("学习", ["课程", "学习", "练习"]),
            ("心愿", ["想去", "想做", "心愿"]),
        ]
        let kind = rules.first { $0.1.contains(where: input.contains) }?.0 ?? "清单"
        var lines = input.split(whereSeparator: \.isNewline)
            .map { String($0).trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        let bullet = "^([#*•-]+|[0-9]+[.、)）])\\s*"
        let name = (lines.first ?? kind).replacingOccurrences(of: bullet, with: "", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: "：: "))
        // A first line that isn't an item itself is only the title.
        if lines.count > 1, let first = lines.first, first.hasPrefix("#") || first.hasSuffix("：") || first.hasSuffix(":")
            || (first.range(of: bullet, options: .regularExpression) == nil && lines[1].range(of: bullet, options: .regularExpression) != nil) {
            lines.removeFirst()
        }
        let steps = lines.map { $0.replacingOccurrences(of: bullet, with: "", options: .regularExpression) }
            .filter { !$0.isEmpty }.prefix(100).map { line in
                StepItem(pick: Pick(id: UUID().uuidString, title: String(line.prefix(42)), note: line.count > 42 ? line : "", topic: kind))
            }
        return Room(name: String(name.prefix(24)), kind: kind, steps: Array(steps))
    }
}

private struct LinesPreview: View {
    @State var room: Room
    let busy: Bool
    let error: String
    let save: (Room) -> Void

    var body: some View {
        Form {
            Section { TextField("名称", text: $room.name).font(.headline) }
            Section {
                ForEach($room.steps) { $step in TextField("内容", text: $step.pick.title, axis: .vertical) }
                    .onDelete { room.steps.remove(atOffsets: $0) }
            } header: { Text("\(room.steps.count) 项") } footer: { if !error.isEmpty { Text(error).foregroundStyle(.red) } }
        }
        .navigationTitle("按行整理")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                if busy { ProgressView() } else {
                    Button("保存") { save(room) }.disabled(room.steps.isEmpty || room.name.isEmpty)
                }
            }
        }
    }
}
