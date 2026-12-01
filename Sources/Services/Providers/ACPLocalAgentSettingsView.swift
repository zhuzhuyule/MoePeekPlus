import Defaults
import SwiftUI

/// Unified light-theme settings view for `ACPLocalAgentProvider`.
/// Built exclusively with `SettingsLightCanvas`, `SettingsLightCard`, and `SettingsLightSection`
/// (pure light surface without system grouped forms or dark-mode remnants).
struct ACPLocalAgentSettingsView: View {
    let provider: ACPLocalAgentProvider
    let discoveryCoordinator: ACPDiscoveryCoordinator
    let autoDiscoverOnAppear: Bool
    let autoFetchIfCacheEmpty: Bool

    @State private var connectionManager: ACPLocalAgentConnectionManager
    @State private var modelText: String
    @State private var cachedCatalog: ACPModelCatalogCache
    @State private var parallelEntriesState: [ParallelModelEntry]
    @State private var systemPromptText: String
    @State private var cachedPathText: String
    @State private var cachedVersionText: String
    @State private var cachedUsableFlag: Bool
    @State private var metaService = ModelMetadataService.shared

    private static var isRunningUnitTests: Bool {
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
    }

    init(
        provider: ACPLocalAgentProvider,
        connectionManager: ACPLocalAgentConnectionManager? = nil,
        discoveryCoordinator: ACPDiscoveryCoordinator = .shared,
        autoDiscoverOnAppear: Bool? = nil,
        autoFetchIfCacheEmpty: Bool? = nil
    ) {
        self.provider = provider
        self.discoveryCoordinator = discoveryCoordinator
        let defaultAuto = !Self.isRunningUnitTests
        self.autoDiscoverOnAppear = autoDiscoverOnAppear ?? defaultAuto
        self.autoFetchIfCacheEmpty = autoFetchIfCacheEmpty ?? defaultAuto

        let initialCatalog = Defaults[provider.cachedModelCatalogKey].sanitized()
        let manager = connectionManager ?? ACPLocalAgentConnectionManager(providerID: provider.acpProviderID)
        manager.modelCatalog = initialCatalog
        if manager.availableModels.isEmpty {
            manager.availableModels = provider.acpProviderID.isNativeACP
                ? initialCatalog.models.map(\.id)
                : provider.acpProviderID.presetModels.map(\.id)
        }
        self._connectionManager = State(initialValue: manager)
        self._modelText = State(initialValue: Defaults[provider.modelKey])
        self._cachedCatalog = State(initialValue: initialCatalog)
        self._parallelEntriesState = State(initialValue: provider.migrateLegacyParallelModelsIfNeeded())
        self._systemPromptText = State(initialValue: Defaults[provider.systemPromptKey])
        self._cachedPathText = State(initialValue: Defaults[provider.cachedExecutablePathKey])
        self._cachedVersionText = State(initialValue: Defaults[provider.cachedVersionKey])
        self._cachedUsableFlag = State(initialValue: Defaults[provider.cachedUsableKey])
    }

    private var modelBinding: Binding<String> {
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

    private var parallelEntriesBinding: Binding<[ParallelModelEntry]> {
        Binding(
            get: { parallelEntriesState },
            set: { newValue in
                parallelEntriesState = newValue
                if Defaults[provider.parallelEntriesKey] != newValue {
                    Defaults[provider.parallelEntriesKey] = newValue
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

    private var activeDiscoveredAgents: [ACPDiscoveredAgent] {
        if !discoveryCoordinator.discoveredAgents.isEmpty {
            return discoveryCoordinator.discoveredAgents
        }
        return connectionManager.discoveredAgents
    }

    private var currentDiscoveryAgent: ACPDiscoveredAgent? {
        discoveryCoordinator.agent(for: provider.acpProviderID) ?? connectionManager.currentDiscovery
    }

    private var isDiscoveryRunning: Bool {
        discoveryCoordinator.isDiscovering || connectionManager.isDiscovering
    }

    private var activeDiscoveryError: String? {
        discoveryCoordinator.lastDiscoveryError ?? connectionManager.discoveryError
    }

    private var parallelFetchedModelIDs: [String] {
        if provider.acpProviderID.isNativeACP {
            return cachedCatalog.models.map(\.id)
        }
        return provider.acpProviderID.presetModels.map(\.id)
    }

    var body: some View {
        SettingsLightCanvas {
            safetyBannerCard

            SettingsLightSection(
                "本机 CLI 探测与状态",
                subtitle: "优先扫描原生安装目录（~/.local/bin、~/.opencode/bin、Homebrew 等），自动识别 PATH 遮蔽与版本门禁。"
            ) {
                HStack(spacing: 6) {
                    if isDiscoveryRunning {
                        ProgressView()
                            .controlSize(.small)
                        Button("取消") {
                            discoveryCoordinator.cancelDiscovery()
                            connectionManager.cancelInFlight()
                        }
                        .controlSize(.small)
                    } else {
                        Button {
                            Task { await triggerDiscovery(force: true) }
                        } label: {
                            Label("探测 / 刷新本机 CLI", systemImage: "magnifyingglass")
                                .font(.system(size: 11.5, weight: .medium))
                        }
                        .controlSize(.small)
                    }
                }
            } content: {
                currentCLIStatusView
                SettingsLightDivider()
                allCLIsOverviewSection
            }

            SettingsLightSection(
                "模型与只读握手",
                subtitle: provider.acpProviderID.isNativeACP
                    ? "支持通过 ACP `session/new` 零 Token 拉取并缓存本机已授权模型列表，并执行只读 `initialize` 握手测试。"
                    : "Tier 2 只读流式 CLI：内置官方常用模型预设（零 Token），通过标准输入传入文本，握手仅校验可执行文件与版本。"
            ) {
                modelAndHandshakeSection
            }

            SettingsLightSection(
                "Parallel Models",
                subtitle: "可同时添加多个本地 CLI 模型或独立端点模型进行并行对比输出。"
            ) {
                ParallelModelsList(
                    providerID: provider.id,
                    primaryBaseURL: "",
                    defaultProviderKind: provider.defaultParallelProviderKind,
                    fetchedModels: parallelFetchedModelIDs,
                    entries: parallelEntriesBinding,
                    metaService: metaService,
                    defaultModel: modelText
                )
            }

            SettingsLightSection("System Prompt") {
                TextEditor(text: systemPromptBinding)
                    .font(.system(.body, design: .monospaced))
                    .foregroundStyle(LightThemeTokens.textPrimary)
                    .scrollContentBackground(.hidden)
                    .frame(minHeight: 80, maxHeight: 140)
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
        }
        .task(id: provider.id) {
            await performInitialSyncIfNeeded()
        }
        .onDisappear {
            connectionManager.cancelInFlight()
        }
        .onReceive(Defaults.publisher(provider.modelKey).map(\.newValue)) { newValue in
            if modelText != newValue { modelText = newValue }
        }
        .onReceive(Defaults.publisher(provider.cachedModelCatalogKey).map(\.newValue)) { newCatalog in
            let sanitized = newCatalog.sanitized()
            if cachedCatalog != sanitized {
                cachedCatalog = sanitized
                connectionManager.modelCatalog = sanitized
                if provider.acpProviderID.isNativeACP {
                    connectionManager.availableModels = sanitized.models.map(\.id)
                }
            }
        }
        .onReceive(Defaults.publisher(provider.parallelEntriesKey).map(\.newValue)) { newValue in
            if parallelEntriesState != newValue { parallelEntriesState = newValue }
        }
        .onReceive(Defaults.publisher(provider.systemPromptKey).map(\.newValue)) { newValue in
            if systemPromptText != newValue { systemPromptText = newValue }
        }
        .onReceive(Defaults.publisher(provider.cachedExecutablePathKey).map(\.newValue)) { newValue in
            if cachedPathText != newValue { cachedPathText = newValue }
        }
        .onReceive(Defaults.publisher(provider.cachedVersionKey).map(\.newValue)) { newValue in
            if cachedVersionText != newValue { cachedVersionText = newValue }
        }
        .onReceive(Defaults.publisher(provider.cachedUsableKey).map(\.newValue)) { newValue in
            if cachedUsableFlag != newValue { cachedUsableFlag = newValue }
        }
    }

    // MARK: - Read-Only Safety Banner

    private var safetyBannerCard: some View {
        SettingsLightCard(spacing: 8, padding: 12) {
            HStack(spacing: 8) {
                PrivacyBadgeView(
                    kind: .localCLIAccount(
                        label: String(localized: "本地 CLI · \(provider.acpProviderID.shortLabel)")
                    )
                )
                Text(provider.acpProviderID.isNativeACP ? "Tier 1 · Native ACP (Stdio)" : "Tier 2 · CLI Stream (Read-Only)")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(LightThemeTokens.activePillText)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(LightThemeTokens.activePillBackground, in: Capsule())
                Spacer()
            }

            Text("仅只读模式（`advisory`）：禁用文件写入与终端执行，直接复用本机已登录 CLI，绝不提取或保存账号密钥。")
                .font(.system(size: 11.5))
                .foregroundStyle(LightThemeTokens.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: - Current CLI Status & All 5 CLIs Overview

    @ViewBuilder
    private var currentCLIStatusView: some View {
        let current = currentDiscoveryAgent
        let displayPath: String = {
            if let path = current?.displayPath() { return path }
            if !cachedPathText.isEmpty { return ACPErrorSanitizer.redactHomePath(cachedPathText) }
            return String(localized: "尚未探测或未安装（点击右上角刷新）")
        }()
        let versionLabel: String = {
            if let v = current?.versionString, !v.isEmpty { return v }
            if !cachedVersionText.isEmpty { return cachedVersionText }
            return "—"
        }()

        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text(provider.displayName)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(LightThemeTokens.textPrimary)

                statusPill(
                    isInstalled: current?.isInstalled ?? !cachedPathText.isEmpty,
                    isUsable: current?.isUsable ?? cachedUsableFlag
                )

                Spacer()

                Text("版本：\(versionLabel)")
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(LightThemeTokens.textSecondary)
            }

            HStack(spacing: 6) {
                Text("路径：")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(LightThemeTokens.textSecondary)
                Text(displayPath)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(LightThemeTokens.textPrimary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
            }

            if let upgradeHint = current?.upgradeHint {
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(LightThemeTokens.fallbackBannerText)
                    Text(upgradeHint)
                        .font(.system(size: 11))
                        .foregroundStyle(LightThemeTokens.fallbackBannerText)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(LightThemeTokens.fallbackBannerBackground)
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .stroke(LightThemeTokens.fallbackBannerBorder, lineWidth: 1)
                )
            }

            if let current, current.isShadowedByPATH, let shadowed = current.shadowedDisplayPath() {
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: "arrow.triangle.branch")
                        .font(.system(size: 11))
                        .foregroundStyle(LightThemeTokens.fallbackBannerText)
                    Text("检测到 PATH 遮蔽：当前 `$PATH` 优先命中 `\(shadowed)`，MoePeekPlus 已自动锁定原生安装目录以避免旧版干扰。")
                        .font(.system(size: 11))
                        .foregroundStyle(LightThemeTokens.fallbackBannerText)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(LightThemeTokens.fallbackBannerBackground)
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .stroke(LightThemeTokens.fallbackBannerBorder, lineWidth: 1)
                )
            }

            if let discoveryError = activeDiscoveryError {
                Text(discoveryError)
                    .font(.system(size: 11))
                    .foregroundStyle(LightThemeTokens.errorText)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private var allCLIsOverviewSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("本机 5 大本地 AI CLI 状态总览")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(LightThemeTokens.textSecondary)

            if activeDiscoveredAgents.isEmpty {
                Text("点击上方「探测 / 刷新本机 CLI」一键扫描 agy / opencode / gemini / claude / codex。")
                    .font(.system(size: 11))
                    .foregroundStyle(LightThemeTokens.textTertiary)
            } else {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(activeDiscoveredAgents) { item in
                        HStack(spacing: 8) {
                            Text(item.providerID.displayName)
                                .font(.system(size: 11.5, weight: item.providerID == provider.acpProviderID ? .semibold : .regular))
                                .foregroundStyle(LightThemeTokens.textPrimary)
                                .frame(width: 120, alignment: .leading)

                            statusPill(isInstalled: item.isInstalled, isUsable: item.isUsable)

                            if let v = item.versionString, !v.isEmpty {
                                Text("v\(v)")
                                    .font(.system(size: 10.5, design: .monospaced))
                                    .foregroundStyle(LightThemeTokens.textSecondary)
                            }

                            if item.isShadowedByPATH {
                                Text("PATH 遮蔽")
                                    .font(.system(size: 9.5, weight: .semibold))
                                    .foregroundStyle(LightThemeTokens.fallbackBannerText)
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 1)
                                    .background(LightThemeTokens.fallbackBannerBackground, in: Capsule())
                            }

                            Spacer(minLength: 4)

                            if let path = item.displayPath() {
                                Text(path)
                                    .font(.system(size: 10, design: .monospaced))
                                    .foregroundStyle(LightThemeTokens.textTertiary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            }
                        }
                        .padding(.vertical, 2)
                    }
                }
            }
        }
    }

    private func statusPill(isInstalled: Bool, isUsable: Bool) -> some View {
        let label: String
        let fg: Color
        let bg: Color
        if isInstalled && isUsable {
            label = "已就绪"
            fg = LightThemeTokens.localBadgeText
            bg = LightThemeTokens.localBadgeBackground
        } else if isInstalled {
            label = "需升级"
            fg = LightThemeTokens.fallbackBannerText
            bg = LightThemeTokens.fallbackBannerBackground
        } else {
            label = "未检测到"
            fg = LightThemeTokens.textSecondary
            bg = LightThemeTokens.subtleSurface
        }
        return Text(label)
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(fg)
            .padding(.horizontal, 6)
            .padding(.vertical, 1.5)
            .background(bg, in: Capsule())
    }

    // MARK: - Model Selection & Read-Only Handshake Test

    private var modelAndHandshakeSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Default Model（默认跟随 CLI 当前模型）")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(LightThemeTokens.textPrimary)

                ACPModelPickerRow(
                    providerID: provider.acpProviderID,
                    mode: .providerSettings,
                    modelID: modelBinding,
                    catalog: cachedCatalog,
                    isFetching: connectionManager.isFetchingModels,
                    fetchError: connectionManager.modelFetchError,
                    onRefresh: provider.acpProviderID.isNativeACP ? {
                        Task { await triggerModelCatalogFetch(silent: false) }
                    } : nil,
                    onCancelFetch: {
                        connectionManager.cancelModelFetch()
                    }
                )
            }

            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Button {
                        Task {
                            await connectionManager.testConnection {
                                try await provider.probeReadOnly()
                            }
                        }
                    } label: {
                        Label("测试只读连接 / 握手", systemImage: "bolt.horizontal")
                    }
                    .disabled(connectionManager.isTestingConnection)

                    if connectionManager.isTestingConnection {
                        ProgressView()
                            .controlSize(.small)
                        Button("取消") {
                            connectionManager.cancelInFlight()
                        }
                        .controlSize(.small)
                    }
                }

                if let result = connectionManager.testResult {
                    switch result {
                    case let .success(protocolVersion, agentName, latencyMs):
                        let detail = protocolVersion > 0
                            ? "ACP v\(protocolVersion) · \(agentName ?? provider.displayName) (\(latencyMs)ms)"
                            : "\(agentName ?? provider.displayName) 就绪 (\(latencyMs)ms)"
                        Label(detail, systemImage: "checkmark.circle.fill")
                            .foregroundStyle(LightThemeTokens.toastCheckmark)
                            .font(.caption)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    case let .failure(message):
                        Label(message, systemImage: "xmark.circle.fill")
                            .foregroundStyle(LightThemeTokens.errorText)
                            .font(.caption)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .textSelection(.enabled)
                    }
                }
            }
        }
    }

    // MARK: - Helpers

    private func performInitialSyncIfNeeded() async {
        if autoDiscoverOnAppear {
            _ = await triggerDiscovery(force: false)
        }
        guard !Task.isCancelled else { return }

        let latestCatalog = Defaults[provider.cachedModelCatalogKey]
        if cachedCatalog != latestCatalog {
            cachedCatalog = latestCatalog
        }

        if autoFetchIfCacheEmpty,
           discoveryCoordinator.shouldAutoFetchCatalog(
               for: provider.acpProviderID,
               isConfigured: provider.isConfigured,
               cachedCatalog: latestCatalog
           )
        {
            discoveryCoordinator.markAutoFetchAttempted(for: provider.acpProviderID)
            await triggerModelCatalogFetch(silent: true)
        }
    }

    @discardableResult
    private func triggerDiscovery(force: Bool) async -> [ACPDiscoveredAgent] {
        let results = await discoveryCoordinator.discoverIfNeeded(force: force)
        connectionManager.discoveredAgents = results
        return results
    }

    private func triggerModelCatalogFetch(silent: Bool) async {
        await connectionManager.fetchModelCatalog(
            silent: silent,
            runner: {
                try await provider.fetchModelCatalog(persistToDefaults: false)
            },
            onCatalogFetched: { fetched in
                provider.saveModelCatalog(fetched)
                cachedCatalog = fetched
            }
        )
    }
}
