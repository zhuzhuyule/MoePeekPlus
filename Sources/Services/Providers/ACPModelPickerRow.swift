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

enum ACPModelPickerLogic: Sendable {
    /// Returns the selectable model list for a given ACP provider:
    /// Tier 1 uses persisted `session/new` catalog; Tier 2 uses official zero-token presets.
    static func candidateModels(
        for providerID: ACPProviderID,
        catalog: ACPModelCatalogCache
    ) -> [ACPModelInfo] {
        providerID.isNativeACP ? catalog.models : providerID.presetModels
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
        switch mode {
        case .providerSettings:
            if let currentID = cachedCatalog.trimmedCurrentModelId {
                let label = cachedCatalog.displayLabel(forModelID: currentID)
                return "跟随 CLI 默认（\(label)）"
            }
            return "跟随 CLI 默认"

        case .routingOverride:
            let configured = configuredProviderDefaultModel?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let effectiveDefault: String
            if !configured.isEmpty {
                effectiveDefault = configured
            } else if let currentID = cachedCatalog.trimmedCurrentModelId {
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
        let trimmed = currentModelID.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            return .followDefault
        }
        if availableModels.contains(where: { $0.id == trimmed }) {
            return .model(trimmed)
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

        if !catalog.isEmpty {
            if let updatedAt = catalog.updatedAt {
                let formatted = timeFormatter?(updatedAt) ?? formatTimeHHMM(updatedAt)
                return "已缓存 \(catalog.models.count) 个模型 · 上次刷新 \(formatted)"
            }
            return "已缓存 \(catalog.models.count) 个模型"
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
                if modelID != updated.modelID {
                    modelID = updated.modelID
                }
            }
        )
    }

    private var customTextBinding: Binding<String> {
        Binding(
            get: { modelID },
            set: { newValue in
                modelID = newValue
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
                            if modelID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                isCustomInputExpanded = false
                            }
                        }

                    Button("恢复默认") {
                        modelID = ""
                        isCustomInputExpanded = false
                    }
                    .controlSize(.small)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(LightThemeTokens.textSecondary)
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
                if catalog.isEmpty {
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
        self._catalog = State(initialValue: Defaults[provider.cachedModelCatalogKey])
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
                            try await provider.fetchModelCatalog()
                        },
                        onCatalogFetched: { fetched in
                            catalog = fetched
                        }
                    )
                }
            } : nil,
            onCancelFetch: {
                connectionManager.cancelModelFetch()
            }
        )
        .onReceive(Defaults.publisher(provider.cachedModelCatalogKey).map(\.newValue)) { newCatalog in
            if catalog != newCatalog {
                catalog = newCatalog
            }
        }
        .onReceive(Defaults.publisher(provider.modelKey).map(\.newValue)) { newDefault in
            if providerDefaultModel != newDefault {
                providerDefaultModel = newDefault
            }
        }
    }
}
