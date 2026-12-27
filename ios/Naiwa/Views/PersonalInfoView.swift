import SwiftUI

// MARK: - Model

/// 证件夹: passports, IDs, licences, loyalty numbers, addresses. Stored encrypted on the worker,
/// kept out of memory; agents read it with get_personal_info (every read is logged).
enum PersonalInfoType: String, Codable, CaseIterable, Identifiable {
    case passport
    case idCard = "id_card"
    case driversLicense = "drivers_license"
    case frequentFlyer = "frequent_flyer"
    case address
    case contact
    case other

    var id: String { rawValue }

    var label: String {
        switch self {
        case .passport: return String(localized: "护照")
        case .idCard: return String(localized: "身份证")
        case .driversLicense: return String(localized: "驾照")
        case .frequentFlyer: return String(localized: "常旅客")
        case .address: return String(localized: "地址")
        case .contact: return String(localized: "联系方式")
        case .other: return String(localized: "其他")
        }
    }

    var icon: String {
        switch self {
        case .passport: return "book.closed"
        case .idCard: return "person.text.rectangle"
        case .driversLicense: return "car"
        case .frequentFlyer: return "airplane"
        case .address: return "house"
        case .contact: return "phone"
        case .other: return "doc.text"
        }
    }

    /// Same keys as the worker's PERSONAL_INFO_FIELDS, in form order. Global formats: countries as
    /// ISO codes, sex M/F/X, dates YYYY-MM-DD, passport names in Latin letters as printed.
    var fields: [PersonalInfoField] {
        switch self {
        case .passport:
            return [.init("surname", "姓 Surname", .caps), .init("givenNames", "名 Given names", .caps),
                    .init("number", "护照号码", .caps), .init("nationality", "国籍", .country), .init("issuingCountry", "签发国", .country),
                    .init("dateOfBirth", "出生日期", .date), .init("sex", "性别", .sex), .init("placeOfBirth", "出生地", .caps),
                    .init("issueDate", "签发日期", .date), .init("expiryDate", "有效期至", .date), .init("issuingAuthority", "签发机关")]
        case .idCard:
            return [.init("fullName", "姓名"), .init("number", "证件号码", .caps), .init("issuingCountry", "签发国", .country),
                    .init("dateOfBirth", "出生日期", .date), .init("sex", "性别", .sex), .init("address", "住址"),
                    .init("issuingAuthority", "签发机关"), .init("issueDate", "签发日期", .date), .init("expiryDate", "有效期至", .date)]
        case .driversLicense:
            return [.init("fullName", "姓名"), .init("number", "驾照号码", .caps), .init("licenseClass", "准驾车型", .caps),
                    .init("issuingCountry", "签发国", .country), .init("issuingRegion", "州/省"), .init("dateOfBirth", "出生日期", .date),
                    .init("issueDate", "签发日期", .date), .init("expiryDate", "有效期至", .date)]
        case .frequentFlyer:
            return [.init("program", "会员计划"), .init("airline", "航司"), .init("number", "会员号", .caps),
                    .init("fullName", "会员姓名"), .init("tier", "等级")]
        case .address:
            return [.init("recipient", "收件人"), .init("phone", "电话", .phone), .init("line1", "街道地址"), .init("line2", "公寓/楼层"),
                    .init("city", "城市"), .init("state", "州/省"), .init("postalCode", "邮编", .caps), .init("country", "国家/地区", .country)]
        case .contact:
            return [.init("fullName", "姓名"), .init("phone", "电话", .phone), .init("email", "邮箱", .email)]
        case .other:
            return [.init("number", "号码", .caps)]
        }
    }
}

struct PersonalInfoField: Identifiable {
    enum Kind { case text, caps, date, country, sex, phone, email }
    let key: String
    let label: String
    let kind: Kind
    var id: String { key }

    init(_ key: String, _ label: LocalizedStringResource, _ kind: Kind = .text) {
        self.key = key
        self.label = String(localized: label)
        self.kind = kind
    }

    /// A stored value as shown in the app.
    func display(_ raw: String) -> String {
        switch kind {
        case .country: return Country.display(raw) ?? raw
        case .sex: return ["M": String(localized: "男 M"), "F": String(localized: "女 F"), "X": "X"][raw.uppercased()] ?? raw
        default: return raw
        }
    }
}

struct PersonalInfoItem: Identifiable, Codable, Hashable {
    let id: String
    let type: PersonalInfoType
    let label: String
    let fields: [String: String]
    let summary: String
    let expiresOn: String?
    let createdAt: String
    let updatedAt: String

    /// Days until expiry (negative once expired); nil without a date.
    var daysToExpiry: Int? {
        guard let expiresOn, let date = PersonalInfoItem.day.date(from: expiresOn) else { return nil }
        return Calendar.current.dateComponents([.day], from: Calendar.current.startOfDay(for: Date()), to: date).day
    }

    static let day: DateFormatter = {
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .gregorian)
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()
}

struct PersonalInfoRead: Identifiable, Codable, Hashable {
    let id: String
    let itemId: String
    let itemLabel: String
    let purpose: String
    let createdAt: String
}

struct PersonalInfoPayload: Decodable {
    let items: [PersonalInfoItem]
    let reads: [PersonalInfoRead]
    let ready: Bool
}

// MARK: - Client

extension CloudAgentClient {
    func fetchPersonalInfo() async throws -> PersonalInfoPayload {
        try await send(try makeRequest(path: "/api/personal-info"))
    }

    func createPersonalInfo(type: PersonalInfoType, label: String, fields: [String: String]) async throws -> PersonalInfoItem {
        struct Body: Encodable { let type: PersonalInfoType; let label: String; let fields: [String: String] }
        let body = try JSONEncoder().encode(Body(type: type, label: label, fields: fields))
        return try await send(try makeRequest(path: "/api/personal-info", method: "POST", body: body))
    }

    func updatePersonalInfo(id: String, label: String, fields: [String: String]) async throws -> PersonalInfoItem {
        struct Body: Encodable { let label: String; let fields: [String: String] }
        let body = try JSONEncoder().encode(Body(label: label, fields: fields))
        return try await send(try makeRequest(path: "/api/personal-info/\(id)", method: "PATCH", body: body))
    }

    func deletePersonalInfo(id: String) async throws {
        let req = try makeRequest(path: "/api/personal-info/\(id)", method: "DELETE")
        let (_, response) = try await URLSession.shared.data(for: req)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            throw CloudClientError.httpError(500, String(localized: "删除失败"))
        }
    }
}

// MARK: - Store

extension AgentStore {
    /// False when the list couldn't be read (what's shown may be stale or empty for that reason).
    @discardableResult
    func loadPersonalInfo() async -> Bool {
        guard isAuthenticated, !isDemo else { return true }
        do {
            let payload = try await client.fetchPersonalInfo()
            personalInfo = payload.items
            personalInfoReads = payload.reads
            return true
        } catch {
            return false
        }
    }

    @discardableResult
    func savePersonalInfo(existing: PersonalInfoItem?, type: PersonalInfoType, label: String, fields: [String: String]) async -> String? {
        do {
            if let existing {
                let item = try await client.updatePersonalInfo(id: existing.id, label: label, fields: fields)
                if let i = personalInfo.firstIndex(where: { $0.id == item.id }) { personalInfo[i] = item }
            } else {
                let item = try await client.createPersonalInfo(type: type, label: label, fields: fields)
                personalInfo.append(item)
            }
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    func deletePersonalInfo(_ id: String) async {
        personalInfo.removeAll { $0.id == id }
        try? await client.deletePersonalInfo(id: id)
    }
}

// MARK: - Section (关于你 tab): a wallet of document cards

struct PersonalInfoSection: View {
    @Bindable var store: AgentStore
    @Environment(\.colorScheme) private var colorScheme
    @State private var editor: PersonalInfoEditorTarget?
    @State private var detail: PersonalInfoItem?
    @State private var loadFailed = false

    private var palette: NaiwaPalette { NaiwaPalette(colorScheme) }
    /// How much of each card shows above the next one in the stack.
    private let peek: CGFloat = 58

    private var sorted: [PersonalInfoItem] {
        let order = Dictionary(uniqueKeysWithValues: PersonalInfoType.allCases.enumerated().map { ($1, $0) })
        return store.personalInfo.sorted { (order[$0.type] ?? 0, $0.createdAt) < (order[$1.type] ?? 0, $1.createdAt) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                HStack(spacing: 6) {
                    Text("证件夹")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(palette.ink)
                    Image(systemName: "lock.fill")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(palette.softInk)
                }
                .padding(.leading, 4)
                Spacer()
                Menu {
                    ForEach(PersonalInfoType.allCases) { t in
                        Button { editor = .new(t) } label: { Label(t.label, systemImage: t.icon) }
                    }
                } label: {
                    Label("添加", systemImage: "plus")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(palette.softInk)
                }
            }

            if loadFailed {
                HStack {
                    Text("没读到证件夹，可能是连不上你的 Mac。").font(.system(size: 13)).foregroundStyle(palette.softInk)
                    Spacer()
                    Button("重试") { Task { loadFailed = !(await store.loadPersonalInfo()) } }
                        .font(.system(size: 13, weight: .semibold)).foregroundStyle(palette.ink)
                        .frame(minWidth: 44, minHeight: 44)
                }
            }
            if store.personalInfo.isEmpty, !loadFailed {
                VStack(alignment: .leading, spacing: 4) {
                    Text("还没有证件")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(palette.ink)
                    Text("护照、身份证件、常旅客卡、地址放这里，\(store.agentName) 订票填表时会自己来取。加密保存，不进记忆。")
                        .font(.system(size: 13, weight: .regular))
                        .foregroundStyle(palette.softInk)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(16)
                .overlay(
                    RoundedRectangle(cornerRadius: 20, style: .continuous)
                        .stroke(palette.dashed, style: StrokeStyle(lineWidth: 1, dash: [3.5, 3.5]))
                )
            } else if !store.personalInfo.isEmpty {
                ZStack(alignment: .top) {
                    ForEach(Array(sorted.enumerated()), id: \.element.id) { i, item in
                        DocumentCard(item: item)
                            .overlay(alignment: .topTrailing) { expiryBadge(item) }
                            .offset(y: CGFloat(i) * peek)
                            .onTapGesture { detail = item }
                            .contextMenu {
                                if let number = item.fields["number"] {
                                    Button { UIPasteboard.general.string = number } label: { Label("复制号码", systemImage: "doc.on.doc") }
                                }
                                Button { editor = .edit(item) } label: { Label("编辑", systemImage: "pencil") }
                            }
                    }
                }
                .frame(height: DocumentCard.height + CGFloat(max(sorted.count - 1, 0)) * peek, alignment: .top)
                .padding(.bottom, 6)
            }
        }
        .task {
            loadFailed = !(await store.loadPersonalInfo())
            #if DEBUG
            if store.isDemo, let tab = UserDefaults.standard.string(forKey: "naiwaDemoTab"), tab.hasPrefix("doc:") {
                detail = store.personalInfo.first { $0.id == String(tab.dropFirst(4)) }
            }
            #endif
        }
        .sheet(item: $editor) { target in
            PersonalInfoEditorSheet(store: store, target: target)
                .presentationDetents([.large])
        }
        .sheet(item: $detail) { item in
            PersonalInfoDetailSheet(store: store, itemID: item.id)
                .presentationDetents([.large])
                .presentationDragIndicator(.visible)
        }
    }

    @ViewBuilder
    private func expiryBadge(_ item: PersonalInfoItem) -> some View {
        if let days = item.daysToExpiry, days <= 180 {
            Text(days < 0 ? "已过期" : "\(days) 天后到期")
                .font(.system(size: 10.5, weight: .bold))
                .foregroundStyle(.white)
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(Capsule().fill(days < 0 ? Color.red : Color.orange))
                .padding(.top, 34)
                .padding(.trailing, 16)
        }
    }
}

// MARK: - Detail

private struct PersonalInfoDetailSheet: View {
    @Bindable var store: AgentStore
    let itemID: String
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @State private var reveal = false
    @State private var editing: PersonalInfoEditorTarget?
    @State private var copied: String?

    private var palette: NaiwaPalette { NaiwaPalette(colorScheme) }
    private var item: PersonalInfoItem? { store.personalInfo.first { $0.id == itemID } }

    var body: some View {
        NavigationStack {
            ScrollView {
                if let item {
                    VStack(alignment: .leading, spacing: 18) {
                        Group {
                            if item.type == .passport {
                                PassportDataPage(item: item, revealNumber: reveal)
                            } else {
                                DocumentCard(item: item, revealNumber: reveal)
                            }
                        }
                        .onTapGesture { withAnimation(.snappy) { reveal.toggle() } }

                        if item.fields["number"] != nil {
                            Button {
                                withAnimation(.snappy) { reveal.toggle() }
                            } label: {
                                Label(reveal ? "隐藏号码" : "显示号码", systemImage: reveal ? "eye.slash" : "eye")
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundStyle(palette.softInk)
                            }
                            .buttonStyle(.plain)
                            .frame(maxWidth: .infinity)
                        }

                        fieldsCard(item)

                        let reads = store.personalInfoReads.filter { $0.itemId == item.id }
                        if !reads.isEmpty {
                            VStack(alignment: .leading, spacing: 8) {
                                Text("\(store.agentName) 读取过")
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundStyle(palette.softInk)
                                    .padding(.leading, 4)
                                VStack(alignment: .leading, spacing: 10) {
                                    ForEach(reads.prefix(10)) { read in
                                        HStack(alignment: .firstTextBaseline, spacing: 10) {
                                            Text(readTime(read.createdAt))
                                                .font(.system(size: 12, weight: .medium).monospacedDigit())
                                                .foregroundStyle(palette.softInk)
                                                .lineLimit(1)
                                                .minimumScaleFactor(0.7)
                                                .frame(width: 84, alignment: .leading)
                                            Text(read.purpose)
                                                .font(.system(size: 13.5))
                                                .foregroundStyle(palette.ink)
                                        }
                                    }
                                }
                                .padding(14)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(palette.card))
                            }
                        }
                    }
                    .padding(20)
                }
            }
            .background(palette.canvas.ignoresSafeArea())
            .navigationTitle(item?.label ?? "")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("完成") { dismiss() } }
                ToolbarItem(placement: .primaryAction) {
                    if let item { Button("编辑") { editing = .edit(item) } }
                }
            }
            .sheet(item: $editing) { target in
                PersonalInfoEditorSheet(store: store, target: target, onDelete: { dismiss() })
                    .presentationDetents([.large])
            }
            .overlay(alignment: .bottom) {
                if let copied {
                    Text("已复制\(copied)")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(palette.onInk)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(Capsule().fill(palette.ink))
                        .padding(.bottom, 24)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
        }
    }

    private func fieldsCard(_ item: PersonalInfoItem) -> some View {
        let known = item.type.fields.filter { item.fields[$0.key] != nil }
        let extra = item.fields.keys.filter { k in !item.type.fields.contains { $0.key == k } }.sorted()
        return VStack(spacing: 0) {
            ForEach(known) { field in
                fieldRow(field.label, field.display(item.fields[field.key] ?? ""), raw: item.fields[field.key] ?? "", secret: field.key == "number")
            }
            ForEach(extra, id: \.self) { key in
                fieldRow(key == "notes" ? String(localized: "备注") : key, item.fields[key] ?? "", raw: item.fields[key] ?? "", secret: false)
            }
        }
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(palette.card))
    }

    private func fieldRow(_ label: String, _ value: String, raw: String, secret: Bool) -> some View {
        Button {
            UIPasteboard.general.string = raw
            withAnimation(.snappy) { copied = label }
            Task {
                try? await Task.sleep(for: .seconds(1.4))
                withAnimation(.snappy) { copied = nil }
            }
        } label: {
            HStack(alignment: .firstTextBaseline) {
                Text(label)
                    .font(.system(size: 13.5))
                    .foregroundStyle(palette.softInk)
                Spacer(minLength: 16)
                Text(secret && !reveal && value.count > 4 ? String(repeating: "•", count: value.count - 4) + value.suffix(4) : value)
                    .font(.system(size: 14.5, weight: .medium, design: secret ? .monospaced : .default))
                    .foregroundStyle(palette.ink)
                    .multilineTextAlignment(.trailing)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func readTime(_ iso: String) -> String {
        guard let date = ISO8601Parser.parse(iso) else { return "" }
        if Calendar.current.isDateInToday(date) {
            return String(localized: "今天 \(date.formatted(date: .omitted, time: .shortened))")
        }
        let f = DateFormatter()
        f.setLocalizedDateFormatFromTemplate("MMMdjmm")
        return f.string(from: date)
    }
}

// MARK: - Editor

enum PersonalInfoEditorTarget: Identifiable {
    case new(PersonalInfoType)
    case edit(PersonalInfoItem)

    var id: String {
        switch self {
        case .new(let t): return "new-\(t.rawValue)"
        case .edit(let item): return item.id
        }
    }
}

private struct PersonalInfoEditorSheet: View {
    let store: AgentStore
    let target: PersonalInfoEditorTarget
    var onDelete: (() -> Void)? = nil
    @Environment(\.dismiss) private var dismiss

    @State private var label = ""
    @State private var values: [String: String] = [:]
    @State private var notes = ""
    @State private var saving = false
    @State private var error: String?
    @State private var confirmDelete = false

    private var existing: PersonalInfoItem? {
        if case .edit(let item) = target { return item }
        return nil
    }

    private var type: PersonalInfoType {
        switch target {
        case .new(let t): return t
        case .edit(let item): return item.type
        }
    }

    private var cleaned: [String: String] {
        var out: [String: String] = [:]
        for (k, v) in values {
            let s = v.trimmingCharacters(in: .whitespacesAndNewlines)
            if !s.isEmpty { out[k] = s }
        }
        let n = notes.trimmingCharacters(in: .whitespacesAndNewlines)
        if !n.isEmpty { out["notes"] = n }
        return out
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("名称，比如「\(placeholderLabel)」", text: $label)
                }
                Section {
                    ForEach(type.fields) { field in
                        fieldRow(field)
                    }
                } footer: {
                    if type == .passport {
                        Text("姓名按护照上的拉丁字母填写，订机票时就用这个。")
                    }
                }
                Section {
                    TextField("备注", text: $notes, axis: .vertical)
                        .lineLimit(2...5)
                } footer: {
                    Text("加密保存在你的 Mac 上，不会写进记忆。\(store.agentName) 订票、填表时会自己读取，每次读取都有记录。")
                }
                if let error {
                    Section { Text(error).foregroundStyle(.red).font(.footnote) }
                }
                if let existing {
                    Section {
                        Button("删除", role: .destructive) { confirmDelete = true }
                    }
                    .confirmationDialog("删除「\(existing.label)」？", isPresented: $confirmDelete, titleVisibility: .visible) {
                        Button("删除", role: .destructive) {
                            Haptics.thud()
                            Task {
                                await store.deletePersonalInfo(existing.id)
                                dismiss()
                                onDelete?()
                            }
                        }
                    }
                }
            }
            .navigationTitle(existing == nil ? "添加\(type.label)" : "编辑\(type.label)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") { Task { await save() } }
                        .disabled(cleaned.isEmpty || saving)
                }
            }
        }
        .onAppear {
            guard let existing else { return }
            label = existing.label
            var v = existing.fields
            notes = v.removeValue(forKey: "notes") ?? ""
            values = v
        }
    }

    @ViewBuilder
    private func fieldRow(_ field: PersonalInfoField) -> some View {
        let text = binding(field.key)
        switch field.kind {
        case .country:
            NavigationLink {
                CountryPicker(title: field.label, selection: text)
            } label: {
                LabeledContent(field.label) {
                    Text(Country.display(text.wrappedValue) ?? String(localized: "选择"))
                        .foregroundStyle(text.wrappedValue.isEmpty ? .tertiary : .secondary)
                }
            }
        case .sex:
            Picker(field.label, selection: text) {
                Text("未填").tag("")
                Text("男 M").tag("M")
                Text("女 F").tag("F")
                Text("X").tag("X")
            }
        case .date:
            DateFieldRow(label: field.label, text: text)
        default:
            LabeledContent(field.label) {
                TextField("", text: text)
                    .multilineTextAlignment(.trailing)
                    .textInputAutocapitalization(field.kind == .caps ? .characters : .never)
                    .autocorrectionDisabled()
                    .keyboardType(field.kind == .phone ? .phonePad : field.kind == .email ? .emailAddress : .default)
                    .textContentType(contentType(field.key))
            }
        }
    }

    private var placeholderLabel: String {
        switch type {
        case .passport: return String(localized: "我的护照")
        case .frequentFlyer: return "Miles & More"
        case .address: return String(localized: "家里地址")
        default: return type.label
        }
    }

    private func binding(_ key: String) -> Binding<String> {
        Binding(get: { values[key] ?? "" }, set: { values[key] = $0 })
    }

    private func contentType(_ key: String) -> UITextContentType? {
        switch key {
        case "fullName", "recipient": return .name
        case "surname": return .familyName
        case "givenNames": return .givenName
        case "phone": return .telephoneNumber
        case "email": return .emailAddress
        case "line1": return .streetAddressLine1
        case "line2": return .streetAddressLine2
        case "city": return .addressCity
        case "state": return .addressState
        case "postalCode": return .postalCode
        default: return nil
        }
    }

    /// Without a name, documents are called after their country ("中国护照"); the worker names the rest.
    private var autoLabel: String {
        let country = values["issuingCountry"] ?? values["nationality"] ?? ""
        if [.passport, .idCard, .driversLicense].contains(type), Country.isCode(country) {
            return String(localized: "\(Country.name(country))\(type.label)")
        }
        return ""
    }

    private func save() async {
        saving = true
        defer { saving = false }
        var name = label.trimmingCharacters(in: .whitespacesAndNewlines)
        if name.isEmpty { name = autoLabel }
        if let message = await store.savePersonalInfo(existing: existing, type: type, label: name, fields: cleaned) {
            error = message
            Haptics.error()
        } else {
            Haptics.success()
            dismiss()
        }
    }
}

/// An optional date stored as YYYY-MM-DD: "添加" until set, then a compact picker with a clear button.
private struct DateFieldRow: View {
    let label: String
    @Binding var text: String

    var body: some View {
        if let date = PersonalInfoItem.day.date(from: text) {
            HStack {
                DatePicker(label, selection: Binding(get: { date }, set: { text = PersonalInfoItem.day.string(from: $0) }), displayedComponents: .date)
                Button {
                    text = ""
                } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.tertiary)
                }
                .buttonStyle(.plain)
            }
        } else {
            HStack {
                Text(label)
                Spacer()
                Button("添加") { text = PersonalInfoItem.day.string(from: Date()) }
            }
        }
    }
}

private struct CountryPicker: View {
    let title: String
    @Binding var selection: String
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""

    private var results: [String] {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return Country.codes }
        return Country.codes.filter {
            Country.name($0).localizedCaseInsensitiveContains(q) || Country.englishName($0).localizedCaseInsensitiveContains(q) || $0.caseInsensitiveCompare(q) == .orderedSame
        }
    }

    var body: some View {
        List(results, id: \.self) { code in
            Button {
                selection = code
                dismiss()
            } label: {
                HStack {
                    Text(Country.flag(code))
                    Text(Country.name(code)).foregroundStyle(.primary)
                    Spacer()
                    if code == selection { Image(systemName: "checkmark").foregroundStyle(.tint) }
                }
            }
        }
        .searchable(text: $query, prompt: "搜索国家或地区")
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
    }
}
