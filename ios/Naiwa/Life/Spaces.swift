import SwiftUI

/// Lists of things to do: a trip, a course, a checklist, a wish list.
struct RoomsView: View {
    @Environment(LifeStore.self) private var life
    @State private var create = false
    @State private var compose = false
    @State private var next: UUID?

    var body: some View {
        List {
            ForEach(life.data.rooms) { room in
                NavigationLink { RoomDetail(id: room.id) } label: { RoomRow(room: room) }
            }
            .onDelete { life.data.rooms.remove(atOffsets: $0) }
        }
        .overlay {
            if life.data.rooms.isEmpty {
                ContentUnavailableView {
                    Label("还没有空间", systemImage: "square.grid.2x2")
                } description: {
                    Text("把一段计划、一份清单或聊天里的建议整理成可以打勾的空间。")
                } actions: {
                    Button("整理成空间") { compose = true }.buttonStyle(.bordered)
                }
            }
        }
        .navigationTitle("空间")
        .toolbar {
            Menu {
                Button { compose = true } label: { Label("从文字整理", systemImage: "text.badge.plus") }
                Button { create = true } label: { Label("新建空白空间", systemImage: "plus") }
            } label: { Image(systemName: "plus") }
                .accessibilityLabel("新建空间")
        }
        .sheet(isPresented: $create) { NewRoom { open($0) } }
        .sheet(isPresented: $compose) { SpaceComposer(input: "") { open($0) } }
        .navigationDestination(item: $next) { RoomDetail(id: $0) }
    }

    private func open(_ room: Room) {
        life.addRoom(room)
        next = room.id
    }
}

private struct RoomRow: View {
    let room: Room
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: room.image)
                .font(.system(size: 16, weight: .semibold))
                .frame(width: 40, height: 40)
                .background(NaiwaPalette(scheme).subtleFill, in: .rect(cornerRadius: 10))
            VStack(alignment: .leading, spacing: 3) {
                Text(room.name).font(.system(size: 16, weight: .semibold)).lineLimit(1)
                Text(room.steps.isEmpty ? room.kind : "\(room.kind) · \(room.complete)/\(room.steps.count)")
                    .font(.system(size: 13)).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
    }
}

private struct NewRoom: View {
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var kind = "清单"
    var open: (Room) -> Void

    var body: some View {
        NavigationStack {
            Form {
                TextField("名称", text: $name)
                Picker("类型", selection: $kind) {
                    ForEach(Room.types, id: \.0) { Label($0.0, systemImage: $0.1).tag($0.0) }
                }
                .pickerStyle(.inline)
            }
            .navigationTitle("新建空间")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("创建") {
                        dismiss()
                        open(Room(name: name.isEmpty ? kind : name, kind: kind, steps: []))
                    }
                }
            }
        }
    }
}

struct RoomDetail: View {
    let id: UUID
    @Environment(LifeStore.self) private var life

    var body: some View {
        @Bindable var model = life
        if let index = life.data.rooms.firstIndex(where: { $0.id == id }) {
            RoomEditor(room: $model.data.rooms[index])
        } else {
            ContentUnavailableView("空间已删除", systemImage: "square.grid.2x2")
        }
    }
}

private struct RoomEditor: View {
    @Binding var room: Room
    @Environment(LifeStore.self) private var life
    @State private var newItem = ""
    @FocusState private var adding: Bool

    private var asText: String {
        room.name + "\n" + room.steps.enumerated()
            .map { "\($0.offset + 1). \($0.element.done ? "✓ " : "")\($0.element.pick.title)" }
            .joined(separator: "\n")
    }

    var body: some View {
        List {
            Section {
                TextField("名称", text: $room.name).font(.system(size: 22, weight: .bold))
                if !room.steps.isEmpty {
                    ProgressView(value: Double(room.complete), total: Double(room.steps.count)) {
                        Text("\(room.kind) · 完成 \(room.complete)/\(room.steps.count)")
                            .font(.system(size: 13)).foregroundStyle(.secondary)
                    }
                    .tint(StickerTheme.naiwaDeep)
                }
            }
            Section {
                ForEach($room.steps) { $item in
                    HStack(alignment: .top, spacing: 12) {
                        Button {
                            withAnimation(.snappy) { item.done.toggle() }
                            if item.done, room.steps.allSatisfy(\.done) { Haptics.success() } else { Haptics.select() }
                        } label: {
                            Image(systemName: item.done ? "checkmark.circle.fill" : "circle")
                                .font(.system(size: 22))
                                .foregroundStyle(item.done ? StickerTheme.naiwaDeep : Color.secondary)
                                .frame(minWidth: 36, minHeight: 44, alignment: .top)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel(item.done ? "标记未完成" : "标记完成")
                        NavigationLink { StepEditor(item: $item) } label: {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(item.pick.title)
                                    .strikethrough(item.done)
                                    .foregroundStyle(item.done ? .secondary : .primary)
                                let detail = item.notes.isEmpty ? item.pick.preview : item.notes
                                if !detail.isEmpty {
                                    Text(detail).font(.system(size: 13)).foregroundStyle(.secondary).lineLimit(2)
                                }
                            }
                        }
                    }
                    .padding(.vertical, 2)
                }
                .onDelete { room.steps.remove(atOffsets: $0) }
                .onMove { room.steps.move(fromOffsets: $0, toOffset: $1) }
                HStack(spacing: 12) {
                    Image(systemName: "plus.circle.fill").font(.system(size: 22)).foregroundStyle(.secondary)
                    TextField("添加一项", text: $newItem)
                        .focused($adding)
                        .submitLabel(.done)
                        .onSubmit(addItem)
                }
                if !life.data.saved.isEmpty {
                    Menu {
                        ForEach(life.data.saved.prefix(30)) { p in
                            Button(p.title) { room.steps.append(StepItem(pick: p)) }
                        }
                    } label: {
                        Label("从收藏添加", systemImage: "bookmark").font(.system(size: 15))
                    }
                }
            }
            Section {
                Button {
                    life.discuss("帮我完善这份\(room.kind)，保留已经确定的内容：\n" + asText)
                } label: {
                    Label("请奶蛙一起规划", systemImage: "bubble.left")
                }
            }
        }
        .navigationTitle(room.kind)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                ShareLink(item: asText)
                EditButton()
            }
        }
    }

    private func addItem() {
        let title = newItem.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return }
        room.steps.append(StepItem(pick: Pick(id: UUID().uuidString, title: title, note: "", topic: room.kind)))
        newItem = ""
        adding = true
    }
}

private struct StepEditor: View {
    @Binding var item: StepItem

    var body: some View {
        Form {
            Section {
                TextField("标题", text: $item.pick.title, axis: .vertical).font(.system(size: 17, weight: .semibold))
                Toggle("已完成", isOn: $item.done)
            }
            if !item.pick.note.isEmpty {
                Section("内容") {
                    MarkdownMessageView(raw: item.pick.note, baseSize: 15).textSelection(.enabled)
                }
            }
            Section("备注") {
                TextField("记点什么", text: $item.notes, axis: .vertical).lineLimit(3 ... 10)
            }
            if let url = item.pick.link {
                Section { Link("打开链接", destination: url) }
            }
            if let place = item.pick.place, !place.isEmpty,
               let url = URL(string: "https://maps.apple.com/?q=" + (place.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? "")) {
                Section { Link("在地图中查看 · " + place, destination: url) }
            }
        }
        .navigationTitle("详情")
        .navigationBarTitleDisplayMode(.inline)
    }
}
