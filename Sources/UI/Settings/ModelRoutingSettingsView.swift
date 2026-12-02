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
    @Default(.modelRouteVision) private var visionTarget
    @Default(.customActionSystemPrompts) private var customActionPrompts
    @Default(.acpDiscoveryRevision) private var acpDiscoveryRevision

    @State private var expandedPromptKind: BuiltInActionPromptKind? = .explain
    @State private var promptDrafts: [BuiltInActionPromptKind: String]
    @State private var translationCustomAPIKey: String = ""
    @State private var lastPersistedTranslationAPIKey: String = ""
    @State private var didLoadTranslationSecret = false
    @State private var translationAPIKeyPersistTask: Task<Void, Never>?
    @State private var visionCustomAPIKey: String = ""
    @State private var lastPersistedVisionAPIKey: String = ""
    @State private var didLoadVisionSecret = false
    @State private var visionAPIKeyPersistTask: Task<Void, Never>?
    @State private var acpFetchManagers: [ACPProviderID: ACPLocalAgentConnectionManager] = Dictionary(
        uniqueKeysWithValues: ACPProviderID.allCases.map { ($0, ACPLocalAgentConnectionManager(providerID: $0)) }
    )
    @FocusState private var isTranslationAPIKeyFocused: Bool
    @FocusState private var isVisionAPIKeyFocused: Bool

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
        let configured = registry.providers.filter { $0.acceptsMarkdownInput && $0.isConfigured }
        let custom = configured.filter { $0.category == .custom }
        let apiAndLocal = configured.filter { $0.category != .custom && $0.category != .localCLI }
        let localCLI = configured.filter { $0.category == .localCLI }
        return custom + apiAndLocal + localCLI
    }

    /// Configured non-ACP providers eligible for the dedicated Vision / VLM tier.
    private var visionEligibleProviders: [any TranslationProvider] {
        let configured = registry.providers.filter {
            $0.category != .localCLI && $0.acceptsMarkdownInput && $0.supportsVisionImageInput && $0.isConfigured
        }
        let custom = configured.filter { $0.category == .custom }
        let apiAndLocal = configured.filter { $0.category != .custom }
        return custom + apiAndLocal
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
        let currentLLMProviders = llmProviders
        SettingsLightCanvas {
            SettingsLightSection("模型路由说明") {
                Text("各档模型路由均为可选项：留空「自动跟随默认」或保持「继承主配置模型」开启时，MoePeekPlus 优先使用你在「Services / Order」中已配置的自定义/API/本地模型；「👁 视觉识图档」与文本解释/询问彻底解耦，专用于截图 VLM 识图与 VLM 模型 OCR。")
                    .font(.system(size: 11.5))
                    .foregroundStyle(LightThemeTokens.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            tierSection(
                title: "快速档（Fast）",
                subtitle: "用于日常「解释」与默认「询问」摘要，建议绑定延迟低、性价比高的模型（如 gpt-4o-mini / deepseek-chat / 本地 Ollama）。",
                providers: currentLLMProviders,
                binding: $fastTarget,
                allowModelOverride: true
            )

            tierSection(
                title: "高级档（Advanced）",
                subtitle: "用于复杂代码/报错深度解释或点击「高级」切档后的强推理问答（如 claude-sonnet / gpt-4o / deepseek-reasoner）。",
                providers: currentLLMProviders,
                binding: $advancedTarget,
                allowModelOverride: true
            )

            dedicatedVisionSection

            dedicatedTranslationSection

            builtInActionPromptsSection
        }
        .onAppear {
            _ = ModelTierConfig.resolveAndSyncTranslationInheritPrimary()
            loadTranslationSecretIfNeeded()
            loadVisionSecretIfNeeded()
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
            flushVisionAPIKeyPersist()
            for manager in acpFetchManagers.values {
                manager.cancelInFlight()
            }
        }
    }

    // MARK: - Dedicated Vision / VLM Section

    private enum VisionRouteMode: Equatable {
        case auto
        case existingProvider
        case customEndpoint
    }

    private var visionRouteMode: VisionRouteMode {
        guard let target = visionTarget else { return .auto }
        return target.isCustomEndpoint ? .customEndpoint : .existingProvider
    }

    private var dedicatedVisionSection: some View {
        SettingsLightSection(
            "👁 视觉识图档（Vision / VLM）",
            subtitle: "专用于「VLM 直识原图」与「自定义 VLM 模型 OCR」，与文本快速/高级档彻底解耦（仅支持自定义/API/本地多模态模型，自动排除本地 CLI）。"
        ) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    modePill(title: "自动选择视觉模型", active: visionRouteMode == .auto) {
                        visionTarget = nil
                    }
                    modePill(title: "指定已有服务商", active: visionRouteMode == .existingProvider) {
                        if visionTarget == nil || visionTarget?.isCustomEndpoint == true {
                            if let first = visionEligibleProviders.first {
                                visionTarget = ModelRouteTarget(providerID: first.id, modelOverride: nil)
                            } else {
                                visionTarget = ModelRouteTarget(providerID: "", modelOverride: nil)
                            }
                        }
                    }
                    modePill(title: "独立自定义 VLM 接口", active: visionRouteMode == .customEndpoint) {
                        let existing = visionTarget
                        visionTarget = ModelRouteTarget(
                            providerID: ModelRouteTarget.customVisionEndpointProviderID,
                            modelOverride: existing?.isCustomEndpoint == true ? existing?.modelOverride : "",
                            customBaseURL: existing?.customBaseURL ?? "",
                            customProviderKind: existing?.customProviderKind ?? .openAICompatible,
                            customDisplayName: existing?.customDisplayName
                        )
                    }
                    Spacer(minLength: 0)
                }

                SettingsLightDivider()

                switch visionRouteMode {
                case .auto:
                    visionAutoStatusRow
                case .existingProvider:
                    existingProviderVisionFields
                case .customEndpoint:
                    customVisionEndpointFields
                }
            }
        }
    }

    static func formattedVisionModelLabel(provider: any TranslationProvider, modelID: String) -> String {
        let trimmedModel = modelID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedModel.isEmpty else { return provider.displayName }
        if provider.displayName.hasSuffix(" · \(trimmedModel)") || provider.displayName == trimmedModel {
            return provider.displayName
        }
        return "\(provider.displayName) · \(trimmedModel)"
    }

    @ViewBuilder
    private var visionAutoStatusRow: some View {
        let autoResolution = ModelTierRouter.resolveVision(
            config: ModelTierConfig(vision: nil),
            in: registry,
            secretStore: secretStore
        )
        if let provider = autoResolution.provider {
            let modelID = VisionCapabilityChecker.modelID(for: provider)
            HStack(spacing: 8) {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 11.5))
                    .foregroundStyle(LightThemeTokens.toastCheckmark)
                Text("当前自动匹配：\(Self.formattedVisionModelLabel(provider: provider, modelID: modelID))")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(LightThemeTokens.textPrimary)
                    .lineLimit(1)
                Spacer(minLength: 4)
                PrivacyBadgeView(
                    kind: PrivacyBadgeKind.forOCREngine(
                        .vlmModel,
                        endpointURL: PrivacyBadgeKind.endpointURL(for: provider)
                    )
                )
            }
        } else {
            HStack(spacing: 6) {
                Image(systemName: "info.circle")
                    .font(.system(size: 11.5))
                    .foregroundStyle(LightThemeTokens.fallbackBannerText)
                Text("当前未自动检测到视觉模型：可在此指定已有服务商、配置独立 VLM 接口，或在「Services」中为自定义模型开启「支持视觉识图（VLM）」。")
                    .font(.system(size: 11.5))
                    .foregroundStyle(LightThemeTokens.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    @ViewBuilder
    private var existingProviderVisionFields: some View {
        let selectedProviderID = Binding<String>(
            get: {
                guard let target = visionTarget, !target.isCustomEndpoint else { return "" }
                return target.providerID
            },
            set: { newID in
                if newID.isEmpty {
                    visionTarget = ModelRouteTarget(providerID: "", modelOverride: nil)
                } else {
                    let existingOverride = visionTarget?.providerID == newID ? visionTarget?.modelOverride : nil
                    visionTarget = ModelRouteTarget(providerID: newID, modelOverride: existingOverride)
                }
            }
        )
        let selectedProvider = visionEligibleProviders.first(where: { $0.id == selectedProviderID.wrappedValue })

        HStack(spacing: 12) {
            Text("服务商")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(LightThemeTokens.textPrimary)
                .frame(width: 72, alignment: .leading)

            Picker("服务商", selection: selectedProviderID) {
                Text("请选择服务商").tag("")
                Divider()
                ForEach(visionEligibleProviders, id: \.id) { provider in
                    Text(provider.displayName).tag(provider.id)
                }
            }
            .labelsHidden()

            if let selectedProvider {
                PrivacyBadgeView(
                    kind: PrivacyBadgeKind.forOCREngine(
                        .vlmModel,
                        endpointURL: PrivacyBadgeKind.endpointURL(for: selectedProvider)
                    )
                )
            }
        }

        if let selectedProvider {
            let modelBinding = Binding<String>(
                get: { visionTarget?.modelOverride ?? "" },
                set: { newModel in
                    guard var current = visionTarget, !current.isCustomEndpoint else { return }
                    let trimmed = newModel.trimmingCharacters(in: .whitespacesAndNewlines)
                    current.modelOverride = trimmed.isEmpty ? nil : trimmed
                    visionTarget = current
                }
            )
            HStack(alignment: .center, spacing: 12) {
                Text("模型覆盖")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(LightThemeTokens.textPrimary)
                    .frame(width: 72, alignment: .leading)

                TextField("留空使用该服务商默认模型", text: modelBinding)
                    .textFieldStyle(.roundedBorder)
                    .autocorrectionDisabled()
            }

            let effectiveModel = visionTarget?.trimmedModelOverride ?? VisionCapabilityChecker.modelID(for: selectedProvider)
            if !VisionCapabilityChecker.supportsVision(provider: selectedProvider, modelID: effectiveModel) {
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: "info.circle.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(LightThemeTokens.activePillText)
                        .padding(.top, 1.5)
                    Text("视觉档将直接以多模态图片方式调用该模型（不会被别名拦截）；如需同时参与自动视觉回退，也可在「Services」中开启「支持视觉识图（VLM）」。")
                        .font(.system(size: 11))
                        .foregroundStyle(LightThemeTokens.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        } else if visionEligibleProviders.isEmpty {
            Text("暂无已配置的自定义/API/本地 LLM 服务，可先在「Services」添加，或切换到「独立自定义 VLM 接口」。")
                .font(.system(size: 11))
                .foregroundStyle(LightThemeTokens.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder
    private var customVisionEndpointFields: some View {
        let kindBinding = Binding<ParallelModelProviderKind>(
            get: { visionTarget?.customProviderKind ?? .openAICompatible },
            set: { newKind in
                updateCustomVisionTarget { $0.customProviderKind = newKind }
            }
        )
        let baseURLBinding = Binding<String>(
            get: { visionTarget?.customBaseURL ?? "" },
            set: { newURL in
                updateCustomVisionTarget { $0.customBaseURL = newURL }
            }
        )
        let modelIDBinding = Binding<String>(
            get: { visionTarget?.modelOverride ?? "" },
            set: { newModel in
                updateCustomVisionTarget { $0.modelOverride = newModel }
            }
        )
        let displayNameBinding = Binding<String>(
            get: { visionTarget?.customDisplayName ?? "" },
            set: { newName in
                let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
                updateCustomVisionTarget { $0.customDisplayName = trimmed.isEmpty ? nil : newName }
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
                    PrivacyBadgeView(kind: PrivacyBadgeKind.forOCREngine(.vlmModel, endpointURL: trimmedURL))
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

            TextField("https://api.openai.com/v1 或 http://127.0.0.1:11434/v1", text: baseURLBinding)
                .textFieldStyle(.roundedBorder)
                .autocorrectionDisabled()
        }

        HStack(spacing: 12) {
            Text("API Key")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(LightThemeTokens.textPrimary)
                .frame(width: 72, alignment: .leading)

            SecureField("安全存储于 Keychain（本地或网关免密可留空）", text: $visionCustomAPIKey)
                .textFieldStyle(.roundedBorder)
                .focused($isVisionAPIKeyFocused)
                .onSubmit { flushVisionAPIKeyPersist() }
                .onChange(of: visionCustomAPIKey) { _, _ in
                    scheduleVisionAPIKeyPersist()
                }
                .onChange(of: isVisionAPIKeyFocused) { _, focused in
                    if !focused { flushVisionAPIKeyPersist() }
                }
        }

        HStack(spacing: 12) {
            Text("模型 ID")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(LightThemeTokens.textPrimary)
                .frame(width: 72, alignment: .leading)

            TextField("例如 qwen2.5-vl / xop35qwen2b / gpt-4o", text: modelIDBinding)
                .textFieldStyle(.roundedBorder)
                .autocorrectionDisabled()
        }

        HStack(spacing: 12) {
            Text("显示名称")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(LightThemeTokens.textPrimary)
                .frame(width: 72, alignment: .leading)

            TextField("可选（留空默认显示「视觉识图 · 模型 ID」）", text: displayNameBinding)
                .textFieldStyle(.roundedBorder)
        }
    }

    private func updateCustomVisionTarget(_ mutate: (inout ModelRouteTarget) -> Void) {
        var current = (visionTarget?.isCustomEndpoint == true)
            ? visionTarget!
            : ModelRouteTarget(
                providerID: ModelRouteTarget.customVisionEndpointProviderID,
                modelOverride: "",
                customBaseURL: "",
                customProviderKind: .openAICompatible,
                customDisplayName: nil
            )
        mutate(&current)
        visionTarget = current
    }

    private func loadVisionSecretIfNeeded() {
        let stored = secretStore.secret(forKey: KeychainSecretStore.visionRouteAPIKeyAccount)
        lastPersistedVisionAPIKey = stored
        visionCustomAPIKey = stored
        didLoadVisionSecret = true
    }

    private func scheduleVisionAPIKeyPersist() {
        visionAPIKeyPersistTask?.cancel()
        guard didLoadVisionSecret, visionCustomAPIKey != lastPersistedVisionAPIKey else { return }
        let pending = visionCustomAPIKey
        visionAPIKeyPersistTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled, pending != lastPersistedVisionAPIKey else { return }
            lastPersistedVisionAPIKey = pending
            secretStore.setSecret(pending, forKey: KeychainSecretStore.visionRouteAPIKeyAccount)
        }
    }

    private func flushVisionAPIKeyPersist() {
        visionAPIKeyPersistTask?.cancel()
        visionAPIKeyPersistTask = nil
        guard didLoadVisionSecret, visionCustomAPIKey != lastPersistedVisionAPIKey else { return }
        lastPersistedVisionAPIKey = visionCustomAPIKey
        secretStore.setSecret(visionCustomAPIKey, forKey: KeychainSecretStore.visionRouteAPIKeyAccount)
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

                let nonCLIProviders = providers.filter { $0.category != .localCLI }
                let cliProviders = providers.filter { $0.category == .localCLI }
                Picker("服务商", selection: selectedProviderID) {
                    Text("自动跟随默认").tag("")
                    if !nonCLIProviders.isEmpty {
                        Divider()
                        ForEach(nonCLIProviders, id: \.id) { provider in
                            Text(provider.category == .custom ? "\(provider.displayName)（自定义）" : provider.displayName)
                                .tag(provider.id)
                        }
                    }
                    if !cliProviders.isEmpty {
                        Divider()
                        ForEach(cliProviders, id: \.id) { provider in
                            Text("\(provider.displayName)（本地 CLI · ACP）")
                                .tag(provider.id)
                        }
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
