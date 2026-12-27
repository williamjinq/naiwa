import SwiftUI

/// 设置 → 模型: Naiwa's own cloud brain, or the user's own provider (URL + key + model).
/// The key is sent to the worker once and kept there (encrypted); the app only ever sees a masked hint.
struct ModelSettingsSheet: View {
    let store: AgentStore
    @Environment(\.dismiss) private var dismiss

    private enum Source: Hashable { case cloud, own }

    /// One-tap base URLs for OpenAI-compatible services.
    private struct Preset: Identifiable {
        let name: String
        let url: String
        var id: String { url }
    }

    private static let presets: [Preset] = [
        Preset(name: "OpenAI", url: "https://api.openai.com/v1"),
        Preset(name: "OpenRouter", url: "https://openrouter.ai/api/v1"),
        Preset(name: "DeepSeek", url: "https://api.deepseek.com/v1"),
        Preset(name: String(localized: "Kimi（Moonshot）"), url: "https://api.moonshot.cn/v1"),
        Preset(name: String(localized: "通义千问（百炼）"), url: "https://dashscope.aliyuncs.com/compatible-mode/v1"),
        Preset(name: String(localized: "智谱 GLM"), url: "https://open.bigmodel.cn/api/paas/v4"),
        Preset(name: String(localized: "硅基流动"), url: "https://api.siliconflow.cn/v1"),
    ]

    private static let ownProviders: [LLMProvider] = [.openai, .anthropic, .gemini]

    @State private var source: Source
    @State private var provider: LLMProvider
    @State private var baseUrl: String
    @State private var model: String
    @State private var apiKey = ""

    @State private var models: [String] = []
    @State private var loadingModels = false
    @State private var testing = false
    @State private var testResult: CloudAgentClient.BrainTestResult?
    @State private var saving = false
    @State private var error: String?

    init(store: AgentStore) {
        self.store = store
        let s = store.settings
        // When on the cloud brain, prefill with the own setup saved before, so switching back is one tap.
        let keyProvider = s.apiKeyFor?.split(separator: "|").first.flatMap { LLMProvider(rawValue: String($0)) }
        let own = Self.ownProviders.contains(s.provider) ? s.provider : keyProvider.flatMap { Self.ownProviders.contains($0) ? $0 : nil }
        _source = State(initialValue: Self.ownProviders.contains(s.provider) ? .own : .cloud)
        _provider = State(initialValue: own ?? .openai)
        _baseUrl = State(initialValue: own == nil ? Self.defaultURL(.openai) : s.baseUrl)
        _model = State(initialValue: own == nil ? "" : s.model)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("模型来源", selection: $source) {
                        Text(MacLink.shared.isPaired ? "Mac 上的配置" : "服务器配置").tag(Source.cloud)
                        Text("自带模型").tag(Source.own)
                    }
                    .pickerStyle(.segmented)
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets())
                } footer: {
                    if source == .cloud {
                        Text(store.settings.cloudBrainReady
                             ? "用你 Mac 上配好的模型，手机这边不用再填 Key。"
                             : "你的 Mac 还没配置模型。可以在这里选「自带模型」填 Key，或在 Mac 上配置。")
                    }
                }

                if source == .own {
                    ownSections
                }

                if let error {
                    Section { Text(error).foregroundStyle(.red).font(.footnote) }
                }
            }
            .navigationTitle("模型")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    if saving {
                        ProgressView()
                    } else {
                        Button("保存") { Task { await save() } }
                            .disabled(!canSave)
                    }
                }
            }
            .onChange(of: provider) { _, new in
                baseUrl = Self.defaultURL(new)
                model = Self.defaultModel(new)
                models = []
                resetCheck()
            }
            .onChange(of: baseUrl) { _, _ in models = []; resetCheck() }
            .onChange(of: model) { _, _ in resetCheck() }
            .onChange(of: apiKey) { _, _ in resetCheck() }
        }
    }

    // MARK: Own provider form

    @ViewBuilder
    private var ownSections: some View {
        Section {
            Picker("接口类型", selection: $provider) {
                Text("OpenAI 兼容").tag(LLMProvider.openai)
                Text("Anthropic").tag(LLMProvider.anthropic)
                Text("Gemini").tag(LLMProvider.gemini)
            }
            HStack {
                TextField("服务地址", text: $baseUrl)
                    .keyboardType(.URL)
                    .textContentType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .font(.system(size: 15, design: .monospaced))
                if provider == .openai {
                    Menu {
                        ForEach(Self.presets) { p in
                            Button(p.name) { baseUrl = p.url }
                        }
                    } label: {
                        Image(systemName: "list.bullet")
                    }
                }
            }
        } header: {
            Text("服务")
        } footer: {
            Text(provider == .openai
                 ? "支持 OpenAI、OpenRouter、DeepSeek、Kimi、通义、自建 vLLM / One API 等兼容 /chat/completions 的服务。"
                 : "官方地址不用改，用代理或网关时再换。")
        }

        Section {
            SecureField(keyPlaceholder, text: $apiKey)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .font(.system(size: 15, design: .monospaced))
        } header: {
            Text("API Key")
        } footer: {
            Text("Key 加密存在你的 Mac，不会留在手机上，App 也读不回来。换了接口类型或服务地址要重新填。")
        }

        Section {
            HStack {
                TextField("模型名，比如 \(Self.defaultModel(provider).isEmpty ? "gpt-5" : Self.defaultModel(provider))", text: $model)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .font(.system(size: 15, design: .monospaced))
                Menu {
                    if models.isEmpty {
                        Button(loadingModels ? "正在获取…" : "获取模型列表") { Task { await fetchModels() } }
                            .disabled(loadingModels || !hasUsableKey)
                    } else {
                        ForEach(models, id: \.self) { m in
                            Button(m) { model = m }
                        }
                    }
                } label: {
                    if loadingModels { ProgressView() } else { Image(systemName: "chevron.up.chevron.down") }
                }
            }
        } header: {
            Text("模型")
        } footer: {
            Text("聊天、后台任务、定时任务和每晚的记忆整理都用这个模型，费用走你的账号。模型需要支持工具调用（function calling）。")
        }

        Section {
            Button {
                Task { await test() }
            } label: {
                HStack {
                    Label("测试连接", systemImage: "bolt.horizontal")
                    Spacer()
                    if testing { ProgressView() }
                }
            }
            .disabled(testing || !formComplete)
            if let testResult {
                testResultRow(testResult)
            }
        }
    }

    @ViewBuilder
    private func testResultRow(_ r: CloudAgentClient.BrainTestResult) -> some View {
        if r.ok && r.toolsOk != false {
            Label(r.latencyMs.map { String(localized: "连通了，\($0) ms，工具调用正常") } ?? String(localized: "连通了，工具调用正常"), systemImage: "checkmark.circle.fill")
                .foregroundStyle(.green)
                .font(.system(size: 14))
        } else if r.ok {
            Label("连通了，但这次模型没调用工具。后台任务可能用不了，换个支持工具调用的模型更稳。", systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
                .font(.system(size: 14))
        } else {
            Label(r.error ?? String(localized: "连接失败"), systemImage: "xmark.octagon.fill")
                .foregroundStyle(.red)
                .font(.system(size: 14))
                .textSelection(.enabled)
        }
    }

    // MARK: State

    private var trimmedURL: String { baseUrl.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var trimmedModel: String { model.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var trimmedKey: String { apiKey.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// The saved key was entered for this same provider and host, so leaving the field empty keeps it.
    private var savedKeyFits: Bool {
        guard store.settings.hasApiKey, let dest = store.settings.apiKeyFor, !dest.isEmpty else { return false }
        let host = URL(string: trimmedURL)?.host(percentEncoded: false) ?? trimmedURL
        return dest == "\(provider.rawValue)|\(host)"
    }

    private var hasUsableKey: Bool { !trimmedKey.isEmpty || savedKeyFits }

    private var keyPlaceholder: String {
        savedKeyFits ? String(localized: "已保存 \(store.settings.apiKeyHint)，不换就留空") : String(localized: "粘贴 API Key")
    }

    private var formComplete: Bool {
        hasUsableKey && !trimmedModel.isEmpty && (trimmedURL.hasPrefix("https://") || trimmedURL.hasPrefix("http://"))
    }

    private var canSave: Bool {
        source == .cloud ? store.settings.cloudBrainReady : formComplete
    }

    private var draft: CloudAgentClient.BrainDraft {
        .init(provider: provider, baseUrl: trimmedURL, model: trimmedModel, apiKey: trimmedKey.isEmpty ? nil : trimmedKey)
    }

    private func resetCheck() {
        testResult = nil
        error = nil
    }

    /// quiet: a background prefetch after a good test; failing it isn't worth an error.
    private func fetchModels(quiet: Bool = false) async {
        loadingModels = true
        defer { loadingModels = false }
        do {
            let res = try await store.client.listModels(draft)
            models = res.models
            if res.models.isEmpty && !quiet { error = res.error.map { String(localized: "获取模型列表失败：\($0)") } ?? String(localized: "这个服务没返回模型列表，手动填模型名就行。") }
        } catch {
            if !quiet { self.error = error.localizedDescription }
        }
    }

    private func test() async {
        testing = true
        error = nil
        defer { testing = false }
        do {
            testResult = try await store.client.testBrain(draft)
            if testResult?.ok == true {
                Haptics.success()
                if models.isEmpty { await fetchModels(quiet: true) }
            } else {
                Haptics.thud()
            }
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func save() async {
        saving = true
        error = nil
        defer { saving = false }
        do {
            if source == .cloud {
                try await store.saveBrain(provider: .cloud, baseUrl: store.settings.baseUrl, model: store.settings.model, apiKey: nil)
            } else {
                try await store.saveBrain(provider: provider, baseUrl: trimmedURL, model: trimmedModel, apiKey: draft.apiKey)
            }
            Haptics.success()
            dismiss()
        } catch {
            self.error = error.localizedDescription
        }
    }

    // MARK: Defaults

    static func defaultURL(_ p: LLMProvider) -> String {
        switch p {
        case .anthropic: return "https://api.anthropic.com"
        case .gemini: return "https://generativelanguage.googleapis.com/v1beta"
        default: return "https://api.openai.com/v1"
        }
    }

    static func defaultModel(_ p: LLMProvider) -> String {
        switch p {
        case .anthropic: return "claude-sonnet-5-5"
        case .gemini: return "gemini-4-neon"
        default: return ""
        }
    }
}
