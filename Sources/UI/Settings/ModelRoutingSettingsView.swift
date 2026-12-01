import Defaults
import SwiftUI

/// Settings tab「模型路由」for 3-tier model routing (Fast / Advanced / Translation)
/// and editable built-in action system prompts with single & batch reset to default.
struct ModelRoutingSettingsView: View {
    let registry: TranslationProviderRegistry
    let secretStore: KeychainSecretStore
    let discoveryCoordinator: ACPDiscoveryCoordinator
    let autoDiscoverOnAppear: Bool

    @Default(.modelRouteFast) private var fastTarget
    @Default(.modelRouteAdvanced) private var advancedTarget
    @Default(.modelRouteTranslation) private var translationTarget
    @Default(.modelRouteTranslationInheritPrimary) private var translationInheritPrimary
    @Default(.customActionSystemPrompts) private var customActionPrompts
    @Default(.acpDiscoveryRevision) private var acpDiscoveryRevision

    @State private var expandedPromptKind: BuiltInActionPromptKind? = .explain
    @State private var promptDrafts: [BuiltInActionPromptKind: String]
    @State private var translationCustomAPIKey: String = ""
    @State private var lastPersistedTranslationAPIKey: String = ""
    @State private var didLoadTranslationSecret = false
    @State private var translationAPIKeyPersistTask: Task<Void, Never>?
    @State private var acpFetchManagers: [ACPProviderID: ACPLocalAgentConnectionManager] = Dictionary(
        uniqueKeysWithValues: ACPProviderID.allCases.map { ($0, ACPLocalAgentConnectionManager(providerID: $0)) }
    )
    @FocusState private var isTranslationAPIKeyFocused: Bool

    private static var isRunningUnitTests: Bool {
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
    }

    init(
        registry: TranslationProviderRegistry,
        secretStore: KeychainSecretStore = .shared,
        discoveryCoordinator: ACPDiscoveryCoordinator = .shared,
        autoDiscoverOnAppear: Bool? = nil
    ) {
        self.registry = registry
        self.secretStore = secretStore
        self.discoveryCoordinator = discoveryCoordinator
        self.autoDiscoverOnAppear = autoDiscoverOnAppear ?? !Self.isRunningUnitTests
        _ = ModelTierConfig.resolveAndSyncTranslationInheritPrimary()
        let storedPrompts = Defaults[.customActionSystemPrompts]
        var initialDrafts: [BuiltInActionPromptKind: String] = [:]
        for kind in BuiltInActionPromptKind.allCases {
            if let custom = storedPrompts[kind.rawValue],
               !custom.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            {
                initialDrafts[kind] = custom
            } else {
                initialDrafts[kind] = kind.defaultPrompt
            }
        }
        self._promptDrafts = State(initialValue: initialDrafts)
    }

    private var llmProviders: [any TranslationProvider] {
        // Subscribe to global ACP discovery revisions so background silent discovery
        // immediately refreshes configured local CLI providers without reopening Settings.
        let _ = acpDiscoveryRevision
        let _ = discoveryCoordinator.discoveryRevision
        return registry.providers.filter { $0.acceptsMarkdownInput && $0.isConfigured }
    }

    private var allConfiguredProviders: [any TranslationProvider] {
        let _ = acpDiscoveryRevision
        let _ = discoveryCoordinator.discoveryRevision
        return registry.providers.filter { $0.isConfigured }
    }

    private var hasAnyCustomPrompt: Bool {
        BuiltInActionPromptKind.allCases.contains { canResetPrompt($0) }
    }

    var body: some View {
        SettingsLightCanvas {
            SettingsLightSection("三档模型路由说明") {
                Text("三档模型路由均为可选项：留空「自动跟随默认」或保持「继承主配置模型」开启时，MoePeekPlus 会直接复用你在「Services / Order」中已启用的默认模型；若高级档未配置，点击「高级」将平滑回退并轻提示，不会报错中断。")
                    .font(.system(size: 11.5))
                    .foregroundStyle(LightThemeTokens.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            tierSection(
                title: "快速档（Fast）",
                subtitle: "用于日常「解释」与默认「询问」摘要，建议绑定延迟低、性价比高的模型（如 gpt-4o-mini / deepseek-chat / 本地 Ollama）。",
                providers: llmProviders,
                binding: $fastTarget,
                allowModelOverride: true
            )

            tierSection(
                title: "高级档（Advanced）",
                subtitle: "用于复杂代码/报错深度解释或点击「高级」切档后的强推理问答（如 claude-sonnet / gpt-4o / deepseek-reasoner）。",
                providers: llmProviders,
                binding: $advancedTarget,
                allowModelOverride: true
            )

            dedicatedTranslationSection

            builtInActionPromptsSection
        }
        .onAppear {
            _ = ModelTierConfig.resolveAndSyncTranslationInheritPrimary()
            loadTranslationSecretIfNeeded()
            if autoDiscoverOnAppear {
                discoveryCoordinator.triggerBackgroundDiscoveryIfNeeded()
            }
        }
        .onChange(of: fastTarget) { _, _ in
            cancelInactiveACPFetches()
        }
        .onChange(of: advancedTarget) { _, _ in
            cancelInactiveACPFetches()
        }
        .onChange(of: translationTarget) { _, _ in
            cancelInactiveACPFetches()
        }
        .onChange(of: translationInheritPrimary) { _, _ in
            cancelInactiveACPFetches()
        }
        .onDisappear {
            flushTranslationAPIKeyPersist()
            for manager in acpFetchManagers.values {
                manager.cancelInFlight()
            }
        }
    }

    // MARK: - Dedicated Translation Section (Inherit Primary Toggle + Independent Override)

    private var dedicatedTranslationSection: some View {
        SettingsLightSection(
            "🌐 专用翻译档（Translation）",
            subtitle: "默认继承主配置翻译引擎；关闭开关后可单独指定已有服务商或配置独立 Base URL / API Key / 模型 ID。"
        ) {
            HStack(spacing: 6) {
                Text("继承主配置模型")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(LightThemeTokens.textSecondary)
                Toggle("继承主配置模型", isOn: $translationInheritPrimary)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
            }
        } content: {
            if translationInheritPrimary {
                HStack(spacing: 6) {
                    Image(systemName: "arrow.triangle.branch")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(LightThemeTokens.activePillText)
                    Text("当前直接继承「Services / Order」中的主配置翻译引擎；其余已配置引擎仍可在结果区一键「+ 对比翻译」。")
                        .font(.system(size: 11.5))
                        .foregroundStyle(LightThemeTokens.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } else {
                dedicatedTranslationOverrideEditor
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .animation(.easeInOut(duration: 0.16), value: translationInheritPrimary)
    }

    private var isCustomEndpointMode: Binding<Bool> {
        Binding(
            get: { translationTarget?.isCustomEndpoint ?? false },
            set: { useCustom in
                if useCustom {
                    let existing = translationTarget
                    translationTarget = ModelRouteTarget(
                        providerID: ModelRouteTarget.customEndpointProviderID,
                        modelOverride: existing?.isCustomEndpoint == true ? existing?.modelOverride : "",
                        customBaseURL: existing?.customBaseURL ?? "",
                        customProviderKind: existing?.customProviderKind ?? .openAICompatible,
                        customDisplayName: existing?.customDisplayName
                    )
                } else {
                    let fallbackID = allConfiguredProviders.first?.id ?? ""
                    if fallbackID.isEmpty {
                        translationTarget = nil
                    } else {
                        translationTarget = ModelRouteTarget(providerID: fallbackID, modelOverride: nil)
                    }
                }
            }
        )
    }

    @ViewBuilder
    private var dedicatedTranslationOverrideEditor: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                modePill(title: "选择已有服务商", active: !isCustomEndpointMode.wrappedValue) {
                    isCustomEndpointMode.wrappedValue = false
                }
                modePill(title: "独立自定义接口", active: isCustomEndpointMode.wrappedValue) {
                    isCustomEndpointMode.wrappedValue = true
                }
                Spacer(minLength: 0)
            }

            SettingsLightDivider()

            if isCustomEndpointMode.wrappedValue {
                customTranslationEndpointFields
            } else {
                existingProviderTranslationFields
            }
        }
    }

    private func modePill(title: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 11.5, weight: active ? .semibold : .medium))
                .foregroundStyle(active ? LightThemeTokens.activePillText : LightThemeTokens.textSecondary)
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .background(
                    active ? LightThemeTokens.activePillBackground : LightThemeTokens.subtleSurface,
                    in: Capsule()
                )
                .overlay(
                    Capsule()
                        .stroke(
                            active ? LightThemeTokens.activePillBorder : LightThemeTokens.cardBorder,
                            lineWidth: 1
                        )
                )
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private var existingProviderTranslationFields: some View {
        let selectedProviderID = Binding<String>(
            get: {
                guard let target = translationTarget, !target.isCustomEndpoint else { return "" }
                return target.providerID
            },
            set: { newID in
                if newID.isEmpty {
                    translationTarget = nil
                } else {
                    let existingOverride = translationTarget?.providerID == newID ? translationTarget?.modelOverride : nil
                    translationTarget = ModelRouteTarget(providerID: newID, modelOverride: existingOverride)
                }
            }
        )
        let selectedProvider = allConfiguredProviders.first(where: { $0.id == selectedProviderID.wrappedValue })

        HStack(spacing: 12) {
            Text("服务商")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(LightThemeTokens.textPrimary)
                .frame(width: 72, alignment: .leading)

            Picker("服务商", selection: selectedProviderID) {
                Text("请选择服务商").tag("")
                Divider()
                ForEach(allConfiguredProviders, id: \.id) { provider in
                    Text(provider.displayName).tag(provider.id)
                }
            }
            .labelsHidden()

            if let selectedProvider {
                PrivacyBadgeView(kind: PrivacyBadgeKind.forProvider(selectedProvider))
            }
        }

        if let selectedProvider, selectedProvider.acceptsMarkdownInput {
            let modelBinding = Binding<String>(
                get: { translationTarget?.modelOverride ?? "" },
                set: { newModel in
                    guard var current = translationTarget, !current.isCustomEndpoint else { return }
                    let trimmed = newModel.trimmingCharacters(in: .whitespacesAndNewlines)
                    current.modelOverride = trimmed.isEmpty ? nil : trimmed
                    translationTarget = current
                }
            )
            modelOverrideRow(for: selectedProvider, modelBinding: modelBinding)
        }
    }

    @ViewBuilder
    private var customTranslationEndpointFields: some View {
        let kindBinding = Binding<ParallelModelProviderKind>(
            get: { translationTarget?.customProviderKind ?? .openAICompatible },
            set: { newKind in
                updateCustomTranslationTarget { $0.customProviderKind = newKind }
            }
        )
        let baseURLBinding = Binding<String>(
            get: { translationTarget?.customBaseURL ?? "" },
            set: { newURL in
                updateCustomTranslationTarget { $0.customBaseURL = newURL }
            }
        )
        let modelIDBinding = Binding<String>(
            get: { translationTarget?.modelOverride ?? "" },
            set: { newModel in
                updateCustomTranslationTarget { $0.modelOverride = newModel }
            }
        )
        let displayNameBinding = Binding<String>(
            get: { translationTarget?.customDisplayName ?? "" },
            set: { newName in
                let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
                updateCustomTranslationTarget { $0.customDisplayName = trimmed.isEmpty ? nil : newName }
            }
        )

        HStack(spacing: 12) {
            Text("接口协议")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(LightThemeTokens.textPrimary)
                .frame(width: 72, alignment: .leading)

            Picker("接口协议", selection: kindBinding) {
                ForEach(ParallelModelProviderKind.allCases, id: \.self) { kind in
                    Text(kind.displayName).tag(kind)
                }
            }
            .labelsHidden()
            .frame(width: 180)

            Spacer(minLength: 0)

            let trimmedURL = baseURLBinding.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmedURL.isEmpty {
                if ProviderEndpointURL.normalizeBaseURL(trimmedURL) != nil {
                    PrivacyBadgeView(kind: PrivacyBadgeKind.forEndpointURL(trimmedURL))
                } else {
                    Text("URL 格式无效")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(LightThemeTokens.errorText)
                }
            }
        }

        HStack(spacing: 12) {
            Text("Base URL")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(LightThemeTokens.textPrimary)
                .frame(width: 72, alignment: .leading)

            TextField("https://api.deepseek.com/v1 或 http://127.0.0.1:11434/v1", text: baseURLBinding)
                .textFieldStyle(.roundedBorder)
                .autocorrectionDisabled()
        }

        HStack(spacing: 12) {
            Text("API Key")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(LightThemeTokens.textPrimary)
                .frame(width: 72, alignment: .leading)

            SecureField("安全存储于 Keychain（本地服务可留空）", text: $translationCustomAPIKey)
                .textFieldStyle(.roundedBorder)
                .focused($isTranslationAPIKeyFocused)
                .onSubmit { flushTranslationAPIKeyPersist() }
                .onChange(of: translationCustomAPIKey) { _, _ in
                    scheduleTranslationAPIKeyPersist()
                }
                .onChange(of: isTranslationAPIKeyFocused) { _, focused in
                    if !focused { flushTranslationAPIKeyPersist() }
                }
        }

        HStack(spacing: 12) {
            Text("模型 ID")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(LightThemeTokens.textPrimary)
                .frame(width: 72, alignment: .leading)

            TextField("例如 deepseek-chat / qwen2.5:14b", text: modelIDBinding)
                .textFieldStyle(.roundedBorder)
                .autocorrectionDisabled()
        }

        HStack(spacing: 12) {
            Text("显示名称")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(LightThemeTokens.textPrimary)
                .frame(width: 72, alignment: .leading)

            TextField("可选（留空默认显示「专用翻译 · 模型 ID」）", text: displayNameBinding)
                .textFieldStyle(.roundedBorder)
        }
    }

    private func updateCustomTranslationTarget(_ mutate: (inout ModelRouteTarget) -> Void) {
        var current = (translationTarget?.isCustomEndpoint == true)
            ? translationTarget!
            : ModelRouteTarget(
                providerID: ModelRouteTarget.customEndpointProviderID,
                modelOverride: "",
                customBaseURL: "",
                customProviderKind: .openAICompatible,
                customDisplayName: nil
            )
        mutate(&current)
        translationTarget = current
    }

    private func loadTranslationSecretIfNeeded() {
        let stored = secretStore.secret(forKey: KeychainSecretStore.translationRouteAPIKeyAccount)
        lastPersistedTranslationAPIKey = stored
        translationCustomAPIKey = stored
        didLoadTranslationSecret = true
    }

    // MARK: - Tier Section (Fast / Advanced)

    @ViewBuilder
    private func tierSection(
        title: String,
        subtitle: String,
        providers: [any TranslationProvider],
        binding: Binding<ModelRouteTarget?>,
        allowModelOverride: Bool
    ) -> some View {
        let selectedProviderID = Binding<String>(
            get: { binding.wrappedValue?.providerID ?? "" },
            set: { newID in
                if newID.isEmpty {
                    binding.wrappedValue = nil
                } else {
                    let existingOverride = binding.wrappedValue?.providerID == newID ? binding.wrappedValue?.modelOverride : nil
                    binding.wrappedValue = ModelRouteTarget(providerID: newID, modelOverride: existingOverride)
                }
            }
        )

        let selectedProvider = providers.first(where: { $0.id == binding.wrappedValue?.providerID })

        SettingsLightSection(title, subtitle: subtitle) {
            HStack(spacing: 12) {
                Text("服务商")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(LightThemeTokens.textPrimary)
                    .frame(width: 72, alignment: .leading)

                Picker("服务商", selection: selectedProviderID) {
                    Text("自动跟随默认").tag("")
                    Divider()
                    ForEach(providers, id: \.id) { provider in
                        Text(provider.displayName).tag(provider.id)
                    }
                }
                .labelsHidden()
            }

            if allowModelOverride, let selectedProvider, selectedProvider.acceptsMarkdownInput {
                let modelBinding = Binding<String>(
                    get: { binding.wrappedValue?.modelOverride ?? "" },
                    set: { newModel in
                        guard var current = binding.wrappedValue else { return }
                        let trimmed = newModel.trimmingCharacters(in: .whitespacesAndNewlines)
                        current.modelOverride = trimmed.isEmpty ? nil : trimmed
                        binding.wrappedValue = current
                    }
                )
                modelOverrideRow(for: selectedProvider, modelBinding: modelBinding)
            }
        }
    }

    private func cancelInactiveACPFetches() {
        ACPRoutingFetchLifecycleHelper.cancelInactiveManagers(
            acpFetchManagers,
            fast: fastTarget,
            advanced: advancedTarget,
            translation: translationTarget,
            translationInheritsPrimary: translationInheritPrimary
        )
    }

    @ViewBuilder
    private func modelOverrideRow(
        for provider: any TranslationProvider,
        modelBinding: Binding<String>
    ) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Text("模型覆盖")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(LightThemeTokens.textPrimary)
                .frame(width: 72, alignment: .leading)
                .padding(.top, 4)

            if let acpProvider = provider as? ACPLocalAgentProvider {
                let manager = acpFetchManagers[acpProvider.acpProviderID]
                    ?? ACPLocalAgentConnectionManager(providerID: acpProvider.acpProviderID)
                ACPRoutingModelPickerView(
                    provider: acpProvider,
                    modelOverride: modelBinding,
                    connectionManager: manager
                )
                .id(acpProvider.id)
            } else {
                TextField("留空使用该服务商默认模型", text: modelBinding)
                    .textFieldStyle(.roundedBorder)
                    .autocorrectionDisabled()
            }
        }
    }

    // MARK: - Built-in Action System Prompts

    private var builtInActionPromptsSection: some View {
        SettingsLightSection(
            "内置动作系统提示词",
            subtitle: "可按需自定义解释、排障、询问、VLM 识图、查词与要点提炼的系统提示词；清空或点击「恢复默认」即自动回退内置默认模板。"
        ) {
            Button("全部恢复默认") {
                ActionPromptTemplates.resetAllCustomPrompts()
                for kind in BuiltInActionPromptKind.allCases {
                    promptDrafts[kind] = kind.defaultPrompt
                }
            }
            .font(.system(size: 11, weight: .medium))
            .buttonStyle(.borderless)
            .foregroundStyle(hasAnyCustomPrompt ? LightThemeTokens.activePillText : LightThemeTokens.textTertiary)
            .disabled(!hasAnyCustomPrompt)
        } content: {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(BuiltInActionPromptKind.allCases) { kind in
                    promptEditorItem(for: kind)
                }
            }
        }
    }

    @ViewBuilder
    private func promptEditorItem(for kind: BuiltInActionPromptKind) -> some View {
        let isExpanded = expandedPromptKind == kind
        let customized = isPromptCustomized(kind)
        let resettable = canResetPrompt(kind)
        let isDraftEmpty = (promptDrafts[kind] ?? kind.defaultPrompt)
            .trimmingCharacters(in: .whitespacesAndNewlines).isEmpty

        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Button {
                    withAnimation(.easeInOut(duration: 0.16)) {
                        expandedPromptKind = isExpanded ? nil : kind
                    }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(LightThemeTokens.textSecondary)
                            .frame(width: 12)

                        Text(kind.title)
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(LightThemeTokens.textPrimary)

                        if customized {
                            Text("已自定义")
                                .font(.system(size: 10, weight: .medium))
                                .foregroundStyle(LightThemeTokens.activePillText)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 1.5)
                                .background(LightThemeTokens.activePillBackground, in: Capsule())
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                Spacer(minLength: 8)

                Button("恢复默认") {
                    ActionPromptTemplates.resetCustomPrompt(for: kind)
                    promptDrafts[kind] = kind.defaultPrompt
                }
                .font(.system(size: 11, weight: .medium))
                .buttonStyle(.borderless)
                .foregroundStyle(resettable ? LightThemeTokens.activePillText : LightThemeTokens.textTertiary)
                .disabled(!resettable)
            }

            if isExpanded {
                Text(kind.hint)
                    .font(.system(size: 11))
                    .foregroundStyle(LightThemeTokens.textSecondary)

                TextEditor(text: promptBinding(for: kind))
                    .font(.system(size: 11.5, design: .monospaced))
                    .frame(minHeight: 84, maxHeight: 132)
                    .padding(6)
                    .background(LightThemeTokens.cardBackground)
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .stroke(LightThemeTokens.cardBorder, lineWidth: 1)
                    )

                if isDraftEmpty {
                    Text("当前为空，运行时将自动使用内置默认提示词；点击「恢复默认」可重新填入默认模板。")
                        .font(.system(size: 10.5))
                        .foregroundStyle(LightThemeTokens.textSecondary)
                }
            }
        }
        .padding(10)
        .background(LightThemeTokens.subtleSurface)
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .stroke(LightThemeTokens.cardBorder, lineWidth: 1)
        )
    }

    private func isPromptCustomized(_ kind: BuiltInActionPromptKind) -> Bool {
        guard let custom = customActionPrompts[kind.rawValue] else { return false }
        let trimmed = custom.trimmingCharacters(in: .whitespacesAndNewlines)
        return !trimmed.isEmpty && custom != kind.defaultPrompt
    }

    private func canResetPrompt(_ kind: BuiltInActionPromptKind) -> Bool {
        if isPromptCustomized(kind) { return true }
        let draft = promptDrafts[kind] ?? kind.defaultPrompt
        return draft != kind.defaultPrompt
    }

    private func promptBinding(for kind: BuiltInActionPromptKind) -> Binding<String> {
        Binding(
            get: {
                promptDrafts[kind] ?? kind.defaultPrompt
            },
            set: { newValue in
                promptDrafts[kind] = newValue
                ActionPromptTemplates.setCustomPrompt(newValue, for: kind)
            }
        )
    }

    private func scheduleTranslationAPIKeyPersist() {
        translationAPIKeyPersistTask?.cancel()
        guard didLoadTranslationSecret, translationCustomAPIKey != lastPersistedTranslationAPIKey else { return }
        let pending = translationCustomAPIKey
        translationAPIKeyPersistTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled, pending != lastPersistedTranslationAPIKey else { return }
            lastPersistedTranslationAPIKey = pending
            secretStore.setSecret(pending, forKey: KeychainSecretStore.translationRouteAPIKeyAccount)
        }
    }

    private func flushTranslationAPIKeyPersist() {
        translationAPIKeyPersistTask?.cancel()
        translationAPIKeyPersistTask = nil
        guard didLoadTranslationSecret, translationCustomAPIKey != lastPersistedTranslationAPIKey else { return }
        lastPersistedTranslationAPIKey = translationCustomAPIKey
        secretStore.setSecret(translationCustomAPIKey, forKey: KeychainSecretStore.translationRouteAPIKeyAccount)
    }
}


// MARK: - ACP Routing Fetch Lifecycle Helper (P35-P2-02)

/// Tracks which ACP providers are actively referenced across Fast / Advanced / Translation routing slots
/// and cancels stale model-catalog fetches + error banners for providers that leave all slots.
enum ACPRoutingFetchLifecycleHelper: Sendable {
    static func activeACPProviderIDs(
        fast: ModelRouteTarget?,
        advanced: ModelRouteTarget?,
        translation: ModelRouteTarget?,
        translationInheritsPrimary: Bool
    ) -> Set<ACPProviderID> {
        var active = Set<ACPProviderID>()
        let translationCandidate: ModelRouteTarget? = {
            guard !translationInheritsPrimary, let translation, !translation.isCustomEndpoint else {
                return nil
            }
            return translation
        }()
        for target in [fast, advanced, translationCandidate] {
            guard let pid = target?.providerID else { continue }
            if let acpID = ACPProviderID.allCases.first(where: { $0.providerRegistryID == pid }) {
                active.insert(acpID)
            }
        }
        return active
    }

    @MainActor
    static func cancelInactiveManagers(
        _ managers: [ACPProviderID: ACPLocalAgentConnectionManager],
        fast: ModelRouteTarget?,
        advanced: ModelRouteTarget?,
        translation: ModelRouteTarget?,
        translationInheritsPrimary: Bool
    ) {
        let active = activeACPProviderIDs(
            fast: fast,
            advanced: advanced,
            translation: translation,
            translationInheritsPrimary: translationInheritsPrimary
        )
        for (providerID, manager) in managers where !active.contains(providerID) {
            manager.cancelModelFetch(clearError: true)
        }
    }
}
