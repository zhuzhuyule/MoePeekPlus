import AppKit
import Defaults
import SwiftUI
import XCTest
@testable import MoePeekPlus

final class ACPModelPickerAndDiscoveryTests: XCTestCase {
    // MARK: - Mocks

    private final class CountingEnvironmentProbe: ACPEnvironmentProbing, @unchecked Sendable {
        let homeDirectory: String
        let pathEnvironment: String
        private let executables: Set<String>
        private let versions: [String: String]
        private let lock = NSLock()
        private var _versionCallCount: Int = 0
        private let artificialDelay: Duration?

        init(
            homeDirectory: String = "/Users/mockuser",
            pathEnvironment: String = "/opt/homebrew/bin:/usr/local/bin:/usr/bin",
            executables: Set<String>,
            versions: [String: String],
            artificialDelay: Duration? = nil
        ) {
            self.homeDirectory = homeDirectory
            self.pathEnvironment = pathEnvironment
            self.executables = executables
            self.versions = versions
            self.artificialDelay = artificialDelay
        }

        var versionCallCount: Int {
            lock.withLock { _versionCallCount }
        }

        func isExecutableFile(atPath path: String) -> Bool {
            executables.contains(path)
        }

        func resolveSymlink(atPath path: String) -> String {
            path
        }

        func runVersionCommand(executablePath: String, args: [String], timeout: Duration) async -> String? {
            lock.withLock { _versionCallCount += 1 }
            if let artificialDelay {
                try? await Task.sleep(for: artificialDelay)
            }
            return versions[executablePath]
        }
    }

    private final class MockCatalogAdapter: UnifiedAcpAdapter, @unchecked Sendable {
        let id: ACPProviderID
        var tier: ACPAdapterTier { id.tier }

        private let lock = NSLock()
        private var _openSessionCount = 0
        private var _closeSessionCount = 0
        private var _probeCount = 0
        private var nextResult: Result<ACPSessionInfo, Error>
        private let delay: Duration?

        init(
            id: ACPProviderID,
            result: Result<ACPSessionInfo, Error>,
            delay: Duration? = nil
        ) {
            self.id = id
            self.nextResult = result
            self.delay = delay
        }

        var openSessionCount: Int { lock.withLock { _openSessionCount } }
        var closeSessionCount: Int { lock.withLock { _closeSessionCount } }
        var probeCount: Int { lock.withLock { _probeCount } }

        func updateResult(_ result: Result<ACPSessionInfo, Error>) {
            lock.withLock { nextResult = result }
        }

        func probe(agent: ACPAgentDescriptor, client: ACPClientIdentity, timeout: Duration) async throws -> ACPProbeResult {
            lock.withLock { _probeCount += 1 }
            return ACPProbeResult(protocolVersion: 1, agentInfo: ACPAgentInfo(name: id.displayName, title: nil, version: "1.0"), authMethods: [], latencyMs: 5)
        }

        func openSession(config: ACPSessionConfig) async throws -> ACPSessionInfo {
            try ACPComplianceValidator.assertCompliantSessionConfig(config)
            lock.withLock { _openSessionCount += 1 }
            if let delay {
                try await Task.sleep(for: delay)
            }
            let result = lock.withLock { nextResult }
            return try result.get()
        }

        func setConfigOption(sessionId: String, optionId: String, value: String) async throws {}

        func prompt(sessionId: String, prompt: String, modelId: String?, timeout: Duration) -> AsyncThrowingStream<UnifiedAcpEvent, Error> {
            AsyncThrowingStream { continuation in
                continuation.yield(.textDelta(text: "ok"))
                continuation.yield(.done(stopReason: "end_turn"))
                continuation.finish()
            }
        }

        func cancelTurn(sessionId: String) async {}

        func closeSession(sessionId: String) async {
            lock.withLock { _closeSessionCount += 1 }
        }
    }

    // MARK: - Defaults Snapshot / Restore Hygiene

    private struct SavedACPDefaults {
        var paths: [ACPProviderID: String] = [:]
        var versions: [ACPProviderID: String] = [:]
        var usables: [ACPProviderID: Bool] = [:]
        var models: [ACPProviderID: String] = [:]
        var catalogs: [ACPProviderID: ACPModelCatalogCache] = [:]
        var lastDiscoveryAt: Date?
        var discoveryRevision: Int = 0
        var routeFast: ModelRouteTarget?
        var routeAdvanced: ModelRouteTarget?
        var routeTranslation: ModelRouteTarget?
        var routeTranslationInherit: Bool = true
    }

    @MainActor
    private func snapshotDefaults() -> SavedACPDefaults {
        var saved = SavedACPDefaults()
        for pid in ACPProviderID.allCases {
            let p = ACPLocalAgentProvider(acpProviderID: pid)
            saved.paths[pid] = Defaults[p.cachedExecutablePathKey]
            saved.versions[pid] = Defaults[p.cachedVersionKey]
            saved.usables[pid] = Defaults[p.cachedUsableKey]
            saved.models[pid] = Defaults[p.modelKey]
            saved.catalogs[pid] = Defaults[p.cachedModelCatalogKey]
        }
        saved.lastDiscoveryAt = Defaults[.acpLastDiscoveryAt]
        saved.discoveryRevision = Defaults[.acpDiscoveryRevision]
        saved.routeFast = Defaults[.modelRouteFast]
        saved.routeAdvanced = Defaults[.modelRouteAdvanced]
        saved.routeTranslation = Defaults[.modelRouteTranslation]
        saved.routeTranslationInherit = Defaults[.modelRouteTranslationInheritPrimary]
        return saved
    }

    @MainActor
    private func restoreDefaults(_ saved: SavedACPDefaults) {
        for pid in ACPProviderID.allCases {
            let p = ACPLocalAgentProvider(acpProviderID: pid)
            Defaults[p.cachedExecutablePathKey] = saved.paths[pid] ?? ""
            Defaults[p.cachedVersionKey] = saved.versions[pid] ?? ""
            Defaults[p.cachedUsableKey] = saved.usables[pid] ?? false
            Defaults[p.modelKey] = saved.models[pid] ?? ""
            Defaults[p.cachedModelCatalogKey] = saved.catalogs[pid] ?? .empty
        }
        Defaults[.acpLastDiscoveryAt] = saved.lastDiscoveryAt
        Defaults[.acpDiscoveryRevision] = saved.discoveryRevision
        Defaults[.modelRouteFast] = saved.routeFast
        Defaults[.modelRouteAdvanced] = saved.routeAdvanced
        Defaults[.modelRouteTranslation] = saved.routeTranslation
        Defaults[.modelRouteTranslationInheritPrimary] = saved.routeTranslationInherit
    }

    // MARK: - 1. Silent Auto-Discovery & `isConfigured` Sync (Zero Tier 1 Session Spawn)

    @MainActor
    func testBackgroundDiscoveryUpdatesDefaultsIsConfiguredRevisionAndSpawnsZeroSessions() async {
        let saved = snapshotDefaults()
        defer { restoreDefaults(saved) }

        for pid in ACPProviderID.allCases {
            ACPLocalAgentProvider(acpProviderID: pid).clearDiscoveryCache()
        }
        Defaults[.acpLastDiscoveryAt] = nil
        Defaults[.acpDiscoveryRevision] = 10

        let probe = CountingEnvironmentProbe(
            executables: [
                "/Users/mockuser/.local/bin/agy",
                "/Users/mockuser/.opencode/bin/opencode",
                "/opt/homebrew/bin/claude",
            ],
            versions: [
                "/Users/mockuser/.local/bin/agy": "agy 1.5.20",
                "/Users/mockuser/.opencode/bin/opencode": "opencode 0.3.1",
                "/opt/homebrew/bin/claude": "2.1.4 (Claude Code)",
            ],
            artificialDelay: .milliseconds(25)
        )
        let discovery = ACPDiscovery(probe: probe, versionTimeout: .seconds(2))
        let coordinator = ACPDiscoveryCoordinator(discovery: discovery, timeout: .seconds(4))

        // Concurrent non-force calls must coalesce into single-flight execution.
        async let firstRun = coordinator.discoverIfNeeded(force: false)
        async let secondRun = coordinator.discoverIfNeeded(force: false)
        let (r1, r2) = await (firstRun, secondRun)

        XCTAssertEqual(r1.count, ACPProviderID.allCases.count)
        XCTAssertEqual(r1, r2)
        XCTAssertEqual(probe.versionCallCount, 3, "Single-flight must probe only the 3 installed CLIs once")
        XCTAssertEqual(coordinator.discoveryRevision, 11)
        XCTAssertEqual(Defaults[.acpDiscoveryRevision], 11)
        XCTAssertNotNil(coordinator.lastDiscoveryAt)
        XCTAssertNotNil(Defaults[.acpLastDiscoveryAt])
        XCTAssertTrue(coordinator.hasCompletedDiscoveryInSession)
        XCTAssertFalse(coordinator.isDiscovering)

        // Verify `isConfigured` reflects discovered usability immediately.
        XCTAssertTrue(ACPLocalAgentProvider(acpProviderID: .antigravity).isConfigured)
        XCTAssertTrue(ACPLocalAgentProvider(acpProviderID: .opencode).isConfigured)
        XCTAssertTrue(ACPLocalAgentProvider(acpProviderID: .claude).isConfigured)
        XCTAssertFalse(ACPLocalAgentProvider(acpProviderID: .gemini).isConfigured)
        XCTAssertFalse(ACPLocalAgentProvider(acpProviderID: .codex).isConfigured)

        // Subsequent non-force call returns cached results with zero extra subprocess probing.
        let cachedRun = await coordinator.discoverIfNeeded(force: false)
        XCTAssertEqual(cachedRun, r1)
        XCTAssertEqual(probe.versionCallCount, 3)

        // Below-minimum agy version (1.4.0 < 1.5.1) must be marked unusable (`isConfigured == false`).
        let outdatedProbe = CountingEnvironmentProbe(
            executables: ["/Users/mockuser/.local/bin/agy"],
            versions: ["/Users/mockuser/.local/bin/agy": "agy 1.4.0"]
        )
        let outdatedCoord = ACPDiscoveryCoordinator(
            discovery: ACPDiscovery(probe: outdatedProbe, versionTimeout: .seconds(2)),
            timeout: .seconds(4)
        )
        _ = await outdatedCoord.discoverIfNeeded(force: true)
        XCTAssertFalse(ACPLocalAgentProvider(acpProviderID: .antigravity).isConfigured)
        XCTAssertEqual(outdatedCoord.agent(for: .antigravity)?.meetsMinimumVersion, false)
        XCTAssertEqual(Defaults[.acpDiscoveryRevision], 12)
    }

    // MARK: - 2. Model Catalog Persistence (`id` + `name` + `currentModelId` + `updatedAt`)

    @MainActor
    func testModelCatalogPersistenceSurvivesProviderReinstantiation() {
        let saved = snapshotDefaults()
        defer { restoreDefaults(saved) }

        let fixedDate = Date(timeIntervalSince1970: 1_764_576_000)
        let expectedCatalog = ACPModelCatalogCache(
            models: [
                ACPModelInfo(id: "gemini-2.5-pro", name: "Gemini 2.5 Pro"),
                ACPModelInfo(id: "gemini-2.5-flash", name: "Gemini 2.5 Flash"),
                ACPModelInfo(id: "custom-raw-id", name: "custom-raw-id"),
            ],
            currentModelId: "gemini-2.5-pro",
            updatedAt: fixedDate
        )

        let writer = ACPLocalAgentProvider(acpProviderID: .gemini)
        writer.saveModelCatalog(expectedCatalog)

        // Recreate fresh provider instance (simulating closing & reopening Settings / app restart).
        let reader = ACPLocalAgentProvider(acpProviderID: .gemini)
        let restored = reader.cachedModelCatalog

        XCTAssertEqual(restored.models, expectedCatalog.models)
        XCTAssertEqual(restored.models.map(\.id), ["gemini-2.5-pro", "gemini-2.5-flash", "custom-raw-id"])
        XCTAssertEqual(restored.models.map(\.name), ["Gemini 2.5 Pro", "Gemini 2.5 Flash", "custom-raw-id"])
        XCTAssertEqual(restored.currentModelId, "gemini-2.5-pro")
        XCTAssertEqual(restored.updatedAt?.timeIntervalSince1970 ?? 0, fixedDate.timeIntervalSince1970, accuracy: 0.001)
        XCTAssertEqual(reader.effectiveModels, expectedCatalog.models)
        XCTAssertEqual(restored.displayLabel(forModelID: "gemini-2.5-pro"), "Gemini 2.5 Pro")
    }

    // MARK: - 3. Tier 1 Cache Hit, Empty-Cache Auto-Fetch Guard, Refresh Persist, Error Sanitization & Cancel

    @MainActor
    func testTier1ModelCatalogFetchPersistRefreshErrorSanitizationAndSingleFlightCancel() async throws {
        let saved = snapshotDefaults()
        defer { restoreDefaults(saved) }

        let probe = CountingEnvironmentProbe(
            executables: ["/Users/mockuser/.local/bin/agy"],
            versions: ["/Users/mockuser/.local/bin/agy": "agy 1.5.22"]
        )
        let discovery = ACPDiscovery(probe: probe)
        let initialSession = ACPSessionInfo(
            sessionId: "sess-1",
            currentModelId: "claude-sonnet-4-5",
            availableModels: [
                ACPModelInfo(id: "claude-sonnet-4-5", name: "Claude Sonnet 4.5"),
                ACPModelInfo(id: "gemini-2.5-pro", name: "Gemini 2.5 Pro"),
            ],
            currentModeId: "default",
            configOptions: []
        )
        let mockAdapter = MockCatalogAdapter(id: .antigravity, result: .success(initialSession))
        let provider = ACPLocalAgentProvider(
            acpProviderID: .antigravity,
            discovery: discovery,
            adapterFactory: { _ in mockAdapter }
        )
        provider.clearModelCatalog()
        provider.applyDiscoveryResult(ACPDiscoveredAgent(
            providerID: .antigravity,
            executablePath: "/Users/mockuser/.local/bin/agy",
            resolvedPath: "/Users/mockuser/.local/bin/agy",
            versionString: "1.5.22",
            parsedVersion: ACPSemanticVersion(major: 1, minor: 5, patch: 22),
            meetsMinimumVersion: true,
            upgradeHint: nil,
            isShadowedByPATH: false,
            shadowedPATHBinary: nil
        ))

        let coordinator = ACPDiscoveryCoordinator(discovery: discovery, persistToGlobalDefaults: false)

        // Empty cache + usable Tier 1 -> auto-fetch allowed once.
        XCTAssertTrue(
            coordinator.shouldAutoFetchCatalog(
                for: .antigravity,
                isConfigured: provider.isConfigured,
                cachedCatalog: provider.cachedModelCatalog
            )
        )
        coordinator.markAutoFetchAttempted(for: .antigravity)
        // Once attempted, never auto-triggers again in the same lifecycle (anti-risk guard).
        XCTAssertFalse(
            coordinator.shouldAutoFetchCatalog(
                for: .antigravity,
                isConfigured: provider.isConfigured,
                cachedCatalog: provider.cachedModelCatalog
            )
        )

        // Fetch catalog via ConnectionManager and verify persistence + immediate session close.
        let manager = ACPLocalAgentConnectionManager(providerID: .antigravity)
        await manager.fetchModelCatalog(
            runner: { try await provider.fetchModelCatalog() }
        )

        XCTAssertFalse(manager.isFetchingModels)
        XCTAssertNil(manager.modelFetchError)
        XCTAssertEqual(mockAdapter.openSessionCount, 1)
        XCTAssertEqual(mockAdapter.closeSessionCount, 1)
        XCTAssertEqual(provider.cachedModelCatalog.models.count, 2)
        XCTAssertEqual(provider.cachedModelCatalog.currentModelId, "claude-sonnet-4-5")
        XCTAssertNotNil(provider.cachedModelCatalog.updatedAt)

        // Even after resetting session tracking, non-empty cache hit suppresses auto-fetch.
        coordinator.resetAutoFetchTracking()
        XCTAssertFalse(
            coordinator.shouldAutoFetchCatalog(
                for: .antigravity,
                isConfigured: provider.isConfigured,
                cachedCatalog: provider.cachedModelCatalog
            )
        )

        // Explicit refresh updates persisted catalog.
        let refreshedSession = ACPSessionInfo(
            sessionId: "sess-2",
            currentModelId: "gemini-2.5-pro",
            availableModels: [
                ACPModelInfo(id: "gemini-2.5-pro", name: "Gemini 2.5 Pro"),
                ACPModelInfo(id: "o3", name: "OpenAI o3"),
                ACPModelInfo(id: "claude-opus-4-1", name: "Claude Opus 4.1"),
            ],
            currentModeId: "default",
            configOptions: []
        )
        mockAdapter.updateResult(.success(refreshedSession))
        await manager.fetchModelCatalog(
            runner: { try await provider.fetchModelCatalog() }
        )
        XCTAssertEqual(provider.cachedModelCatalog.models.map(\.id), ["gemini-2.5-pro", "o3", "claude-opus-4-1"])
        XCTAssertEqual(provider.cachedModelCatalog.currentModelId, "gemini-2.5-pro")
        XCTAssertEqual(mockAdapter.openSessionCount, 2)
        XCTAssertEqual(mockAdapter.closeSessionCount, 2)

        // Failed refresh must sanitize error AND keep existing usable cached catalog intact.
        mockAdapter.updateResult(.failure(
            ACPError.handshakeFailed(message: "token ya29.a0AfH6SM_SECRET_TOKEN_XYZ failed at /Users/zac/private")
        ))
        await manager.fetchModelCatalog(
            silent: false,
            runner: { try await provider.fetchModelCatalog() }
        )
        XCTAssertFalse(manager.isFetchingModels)
        XCTAssertNotNil(manager.modelFetchError)
        XCTAssertFalse(manager.modelFetchError?.contains("ya29.a0AfH6SM_SECRET_TOKEN_XYZ") ?? true)
        XCTAssertEqual(
            provider.cachedModelCatalog.models.map(\.id),
            ["gemini-2.5-pro", "o3", "claude-opus-4-1"],
            "Failed refresh must not wipe existing persisted model catalog"
        )
        XCTAssertEqual(manager.modelCatalog.models.map(\.id), ["gemini-2.5-pro", "o3", "claude-opus-4-1"])

        // Cancel in-flight model fetch immediately clears loading state without sticking.
        let slowAdapter = MockCatalogAdapter(id: .antigravity, result: .success(refreshedSession), delay: .seconds(5))
        let slowProvider = ACPLocalAgentProvider(
            acpProviderID: .antigravity,
            discovery: discovery,
            adapterFactory: { _ in slowAdapter }
        )
        let cancelTask = Task { @MainActor in
            await manager.fetchModelCatalog(runner: { try await slowProvider.fetchModelCatalog() })
        }
        try? await Task.sleep(for: .milliseconds(30))
        XCTAssertTrue(manager.isFetchingModels)
        manager.cancelModelFetch()
        XCTAssertFalse(manager.isFetchingModels)
        await cancelTask.value
        XCTAssertFalse(manager.isFetchingModels)
    }

    // MARK: - 4. Tier 2 Official Zero-Token Presets & Custom Model Override

    @MainActor
    func testTier2PresetsZeroExternalCallsAndCustomModelCanonicalArgs() async throws {
        // Tier 1 presets are empty; Tier 2 presets are populated with official shortcuts.
        XCTAssertTrue(ACPProviderID.antigravity.presetModels.isEmpty)
        XCTAssertTrue(ACPProviderID.opencode.presetModels.isEmpty)
        XCTAssertTrue(ACPProviderID.gemini.presetModels.isEmpty)
        XCTAssertGreaterThanOrEqual(ACPProviderID.claude.presetModels.count, 5)
        XCTAssertGreaterThanOrEqual(ACPProviderID.codex.presetModels.count, 5)
        XCTAssertTrue(ACPProviderID.claude.presetModels.contains { $0.id == "sonnet" })
        XCTAssertTrue(ACPProviderID.claude.presetModels.contains { $0.id == "opus" })
        XCTAssertTrue(ACPProviderID.codex.presetModels.contains { $0.id == "gpt-5.3-codex" })

        let probe = CountingEnvironmentProbe(executables: [], versions: [:])
        let claudeAdapter = MockCatalogAdapter(
            id: .claude,
            result: .failure(ACPError.handshakeFailed(message: "must not be called"))
        )
        let codexAdapter = MockCatalogAdapter(
            id: .codex,
            result: .failure(ACPError.handshakeFailed(message: "must not be called"))
        )

        let claudeProvider = ACPLocalAgentProvider(
            acpProviderID: .claude,
            discovery: ACPDiscovery(probe: probe),
            adapterFactory: { _ in claudeAdapter }
        )
        let codexProvider = ACPLocalAgentProvider(
            acpProviderID: .codex,
            discovery: ACPDiscovery(probe: probe),
            adapterFactory: { _ in codexAdapter }
        )

        let claudeCatalog = try await claudeProvider.fetchModelCatalog()
        let codexCatalog = try await codexProvider.fetchModelCatalog()

        XCTAssertEqual(claudeCatalog.models, ACPProviderID.claude.presetModels)
        XCTAssertEqual(codexCatalog.models, ACPProviderID.codex.presetModels)
        XCTAssertEqual(probe.versionCallCount, 0, "Tier 2 model catalog must never spawn subprocesses")
        XCTAssertEqual(claudeAdapter.openSessionCount, 0)
        XCTAssertEqual(claudeAdapter.probeCount, 0)
        XCTAssertEqual(codexAdapter.openSessionCount, 0)
        XCTAssertEqual(codexAdapter.probeCount, 0)

        // Auto-fetch guard is always false for Tier 2.
        let coord = ACPDiscoveryCoordinator(discovery: ACPDiscovery(probe: probe), persistToGlobalDefaults: false)
        XCTAssertFalse(coord.shouldAutoFetchCatalog(for: .claude, isConfigured: true, cachedCatalog: .empty))
        XCTAssertFalse(coord.shouldAutoFetchCatalog(for: .codex, isConfigured: true, cachedCatalog: .empty))

        // Custom model ID override maps cleanly to CLI flags.
        let claudeArgs = ACPProviderID.claude.canonicalArgs(modelID: "claude-opus-4-5-custom")
        XCTAssertTrue(claudeArgs.contains("--model"))
        if let idx = claudeArgs.firstIndex(of: "--model") {
            XCTAssertEqual(claudeArgs[claudeArgs.index(after: idx)], "claude-opus-4-5-custom")
        }

        let codexArgs = ACPProviderID.codex.canonicalArgs(modelID: "o4-mini-custom")
        XCTAssertTrue(codexArgs.contains("-m"))
        if let idx = codexArgs.firstIndex(of: "-m") {
            XCTAssertEqual(codexArgs[codexArgs.index(after: idx)], "o4-mini-custom")
        }
    }

    // MARK: - 5. Picker State Machine, Routing Fallback Priority, ModelTierRouter & Light-Theme Render

    @MainActor
    func testPickerStateMachineRoutingFallbackPriorityAndModelTierRouterPassthrough() {
        let saved = snapshotDefaults()
        defer { restoreDefaults(saved) }

        let catalog = ACPModelCatalogCache(
            models: [
                ACPModelInfo(id: "gemini-2.5-pro", name: "Gemini 2.5 Pro"),
                ACPModelInfo(id: "gemini-2.5-flash", name: "Gemini 2.5 Flash"),
            ],
            currentModelId: "gemini-2.5-pro",
            updatedAt: Date(timeIntervalSince1970: 1_764_576_000)
        )

        // Default label priority in provider settings mode.
        XCTAssertEqual(
            ACPModelPickerLogic.effectiveDefaultLabel(
                mode: .providerSettings,
                configuredProviderDefaultModel: nil,
                cachedCatalog: catalog
            ),
            "跟随 CLI 默认（Gemini 2.5 Pro）"
        )
        XCTAssertEqual(
            ACPModelPickerLogic.effectiveDefaultLabel(
                mode: .providerSettings,
                configuredProviderDefaultModel: nil,
                cachedCatalog: .empty
            ),
            "跟随 CLI 默认"
        )

        // Default label priority in routing override mode:
        // configuredProviderDefaultModel > cachedCatalog.currentModelId > "CLI 默认".
        XCTAssertEqual(
            ACPModelPickerLogic.effectiveDefaultLabel(
                mode: .routingOverride,
                configuredProviderDefaultModel: "gemini-2.5-flash",
                cachedCatalog: catalog
            ),
            "留空使用该服务商默认模型（gemini-2.5-flash）"
        )
        XCTAssertEqual(
            ACPModelPickerLogic.effectiveDefaultLabel(
                mode: .routingOverride,
                configuredProviderDefaultModel: "   ",
                cachedCatalog: catalog
            ),
            "留空使用该服务商默认模型（gemini-2.5-pro）"
        )
        XCTAssertEqual(
            ACPModelPickerLogic.effectiveDefaultLabel(
                mode: .routingOverride,
                configuredProviderDefaultModel: "",
                cachedCatalog: .empty
            ),
            "留空使用该服务商默认模型（CLI 默认）"
        )

        // Selection resolution & transitions.
        XCTAssertEqual(
            ACPModelPickerLogic.resolveSelection(currentModelID: "", availableModels: catalog.models, forceCustomMode: false),
            .followDefault
        )
        XCTAssertEqual(
            ACPModelPickerLogic.resolveSelection(currentModelID: "gemini-2.5-flash", availableModels: catalog.models, forceCustomMode: false),
            .model("gemini-2.5-flash")
        )
        XCTAssertEqual(
            ACPModelPickerLogic.resolveSelection(currentModelID: "unlisted-experimental-model", availableModels: catalog.models, forceCustomMode: false),
            .custom
        )
        XCTAssertEqual(
            ACPModelPickerLogic.resolveSelection(currentModelID: "", availableModels: catalog.models, forceCustomMode: true),
            .custom
        )

        let appliedDefault = ACPModelPickerLogic.applySelection(.followDefault, currentModelID: "unlisted-experimental-model")
        XCTAssertEqual(appliedDefault.modelID, "")
        XCTAssertFalse(appliedDefault.forceCustomMode)

        let appliedModel = ACPModelPickerLogic.applySelection(.model("gemini-2.5-pro"), currentModelID: "")
        XCTAssertEqual(appliedModel.modelID, "gemini-2.5-pro")
        XCTAssertFalse(appliedModel.forceCustomMode)

        let appliedCustom = ACPModelPickerLogic.applySelection(.custom, currentModelID: "gemini-2.5-pro")
        XCTAssertEqual(appliedCustom.modelID, "gemini-2.5-pro")
        XCTAssertTrue(appliedCustom.forceCustomMode)

        // ModelTierRouter integration with ACP providers for Fast / Advanced / Translation tiers.
        let opencode = ACPLocalAgentProvider(acpProviderID: .opencode)
        opencode.applyDiscoveryResult(ACPDiscoveredAgent(
            providerID: .opencode,
            executablePath: "/Users/mockuser/.opencode/bin/opencode",
            resolvedPath: "/Users/mockuser/.opencode/bin/opencode",
            versionString: "0.3.1",
            parsedVersion: ACPSemanticVersion(major: 0, minor: 3, patch: 1),
            meetsMinimumVersion: true,
            upgradeHint: nil,
            isShadowedByPATH: false,
            shadowedPATHBinary: nil
        ))
        let claude = ACPLocalAgentProvider(acpProviderID: .claude)
        claude.applyDiscoveryResult(ACPDiscoveredAgent(
            providerID: .claude,
            executablePath: "/opt/homebrew/bin/claude",
            resolvedPath: "/opt/homebrew/bin/claude",
            versionString: "2.1.4",
            parsedVersion: ACPSemanticVersion(major: 2, minor: 1, patch: 4),
            meetsMinimumVersion: true,
            upgradeHint: nil,
            isShadowedByPATH: false,
            shadowedPATHBinary: nil
        ))
        let registry = TranslationProviderRegistry(
            providers: [opencode, claude],
            enabledProviderIDs: { [opencode.id, claude.id] },
            providerOrder: { [opencode.id, claude.id] },
            onDemandProviderIDs: { [] }
        )

        let config = ModelTierConfig(
            fast: ModelRouteTarget(providerID: opencode.id, modelOverride: "openai/gpt-5-mini"),
            advanced: ModelRouteTarget(providerID: claude.id, modelOverride: nil),
            translation: ModelRouteTarget(providerID: claude.id, modelOverride: "sonnet"),
            translationInheritsPrimary: false
        )

        let fastRes = ModelTierRouter.resolve(tier: .fast, config: config, in: registry)
        XCTAssertFalse(fastRes.didFallback)
        XCTAssertEqual((fastRes.provider as? ModelSlotProvider)?.modelOverride, "openai/gpt-5-mini")
        XCTAssertEqual(fastRes.provider?.configurationID, opencode.id)

        let advRes = ModelTierRouter.resolve(tier: .advanced, config: config, in: registry)
        XCTAssertFalse(advRes.didFallback)
        XCTAssertNil(advRes.provider as? ModelSlotProvider, "Nil override must fall back to provider default")
        XCTAssertEqual(advRes.provider?.id, claude.id)

        let transRes = ModelTierRouter.resolve(tier: .translation, config: config, in: registry)
        XCTAssertFalse(transRes.didFallback)
        XCTAssertEqual((transRes.provider as? ModelSlotProvider)?.modelOverride, "sonnet")
        XCTAssertEqual(transRes.provider?.configurationID, claude.id)

        // Offscreen render checks across all 5 CLI providers & routing view with configured ACP providers.
        Defaults[.modelRouteFast] = ModelRouteTarget(providerID: opencode.id, modelOverride: "openai/gpt-5-mini")
        Defaults[.modelRouteAdvanced] = ModelRouteTarget(providerID: claude.id, modelOverride: "opus")
        Defaults[.modelRouteTranslationInheritPrimary] = false
        Defaults[.modelRouteTranslation] = ModelRouteTarget(providerID: claude.id, modelOverride: "sonnet")

        for pid in ACPProviderID.allCases {
            var modelValue = pid.isNativeACP ? "custom-id" : "sonnet"
            let row = ACPModelPickerRow(
                providerID: pid,
                mode: .routingOverride,
                modelID: Binding(get: { modelValue }, set: { modelValue = $0 }),
                catalog: catalog,
                configuredProviderDefaultModel: "default-m",
                isFetching: false,
                fetchError: nil,
                onRefresh: {},
                onCancelFetch: {}
            )
            let rowHost = NSHostingView(rootView: row)
            rowHost.frame = NSRect(x: 0, y: 0, width: 420, height: 120)
            rowHost.layoutSubtreeIfNeeded()
        }

        let routingView = ModelRoutingSettingsView(registry: registry)
        let routingHost = NSHostingView(rootView: routingView)
        routingHost.frame = NSRect(x: 0, y: 0, width: 720, height: 820)
        routingHost.layoutSubtreeIfNeeded()

        // Pure light-theme static contract for ACPModelPickerRow.swift.
        let pickerFile = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Sources/Services/Providers/ACPModelPickerRow.swift")
        if let src = try? String(contentsOf: pickerFile, encoding: .utf8) {
            XCTAssertFalse(src.contains("Form {"), "ACPModelPickerRow must not use Form {")
            XCTAssertFalse(src.contains(".formStyle(.grouped)"), "ACPModelPickerRow must not use .formStyle(.grouped)")
            XCTAssertTrue(src.contains("LightThemeTokens"), "ACPModelPickerRow must use LightThemeTokens")
        }
    }
}
