import SwiftUI

/// Reusable parallel model configuration panel with default primary-API inheritance,
/// per-entry toggleable Base URL / API Key / protocol override (Keychain-isolated),
/// quick picking from fetched models, and adding custom models or independent providers.
struct ParallelModelsList: View {
    let providerID: String
    let primaryBaseURL: String
    let defaultProviderKind: ParallelModelProviderKind
    let fetchedModels: [String]
    @Binding var entries: [ParallelModelEntry]
    let metaService: ModelMetadataService
    let defaultModel: String

    enum InheritedModelAddValidation: Equatable {
        case valid(String)
        case empty
        case duplicatesDefaultModel
        case duplicatesExistingEntry
        case limitReached
    }

    static func validateCustomInheritedModel(
        _ rawInput: String,
        defaultModel: String,
        existingEntries: [ParallelModelEntry],
        maxCount: Int = maxParallelModels
    ) -> InheritedModelAddValidation {
        let trimmed = rawInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .empty }
        let trimmedDefault = defaultModel.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedDefault.isEmpty, trimmed == trimmedDefault {
            return .duplicatesDefaultModel
        }
        if existingEntries.contains(where: { $0.inheritPrimaryAPI && $0.trimmedModelID == trimmed }) {
            return .duplicatesExistingEntry
        }
        guard existingEntries.count < maxCount else { return .limitReached }
        return .valid(trimmed)
    }

    @State private var modelSearchQuery = ""
    @State private var customModelInput = ""
    @State private var inputNotice: String?

    private var trimmedDefaultModel: String {
        defaultModel.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var inheritedModelIDs: Set<String> {
        Set(entries.filter(\.inheritPrimaryAPI).map(\.trimmedModelID))
    }

    private var candidateFetchedModels: [String] {
        fetchedModels.filter { $0 != trimmedDefaultModel }
    }

    private var searchFilteredModels: [String] {
        let query = modelSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return candidateFetchedModels }
        return candidateFetchedModels.filter { $0.localizedCaseInsensitiveContains(query) }
    }

    private var totalActiveCount: Int {
        let validEntries = entries.filter { !$0.trimmedModelID.isEmpty }
        guard !validEntries.isEmpty else { return 0 }
        var count = 0
        var seenInherited = Set<String>()
        let hasInheritedDefault = validEntries.contains {
            $0.inheritPrimaryAPI && $0.trimmedModelID == trimmedDefaultModel
        }
        if !trimmedDefaultModel.isEmpty, !hasInheritedDefault {
            count += 1
            seenInherited.insert(trimmedDefaultModel)
        }
        for entry in validEntries {
            if count >= maxParallelModels { break }
            if entry.inheritPrimaryAPI {
                if seenInherited.contains(entry.trimmedModelID) { continue }
                seenInherited.insert(entry.trimmedModelID)
            }
            count += 1
        }
        return count
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            // Header
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("并行模型默认继承上方主配置 API；关闭「继承主配置 API」可单独填写差异化 Base URL、API Key 与协议。")
                    .font(.system(size: 11))
                    .foregroundStyle(LightThemeTokens.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                if !entries.isEmpty {
                    Button("全部清空") {
                        clearAllEntries()
                    }
                    .font(.system(size: 11, weight: .medium))
                    .buttonStyle(.borderless)
                    .foregroundStyle(LightThemeTokens.errorText)
                }
            }

            // Implicit Primary Default Model Row
            if !trimmedDefaultModel.isEmpty {
                defaultPrimaryModelRow
            }

            // Configured Parallel Entries
            if !entries.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text("已添加并行模型（\(entries.count)/\(maxParallelModels)）")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(LightThemeTokens.textSecondary)

                    ForEach($entries) { $entry in
                        ParallelModelEntryRow(
                            providerID: providerID,
                            primaryBaseURL: primaryBaseURL,
                            entry: $entry,
                            metaMatch: metaService.meta(for: entry.trimmedModelID),
                            isEntryPresent: { targetID in
                                entries.contains(where: { $0.id == targetID })
                            },
                            onDelete: { deleteEntry(entry) }
                        )
                    }
                }
            }

            SettingsLightDivider()

            // Quick add custom model (inherited) + Add independent model/provider
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    TextField(String(localized: "输入模型 ID（默认继承主配置 API）…"), text: $customModelInput)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit { addCustomInheritedModel() }
                        .onChange(of: customModelInput) { _, newValue in
                            if !newValue.isEmpty {
                                inputNotice = nil
                            }
                        }

                    Button {
                        addCustomInheritedModel()
                    } label: {
                        Label("添加", systemImage: "plus.circle")
                            .font(.system(size: 12))
                    }
                    .controlSize(.small)
                    .disabled(
                        customModelInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                            || entries.count >= maxParallelModels
                    )

                    Button {
                        addIndependentProviderEntry()
                    } label: {
                        Label("独立配置", systemImage: "server.rack")
                            .font(.system(size: 12))
                    }
                    .controlSize(.small)
                    .disabled(entries.count >= maxParallelModels)
                    .help(String(localized: "新增独立 Base URL 与 API Key 的并行模型或 Provider"))
                }

                if let inputNotice {
                    Text(inputNotice)
                        .font(.system(size: 11))
                        .foregroundStyle(LightThemeTokens.fallbackBannerText)
                }
            }

            // Quick Pick from Fetched Models
            if !candidateFetchedModels.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("从已拉取模型中快速勾选（默认继承主配置 API）")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(LightThemeTokens.textSecondary)

                    TextField("Search models…", text: $modelSearchQuery)
                        .textFieldStyle(.roundedBorder)

                    if searchFilteredModels.isEmpty && !modelSearchQuery.trimmingCharacters(in: .whitespaces).isEmpty {
                        Text("No models match your search.")
                            .font(.caption)
                            .foregroundStyle(LightThemeTokens.textSecondary)
                            .padding(.vertical, 6)
                    } else {
                        ScrollView {
                            VStack(alignment: .leading, spacing: 2) {
                                ForEach(searchFilteredModels, id: \.self) { modelID in
                                    let isSelected = inheritedModelIDs.contains(modelID)
                                    ModelCheckboxRow(
                                        modelID: modelID,
                                        isEnabled: isSelected,
                                        isUnknown: false,
                                        isDisabled: !isSelected && entries.count >= maxParallelModels,
                                        isDefault: false,
                                        metaMatch: metaService.meta(for: modelID),
                                        onToggle: { toggleFetchedModel(modelID) }
                                    )
                                }
                            }
                        }
                        .frame(maxHeight: 150)
                        .padding(6)
                        .background(LightThemeTokens.subtleSurface)
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .stroke(LightThemeTokens.cardBorder, lineWidth: 1)
                        )
                    }
                }
            } else if entries.isEmpty {
                Text("点击上方刷新按钮拉取模型列表，或直接输入模型 ID / 点击「独立配置」添加其他模型。")
                    .font(.system(size: 11))
                    .foregroundStyle(LightThemeTokens.textSecondary)
            }

            if totalActiveCount > 0 {
                Text("当前已启用 \(totalActiveCount) 个并发槽位（含默认主模型），翻译时将并行输出对比结果。")
                    .font(.system(size: 11))
                    .foregroundStyle(LightThemeTokens.textSecondary)
            }

            if metaService.hasFetched, let modelsDevURL = URL(string: "https://models.dev") {
                HStack(spacing: 4) {
                    Text("Capability data from")
                        .font(.caption2)
                        .foregroundStyle(LightThemeTokens.textTertiary)
                    Link("Models.dev", destination: modelsDevURL)
                        .font(.caption2)
                        .foregroundStyle(LightThemeTokens.activePillText)
                }
            }
        }
    }

    // MARK: - Default Primary Model Row

    private var defaultPrimaryModelRow: some View {
        HStack(spacing: 8) {
            Image(systemName: "lock.fill")
                .font(.system(size: 11))
                .foregroundStyle(LightThemeTokens.activePillText)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(trimmedDefaultModel)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(LightThemeTokens.textPrimary)
                        .lineLimit(1)

                    Text("默认主模型")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(LightThemeTokens.activePillText)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1.5)
                        .background(LightThemeTokens.activePillBackground, in: Capsule())
                }

                Text("默认继承上方主配置 Base URL 与 API Key")
                    .font(.system(size: 10.5))
                    .foregroundStyle(LightThemeTokens.textSecondary)
            }

            Spacer(minLength: 8)

            if ProviderEndpointURL.normalizeBaseURL(primaryBaseURL) != nil {
                PrivacyBadgeView(kind: PrivacyBadgeKind.forEndpointURL(primaryBaseURL))
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(LightThemeTokens.subtleSurface)
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .stroke(LightThemeTokens.cardBorder, lineWidth: 1)
        )
    }

    // MARK: - Actions

    private func toggleFetchedModel(_ modelID: String) {
        if let index = entries.firstIndex(where: { $0.inheritPrimaryAPI && $0.trimmedModelID == modelID }) {
            let removed = entries.remove(at: index)
            removed.deleteOverrideAPIKey(providerID: providerID)
        } else {
            guard entries.count < maxParallelModels else { return }
            entries.append(
                ParallelModelEntry(
                    modelID: modelID,
                    inheritPrimaryAPI: true,
                    providerKind: defaultProviderKind
                )
            )
        }
    }

    private func addCustomInheritedModel() {
        switch Self.validateCustomInheritedModel(
            customModelInput,
            defaultModel: defaultModel,
            existingEntries: entries
        ) {
        case .valid(let trimmed):
            inputNotice = nil
            entries.append(
                ParallelModelEntry(
                    modelID: trimmed,
                    inheritPrimaryAPI: true,
                    providerKind: defaultProviderKind
                )
            )
            customModelInput = ""
        case .duplicatesDefaultModel:
            inputNotice = String(localized: "「\(trimmedDefaultModel)」已作为默认主模型自动包含，无需重复添加。")
            customModelInput = ""
        case .duplicatesExistingEntry:
            inputNotice = String(localized: "该并行模型已存在，无需重复添加。")
            customModelInput = ""
        case .limitReached:
            inputNotice = String(localized: "最多添加 \(maxParallelModels) 个并行模型。")
        case .empty:
            inputNotice = nil
        }
    }

    private func addIndependentProviderEntry() {
        guard entries.count < maxParallelModels else { return }
        withAnimation(.easeInOut(duration: 0.16)) {
            entries.append(
                ParallelModelEntry(
                    modelID: "",
                    displayName: nil,
                    inheritPrimaryAPI: false,
                    providerKind: defaultProviderKind,
                    overrideBaseURL: ""
                )
            )
        }
    }

    private func deleteEntry(_ entry: ParallelModelEntry) {
        entry.deleteOverrideAPIKey(providerID: providerID)
        entries.removeAll { $0.id == entry.id }
    }

    private func clearAllEntries() {
        for entry in entries {
            entry.deleteOverrideAPIKey(providerID: providerID)
        }
        entries.removeAll()
    }
}

// MARK: - Per-Entry Card Row

/// Testable persistence guard implementing SEC-R3-P2-01 / 02 / 03 invariants for `ParallelModelEntryRow`.
enum ParallelModelEntryKeychainGuard: Sendable {
    static func shouldPersist(
        hasLoadedSecret: Bool,
        isDeleted: Bool,
        inheritPrimaryAPI: Bool = false,
        pendingKey: String,
        lastPersistedKey: String,
        targetEntryID: UUID,
        activeEntryID: UUID,
        isEntryPresent: (UUID) -> Bool
    ) -> Bool {
        guard hasLoadedSecret, !isDeleted, !inheritPrimaryAPI else { return false }
        guard pendingKey != lastPersistedKey else { return false }
        guard targetEntryID == activeEntryID else { return false }
        guard isEntryPresent(targetEntryID) else { return false }
        return true
    }

    static func effectiveProviderID(loadedProviderID: String, currentProviderID: String) -> String {
        loadedProviderID.isEmpty ? currentProviderID : loadedProviderID
    }
}

private struct ParallelModelEntryRow: View {
    let providerID: String
    let primaryBaseURL: String
    @Binding var entry: ParallelModelEntry
    let metaMatch: ModelMetadataService.MetaMatch?
    let isEntryPresent: (UUID) -> Bool
    let onDelete: () -> Void

    @State private var overrideAPIKeyText: String = ""
    @State private var lastPersistedAPIKey: String = ""
    @State private var hasLoadedSecret = false
    @State private var loadedEntry: ParallelModelEntry?
    @State private var loadedProviderID: String = ""
    @State private var isDeleted = false
    @State private var apiKeyPersistTask: Task<Void, Never>?
    @FocusState private var isAPIKeyFocused: Bool

    private var effectiveURLForBadge: String {
        entry.effectiveBaseURL(primaryBaseURL: primaryBaseURL)
    }

    private var displayNameBinding: Binding<String> {
        Binding(
            get: { entry.displayName ?? "" },
            set: { newValue in
                let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
                entry.displayName = trimmed.isEmpty ? nil : newValue
            }
        )
    }

    private var inheritBinding: Binding<Bool> {
        Binding(
            get: { entry.inheritPrimaryAPI },
            set: { newValue in
                if newValue {
                    // SEC-R3-P2-02 / PHASE3-P2-01: cancel pending debounced Keychain write and
                    // discard unpersisted draft text when reverting to inherited primary API.
                    apiKeyPersistTask?.cancel()
                    apiKeyPersistTask = nil
                    overrideAPIKeyText = lastPersistedAPIKey
                }
                loadedEntry?.inheritPrimaryAPI = newValue
                withAnimation(.easeInOut(duration: 0.16)) {
                    entry.inheritPrimaryAPI = newValue
                }
            }
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(entry.trimmedDisplayName ?? (entry.trimmedModelID.isEmpty ? String(localized: "新建独立模型") : entry.trimmedModelID))
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(LightThemeTokens.textPrimary)
                            .lineLimit(1)

                        if !entry.inheritPrimaryAPI {
                            Text(entry.providerKind.displayName)
                                .font(.system(size: 10, weight: .medium))
                                .foregroundStyle(LightThemeTokens.indraBadgeText)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 1.5)
                                .background(LightThemeTokens.indraBadgeBackground, in: Capsule())
                        }
                    }

                    if entry.inheritPrimaryAPI {
                        Text("继承主配置 Base URL 与 API Key")
                            .font(.system(size: 10.5))
                            .foregroundStyle(LightThemeTokens.textSecondary)
                    } else if let normalized = ProviderEndpointURL.normalizeBaseURL(entry.overrideBaseURL) {
                        Text(normalized)
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundStyle(LightThemeTokens.textSecondary)
                            .lineLimit(1)
                    } else {
                        Text("请填写独立 Base URL 与模型 ID")
                            .font(.system(size: 10.5))
                            .foregroundStyle(LightThemeTokens.fallbackBannerText)
                    }
                }

                Spacer(minLength: 6)

                if ProviderEndpointURL.normalizeBaseURL(effectiveURLForBadge) != nil {
                    PrivacyBadgeView(kind: PrivacyBadgeKind.forEndpointURL(effectiveURLForBadge))
                }

                Toggle("继承主配置 API", isOn: inheritBinding)
                    .toggleStyle(.switch)
                    .controlSize(.mini)
                    .font(.system(size: 11))
                    .foregroundStyle(LightThemeTokens.textSecondary)

                Button(role: .destructive) {
                    apiKeyPersistTask?.cancel()
                    apiKeyPersistTask = nil
                    isDeleted = true
                    onDelete()
                } label: {
                    Image(systemName: "trash")
                        .font(.system(size: 11))
                        .foregroundStyle(LightThemeTokens.textSecondary)
                }
                .buttonStyle(.borderless)
                .help(String(localized: "移除此并行模型"))
            }

            if !entry.inheritPrimaryAPI {
                SettingsLightDivider()

                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 10) {
                        Text("协议类型")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(LightThemeTokens.textSecondary)
                            .frame(width: 68, alignment: .leading)

                        Picker("协议类型", selection: $entry.providerKind) {
                            ForEach(ParallelModelProviderKind.allCases, id: \.self) { kind in
                                Text(kind.displayName).tag(kind)
                            }
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                    }

                    HStack(spacing: 10) {
                        Text("模型 ID")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(LightThemeTokens.textSecondary)
                            .frame(width: 68, alignment: .leading)

                        TextField("gpt-4o / claude-sonnet-4-5-20250929", text: $entry.modelID)
                            .textFieldStyle(.roundedBorder)
                    }

                    HStack(spacing: 10) {
                        Text("显示名称")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(LightThemeTokens.textSecondary)
                            .frame(width: 68, alignment: .leading)

                        TextField("可选别名（留空显示模型 ID）", text: displayNameBinding)
                            .textFieldStyle(.roundedBorder)
                    }

                    HStack(spacing: 10) {
                        Text("Base URL")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(LightThemeTokens.textSecondary)
                            .frame(width: 68, alignment: .leading)

                        TextField(entry.providerKind.defaultBaseURLPlaceholder, text: $entry.overrideBaseURL)
                            .textFieldStyle(.roundedBorder)
                    }

                    HStack(spacing: 10) {
                        Text("API Key")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(LightThemeTokens.textSecondary)
                            .frame(width: 68, alignment: .leading)

                        SecureField(entry.providerKind.apiKeyPlaceholder, text: $overrideAPIKeyText)
                            .textFieldStyle(.roundedBorder)
                            .focused($isAPIKeyFocused)
                            .onSubmit {
                                flushAPIKeyPersist(for: loadedEntry ?? entry)
                            }
                    }

                    Text("独立 API Key 仅存储于本机 Keychain（ThisDeviceOnly），不会写入配置文件或 UserDefaults。")
                        .font(.system(size: 10))
                        .foregroundStyle(LightThemeTokens.textTertiary)
                }
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .padding(10)
        .background(LightThemeTokens.subtleSurface)
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .stroke(LightThemeTokens.cardBorder, lineWidth: 1)
        )
        .onAppear {
            loadSecretIfNeeded()
        }
        .onChange(of: entry.id) { _, _ in
            if let previous = loadedEntry {
                flushAPIKeyPersist(for: previous)
            }
            hasLoadedSecret = false
            isDeleted = false
            loadSecretIfNeeded()
        }
        .onChange(of: providerID) { _, _ in
            // SEC-R3-P2-03: flush under the captured `loadedProviderID` before reloading for the new provider.
            if let previous = loadedEntry {
                flushAPIKeyPersist(for: previous)
            }
            hasLoadedSecret = false
            isDeleted = false
            loadSecretIfNeeded()
        }
        .onChange(of: overrideAPIKeyText) { _, _ in
            scheduleAPIKeyPersist()
        }
        .onChange(of: isAPIKeyFocused) { _, focused in
            if !focused, !entry.inheritPrimaryAPI {
                flushAPIKeyPersist(for: loadedEntry ?? entry)
            }
        }
        .onDisappear {
            if !entry.inheritPrimaryAPI {
                flushAPIKeyPersist(for: loadedEntry ?? entry)
            }
        }
    }

    private func loadSecretIfNeeded() {
        guard !hasLoadedSecret else { return }
        loadedEntry = entry
        loadedProviderID = providerID
        let stored = entry.overrideAPIKey(providerID: providerID)
        lastPersistedAPIKey = stored
        overrideAPIKeyText = stored
        hasLoadedSecret = true
    }

    private func scheduleAPIKeyPersist() {
        apiKeyPersistTask?.cancel()
        let targetEntry = loadedEntry ?? entry
        let targetProviderID = ParallelModelEntryKeychainGuard.effectiveProviderID(
            loadedProviderID: loadedProviderID,
            currentProviderID: providerID
        )
        let effectiveInheritPrimaryAPI = targetEntry.id == entry.id
            ? entry.inheritPrimaryAPI
            : targetEntry.inheritPrimaryAPI
        guard ParallelModelEntryKeychainGuard.shouldPersist(
            hasLoadedSecret: hasLoadedSecret,
            isDeleted: isDeleted,
            inheritPrimaryAPI: effectiveInheritPrimaryAPI,
            pendingKey: overrideAPIKeyText,
            lastPersistedKey: lastPersistedAPIKey,
            targetEntryID: targetEntry.id,
            activeEntryID: loadedEntry?.id ?? entry.id,
            isEntryPresent: isEntryPresent
        ) else { return }

        let pending = overrideAPIKeyText
        apiKeyPersistTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled else { return }
            let currentInheritPrimaryAPI = targetEntry.id == entry.id
                ? entry.inheritPrimaryAPI
                : targetEntry.inheritPrimaryAPI
            guard ParallelModelEntryKeychainGuard.shouldPersist(
                hasLoadedSecret: hasLoadedSecret,
                isDeleted: isDeleted,
                inheritPrimaryAPI: currentInheritPrimaryAPI,
                pendingKey: pending,
                lastPersistedKey: lastPersistedAPIKey,
                targetEntryID: targetEntry.id,
                activeEntryID: loadedEntry?.id ?? entry.id,
                isEntryPresent: isEntryPresent
            ) else { return }
            lastPersistedAPIKey = pending
            targetEntry.setOverrideAPIKey(pending, providerID: targetProviderID)
        }
    }

    private func flushAPIKeyPersist(for targetEntry: ParallelModelEntry) {
        apiKeyPersistTask?.cancel()
        apiKeyPersistTask = nil
        let targetProviderID = ParallelModelEntryKeychainGuard.effectiveProviderID(
            loadedProviderID: loadedProviderID,
            currentProviderID: providerID
        )
        let effectiveInheritPrimaryAPI = targetEntry.id == entry.id
            ? entry.inheritPrimaryAPI
            : targetEntry.inheritPrimaryAPI
        guard ParallelModelEntryKeychainGuard.shouldPersist(
            hasLoadedSecret: hasLoadedSecret,
            isDeleted: isDeleted,
            inheritPrimaryAPI: effectiveInheritPrimaryAPI,
            pendingKey: overrideAPIKeyText,
            lastPersistedKey: lastPersistedAPIKey,
            targetEntryID: targetEntry.id,
            activeEntryID: targetEntry.id,
            isEntryPresent: isEntryPresent
        ) else { return }
        lastPersistedAPIKey = overrideAPIKeyText
        targetEntry.setOverrideAPIKey(overrideAPIKeyText, providerID: targetProviderID)
    }
}
