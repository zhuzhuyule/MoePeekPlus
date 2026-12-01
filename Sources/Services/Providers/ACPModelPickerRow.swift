import Defaults
import SwiftUI

// MARK: - Picker Selection State Machine (Pure Logic, Unit-Testable)

enum ACPModelPickerSelection: Hashable, Sendable {
    case followDefault
    case model(String)
    case custom
}

enum ACPModelPickerMode: Equatable, Sendable {
    /// Service settings page (`Settings -> 服务商`): configures provider's own default model.
    case providerSettings
    /// Routing settings page (`Settings -> 模型路由`): overrides provider's model for one tier/slot.
    case routingOverride
}

struct ACPCustomModelInputResult: Equatable, Sendable {
    let committedModelID: String
    let validationError: String?
    let keepCustomExpanded: Bool
    let shouldCommit: Bool
}

struct ACPModelPickerTriggerDisplay: Equatable, Sendable {
    let title: String
    let badgeText: String?
    let isLocal: Bool
    let isCLIDefault: Bool
}

struct ACPModelTierSection: Identifiable, Equatable, Sendable {
    let tier: ACPModelCostTier
    let models: [ACPRankedModel]

    var id: ACPModelCostTier { tier }
}

enum ACPModelPickerLogic: Sendable {
    /// Returns the candidate model list for a provider:
    /// - Tier 1 (native ACP): sanitized cached `session/new` catalog models.
    /// - Tier 2 (`claude` / `codex`): zero-token official preset models.
    static func candidateModels(
        for providerID: ACPProviderID,
        catalog: ACPModelCatalogCache
    ) -> [ACPModelInfo] {
        if providerID.isNativeACP {
            return catalog.sanitized().models
        }
        return providerID.presetModels
    }

    /// Returns candidate models ranked using `acp-integration` v1.2.0 Free-First 4-tier dynamic rules.
    static func rankedCandidateModels(
        for providerID: ACPProviderID,
        catalog: ACPModelCatalogCache
    ) -> [ACPRankedModel] {
        let sanitized = catalog.sanitized()
        let models = candidateModels(for: providerID, catalog: sanitized)
        return rankRecommendedModels(models, cliDefaultModelId: sanitized.currentModelId)
    }

    /// Groups ranked models into non-empty tier sections ordered from Tier 1 (`.free`) to Tier 4 (`.advanced`).
    static func groupedSections(from ranked: [ACPRankedModel]) -> [ACPModelTierSection] {
        ACPModelCostTier.allCases.compactMap { tier in
            let matching = ranked.filter { $0.tier == tier }
            guard !matching.isEmpty else { return nil }
            return ACPModelTierSection(tier: tier, models: matching)
        }
    }

    /// Computes the display label for the "Follow CLI Default / Inherit Provider Default" first option.
    static func effectiveDefaultLabel(
        mode: ACPModelPickerMode,
        configuredProviderDefaultModel: String?,
        cachedCatalog: ACPModelCatalogCache
    ) -> String {
        let sanitizedCatalog = cachedCatalog.sanitized()
        let trimmedProviderDefault = configuredProviderDefaultModel?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let cliDefault = sanitizedCatalog.currentModelId?
            .trimmingCharacters(in: .whitespacesAndNewlines)

        switch mode {
        case .providerSettings:
            if let cliDefault, !cliDefault.isEmpty {
                let label = sanitizedCatalog.displayLabel(forModelID: cliDefault)
                return "跟随 CLI 默认（\(label)）"
            }
            return "跟随 CLI 默认"

        case .routingOverride:
            let effectiveDefault: String
            if let trimmedProviderDefault, !trimmedProviderDefault.isEmpty {
                effectiveDefault = trimmedProviderDefault
            } else if let cliDefault, !cliDefault.isEmpty {
                effectiveDefault = cliDefault
            } else {
                effectiveDefault = "CLI 默认"
            }
            return "留空使用该服务商默认模型（\(effectiveDefault)）"
        }
    }

    /// Resolves the active picker state so every value maps cleanly to default / catalog model / custom.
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

    /// Applies a picker selection change into `(modelID, forceCustomMode)`.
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

    /// Computes the trigger button title and optional badge for the current selection.
    static func triggerDisplay(
        selection: ACPModelPickerSelection,
        currentModelID: String,
        defaultLabel: String,
        rankedModels: [ACPRankedModel]
    ) -> ACPModelPickerTriggerDisplay {
        switch selection {
        case .followDefault:
            return ACPModelPickerTriggerDisplay(
                title: defaultLabel,
                badgeText: nil,
                isLocal: false,
                isCLIDefault: false
            )
        case let .model(id):
            if let ranked = rankedModels.first(where: { $0.id == id }) {
                return ACPModelPickerTriggerDisplay(
                    title: ranked.model.name,
                    badgeText: ranked.badgeText,
                    isLocal: ranked.isLocal,
                    isCLIDefault: ranked.isCLIDefault
                )
            }
            return ACPModelPickerTriggerDisplay(
                title: id,
                badgeText: nil,
                isLocal: false,
                isCLIDefault: false
            )
        case .custom:
            if currentModelID.isEmpty {
                return ACPModelPickerTriggerDisplay(
                    title: "自定义模型 ID…",
                    badgeText: nil,
                    isLocal: false,
                    isCLIDefault: false
                )
            }
            return ACPModelPickerTriggerDisplay(
                title: "自定义：\(currentModelID)",
                badgeText: nil,
                isLocal: false,
                isCLIDefault: false
            )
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
            return "内置常用模型预设（零 Token），支持搜索筛选或「自定义模型 ID…」手输任意模型"
        }

        let sanitizedCatalog = catalog.sanitized()
        if !sanitizedCatalog.isEmpty {
            let ranked = rankRecommendedModels(sanitizedCatalog.models, cliDefaultModelId: sanitizedCatalog.currentModelId)
            let freeCount = ranked.filter { $0.tier == .free }.count
            let freeSummary = freeCount > 0 ? "（含 \(freeCount) 个免费/本地）" : ""
            if let updatedAt = sanitizedCatalog.updatedAt {
                let formatted = timeFormatter?(updatedAt) ?? formatTimeHHMM(updatedAt)
                return "已缓存 \(sanitizedCatalog.models.count) 个模型\(freeSummary) · 上次刷新 \(formatted)"
            }
            return "已缓存 \(sanitizedCatalog.models.count) 个模型\(freeSummary)"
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

// MARK: - Reusable Pure Light-Theme Searchable Model Picker Row

/// Shared pure light-theme ACP model picker row used by both `ACPLocalAgentSettingsView`
/// and `ModelRoutingSettingsView`. Supports live search, Free/Local quick filtering,
/// and Free-First 4-tier grouped display (`acp-integration` v1.2.0).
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
    @State private var isPopoverPresented: Bool = false
    @State private var searchQuery: String = ""
    @State private var quickFilter: ACPModelQuickFilter = .all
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

    private var rankedModels: [ACPRankedModel] {
        ACPModelPickerLogic.rankedCandidateModels(for: providerID, catalog: catalog)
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

    private var triggerDisplay: ACPModelPickerTriggerDisplay {
        ACPModelPickerLogic.triggerDisplay(
            selection: activeSelection,
            currentModelID: modelID,
            defaultLabel: defaultOptionLabel,
            rankedModels: rankedModels
        )
    }

    private func applySelection(_ newSelection: ACPModelPickerSelection) {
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
                Button {
                    isPopoverPresented.toggle()
                } label: {
                    HStack(spacing: 6) {
                        Text(triggerDisplay.title)
                            .font(.system(size: 12.5, weight: .regular))
                            .foregroundStyle(LightThemeTokens.textPrimary)
                            .lineLimit(1)
                            .truncationMode(.middle)

                        if let badge = triggerDisplay.badgeText {
                            ACPModelBadgeView(
                                text: badge,
                                isLocal: triggerDisplay.isLocal,
                                isCLIDefault: triggerDisplay.isCLIDefault
                            )
                        }

                        Spacer(minLength: 4)

                        Image(systemName: "chevron.up.chevron.down")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(LightThemeTokens.textSecondary)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(LightThemeTokens.cardBackground)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .stroke(
                                isPopoverPresented
                                    ? LightThemeTokens.activePillBorder
                                    : LightThemeTokens.cardBorder,
                                lineWidth: LightThemeTokens.cardBorderWidth
                            )
                    )
                }
                .buttonStyle(.plain)
                .popover(isPresented: $isPopoverPresented, arrowEdge: .bottom) {
                    ACPModelPickerPopoverContent(
                        rankedModels: rankedModels,
                        defaultOptionLabel: defaultOptionLabel,
                        activeSelection: activeSelection,
                        searchQuery: $searchQuery,
                        quickFilter: $quickFilter,
                        onSelect: { selection in
                            applySelection(selection)
                            isPopoverPresented = false
                        }
                    )
                    .preferredColorScheme(.light)
                }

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
            isPopoverPresented = false
            searchQuery = ""
            quickFilter = .all
            customDraftText = modelID
            validationError = ACPModelIDValidator.validationErrorMessage(for: modelID)
        }
        .onChange(of: isPopoverPresented) { _, presented in
            if !presented {
                searchQuery = ""
            } else if rankedModels.allSatisfy({ $0.tier != .free }) {
                quickFilter = .all
            }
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

// MARK: - Pure Light-Theme Searchable Popover Content

private struct ACPModelBadgeView: View {
    let text: String
    let isLocal: Bool
    let isCLIDefault: Bool

    private var backgroundColor: Color {
        if isLocal {
            return LightThemeTokens.localCLIBadgeBackground
        }
        if isCLIDefault {
            return LightThemeTokens.activePillBackground
        }
        return LightThemeTokens.localBadgeBackground
    }

    private var foregroundColor: Color {
        if isLocal {
            return LightThemeTokens.localCLIBadgeText
        }
        if isCLIDefault {
            return LightThemeTokens.activePillText
        }
        return LightThemeTokens.localBadgeText
    }

    var body: some View {
        Text(text)
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(foregroundColor)
            .padding(.horizontal, 5)
            .padding(.vertical, 1.5)
            .background(
                Capsule(style: .continuous)
                    .fill(backgroundColor)
            )
    }
}

private struct ACPModelPickerPopoverContent: View {
    let rankedModels: [ACPRankedModel]
    let defaultOptionLabel: String
    let activeSelection: ACPModelPickerSelection
    @Binding var searchQuery: String
    @Binding var quickFilter: ACPModelQuickFilter
    let onSelect: (ACPModelPickerSelection) -> Void

    @State private var hoveredRowID: String?

    private var freeModelCount: Int {
        rankedModels.filter { $0.tier == .free }.count
    }

    private var effectiveQuickFilter: ACPModelQuickFilter {
        freeModelCount > 0 ? quickFilter : .all
    }

    private var filteredModels: [ACPRankedModel] {
        filterRankedModels(rankedModels, query: searchQuery, filter: effectiveQuickFilter)
    }

    private var groupedSections: [ACPModelTierSection] {
        ACPModelPickerLogic.groupedSections(from: filteredModels)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Search header
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(LightThemeTokens.textSecondary)

                TextField("搜索模型名、ID 或服务商前缀…", text: $searchQuery)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12.5))
                    .foregroundStyle(LightThemeTokens.textPrimary)
                    .autocorrectionDisabled()

                if !searchQuery.isEmpty {
                    Button {
                        searchQuery = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 12))
                            .foregroundStyle(LightThemeTokens.textTertiary)
                    }
                    .buttonStyle(.plain)
                    .help(String(localized: "清空搜索"))
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(LightThemeTokens.subtleSurface)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .stroke(LightThemeTokens.cardBorder, lineWidth: LightThemeTokens.cardBorderWidth)
            )
            .padding(.horizontal, 10)
            .padding(.top, 10)
            .padding(.bottom, 8)

            // Quick filter pills (shown whenever Free / Local models exist)
            if freeModelCount > 0 {
                HStack(spacing: 6) {
                    filterPill(
                        title: "全部 (\(rankedModels.count))",
                        isSelected: effectiveQuickFilter == .all
                    ) {
                        quickFilter = .all
                    }

                    filterPill(
                        title: "免费与本地 Free (\(freeModelCount))",
                        isSelected: effectiveQuickFilter == .freeAndLocal
                    ) {
                        quickFilter = .freeAndLocal
                    }

                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 10)
                .padding(.bottom, 8)
            }

            Divider()
                .overlay(LightThemeTokens.cardBorder)

            // Scrollable pinned default + 4-tier grouped list
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    defaultRowButton

                    if !groupedSections.isEmpty {
                        Divider()
                            .overlay(LightThemeTokens.cardBorder)
                            .padding(.vertical, 4)

                        ForEach(groupedSections) { section in
                            HStack(spacing: 4) {
                                Text(section.tier.sectionTitle)
                                    .font(.system(size: 10.5, weight: .semibold))
                                    .foregroundStyle(LightThemeTokens.textTertiary)
                                Text("(\(section.models.count))")
                                    .font(.system(size: 10))
                                    .foregroundStyle(LightThemeTokens.textTertiary)
                            }
                            .padding(.horizontal, 10)
                            .padding(.top, 6)
                            .padding(.bottom, 2)

                            ForEach(section.models) { item in
                                rankedModelRowButton(item)
                            }
                        }
                    } else if !searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        Text("未找到匹配「\(searchQuery)」的模型，可清空搜索或使用底部「自定义模型 ID…」")
                            .font(.system(size: 11.5))
                            .foregroundStyle(LightThemeTokens.textSecondary)
                            .multilineTextAlignment(.center)
                            .frame(maxWidth: .infinity)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 18)
                    } else if rankedModels.isEmpty {
                        Text("暂无已缓存模型，可点击刷新按钮拉取或使用底部「自定义模型 ID…」")
                            .font(.system(size: 11.5))
                            .foregroundStyle(LightThemeTokens.textSecondary)
                            .multilineTextAlignment(.center)
                            .frame(maxWidth: .infinity)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 18)
                    }
                }
                .padding(.horizontal, 6)
                .padding(.vertical, 6)
            }
            .frame(maxHeight: 248)

            Divider()
                .overlay(LightThemeTokens.cardBorder)

            // Footer: Custom Model ID entry
            Button {
                onSelect(.custom)
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: activeSelection == .custom ? "checkmark" : "pencil.line")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(
                            activeSelection == .custom
                                ? LightThemeTokens.activePillText
                                : LightThemeTokens.textSecondary
                        )
                        .frame(width: 14)

                    Text("自定义模型 ID…")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(LightThemeTokens.textPrimary)

                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .contentShape(Rectangle())
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(hoveredRowID == "__custom__" ? LightThemeTokens.subtleSurface : .clear)
                )
            }
            .buttonStyle(.plain)
            .padding(6)
            .onHover { hovering in
                hoveredRowID = hovering ? "__custom__" : (hoveredRowID == "__custom__" ? nil : hoveredRowID)
            }
        }
        .frame(width: 380)
        .background(LightThemeTokens.cardBackground)
    }

    private func filterPill(title: String, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 11, weight: isSelected ? .semibold : .medium))
                .foregroundStyle(isSelected ? LightThemeTokens.activePillText : LightThemeTokens.textSecondary)
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .background(
                    Capsule(style: .continuous)
                        .fill(isSelected ? LightThemeTokens.activePillBackground : LightThemeTokens.subtleSurface)
                )
                .overlay(
                    Capsule(style: .continuous)
                        .stroke(
                            isSelected ? LightThemeTokens.activePillBorder : LightThemeTokens.cardBorder,
                            lineWidth: LightThemeTokens.cardBorderWidth
                        )
                )
        }
        .buttonStyle(.plain)
    }

    private var defaultRowButton: some View {
        let isSelected = activeSelection == .followDefault
        let isHovered = hoveredRowID == "__default__"
        return Button {
            onSelect(.followDefault)
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "checkmark")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(LightThemeTokens.activePillText)
                    .opacity(isSelected ? 1 : 0)
                    .frame(width: 14)

                Text(defaultOptionLabel)
                    .font(.system(size: 12, weight: isSelected ? .semibold : .regular))
                    .foregroundStyle(isSelected ? LightThemeTokens.activePillText : LightThemeTokens.textPrimary)
                    .lineLimit(1)
                    .truncationMode(.middle)

                Spacer(minLength: 4)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .contentShape(Rectangle())
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(
                        isSelected
                            ? LightThemeTokens.activePillBackground
                            : (isHovered ? LightThemeTokens.subtleSurface : .clear)
                    )
            )
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            hoveredRowID = hovering ? "__default__" : (hoveredRowID == "__default__" ? nil : hoveredRowID)
        }
    }

    private func rankedModelRowButton(_ item: ACPRankedModel) -> some View {
        let isSelected = activeSelection == .model(item.id)
        let isHovered = hoveredRowID == item.id
        return Button {
            onSelect(.model(item.id))
        } label: {
            HStack(alignment: .center, spacing: 6) {
                Image(systemName: "checkmark")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(LightThemeTokens.activePillText)
                    .opacity(isSelected ? 1 : 0)
                    .frame(width: 14)

                VStack(alignment: .leading, spacing: 1.5) {
                    HStack(spacing: 6) {
                        Text(item.model.name)
                            .font(.system(size: 12, weight: isSelected ? .semibold : .regular))
                            .foregroundStyle(
                                isSelected ? LightThemeTokens.activePillText : LightThemeTokens.textPrimary
                            )
                            .lineLimit(1)
                            .truncationMode(.middle)

                        if let badge = item.badgeText {
                            ACPModelBadgeView(
                                text: badge,
                                isLocal: item.isLocal,
                                isCLIDefault: item.isCLIDefault
                            )
                        }
                    }

                    if item.model.name != item.model.id {
                        Text(item.model.id)
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundStyle(LightThemeTokens.textSecondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }

                Spacer(minLength: 4)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5.5)
            .contentShape(Rectangle())
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(
                        isSelected
                            ? LightThemeTokens.activePillBackground
                            : (isHovered ? LightThemeTokens.subtleSurface : .clear)
                    )
            )
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            hoveredRowID = hovering ? item.id : (hoveredRowID == item.id ? nil : hoveredRowID)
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
