import Defaults
import SwiftUI

/// Reusable OpenAI-compatible provider settings.
/// - `compact: false` (default): renders the unified light-theme card layout with API config,
///   parallel models (inherit/override), system prompt with reset, and optional guide link.
/// - `compact: true`: renders only the API configuration fields VStack (used in onboarding).
struct OpenAIConfigFields: View {
    let provider: OpenAICompatibleProvider
    var compact: Bool = false

    @State private var connectionManager: OpenAIConnectionManager
    @State private var activeProvider: OpenAICompatibleProvider
    @State private var baseURLText: String
    @State private var apiKeyText: String
    @State private var lastPersistedAPIKey: String
    @State private var apiKeyPersistTask: Task<Void, Never>?
    @FocusState private var isAPIKeyFocused: Bool
    @State private var modelText: String
    @State private var parallelEntriesState: [ParallelModelEntry]
    @State private var systemPromptText: String
    @State private var supportsVisionState: Bool
    private let metaService = ModelMetadataService.shared

    init(provider: OpenAICompatibleProvider, compact: Bool = false) {
        self.provider = provider
        self.compact = compact
        let storedKey = provider.rawAPIKey
        let initialEntries = provider.migrateLegacyParallelModelsIfNeeded()
        self._connectionManager = State(initialValue: OpenAIConnectionManager())
        self._activeProvider = State(initialValue: provider)
        self._baseURLText = State(initialValue: Defaults[provider.baseURLKey])
        self._apiKeyText = State(initialValue: storedKey)
        self._lastPersistedAPIKey = State(initialValue: storedKey)
        self._modelText = State(initialValue: Defaults[provider.modelKey])
        self._parallelEntriesState = State(initialValue: initialEntries)
        self._systemPromptText = State(initialValue: Defaults[provider.systemPromptKey])
        self._supportsVisionState = State(initialValue: Defaults[provider.supportsVisionKey])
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

    private var supportsVisionBinding: Binding<Bool> {
        Binding(
            get: { supportsVisionState },
            set: { newValue in
                supportsVisionState = newValue
                if Defaults[provider.supportsVisionKey] != newValue {
                    Defaults[provider.supportsVisionKey] = newValue
                }
                if provider.isCustom {
                    var defs = Defaults[.customProviders]
                    if let idx = defs.firstIndex(where: { $0.id == provider.id }),
                       defs[idx].supportsVision != newValue
                    {
                        defs[idx].supportsVision = newValue
                        Defaults[.customProviders] = defs
                    }
                }
            }
        )
    }

    private var isDefaultSystemPrompt: Bool {
        systemPromptText == provider.systemPromptKey.defaultValue
    }

    /// Chat-like model IDs to keep; filters out embedding, audio, image, moderation models.
    private static let excludedPrefixes = ["embedding", "text-embedding", "whisper", "dall-e", "tts", "davinci", "babbage"]
    private static let excludedSuffixes = ["-embedding", "-search", "-similarity"]

    private var filteredModels: [String] {
        connectionManager.fetchedModels.filter { id in
            let lower = id.lowercased()
            let excluded = Self.excludedPrefixes.contains { lower.hasPrefix($0) }
                || Self.excludedSuffixes.contains { lower.hasSuffix($0) }
                || lower.contains("embed")
                || lower.contains("moderation")
            return !excluded
        }
    }

    var body: some View {
        Group {
            if compact {
                apiConfigurationSection
            } else {
                SettingsLightCanvas {
                    SettingsLightSection("API 配置") {
                        apiConfigurationSection
                    }

                    SettingsLightSection("并行模型") {
                        ParallelModelsList(
                            providerID: provider.id,
                            primaryBaseURL: baseURLText,
                            defaultProviderKind: .openAICompatible,
                            fetchedModels: filteredModels,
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

                    if let urlString = provider.guideURL, let url = URL(string: urlString) {
                        SettingsLightCard(padding: 12) {
                            Link(destination: url) {
                                Label("Get API Key from \(provider.displayName)", systemImage: "arrow.up.right.square")
                                    .font(.system(size: 12, weight: .medium))
                            }
                            .foregroundStyle(LightThemeTokens.activePillText)
                        }
                    }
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
                flushAPIKeyPersist(for: activeProvider)
            }
        }
        .onChange(of: provider.id) { _, _ in
            flushAPIKeyPersist(for: activeProvider)
            activeProvider = provider
            connectionManager.cancelInFlight()
            let storedKey = provider.rawAPIKey
            lastPersistedAPIKey = storedKey
            if apiKeyText != storedKey { apiKeyText = storedKey }
            let storedBaseURL = Defaults[provider.baseURLKey]
            if baseURLText != storedBaseURL { baseURLText = storedBaseURL }
            let storedModel = Defaults[provider.modelKey]
            if modelText != storedModel { modelText = storedModel }
            parallelEntriesState = provider.migrateLegacyParallelModelsIfNeeded()
            let storedPrompt = Defaults[provider.systemPromptKey]
            if systemPromptText != storedPrompt { systemPromptText = storedPrompt }
            let storedVision = Defaults[provider.supportsVisionKey]
            if supportsVisionState != storedVision { supportsVisionState = storedVision }
        }
        .onDisappear {
            flushAPIKeyPersist(for: activeProvider)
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
        .onReceive(Defaults.publisher(provider.systemPromptKey).map(\.newValue)) { newValue in
            if systemPromptText != newValue { systemPromptText = newValue }
        }
        .onReceive(Defaults.publisher(provider.supportsVisionKey).map(\.newValue)) { newValue in
            if supportsVisionState != newValue { supportsVisionState = newValue }
        }
        .task(id: provider.id) {
            guard !compact else { return }
            Task { await metaService.fetchIfNeeded() }
            if connectionManager.fetchedModels.isEmpty,
               provider.isConfigured,
               ProviderEndpointURL.normalizeBaseURL(baseURLText) != nil
            {
                await connectionManager.fetchModels(
                    baseURL: baseURLText,
                    apiKey: apiKeyText,
                    extraHeaders: provider.extraHeaders,
                    silent: true
                )
            }
        }
    }

    // MARK: - Debounced API Key Persistence

    private func scheduleAPIKeyPersist() {
        apiKeyPersistTask?.cancel()
        guard apiKeyText != lastPersistedAPIKey else { return }
        let pendingValue = apiKeyText
        let targetProvider = activeProvider
        apiKeyPersistTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled else { return }
            guard pendingValue != lastPersistedAPIKey, targetProvider.id == activeProvider.id else { return }
            lastPersistedAPIKey = pendingValue
            targetProvider.setAPIKey(pendingValue)
            connectionManager.clearModels()
        }
    }

    private func flushAPIKeyPersist(for targetProvider: OpenAICompatibleProvider) {
        apiKeyPersistTask?.cancel()
        apiKeyPersistTask = nil
        guard apiKeyText != lastPersistedAPIKey else { return }
        lastPersistedAPIKey = apiKeyText
        targetProvider.setAPIKey(apiKeyText)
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
                TextField(provider.baseURLKey.defaultValue, text: $baseURLText)
                    .textFieldStyle(.roundedBorder)
            }

            VStack(alignment: .leading, spacing: 4) {
                Text("API Key")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(LightThemeTokens.textPrimary)
                SecureField("sk-...", text: $apiKeyText)
                    .textFieldStyle(.roundedBorder)
                    .focused($isAPIKeyFocused)
                    .onSubmit {
                        flushAPIKeyPersist(for: activeProvider)
                    }
            }

            VStack(alignment: .leading, spacing: 4) {
                Text("Default Model")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(LightThemeTokens.textPrimary)
                HStack(spacing: 6) {
                    TextField(provider.modelKey.defaultValue, text: model)
                        .textFieldStyle(.roundedBorder)

                    ModelFetchAccessory(
                        connectionManager: connectionManager,
                        model: model,
                        baseURL: baseURLText,
                        apiKey: apiKeyText,
                        extraHeaders: provider.extraHeaders
                    )
                }
                if !compact, parallelEntriesState.isEmpty {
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

            if !compact {
                VStack(alignment: .leading, spacing: 4) {
                    Toggle("支持视觉识图（VLM）", isOn: supportsVisionBinding)
                        .toggleStyle(.switch)
                        .controlSize(.small)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(LightThemeTokens.textPrimary)
                    Text("适用于网关别名或自定义多模态模型；关闭时按模型名自动识别。")
                        .font(.system(size: 11))
                        .foregroundStyle(LightThemeTokens.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            ConnectionTestView(
                connectionManager: connectionManager,
                baseURL: baseURLText,
                apiKey: apiKeyText,
                model: model.wrappedValue,
                extraHeaders: provider.extraHeaders
            )
        }
    }
}

// MARK: - Model Checkbox Row

struct ModelCheckboxRow: View {
    let modelID: String
    let isEnabled: Bool
    let isUnknown: Bool
    let isDisabled: Bool
    var isDefault: Bool = false
    var metaMatch: ModelMetadataService.MetaMatch? = nil
    let onToggle: () -> Void

    var body: some View {
        Button(action: onToggle) {
            HStack(spacing: 6) {
                if isDefault {
                    Image(systemName: "checkmark.square.fill")
                        .foregroundStyle(LightThemeTokens.textSecondary)
                } else {
                    Image(systemName: isEnabled ? "checkmark.square.fill" : "square")
                        .foregroundStyle(isEnabled ? LightThemeTokens.activePillText : LightThemeTokens.textSecondary)
                }
                Text(modelID)
                    .font(.system(size: 12))
                    .foregroundStyle(LightThemeTokens.textPrimary)
                    .lineLimit(1)
                if isDefault {
                    Text("(default)")
                        .font(.caption2)
                        .foregroundStyle(LightThemeTokens.textSecondary)
                    Image(systemName: "lock.fill")
                        .font(.caption2)
                        .foregroundStyle(LightThemeTokens.textSecondary)
                }
                if isUnknown && metaMatch == nil && !isDefault {
                    Text("(unknown)")
                        .font(.caption2)
                        .foregroundStyle(LightThemeTokens.fallbackBannerText)
                }
                Spacer()
                if let match = metaMatch {
                    ModelCapabilityBadges(match: match)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(isDisabled || isDefault)
        .opacity(isDisabled ? 0.5 : 1)
        .padding(.vertical, 3)
        .padding(.horizontal, 4)
    }
}

// MARK: - Model Capability Badges

private struct ModelCapabilityBadges: View {
    let match: ModelMetadataService.MetaMatch

    private var meta: ModelMetadataService.ModelMeta { match.meta }
    private var isApproximate: Bool { match.matchKind == .approximate }

    var body: some View {
        HStack(spacing: 4) {
            if let ctx = meta.contextWindow {
                Text(formatContext(ctx))
                    .font(.caption2)
                    .foregroundStyle(LightThemeTokens.textSecondary)
            }
            if meta.toolCall {
                Image(systemName: "hammer")
                    .font(.caption2)
                    .foregroundStyle(LightThemeTokens.textSecondary)
                    .help(LocalizedStringKey("Supports tool calling"))
            }
            if meta.reasoning {
                Image(systemName: "brain")
                    .font(.caption2)
                    .foregroundStyle(LightThemeTokens.textSecondary)
                    .help(LocalizedStringKey("Supports reasoning / chain-of-thought"))
            }
            if isApproximate {
                Image(systemName: "questionmark.circle")
                    .font(.caption2)
                    .foregroundStyle(LightThemeTokens.fallbackBannerText)
                    .help(LocalizedStringKey("Capability info based on approximate match and may be inaccurate"))
            }
        }
        .opacity(isApproximate ? 0.6 : 1)
    }

    private func formatContext(_ tokens: Int) -> String {
        if tokens >= 1_000_000 {
            return tokens % 1_000_000 == 0
                ? "\(tokens / 1_000_000)M"
                : String(format: "%.1fM", Double(tokens) / 1_000_000)
        }
        if tokens >= 1_000 { return "\(tokens / 1_000)K" }
        return "\(tokens)"
    }
}
