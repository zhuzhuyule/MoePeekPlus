import Defaults
import SwiftUI

/// Settings view for the Anthropic Claude provider.
struct AnthropicSettingsView: View {
    private let provider: AnthropicProvider
    private let metaService = ModelMetadataService.shared

    @State private var connectionManager = AnthropicConnectionManager()
    @State private var baseURLText: String
    @State private var apiKeyText: String
    @State private var lastPersistedAPIKey: String
    @State private var apiKeyPersistTask: Task<Void, Never>?
    @FocusState private var isAPIKeyFocused: Bool
    @State private var modelText: String
    @State private var maxTokensText: String
    @State private var parallelEntriesState: [ParallelModelEntry]
    @State private var systemPromptText: String

    init() {
        let p = AnthropicProvider()
        self.provider = p
        let storedKey = p.rawAPIKey
        let initialEntries = p.migrateLegacyParallelModelsIfNeeded()
        self._baseURLText = State(initialValue: Defaults[p.baseURLKey])
        self._apiKeyText = State(initialValue: storedKey)
        self._lastPersistedAPIKey = State(initialValue: storedKey)
        self._modelText = State(initialValue: Defaults[p.modelKey])
        self._maxTokensText = State(initialValue: String(Defaults[p.maxTokensKey]))
        self._parallelEntriesState = State(initialValue: initialEntries)
        self._systemPromptText = State(initialValue: Defaults[p.systemPromptKey])
    }

    private var model: Binding<String> {
        Binding(
            get: { modelText },
            set: { newValue in
                modelText = newValue
                if Defaults[provider.modelKey] != newValue {
                    Defaults[provider.modelKey] = newValue
                }
            }
        )
    }

    private var parallelEntries: Binding<[ParallelModelEntry]> {
        Binding(
            get: { parallelEntriesState },
            set: { newValue in
                parallelEntriesState = newValue
                Defaults[provider.parallelEntriesKey] = newValue
                if !Defaults[provider.enabledModelsKey].isEmpty {
                    Defaults[provider.enabledModelsKey] = []
                }
            }
        )
    }

    private var systemPromptBinding: Binding<String> {
        Binding(
            get: { systemPromptText },
            set: { newValue in
                systemPromptText = newValue
                if Defaults[provider.systemPromptKey] != newValue {
                    Defaults[provider.systemPromptKey] = newValue
                }
            }
        )
    }

    private var isDefaultSystemPrompt: Bool {
        systemPromptText == provider.systemPromptKey.defaultValue
    }

    var body: some View {
        SettingsLightCanvas {
            SettingsLightSection("API 配置") {
                apiConfigurationSection
            }

            SettingsLightSection("并行模型") {
                ParallelModelsList(
                    providerID: provider.id,
                    primaryBaseURL: baseURLText,
                    defaultProviderKind: .anthropic,
                    fetchedModels: connectionManager.fetchedModels,
                    entries: parallelEntries,
                    metaService: metaService,
                    defaultModel: modelText
                )
            }

            SettingsLightSection("系统提示词 (System Prompt)") {
                Button("恢复默认") {
                    let defaultPrompt = provider.systemPromptKey.defaultValue
                    systemPromptText = defaultPrompt
                    Defaults[provider.systemPromptKey] = defaultPrompt
                }
                .font(.system(size: 11, weight: .medium))
                .buttonStyle(.borderless)
                .foregroundStyle(isDefaultSystemPrompt ? LightThemeTokens.textTertiary : LightThemeTokens.activePillText)
                .disabled(isDefaultSystemPrompt)
            } content: {
                TextEditor(text: systemPromptBinding)
                    .font(.system(size: 12, design: .monospaced))
                    .frame(minHeight: 88, maxHeight: 132)
                    .padding(6)
                    .background(LightThemeTokens.subtleSurface)
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .stroke(LightThemeTokens.cardBorder, lineWidth: 1)
                    )
                Text("使用 {targetLang} 作为目标语言占位符；留空时运行时将自动回退至内置默认翻译提示词。")
                    .font(.system(size: 11))
                    .foregroundStyle(LightThemeTokens.textSecondary)
            }

            if let url = URL(string: "https://console.anthropic.com/settings/keys") {
                SettingsLightCard(padding: 12) {
                    Link(destination: url) {
                        Label("Get API Key from Anthropic", systemImage: "arrow.up.right.square")
                            .font(.system(size: 12, weight: .medium))
                    }
                    .foregroundStyle(LightThemeTokens.activePillText)
                }
            }
        }
        .onChange(of: baseURLText) { _, newValue in
            if Defaults[provider.baseURLKey] != newValue {
                Defaults[provider.baseURLKey] = newValue
            }
            connectionManager.clearModels()
        }
        .onChange(of: apiKeyText) { _, _ in
            scheduleAPIKeyPersist()
        }
        .onChange(of: isAPIKeyFocused) { _, focused in
            if !focused {
                flushAPIKeyPersist()
            }
        }
        .onDisappear {
            flushAPIKeyPersist()
            connectionManager.cancelInFlight()
        }
        .onReceive(Defaults.publisher(provider.baseURLKey).map(\.newValue)) { newValue in
            if baseURLText != newValue { baseURLText = newValue }
        }
        .onReceive(Defaults.publisher(provider.modelKey).map(\.newValue)) { newValue in
            if modelText != newValue { modelText = newValue }
        }
        .onReceive(Defaults.publisher(provider.parallelEntriesKey).map(\.newValue)) { newValue in
            if parallelEntriesState != newValue { parallelEntriesState = newValue }
        }
        .onReceive(Defaults.publisher(provider.maxTokensKey).map(\.newValue)) { newValue in
            let text = String(newValue)
            if maxTokensText != text { maxTokensText = text }
        }
        .onReceive(Defaults.publisher(provider.systemPromptKey).map(\.newValue)) { newValue in
            if systemPromptText != newValue { systemPromptText = newValue }
        }
        .task(id: provider.id) {
            Task { await metaService.fetchIfNeeded() }
            if connectionManager.fetchedModels.isEmpty,
               provider.isConfigured,
               ProviderEndpointURL.normalizeBaseURL(baseURLText) != nil
            {
                await connectionManager.fetchModels(baseURL: baseURLText, apiKey: apiKeyText, silent: true)
            }
        }
    }

    // MARK: - Debounced API Key Persistence

    private func scheduleAPIKeyPersist() {
        apiKeyPersistTask?.cancel()
        guard apiKeyText != lastPersistedAPIKey else { return }
        let pendingValue = apiKeyText
        apiKeyPersistTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled, pendingValue != lastPersistedAPIKey else { return }
            lastPersistedAPIKey = pendingValue
            provider.setAPIKey(pendingValue)
            connectionManager.clearModels()
        }
    }

    private func flushAPIKeyPersist() {
        apiKeyPersistTask?.cancel()
        apiKeyPersistTask = nil
        guard apiKeyText != lastPersistedAPIKey else { return }
        lastPersistedAPIKey = apiKeyText
        provider.setAPIKey(apiKeyText)
        connectionManager.clearModels()
    }

    // MARK: - Sections

    @ViewBuilder
    private var apiConfigurationSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Base URL")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(LightThemeTokens.textPrimary)
                TextField("https://api.anthropic.com", text: $baseURLText)
                    .textFieldStyle(.roundedBorder)
            }

            VStack(alignment: .leading, spacing: 4) {
                Text("API Key")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(LightThemeTokens.textPrimary)
                SecureField("sk-ant-...", text: $apiKeyText)
                    .textFieldStyle(.roundedBorder)
                    .focused($isAPIKeyFocused)
                    .onSubmit {
                        flushAPIKeyPersist()
                    }
            }

            VStack(alignment: .leading, spacing: 4) {
                Text("Default Model")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(LightThemeTokens.textPrimary)
                HStack(spacing: 6) {
                    TextField("claude-sonnet-4-5-20250929", text: model)
                        .textFieldStyle(.roundedBorder)
                    AnthropicModelFetchAccessory(
                        connectionManager: connectionManager,
                        model: model,
                        baseURL: baseURLText,
                        apiKey: apiKeyText
                    )
                }
                if parallelEntriesState.isEmpty {
                    Text("当下方未添加并行模型时默认仅使用此模型。")
                        .font(.system(size: 11))
                        .foregroundStyle(LightThemeTokens.textSecondary)
                }
                if let error = connectionManager.modelFetchError {
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(LightThemeTokens.fallbackBannerText)
                        .font(.caption)
                        .lineLimit(2)
                }
            }

            VStack(alignment: .leading, spacing: 4) {
                Text("Max Tokens")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(LightThemeTokens.textPrimary)
                TextField("4096", text: $maxTokensText)
                    .textFieldStyle(.roundedBorder)
                    .onChange(of: maxTokensText) { _, newValue in
                        if let value = Int(newValue), value > 0, Defaults[provider.maxTokensKey] != value {
                            Defaults[provider.maxTokensKey] = value
                        }
                    }
                Text("Anthropic API requires max_tokens. Default: 4096.")
                    .font(.system(size: 11))
                    .foregroundStyle(LightThemeTokens.textSecondary)
            }

            HStack(spacing: 8) {
                Button {
                    Task {
                        await connectionManager.testConnection(
                            baseURL: baseURLText,
                            apiKey: apiKeyText,
                            model: model.wrappedValue
                        )
                    }
                } label: {
                    Label("Test Connection", systemImage: "bolt.horizontal")
                }
                .disabled(
                    ProviderEndpointURL.normalizeBaseURL(baseURLText) == nil
                        || model.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        || connectionManager.isTestingConnection
                )

                if connectionManager.isTestingConnection {
                    ProgressView()
                        .controlSize(.small)
                    Button {
                        connectionManager.cancelInFlight()
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(LightThemeTokens.textSecondary)
                    }
                    .buttonStyle(.borderless)
                    .help(String(localized: "取消测试"))
                }

                if let result = connectionManager.testResult {
                    switch result {
                    case let .success(latencyMs):
                        Label("Connection successful (\(latencyMs)ms)", systemImage: "checkmark.circle.fill")
                            .foregroundStyle(LightThemeTokens.toastCheckmark)
                            .font(.caption)
                    case let .failure(message):
                        Label(message, systemImage: "xmark.circle.fill")
                            .foregroundStyle(LightThemeTokens.errorText)
                            .font(.caption)
                            .fixedSize(horizontal: false, vertical: true)
                            .textSelection(.enabled)
                    }
                }
            }
        }
    }
}

// MARK: - Anthropic Model Fetch Accessory

private struct AnthropicModelFetchAccessory: View {
    let connectionManager: AnthropicConnectionManager
    @Binding var model: String
    let baseURL: String
    let apiKey: String

    var body: some View {
        if connectionManager.isFetchingModels {
            HStack(spacing: 4) {
                ProgressView()
                    .controlSize(.small)
                Button {
                    connectionManager.cancelInFlight()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(LightThemeTokens.textSecondary)
                }
                .buttonStyle(.borderless)
                .help(String(localized: "取消拉取"))
            }
        } else if !connectionManager.fetchedModels.isEmpty {
            HStack(spacing: 2) {
                Menu {
                    ForEach(connectionManager.fetchedModels, id: \.self) { id in
                        Button(id) { model = id }
                    }
                } label: {
                    Image(systemName: "chevron.down.circle")
                }
                .menuStyle(.borderlessButton)
                .fixedSize()

                Button {
                    Task { await connectionManager.fetchModels(baseURL: baseURL, apiKey: apiKey) }
                } label: {
                    Image(systemName: "arrow.clockwise.circle")
                }
                .buttonStyle(.borderless)
                .help("Refresh model list")
            }
        } else {
            Button {
                Task { await connectionManager.fetchModels(baseURL: baseURL, apiKey: apiKey) }
            } label: {
                Image(systemName: "arrow.clockwise.circle")
            }
            .buttonStyle(.borderless)
            .disabled(ProviderEndpointURL.normalizeBaseURL(baseURL) == nil)
            .help("Fetch available models")
        }
    }
}
