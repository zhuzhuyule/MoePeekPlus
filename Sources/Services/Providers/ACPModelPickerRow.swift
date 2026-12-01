import Defaults
import SwiftUI

// MARK: - Pure Selection State Machine (Unit-Testable)

enum ACPModelPickerSelection: Hashable, Sendable {
    case followDefault
    case model(String)
    case custom
}

enum ACPModelPickerMode: Equatable, Sendable {
    /// Provider settings page (`ACPLocalAgentSettingsView`).
    case providerSettings
    /// Model routing override row (`ModelRoutingSettingsView`).
    case routingOverride
}

struct ACPCustomModelInputResult: Equatable, Sendable {
    let committedModelID: String
    let validationError: String?
    let keepCustomExpanded: Bool
    let shouldCommit: Bool
}

enum ACPModelPickerLogic: Sendable {
    /// Returns the selectable model list for a given ACP provider:
    /// Tier 1 uses persisted `session/new` catalog; Tier 2 uses official zero-token presets.
    static func candidateModels(
        for providerID: ACPProviderID,
        catalog: ACPModelCatalogCache
    ) -> [ACPModelInfo] {
        providerID.isNativeACP ? catalog.sanitized().models : providerID.presetModels
    }

    /// Computes the top default item label for the model picker.
    /// - `.providerSettings`: `"跟随 CLI 默认"` or `"跟随 CLI 默认（<label>）"` when `currentModelId` is cached.
    /// - `.routingOverride`: `"留空使用该服务商默认模型（<effectiveDefault>）"` with priority:
    ///   provider settings default model > cached CLI `currentModelId` > `"CLI 默认"`.
    static func effectiveDefaultLabel(
        mode: ACPModelPickerMode,
        configuredProviderDefaultModel: String?,
        cachedCatalog: ACPModelCatalogCache
    ) -> String {
        let sanitizedCatalog = cachedCatalog.sanitized()
        switch mode {
        case .providerSettings:
            if let currentID = sanitizedCatalog.trimmedCurrentModelId {
                let label = sanitizedCatalog.displayLabel(forModelID: currentID)
                return "跟随 CLI 默认（\(label)）"
            }
            return "跟随 CLI 默认"

        case .routingOverride:
            let configured = configuredProviderDefaultModel?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let effectiveDefault: String
            if !configured.isEmpty {
                effectiveDefault = configured
            } else if let currentID = sanitizedCatalog.trimmedCurrentModelId {
                effectiveDefault = currentID
            } else {
                effectiveDefault = "CLI 默认"
            }
            return "留空使用该服务商默认模型（\(effectiveDefault)）"
        }
    }

    /// Resolves the active `Picker` tag so every value is guaranteed to match an existing menu tag
    /// (zero SwiftUI invalid-tag runtime warnings).
    static func resolveSelection(
        currentModelID: String,
        availableModels: [ACPModelInfo],
        forceCustomMode: Bool
    ) -> ACPModelPickerSelection {
        if forceCustomMode {
            return .custom
        }
        if currentModelID.isEmpty {
            return .followDefault
        }
        if availableModels.contains(where: { $0.id == currentModelID }) {
            return .model(currentModelID)
        }
        return .custom
    }

    /// Applies a picker menu selection change into `(modelID, forceCustomMode)`.
    static func applySelection(
        _ newSelection: ACPModelPickerSelection,
        currentModelID: String
    ) -> (modelID: String, forceCustomMode: Bool) {
        switch newSelection {
        case .followDefault:
            return ("", false)
        case let .model(id):
            return (id, false)
        case .custom:
            return (currentModelID, true)
        }
    }

    /// Processes a user keystroke inside the custom model ID text field:
    /// - Always keeps custom input expanded while editing (`keepCustomExpanded == true`) so clearing
    ///   text or matching an existing preset prefix never collapses the field mid-edit (P35-P2-01).
    /// - Validates against `ACPModelIDValidator`; invalid values surface an inline error and NEVER
    ///   overwrite `committedModelID` / `Defaults` (P35-P1-05).
    static func processCustomInput(
        _ rawInput: String,
        committedModelID: String
    ) -> ACPCustomModelInputResult {
        if rawInput.isEmpty {
            return ACPCustomModelInputResult(
                committedModelID: "",
                validationError: nil,
                keepCustomExpanded: true,
                shouldCommit: true
            )
        }
        if ACPModelIDValidator.isValid(rawInput) {
            return ACPCustomModelInputResult(
                committedModelID: rawInput,
                validationError: nil,
                keepCustomExpanded: true,
                shouldCommit: true
            )
        }
        return ACPCustomModelInputResult(
            committedModelID: committedModelID,
            validationError: ACPModelIDValidator.validationErrorMessage(for: rawInput),
            keepCustomExpanded: true,
            shouldCommit: false
        )
    }

    static func pickerOptionLabel(for model: ACPModelInfo) -> String {
        model.pickerDisplayLabel
    }

    static func cacheMetadataText(
        providerID: ACPProviderID,
        catalog: ACPModelCatalogCache,
        isFetching: Bool,
        timeFormatter: ((Date) -> String)? = nil
    ) -> String {
        guard providerID.isNativeACP else {
            return "内置常用模型预设（零 Token），可选择「自定义模型 ID…」手输任意模型"
        }

        let sanitizedCatalog = catalog.sanitized()
        if !sanitizedCatalog.isEmpty {
            if let updatedAt = sanitizedCatalog.updatedAt {
                let formatted = timeFormatter?(updatedAt) ?? formatTimeHHMM(updatedAt)
                return "已缓存 \(sanitizedCatalog.models.count) 个模型 · 上次刷新 \(formatted)"
            }
            return "已缓存 \(sanitizedCatalog.models.count) 个模型"
        }

        if isFetching {
            return "正在拉取模型列表（零 Token）…"
        }

        return "尚未拉取模型列表"
    }

    private static func formatTimeHHMM(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm"
        return formatter.string(from: date)
    }
}

// MARK: - Reusable Pure Light-Theme Model Picker Row

/// Shared pure light-theme ACP model picker row used by both `ACPLocalAgentSettingsView`
/// and `ModelRoutingSettingsView`.
struct ACPModelPickerRow: View {
    let providerID: ACPProviderID
    let mode: ACPModelPickerMode
    @Binding var modelID: String
    let catalog: ACPModelCatalogCache
    var configuredProviderDefaultModel: String? = nil
    var isFetching: Bool = false
    var fetchError: String? = nil
    var onRefresh: (() -> Void)? = nil
    var onCancelFetch: (() -> Void)? = nil

    @State private var isCustomInputExpanded: Bool = false
    @State private var customDraftText: String
    @State private var validationError: String?

    init(
        providerID: ACPProviderID,
        mode: ACPModelPickerMode,
        modelID: Binding<String>,
        catalog: ACPModelCatalogCache,
        configuredProviderDefaultModel: String? = nil,
        isFetching: Bool = false,
        fetchError: String? = nil,
        onRefresh: (() -> Void)? = nil,
        onCancelFetch: (() -> Void)? = nil
    ) {
        self.providerID = providerID
        self.mode = mode
        self._modelID = modelID
        self.catalog = catalog
        self.configuredProviderDefaultModel = configuredProviderDefaultModel
        self.isFetching = isFetching
        self.fetchError = fetchError
        self.onRefresh = onRefresh
        self.onCancelFetch = onCancelFetch

        let initialValue = modelID.wrappedValue
        self._customDraftText = State(initialValue: initialValue)
        self._validationError = State(initialValue: ACPModelIDValidator.validationErrorMessage(for: initialValue))
    }

    private var candidateModels: [ACPModelInfo] {
        ACPModelPickerLogic.candidateModels(for: providerID, catalog: catalog)
    }

    private var defaultOptionLabel: String {
        ACPModelPickerLogic.effectiveDefaultLabel(
            mode: mode,
            configuredProviderDefaultModel: configuredProviderDefaultModel,
            cachedCatalog: catalog
        )
    }

    private var activeSelection: ACPModelPickerSelection {
        ACPModelPickerLogic.resolveSelection(
            currentModelID: modelID,
            availableModels: candidateModels,
            forceCustomMode: isCustomInputExpanded
        )
    }

    private var pickerSelectionBinding: Binding<ACPModelPickerSelection> {
        Binding(
            get: { activeSelection },
            set: { newSelection in
                let updated = ACPModelPickerLogic.applySelection(newSelection, currentModelID: modelID)
                isCustomInputExpanded = updated.forceCustomMode
                switch newSelection {
                case .followDefault:
                    customDraftText = ""
                    validationError = nil
                    if modelID != "" { modelID = "" }
                case let .model(id):
                    customDraftText = id
                    validationError = nil
                    if modelID != id { modelID = id }
                case .custom:
                    customDraftText = modelID
                    validationError = ACPModelIDValidator.validationErrorMessage(for: modelID)
                }
            }
        )
    }

    private var customTextBinding: Binding<String> {
        Binding(
            get: { customDraftText },
            set: { newValue in
                customDraftText = newValue
                let outcome = ACPModelPickerLogic.processCustomInput(newValue, committedModelID: modelID)
                isCustomInputExpanded = outcome.keepCustomExpanded
                validationError = outcome.validationError
                if outcome.shouldCommit, modelID != outcome.committedModelID {
                    modelID = outcome.committedModelID
                }
            }
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Picker("模型选择", selection: pickerSelectionBinding) {
                    Text(defaultOptionLabel)
                        .tag(ACPModelPickerSelection.followDefault)

                    if !candidateModels.isEmpty {
                        Divider()
                        ForEach(candidateModels) { model in
                            Text(ACPModelPickerLogic.pickerOptionLabel(for: model))
                                .tag(ACPModelPickerSelection.model(model.id))
                        }
                    }

                    Divider()
                    Text("自定义模型 ID…")
                        .tag(ACPModelPickerSelection.custom)
                }
                .labelsHidden()
                .frame(maxWidth: .infinity, alignment: .leading)

                if providerID.isNativeACP {
                    tier1RefreshAccessory
                }
            }

            if activeSelection == .custom {
                HStack(spacing: 6) {
                    TextField("输入自定义模型 ID（留空回退默认）", text: customTextBinding)
                        .textFieldStyle(.roundedBorder)
                        .autocorrectionDisabled()
                        .onSubmit {
                            if customDraftText.isEmpty {
                                isCustomInputExpanded = false
                                validationError = nil
                            }
                        }

                    Button("恢复默认") {
                        modelID = ""
                        customDraftText = ""
                        validationError = nil
                        isCustomInputExpanded = false
                    }
                    .controlSize(.small)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(LightThemeTokens.textSecondary)
                }

                if let validationError {
                    Text(validationError)
                        .font(.system(size: 11))
                        .foregroundStyle(LightThemeTokens.errorText)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Text(
                ACPModelPickerLogic.cacheMetadataText(
                    providerID: providerID,
                    catalog: catalog,
                    isFetching: isFetching
                )
            )
            .font(.system(size: 11))
            .foregroundStyle(LightThemeTokens.textSecondary)
            .fixedSize(horizontal: false, vertical: true)

            if let fetchError, !fetchError.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Text(ACPErrorSanitizer.sanitize(fetchError))
                    .font(.system(size: 11))
                    .foregroundStyle(LightThemeTokens.errorText)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .onChange(of: providerID) { _, _ in
            isCustomInputExpanded = false
            customDraftText = modelID
            validationError = ACPModelIDValidator.validationErrorMessage(for: modelID)
        }
        .onChange(of: modelID) { _, newValue in
            if validationError == nil && customDraftText != newValue {
                customDraftText = newValue
            }
        }
    }

    @ViewBuilder
    private var tier1RefreshAccessory: some View {
        if isFetching {
            HStack(spacing: 6) {
                ProgressView()
                    .controlSize(.small)
                Button("取消") {
                    onCancelFetch?()
                }
                .controlSize(.small)
            }
        } else if let onRefresh {
            switch mode {
            case .providerSettings:
                Button {
                    onRefresh()
                } label: {
                    Label("刷新模型列表", systemImage: "arrow.clockwise")
                        .font(.system(size: 11.5, weight: .medium))
                }
                .controlSize(.small)
                .help(String(localized: "通过 ACP session/new 刷新可用模型列表（零 Token）"))

            case .routingOverride:
                if catalog.sanitized().isEmpty {
                    Button {
                        onRefresh()
                    } label: {
                        Label("拉取模型", systemImage: "arrow.clockwise")
                            .font(.system(size: 11.5, weight: .medium))
                    }
                    .controlSize(.small)
                    .help(String(localized: "通过 ACP session/new 拉取可用模型列表（零 Token）"))
                } else {
                    Button {
                        onRefresh()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 11.5, weight: .medium))
                    }
                    .controlSize(.small)
                    .help(String(localized: "刷新可用模型列表（零 Token）"))
                }
            }
        }
    }
}

// MARK: - Reactive Routing Adapter

/// Reactive adapter connecting an `ACPLocalAgentProvider`'s persisted catalog & default model
/// to `ACPModelPickerRow` inside `ModelRoutingSettingsView`.
struct ACPRoutingModelPickerView: View {
    let provider: ACPLocalAgentProvider
    @Binding var modelOverride: String
    let connectionManager: ACPLocalAgentConnectionManager

    @State private var catalog: ACPModelCatalogCache
    @State private var providerDefaultModel: String

    init(
        provider: ACPLocalAgentProvider,
        modelOverride: Binding<String>,
        connectionManager: ACPLocalAgentConnectionManager
    ) {
        self.provider = provider
        self._modelOverride = modelOverride
        self.connectionManager = connectionManager
        let initialCatalog = Defaults[provider.cachedModelCatalogKey].sanitized()
        self._catalog = State(initialValue: initialCatalog)
        self._providerDefaultModel = State(initialValue: Defaults[provider.modelKey])
    }

    var body: some View {
        ACPModelPickerRow(
            providerID: provider.acpProviderID,
            mode: .routingOverride,
            modelID: $modelOverride,
            catalog: catalog,
            configuredProviderDefaultModel: providerDefaultModel,
            isFetching: connectionManager.isFetchingModels,
            fetchError: connectionManager.modelFetchError,
            onRefresh: provider.acpProviderID.isNativeACP ? {
                Task {
                    await connectionManager.fetchModelCatalog(
                        runner: {
                            try await provider.fetchModelCatalog(persistToDefaults: false)
                        },
                        onCatalogFetched: { fetched in
                            provider.saveModelCatalog(fetched)
                            catalog = fetched
                        }
                    )
                }
            } : nil,
            onCancelFetch: {
                connectionManager.cancelModelFetch()
            }
        )
        .onAppear {
            let current = Defaults[provider.cachedModelCatalogKey].sanitized()
            if catalog != current {
                catalog = current
            }
            if connectionManager.modelCatalog.isEmpty && !current.isEmpty {
                connectionManager.modelCatalog = current
                if provider.acpProviderID.isNativeACP {
                    connectionManager.availableModels = current.models.map(\.id)
                }
            }
        }
        .onReceive(Defaults.publisher(provider.cachedModelCatalogKey).map(\.newValue)) { newCatalog in
            let sanitized = newCatalog.sanitized()
            if catalog != sanitized {
                catalog = sanitized
                connectionManager.modelCatalog = sanitized
                if provider.acpProviderID.isNativeACP {
                    connectionManager.availableModels = sanitized.models.map(\.id)
                }
            }
        }
        .onReceive(Defaults.publisher(provider.modelKey).map(\.newValue)) { newDefault in
            if providerDefaultModel != newDefault {
                providerDefaultModel = newDefault
            }
        }
    }
}
