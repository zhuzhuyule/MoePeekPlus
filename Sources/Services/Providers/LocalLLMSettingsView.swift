import Defaults
import Foundation
import SwiftUI

/// Configuration that captures the differences between LM Studio and Ollama settings views.
struct LocalLLMSettingsConfig {
    let baseURLPlaceholder: String
    let serverCheckPath: String
    let providerName: String
    let downloadURL: String
    let downloadLabel: String
}

/// Single-flight connection & model-fetch manager for local LLM providers (Ollama, LM Studio).
/// Uses tracked tasks, monotonic generation tokens, and hard timeouts so rapid URL edits or
/// unreachable local servers can never wedge loading indicators.
@MainActor @Observable
final class LocalLLMConnectionManager {
    private let session: URLSession
    private let fetchTimeout: Duration
    private let testTimeout: Duration

    private var fetchTask: Task<Void, Never>?
    private var testTask: Task<Void, Never>?
    private var fetchToken: UInt64 = 0
    private var testToken: UInt64 = 0

    var availableModels: [String] = []
    var isFetchingModels = false
    var isTestingConnection = false
    var testResult: ConnectionTestResult?

    enum ConnectionTestResult: Equatable {
        case success(latencyMs: Int)
        case failure(message: String)
    }

    init(
        session: URLSession = connectionCheckURLSession,
        fetchTimeout: Duration = .seconds(12),
        testTimeout: Duration = .seconds(8)
    ) {
        self.session = session
        self.fetchTimeout = fetchTimeout
        self.testTimeout = testTimeout
    }

    func testConnection(baseURL: String, serverCheckPath: String) async {
        testTask?.cancel()
        testTask = nil
        testToken &+= 1
        let token = testToken

        guard let pingURL = ProviderEndpointURL.endpointURL(base: baseURL, path: serverCheckPath) else {
            isTestingConnection = false
            testResult = .failure(message: String(localized: "Please enter a valid Base URL"))
            return
        }

        isTestingConnection = true
        testResult = nil

        var request = URLRequest(url: pingURL)
        request.timeoutInterval = 5
        let finalRequest = request
        let session = self.session
        let timeout = self.testTimeout
        let start = ContinuousClock.now

        let task = Task { @MainActor [weak self] in
            defer {
                if let self, self.testToken == token {
                    self.isTestingConnection = false
                    self.testTask = nil
                }
            }

            do {
                let (_, response) = try await runWithHardTimeout(timeout) {
                    try await session.data(for: finalRequest)
                }
                try Task.checkCancellation()
                guard let self, self.testToken == token else { return }

                let elapsed = Int((ContinuousClock.now - start) / .milliseconds(1))
                if let http = response as? HTTPURLResponse, http.statusCode == 200 {
                    self.testResult = .success(latencyMs: elapsed)
                } else {
                    self.testResult = .failure(message: "Server returned non-200 status")
                }
            } catch is CancellationError {
                return
            } catch let urlError as URLError where urlError.code == .cancelled {
                return
            } catch {
                guard let self, self.testToken == token else { return }
                self.testResult = .failure(message: ProviderEndpointURL.formatConnectionError(error, targetURL: pingURL))
            }
        }

        testTask = task
        await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
    }

    func fetchModels(
        silent: Bool = false,
        fetcher: @escaping @Sendable () async throws -> [String],
        onAutoSelectFirst: ((String) -> Void)? = nil
    ) async {
        fetchTask?.cancel()
        fetchTask = nil
        fetchToken &+= 1
        let token = fetchToken

        isFetchingModels = true

        let timeout = self.fetchTimeout
        let task = Task { @MainActor [weak self] in
            defer {
                if let self, self.fetchToken == token {
                    self.isFetchingModels = false
                    self.fetchTask = nil
                }
            }

            do {
                let models = try await runWithHardTimeout(timeout) {
                    try await fetcher()
                }
                try Task.checkCancellation()
                guard let self, self.fetchToken == token else { return }

                self.availableModels = models
                if let first = models.first {
                    onAutoSelectFirst?(first)
                }
            } catch is CancellationError {
                return
            } catch let urlError as URLError where urlError.code == .cancelled {
                return
            } catch {
                guard let self, self.fetchToken == token else { return }
                if !silent {
                    self.testResult = .failure(message: error.localizedDescription)
                }
            }
        }

        fetchTask = task
        await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
    }

    func cancelInFlight() {
        fetchTask?.cancel()
        fetchTask = nil
        fetchToken &+= 1
        isFetchingModels = false

        testTask?.cancel()
        testTask = nil
        testToken &+= 1
        isTestingConnection = false
    }

    func clearModels() {
        cancelInFlight()
        availableModels = []
        testResult = nil
    }
}

/// Shared settings view for local LLM providers (LM Studio, Ollama).
/// Uses the unified light-theme card layout with API config, parallel models,
/// system prompt with reset, and a download link.
struct LocalLLMSettingsView: View {
    let config: LocalLLMSettingsConfig
    let providerID: String
    let baseURLKey: Defaults.Key<String>
    let modelKey: Defaults.Key<String>
    let enabledModelsKey: Defaults.Key<Set<String>>
    let parallelEntriesKey: Defaults.Key<[ParallelModelEntry]>
    let systemPromptKey: Defaults.Key<String>
    let supportsVisionKey: Defaults.Key<Bool>
    let fetchModelsFromProvider: @Sendable () async throws -> [String]

    @State private var connectionManager = LocalLLMConnectionManager()
    @State private var baseURLText: String
    @State private var modelText: String
    @State private var parallelEntriesState: [ParallelModelEntry]
    @State private var systemPromptText: String
    @State private var supportsVisionState: Bool
    private let metaService = ModelMetadataService.shared

    init(
        config: LocalLLMSettingsConfig,
        providerID: String,
        baseURLKey: Defaults.Key<String>,
        modelKey: Defaults.Key<String>,
        enabledModelsKey: Defaults.Key<Set<String>>,
        parallelEntriesKey: Defaults.Key<[ParallelModelEntry]>,
        systemPromptKey: Defaults.Key<String>,
        supportsVisionKey: Defaults.Key<Bool>? = nil,
        fetchModels: @escaping @Sendable () async throws -> [String]
    ) {
        let resolvedVisionKey = supportsVisionKey ?? VisionCapabilityChecker.supportsVisionKey(for: providerID)
        self.config = config
        self.providerID = providerID
        self.baseURLKey = baseURLKey
        self.modelKey = modelKey
        self.enabledModelsKey = enabledModelsKey
        self.parallelEntriesKey = parallelEntriesKey
        self.systemPromptKey = systemPromptKey
        self.supportsVisionKey = resolvedVisionKey
        self.fetchModelsFromProvider = fetchModels
        self._baseURLText = State(initialValue: Defaults[baseURLKey])
        self._modelText = State(initialValue: Defaults[modelKey])
        self._systemPromptText = State(initialValue: Defaults[systemPromptKey])
        self._supportsVisionState = State(initialValue: Defaults[resolvedVisionKey])

        let existing = Defaults[parallelEntriesKey]
        if existing.isEmpty, !Defaults[enabledModelsKey].isEmpty {
            let defaultModel = Defaults[modelKey].trimmingCharacters(in: .whitespacesAndNewlines)
            let migrated = Defaults[enabledModelsKey]
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty && $0 != defaultModel }
                .sorted()
                .map { ParallelModelEntry(modelID: $0, inheritPrimaryAPI: true, providerKind: .openAICompatible) }
            Defaults[parallelEntriesKey] = migrated
            Defaults[enabledModelsKey] = []
            self._parallelEntriesState = State(initialValue: migrated)
        } else {
            self._parallelEntriesState = State(initialValue: existing)
        }
    }

    private var model: Binding<String> {
        Binding(
            get: { modelText },
            set: { newValue in
                modelText = newValue
                if Defaults[modelKey] != newValue {
                    Defaults[modelKey] = newValue
                }
            }
        )
    }

    private var parallelEntries: Binding<[ParallelModelEntry]> {
        Binding(
            get: { parallelEntriesState },
            set: { newValue in
                parallelEntriesState = newValue
                Defaults[parallelEntriesKey] = newValue
                if !Defaults[enabledModelsKey].isEmpty {
                    Defaults[enabledModelsKey] = []
                }
            }
        )
    }

    private var systemPromptBinding: Binding<String> {
        Binding(
            get: { systemPromptText },
            set: { newValue in
                systemPromptText = newValue
                if Defaults[systemPromptKey] != newValue {
                    Defaults[systemPromptKey] = newValue
                }
            }
        )
    }

    private var supportsVisionBinding: Binding<Bool> {
        Binding(
            get: { supportsVisionState },
            set: { newValue in
                supportsVisionState = newValue
                if Defaults[supportsVisionKey] != newValue {
                    Defaults[supportsVisionKey] = newValue
                }
            }
        )
    }

    private var isDefaultSystemPrompt: Bool {
        systemPromptText == systemPromptKey.defaultValue
    }

    var body: some View {
        SettingsLightCanvas {
            SettingsLightSection("API 配置") {
                apiConfigurationSection
            }

            SettingsLightSection("并行模型") {
                ParallelModelsList(
                    providerID: providerID,
                    primaryBaseURL: baseURLText,
                    defaultProviderKind: .openAICompatible,
                    fetchedModels: connectionManager.availableModels,
                    entries: parallelEntries,
                    metaService: metaService,
                    defaultModel: modelText
                )

                if !parallelEntriesState.isEmpty {
                    Text("Running multiple local models in parallel requires sufficient VRAM. \(config.providerName) may swap models causing increased latency.")
                        .font(.system(size: 11))
                        .foregroundStyle(LightThemeTokens.fallbackBannerText)
                }
            }

            SettingsLightSection("系统提示词 (System Prompt)") {
                Button("恢复默认") {
                    let defaultPrompt = systemPromptKey.defaultValue
                    systemPromptText = defaultPrompt
                    Defaults[systemPromptKey] = defaultPrompt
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

            if let downloadURL = URL(string: config.downloadURL) {
                SettingsLightCard(padding: 12) {
                    Link(destination: downloadURL) {
                        Label(config.downloadLabel, systemImage: "arrow.up.right.square")
                            .font(.system(size: 12, weight: .medium))
                    }
                    .foregroundStyle(LightThemeTokens.activePillText)
                }
            }
        }
        .onChange(of: baseURLText) { _, newValue in
            if Defaults[baseURLKey] != newValue {
                Defaults[baseURLKey] = newValue
            }
            connectionManager.clearModels()
        }
        .onDisappear {
            connectionManager.cancelInFlight()
        }
        .onReceive(Defaults.publisher(baseURLKey).map(\.newValue)) { newValue in
            if baseURLText != newValue { baseURLText = newValue }
        }
        .onReceive(Defaults.publisher(modelKey).map(\.newValue)) { newValue in
            if modelText != newValue { modelText = newValue }
        }
        .onReceive(Defaults.publisher(parallelEntriesKey).map(\.newValue)) { newValue in
            if parallelEntriesState != newValue { parallelEntriesState = newValue }
        }
        .onReceive(Defaults.publisher(systemPromptKey).map(\.newValue)) { newValue in
            if systemPromptText != newValue { systemPromptText = newValue }
        }
        .onReceive(Defaults.publisher(supportsVisionKey).map(\.newValue)) { newValue in
            if supportsVisionState != newValue { supportsVisionState = newValue }
        }
        .task(id: providerID) {
            Task { await metaService.fetchIfNeeded() }
            if connectionManager.availableModels.isEmpty,
               ProviderEndpointURL.normalizeBaseURL(baseURLText) != nil
            {
                await connectionManager.fetchModels(
                    silent: true,
                    fetcher: fetchModelsFromProvider,
                    onAutoSelectFirst: { first in
                        if modelText.isEmpty {
                            model.wrappedValue = first
                        }
                    }
                )
            }
        }
    }

    // MARK: - Sections

    @ViewBuilder
    private var apiConfigurationSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Base URL")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(LightThemeTokens.textPrimary)
                TextField(config.baseURLPlaceholder, text: $baseURLText)
                    .textFieldStyle(.roundedBorder)
            }

            VStack(alignment: .leading, spacing: 4) {
                Text("Default Model")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(LightThemeTokens.textPrimary)
                HStack(spacing: 6) {
                    TextField("Model name", text: model)
                        .textFieldStyle(.roundedBorder)
                    localModelFetchAccessory
                }
                if parallelEntriesState.isEmpty {
                    Text("当下方未添加并行模型时默认仅使用此模型。")
                        .font(.system(size: 11))
                        .foregroundStyle(LightThemeTokens.textSecondary)
                }
            }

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

            HStack(spacing: 8) {
                Button {
                    Task {
                        await connectionManager.testConnection(
                            baseURL: baseURLText,
                            serverCheckPath: config.serverCheckPath
                        )
                    }
                } label: {
                    Label("Test Connection", systemImage: "bolt.horizontal")
                }
                .disabled(baseURLText.isEmpty || connectionManager.isTestingConnection)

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

    @ViewBuilder
    private var localModelFetchAccessory: some View {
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
        } else if !connectionManager.availableModels.isEmpty {
            HStack(spacing: 2) {
                Menu {
                    ForEach(connectionManager.availableModels, id: \.self) { id in
                        Button(id) { model.wrappedValue = id }
                    }
                } label: {
                    Image(systemName: "chevron.down.circle")
                }
                .menuStyle(.borderlessButton)
                .fixedSize()

                Button {
                    Task {
                        await connectionManager.fetchModels(
                            fetcher: fetchModelsFromProvider,
                            onAutoSelectFirst: { first in
                                if modelText.isEmpty {
                                    model.wrappedValue = first
                                }
                            }
                        )
                    }
                } label: {
                    Image(systemName: "arrow.clockwise.circle")
                }
                .buttonStyle(.borderless)
                .help("Refresh model list")
            }
        } else {
            Button {
                Task {
                    await connectionManager.fetchModels(
                        fetcher: fetchModelsFromProvider,
                        onAutoSelectFirst: { first in
                            if modelText.isEmpty {
                                model.wrappedValue = first
                            }
                        }
                    )
                }
            } label: {
                Image(systemName: "arrow.clockwise.circle")
            }
            .buttonStyle(.borderless)
            .disabled(baseURLText.isEmpty)
            .help("Fetch available models")
        }
    }
}
