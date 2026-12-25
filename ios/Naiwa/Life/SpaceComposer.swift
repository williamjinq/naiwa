import SwiftUI

private struct SpacePlan: Decodable {
    struct Item: Decodable { let title: String; let note: String; let minutes: Int; let place: String }
    let name: String
    let kind: String
    let items: [Item]
    var room: Room {
        Room(name: name, kind: Room.types.contains { $0.0 == kind } ? kind : "清单", steps: items.map { item in
            StepItem(pick: Pick(
                id: UUID().uuidString,
                title: item.title,
                note: item.note,
                topic: kind,
                minutes: item.minutes,
                place: item.place.isEmpty ? nil : item.place
            ))
        })
    }
}

struct SpaceComposer: View {
    @Environment(AgentStore.self) var store
    @Environment(\.dismiss) var dismiss
    @State var input: String
    var open: (Room) -> Void
    @State private var preview: Room?
    @State private var busy = false
    @State private var error = ""
    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("粘贴计划，或描述想做的事", text: $input, axis: .vertical).lineLimit(4 ... 10)
                        .accessibilityIdentifier("spaceInput").disabled(busy).onChange(of: input) { _, _ in preview = nil }
                    Button("按行整理") { preview = local(); error = "" }.disabled(empty || busy)
                    if store.isAuthenticated {
                        Button { generate() } label: { if busy { ProgressView() } else { Label(
                            "让奶蛙整理",
                            systemImage: "list.bullet.indent"
                        ) }}.disabled(empty || busy)
                    }
                } footer: { Text("「按行整理」把每一行变成一项；「让奶蛙整理」会把文字发给模型，拆成可执行的步骤。保存前可以预览和修改。") }
                if !error.isEmpty { Text(error).foregroundStyle(.red) }
                if let draft = preview {
                    Section("预览") {
                        TextField("名称", text: Binding(get: { preview?.name ?? "" }, set: { preview?.name = $0 }))
                        Picker("类型", selection: Binding(get: { preview?.kind ?? "清单" }, set: { preview?.kind = $0 })) {
                            ForEach(Room.types, id: \.0) { Text($0.0).tag($0.0) }
                        }
                        ForEach(draft.steps) { step in PickRow(pick: step.pick) }
                            .onDelete { preview?.steps.remove(atOffsets: $0) }
                    }
                }
            }.navigationTitle("整理成空间").navigationBarTitleDisplayMode(.inline).toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") { if let room = preview { dismiss(); open(room) } }
                        .disabled(preview.map { $0.steps.isEmpty || $0.name.isEmpty } ?? true)
                }
            }
        }
    }

    var empty: Bool { input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    func local() -> Room {
        let rules = [
            ("行程", ["旅行", "行程", "出发", "酒店", "游览", "机场", "景点"]),
            ("学习", ["课程", "学习", "练习"]),
            ("心愿", ["想去", "想做", "心愿"]),
        ]
        let kind = rules.first { $0.1.contains(where: input.contains) }?.0 ?? "清单"
        let lines = input.split(whereSeparator: \.isNewline)
            .map { String($0).trimmingCharacters(in: .whitespaces).replacingOccurrences(
                of: "^([#*•-]+|[0-9]+[.、])\\s*",
                with: "",
                options: .regularExpression
            ) }.filter { !$0.isEmpty }
        let steps = lines.prefix(100).map { line in
            StepItem(pick: Pick(
                id: UUID().uuidString,
                title: String(line.prefix(42)),
                note: line.count > 42 ? line : "",
                topic: kind,
                source: line.webLinks.first?.absoluteString
            ))
        }
        return Room(name: String((lines.first ?? kind).prefix(24)), kind: kind, steps: steps)
    }

    func generate() {
        busy = true; error = ""
        Task {
            defer { busy = false }
            do {
                let client = store.client
                let req = try client.makeRequest(
                    path: "/api/spaces/preview",
                    method: "POST",
                    body: JSONEncoder().encode(["input": input])
                )
                let plan: SpacePlan = try await client.send(req)
                preview = plan.room
            } catch { self.error = error.localizedDescription }
        }
    }
}
