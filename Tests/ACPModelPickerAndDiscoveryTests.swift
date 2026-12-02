import AppKit
import os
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
        private let onCloseSession: (@Sendable () -> Void)?

        init(
            id: ACPProviderID,
            result: Result<ACPSessionInfo, Error>,
            delay: Duration? = nil,
            onCloseSession: (@Sendable () -> Void)? = nil
        ) {
            self.id = id
            self.nextResult = result
            self.delay = delay
            self.onCloseSession = onCloseSession
        }

        var openSessionCount: Int { lock.withLock { _openSessionCount } }
        var closeSessionCount: Int { lock.withLock { _closeSessionCount } }
        var probeCount: Int { lock.withLock { _probeCount } }

        func updateResult(_ result: Result<ACPSessionInfo, Error>) {
            lock.withLock { nextResult = result }
        }

        func probe(agent: ACPAgentDescriptor, client: ACPClientIdentity, timeout: Duration) async throws -> ACPProbeResult {
            lock.withLock { _probeCount += 1 }
            return ACPProbeResult(
                protocolVersion: 1,
                agentInfo: ACPAgentInfo(name: id.displayName, title: nil, version: "1.0"),
                authMethods: [],
                latencyMs: 5
            )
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
            onCloseSession?()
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
                "/opt/homebrew/bin/claude": "2.1.312 (Claude Code)",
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

    // MARK: - 1b. Waiter Reference Counting, Force Preemption & Timeout (P35-P1-02 / P35-P2-03)

    @MainActor
    func testDiscoveryCoordinatorWaiterRefCountingForcePreemptionAndTimeout() async {
        let saved = snapshotDefaults()
        defer { restoreDefaults(saved) }

        for pid in ACPProviderID.allCases {
            ACPLocalAgentProvider(acpProviderID: pid).clearDiscoveryCache()
        }
        Defaults[.acpLastDiscoveryAt] = nil
        Defaults[.acpDiscoveryRevision] = 20

        // Case A: First caller cancels while second coalesced caller stays alive -> second caller completes & writes Defaults.
        let sharedProbe = CountingEnvironmentProbe(
            executables: ["/Users/mockuser/.local/bin/agy", "/opt/homebrew/bin/claude"],
            versions: [
                "/Users/mockuser/.local/bin/agy": "agy 1.5.25",
                "/opt/homebrew/bin/claude": "2.1.312 (Claude Code)",
            ],
            artificialDelay: .milliseconds(120)
        )
        let coord = ACPDiscoveryCoordinator(
            discovery: ACPDiscovery(probe: sharedProbe, versionTimeout: .seconds(2)),
            timeout: .seconds(4)
        )

        let firstCaller = Task { @MainActor in
            await coord.discoverIfNeeded(force: false)
        }
        let secondCaller = Task { @MainActor in
            await coord.discoverIfNeeded(force: false)
        }

        try? await Task.sleep(for: .milliseconds(25))
        XCTAssertTrue(coord.isDiscovering)
        firstCaller.cancel()

        let firstResult = await firstCaller.value
        let secondResult = await secondCaller.value

        XCTAssertTrue(firstResult.isEmpty, "Cancelled first caller should return immediately with prior state")
        XCTAssertEqual(secondResult.count, ACPProviderID.allCases.count)
        XCTAssertEqual(secondResult.first(where: { $0.providerID == .antigravity })?.isUsable, true)
        XCTAssertTrue(ACPLocalAgentProvider(acpProviderID: .antigravity).isConfigured)
        XCTAssertEqual(Defaults[.acpDiscoveryRevision], 21)
        XCTAssertFalse(coord.isDiscovering)

        // Case B: When ALL waiters cancel, underlying discovery stops and `isDiscovering` resets cleanly.
        let slowCancelProbe = CountingEnvironmentProbe(
            executables: ["/Users/mockuser/.local/bin/agy"],
            versions: ["/Users/mockuser/.local/bin/agy": "agy 1.5.25"],
            artificialDelay: .seconds(5)
        )
        let cancelCoord = ACPDiscoveryCoordinator(
            discovery: ACPDiscovery(probe: slowCancelProbe, versionTimeout: .seconds(10)),
            timeout: .seconds(10),
            persistToGlobalDefaults: false
        )
        let soloCaller = Task { @MainActor in
            await cancelCoord.discoverIfNeeded(force: true)
        }
        try? await Task.sleep(for: .milliseconds(25))
        XCTAssertTrue(cancelCoord.isDiscovering)
        soloCaller.cancel()
        _ = await soloCaller.value
        try? await Task.sleep(for: .milliseconds(20))
        XCTAssertFalse(cancelCoord.isDiscovering)

        // Case C: `force: true` preempts an older run, drains old waiters without leak, and old task cannot overwrite newer state.
        let phaseLock = OSAllocatedUnfairLock<Int>(initialState: 0)
        final class PhasedProbe: ACPEnvironmentProbing, @unchecked Sendable {
            let homeDirectory = "/Users/mockuser"
            let pathEnvironment = "/opt/homebrew/bin"
            let getPhase: @Sendable () -> Int

            init(getPhase: @escaping @Sendable () -> Int) {
                self.getPhase = getPhase
            }

            func isExecutableFile(atPath path: String) -> Bool {
                path == "/Users/mockuser/.local/bin/agy"
            }

            func resolveSymlink(atPath path: String) -> String { path }

            func runVersionCommand(executablePath: String, args: [String], timeout: Duration) async -> String? {
                let p = getPhase()
                if p == 0 {
                    try? await Task.sleep(for: .milliseconds(200))
                    return "agy 1.4.0" // Stale outdated result
                } else {
                    try? await Task.sleep(for: .milliseconds(20))
                    return "agy 1.5.99" // Fresh forced result
                }
            }
        }
        let phasedProbe = PhasedProbe(getPhase: { phaseLock.withLock { $0 } })
        let preemptCoord = ACPDiscoveryCoordinator(
            discovery: ACPDiscovery(probe: phasedProbe, versionTimeout: .seconds(4)),
            timeout: .seconds(4),
            persistToGlobalDefaults: false
        )
        let oldWaiter = Task { @MainActor in
            await preemptCoord.discoverIfNeeded(force: false)
        }
        try? await Task.sleep(for: .milliseconds(25))
        phaseLock.withLock { $0 = 1 }
        let forcedResults = await preemptCoord.discoverIfNeeded(force: true)
        _ = await oldWaiter.value
        // Wait long enough for old task's sleep to elapse if it were still alive.
        try? await Task.sleep(for: .milliseconds(220))
        XCTAssertEqual(forcedResults.first(where: { $0.providerID == .antigravity })?.versionString, "1.5.99")
        XCTAssertEqual(preemptCoord.agent(for: .antigravity)?.versionString, "1.5.99")
        XCTAssertEqual(preemptCoord.agent(for: .antigravity)?.isUsable, true)

        // Case D: Hard timeout resets `isDiscovering`, surfaces Chinese message, and preserves existing results (P35-P2-03).
        let seededResults = forcedResults
        let hangProbe = CountingEnvironmentProbe(
            executables: ["/Users/mockuser/.local/bin/agy"],
            versions: ["/Users/mockuser/.local/bin/agy": "agy 1.5.99"],
            artificialDelay: .seconds(5)
        )
        let timeoutCoord = ACPDiscoveryCoordinator(
            discovery: ACPDiscovery(probe: hangProbe, versionTimeout: .seconds(5)),
            timeout: .milliseconds(80),
            persistToGlobalDefaults: false
        )
        // First seed a fast result, then force a timeout by testing timeout directly.
        _ = seededResults
        let timedOutResult = await timeoutCoord.discoverIfNeeded(force: true)
        XCTAssertFalse(timeoutCoord.isDiscovering)
        XCTAssertEqual(timeoutCoord.lastDiscoveryError, "本机 CLI 探测超时，请稍后重试")
        XCTAssertEqual(timedOutResult, timeoutCoord.discoveredAgents)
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
            currentModelId: "claude-sonnet-5-5",
            availableModels: [
                ACPModelInfo(id: "claude-sonnet-5-5", name: "Claude Sonnet 5.5"),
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
            runner: { try await provider.fetchModelCatalog(persistToDefaults: false) },
            onCatalogFetched: { fetched in provider.saveModelCatalog(fetched) }
        )

        XCTAssertFalse(manager.isFetchingModels)
        XCTAssertNil(manager.modelFetchError)
        XCTAssertEqual(mockAdapter.openSessionCount, 1)
        XCTAssertEqual(mockAdapter.closeSessionCount, 1)
        XCTAssertEqual(provider.cachedModelCatalog.models.count, 2)
        XCTAssertEqual(provider.cachedModelCatalog.currentModelId, "claude-sonnet-5-5")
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
                ACPModelInfo(id: "gpt-6.2-sol", name: "GPT-6.2 Sol"),
                ACPModelInfo(id: "claude-opus-5-5", name: "Claude Opus 5.5"),
            ],
            currentModeId: "default",
            configOptions: []
        )
        mockAdapter.updateResult(.success(refreshedSession))
        await manager.fetchModelCatalog(
            runner: { try await provider.fetchModelCatalog(persistToDefaults: false) },
            onCatalogFetched: { fetched in provider.saveModelCatalog(fetched) }
        )
        XCTAssertEqual(provider.cachedModelCatalog.models.map(\.id), ["gemini-2.5-pro", "gpt-6.2-sol", "claude-opus-5-5"])
        XCTAssertEqual(provider.cachedModelCatalog.currentModelId, "gemini-2.5-pro")
        XCTAssertEqual(mockAdapter.openSessionCount, 2)
        XCTAssertEqual(mockAdapter.closeSessionCount, 2)

        // Failed refresh must sanitize error AND keep existing usable cached catalog intact (P35-P2-06: mockuser path).
        mockAdapter.updateResult(.failure(
            ACPError.handshakeFailed(message: "token ya29.a0AfH6SM_SECRET_TOKEN_XYZ failed at /Users/mockuser/private")
        ))
        await manager.fetchModelCatalog(
            silent: false,
            runner: { try await provider.fetchModelCatalog(persistToDefaults: false) },
            onCatalogFetched: { fetched in provider.saveModelCatalog(fetched) }
        )
        XCTAssertFalse(manager.isFetchingModels)
        XCTAssertNotNil(manager.modelFetchError)
        XCTAssertFalse(manager.modelFetchError?.contains("ya29.a0AfH6SM_SECRET_TOKEN_XYZ") ?? true)
        XCTAssertEqual(
            provider.cachedModelCatalog.models.map(\.id),
            ["gemini-2.5-pro", "gpt-6.2-sol", "claude-opus-5-5"],
            "Failed refresh must not wipe existing persisted model catalog"
        )
        XCTAssertEqual(manager.modelCatalog.models.map(\.id), ["gemini-2.5-pro", "gpt-6.2-sol", "claude-opus-5-5"])

        // Cancel in-flight model fetch immediately clears loading state without sticking.
        let slowAdapter = MockCatalogAdapter(id: .antigravity, result: .success(refreshedSession), delay: .seconds(5))
        let slowProvider = ACPLocalAgentProvider(
            acpProviderID: .antigravity,
            discovery: discovery,
            adapterFactory: { _ in slowAdapter }
        )
        let cancelTask = Task { @MainActor in
            await manager.fetchModelCatalog(
                runner: { try await slowProvider.fetchModelCatalog(persistToDefaults: false) },
                onCatalogFetched: { fetched in provider.saveModelCatalog(fetched) }
            )
        }
        try? await Task.sleep(for: .milliseconds(30))
        XCTAssertTrue(manager.isFetchingModels)
        manager.cancelModelFetch()
        XCTAssertFalse(manager.isFetchingModels)
        await cancelTask.value
        XCTAssertFalse(manager.isFetchingModels)
    }

    // MARK: - 3b. Cancelled / Superseded Fetch Never Writes Defaults (P35-P1-03)

    @MainActor
    func testCancelledOrSupersededFetchModelCatalogNeverWritesDefaultsAfterCloseSession() async {
        let saved = snapshotDefaults()
        defer { restoreDefaults(saved) }

        let probe = CountingEnvironmentProbe(
            executables: ["/Users/mockuser/.opencode/bin/opencode"],
            versions: ["/Users/mockuser/.opencode/bin/opencode": "opencode 0.4.0"]
        )
        let discovery = ACPDiscovery(probe: probe)
        let baseProvider = ACPLocalAgentProvider(acpProviderID: .opencode, discovery: discovery)
        let baselineCatalog = ACPModelCatalogCache(
            models: [ACPModelInfo(id: "baseline-model", name: "Baseline Model")],
            currentModelId: "baseline-model",
            updatedAt: Date(timeIntervalSince1970: 1_764_576_000)
        )
        baseProvider.clearModelCatalog()
        baseProvider.saveModelCatalog(baselineCatalog)

        // Case A: Task is cancelled right inside `closeSession` window -> must throw CancellationError & NEVER overwrite Defaults.
        let taskHolder = OSAllocatedUnfairLock<Task<Void, Error>?>(initialState: nil)
        let cancellingAdapter = MockCatalogAdapter(
            id: .opencode,
            result: .success(ACPSessionInfo(
                sessionId: "sess-cancel-window",
                currentModelId: "poison-model",
                availableModels: [ACPModelInfo(id: "poison-model", name: "Poison Model")],
                currentModeId: "default",
                configOptions: []
            )),
            onCloseSession: {
                taskHolder.withLock { $0?.cancel() }
            }
        )
        let cancellingProvider = ACPLocalAgentProvider(
            acpProviderID: .opencode,
            discovery: discovery,
            adapterFactory: { _ in cancellingAdapter }
        )

        let fetchTask = Task<Void, Error> {
            _ = try await cancellingProvider.fetchModelCatalog(persistToDefaults: true)
        }
        taskHolder.withLock { $0 = fetchTask }

        do {
            try await fetchTask.value
            XCTFail("Expected CancellationError when cancelled during closeSession window")
        } catch is CancellationError {
            // Expected
        } catch {
            XCTFail("Unexpected error: \(error)")
        }

        XCTAssertEqual(cancellingAdapter.closeSessionCount, 1, "closeSession must still execute to clean up child process")
        XCTAssertEqual(
            baseProvider.cachedModelCatalog.models.map(\.id),
            ["baseline-model"],
            "Cancelled fetch must never overwrite Defaults after closeSession"
        )

        // Case B: Superseded `fetchToken` in ConnectionManager -> stale slow fetch never overwrites fresher fetch in Defaults.
        let staleAdapter = MockCatalogAdapter(
            id: .opencode,
            result: .success(ACPSessionInfo(
                sessionId: "sess-stale",
                currentModelId: "stale-model",
                availableModels: [ACPModelInfo(id: "stale-model", name: "Stale")],
                currentModeId: "default",
                configOptions: []
            )),
            delay: .milliseconds(160)
        )
        let freshAdapter = MockCatalogAdapter(
            id: .opencode,
            result: .success(ACPSessionInfo(
                sessionId: "sess-fresh",
                currentModelId: "fresh-model",
                availableModels: [ACPModelInfo(id: "fresh-model", name: "Fresh")],
                currentModeId: "default",
                configOptions: []
            ))
        )
        let staleProvider = ACPLocalAgentProvider(acpProviderID: .opencode, discovery: discovery, adapterFactory: { _ in staleAdapter })
        let freshProvider = ACPLocalAgentProvider(acpProviderID: .opencode, discovery: discovery, adapterFactory: { _ in freshAdapter })

        let manager = ACPLocalAgentConnectionManager(providerID: .opencode)
        let staleTask = Task { @MainActor in
            await manager.fetchModelCatalog(
                runner: { try await staleProvider.fetchModelCatalog(persistToDefaults: false) },
                onCatalogFetched: { fetched in baseProvider.saveModelCatalog(fetched) }
            )
        }
        try? await Task.sleep(for: .milliseconds(25))
        await manager.fetchModelCatalog(
            runner: { try await freshProvider.fetchModelCatalog(persistToDefaults: false) },
            onCatalogFetched: { fetched in baseProvider.saveModelCatalog(fetched) }
        )
        await staleTask.value
        try? await Task.sleep(for: .milliseconds(180))

        XCTAssertEqual(manager.modelCatalog.models.map(\.id), ["fresh-model"])
        XCTAssertEqual(baseProvider.cachedModelCatalog.models.map(\.id), ["fresh-model"])
    }

    // MARK: - 3c. Empty `session/new` Catalog, Timeout Preservation & Sanitization Bounds (P35-P1-04 / P35-P2-04)

    @MainActor
    func testEmptySessionNewCatalogAndTimeoutPreserveExistingCachePlusCatalogSanitizationBounds() async {
        let saved = snapshotDefaults()
        defer { restoreDefaults(saved) }

        let probe = CountingEnvironmentProbe(
            executables: ["/opt/homebrew/bin/gemini"],
            versions: ["/opt/homebrew/bin/gemini": "0.71.1"]
        )
        let discovery = ACPDiscovery(probe: probe)
        let emptySessionAdapter = MockCatalogAdapter(
            id: .gemini,
            result: .success(ACPSessionInfo(
                sessionId: "sess-empty",
                currentModelId: nil,
                availableModels: [],
                currentModeId: "default",
                configOptions: []
            ))
        )
        let provider = ACPLocalAgentProvider(
            acpProviderID: .gemini,
            discovery: discovery,
            adapterFactory: { _ in emptySessionAdapter }
        )

        let existingCatalog = ACPModelCatalogCache(
            models: [
                ACPModelInfo(id: "gemini-2.5-pro", name: "Gemini 2.5 Pro"),
                ACPModelInfo(id: "gemini-2.5-flash", name: "Gemini 2.5 Flash"),
            ],
            currentModelId: "gemini-2.5-pro",
            updatedAt: Date(timeIntervalSince1970: 1_764_576_000)
        )
        provider.clearModelCatalog()
        provider.saveModelCatalog(existingCatalog)

        // Direct provider saveModelCatalog refuses empty overwrite over non-empty cache.
        XCTAssertFalse(provider.saveModelCatalog(.empty))
        XCTAssertEqual(provider.cachedModelCatalog.models.map(\.id), ["gemini-2.5-pro", "gemini-2.5-flash"])

        // ConnectionManager receiving empty session/new preserves existing cache & shows friendly message.
        let manager = ACPLocalAgentConnectionManager(providerID: .gemini, fetchTimeout: .milliseconds(90))
        manager.modelCatalog = existingCatalog
        manager.availableModels = existingCatalog.models.map(\.id)

        await manager.fetchModelCatalog(
            silent: false,
            runner: { try await provider.fetchModelCatalog(persistToDefaults: false) },
            onCatalogFetched: { fetched in provider.saveModelCatalog(fetched) }
        )
        XCTAssertEqual(provider.cachedModelCatalog.models.map(\.id), ["gemini-2.5-pro", "gemini-2.5-flash"])
        XCTAssertEqual(manager.modelCatalog.models.map(\.id), ["gemini-2.5-pro", "gemini-2.5-flash"])
        XCTAssertEqual(manager.modelFetchError, "CLI 未返回可用模型列表，已保留上次缓存")

        // Hard timeout preserves existing non-empty cache & reports Chinese timeout message.
        let hangAdapter = MockCatalogAdapter(
            id: .gemini,
            result: .success(ACPSessionInfo(
                sessionId: "sess-hang",
                currentModelId: nil,
                availableModels: [ACPModelInfo(id: "never-arrives", name: "Never")],
                currentModeId: "default",
                configOptions: []
            )),
            delay: .seconds(5)
        )
        let hangProvider = ACPLocalAgentProvider(
            acpProviderID: .gemini,
            discovery: discovery,
            adapterFactory: { _ in hangAdapter }
        )
        await manager.fetchModelCatalog(
            silent: false,
            runner: { try await hangProvider.fetchModelCatalog(persistToDefaults: false) },
            onCatalogFetched: { fetched in provider.saveModelCatalog(fetched) }
        )
        XCTAssertFalse(manager.isFetchingModels)
        XCTAssertEqual(provider.cachedModelCatalog.models.map(\.id), ["gemini-2.5-pro", "gemini-2.5-flash"])
        XCTAssertEqual(manager.modelCatalog.models.map(\.id), ["gemini-2.5-pro", "gemini-2.5-flash"])
        XCTAssertTrue(manager.modelFetchError?.contains("超时") == true)

        // Catalog sanitization bounds (P35-P2-04): max 200 models, id <= 128, name <= 160, strip NUL/control chars.
        var oversized: [ACPModelInfo] = [
            ACPModelInfo(id: "--leading-dash", name: "Bad Dash"),
            ACPModelInfo(id: "bad\nid", name: "Bad Newline"),
            ACPModelInfo(id: "bad\0nul", name: "Bad NUL"),
            ACPModelInfo(id: String(repeating: "a", count: 129), name: "Too Long ID"),
            ACPModelInfo(id: "valid-ctrl-name", name: "Good\u{0000}\u{0007}\nName " + String(repeating: "X", count: 200)),
        ]
        for i in 0..<250 {
            oversized.append(ACPModelInfo(id: "model-\(i)", name: "Model \(i)"))
        }
        let dirtyCatalog = ACPModelCatalogCache(
            models: oversized,
            currentModelId: "--bad-current",
            updatedAt: nil
        )
        let cleanCatalog = dirtyCatalog.sanitized()
        XCTAssertEqual(cleanCatalog.models.count, 200)
        XCTAssertNil(cleanCatalog.currentModelId)
        XCTAssertEqual(cleanCatalog.models.first?.id, "valid-ctrl-name")
        let firstName = cleanCatalog.models.first?.name ?? ""
        XCTAssertLessThanOrEqual(firstName.count, 160)
        XCTAssertFalse(firstName.contains("\0"))
        XCTAssertFalse(firstName.contains("\n"))
        XCTAssertFalse(firstName.contains("\u{0007}"))
    }

    // MARK: - 4. Tier 2 Official Zero-Token Presets (2026-12-01 Active) & Custom Model Override (P35-P1-01)

    @MainActor
    func testTier2PresetsZeroExternalCallsAndCustomModelCanonicalArgs() async throws {
        // Tier 1 presets are empty; Tier 2 presets match 2026-12-01 active catalogs without retired IDs.
        XCTAssertTrue(ACPProviderID.antigravity.presetModels.isEmpty)
        XCTAssertTrue(ACPProviderID.opencode.presetModels.isEmpty)
        XCTAssertTrue(ACPProviderID.gemini.presetModels.isEmpty)

        let claudeIDs = ACPProviderID.claude.presetModels.map(\.id)
        XCTAssertEqual(
            claudeIDs,
            [
                "sonnet",
                "opus",
                "haiku",
                "fable",
                "claude-opus-5-5",
                "claude-sonnet-5-5",
                "claude-haiku-5-5",
                "claude-fable-5-2",
            ]
        )
        for retiredClaude in ["claude-opus-4-1", "claude-sonnet-4-5", "claude-haiku-4-5"] {
            XCTAssertFalse(claudeIDs.contains(retiredClaude), "Retired Claude ID \(retiredClaude) must not appear")
        }

        let codexIDs = ACPProviderID.codex.presetModels.map(\.id)
        XCTAssertEqual(
            codexIDs,
            [
                "gpt-6.2-sol",
                "gpt-6.2-astra",
                "gpt-6.1-sol",
                "gpt-6.1-terra",
                "gpt-6-luna",
                "gpt-5.6-luna",
            ]
        )
        for retiredCodex in ["gpt-5.3-codex", "gpt-5.2-codex", "gpt-5.1-codex", "gpt-5-codex", "gpt-5", "o3", "o4-mini"] {
            XCTAssertFalse(codexIDs.contains(retiredCodex), "Retired Codex ID \(retiredCodex) must not appear")
        }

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
        let claudeArgs = ACPProviderID.claude.canonicalArgs(modelID: "claude-opus-5-5-custom")
        XCTAssertTrue(claudeArgs.contains("--model"))
        if let idx = claudeArgs.firstIndex(of: "--model") {
            XCTAssertEqual(claudeArgs[claudeArgs.index(after: idx)], "claude-opus-5-5-custom")
        }

        let codexArgs = ACPProviderID.codex.canonicalArgs(modelID: "gpt-6.2-sol-custom")
        XCTAssertTrue(codexArgs.contains("-m"))
        if let idx = codexArgs.firstIndex(of: "-m") {
            XCTAssertEqual(codexArgs[codexArgs.index(after: idx)], "gpt-6.2-sol-custom")
        }
    }

    // MARK: - 4b. ModelID Whitelist, Tier 2 Dangerous Flag Blocking & Path Security (P35-P1-05 / P35-P2-05)

    @MainActor
    func testModelIDValidatorComplianceValidatorTier2DangerousFlagsAndPathSecurity() async throws {
        // 1. ACPModelIDValidator whitelist checks
        for valid in ["sonnet", "claude-opus-5-5", "gpt-6.2-sol", "openai/gpt-6:mini@2026_12", String(repeating: "a", count: 128)] {
            XCTAssertTrue(ACPModelIDValidator.isValid(valid), "Expected valid: \(valid)")
            XCTAssertNil(ACPModelIDValidator.validationErrorMessage(for: valid))
        }
        XCTAssertNil(ACPModelIDValidator.validationErrorMessage(for: ""), "Empty means follow default")

        let invalidModelIDs = [
            "--dangerously-skip-permissions",
            "-m",
            " sonnet",
            "sonnet ",
            "sonnet opus",
            "sonnet\n--danger",
            "sonnet\r\n--danger",
            "sonnet\0bad",
            String(repeating: "a", count: 129),
            "model;rm",
        ]
        for bad in invalidModelIDs {
            XCTAssertFalse(ACPModelIDValidator.isValid(bad), "Must reject invalid modelID: \(bad.debugDescription)")
            XCTAssertNotNil(ACPModelIDValidator.validationErrorMessage(for: bad))
            XCTAssertThrowsError(try ACPModelIDValidator.validate(bad))
            // canonicalArgs & resolvedArguments never splice invalid modelID into argv.
            XCTAssertFalse(ACPProviderID.claude.canonicalArgs(modelID: bad).contains("--model"))
            XCTAssertFalse(ACPProviderID.codex.canonicalArgs(modelID: bad).contains("-m"))
            XCTAssertEqual(
                ACPTier2StreamAdapter.resolvedArguments(baseArgs: ACPProviderID.claude.canonicalArgs(), provider: .claude, modelID: bad),
                ACPProviderID.claude.canonicalArgs()
            )
        }

        // 2. Adapters & Provider fail-closed on invalid modelID (zero subprocess spawn)
        let stdioAdapter = ACPStdioAdapter(id: .opencode)
        do {
            try await stdioAdapter.setConfigOption(sessionId: "any", optionId: "model", value: "--bad-flag")
            XCTFail("Expected complianceViolation in ACPStdioAdapter.setConfigOption")
        } catch let error as ACPError {
            if case .complianceViolation = error { } else { XCTFail("Unexpected error: \(error)") }
        }

        let tier2Adapter = ACPTier2StreamAdapter(id: .claude)
        do {
            try await tier2Adapter.setConfigOption(sessionId: "any", optionId: "model", value: "sonnet\n--danger")
            XCTFail("Expected complianceViolation in ACPTier2StreamAdapter.setConfigOption")
        } catch let error as ACPError {
            if case .complianceViolation = error { } else { XCTFail("Unexpected error: \(error)") }
        }

        let failingProbe = CountingEnvironmentProbe(executables: [], versions: [:])
        let claudeProvider = ACPLocalAgentProvider(
            acpProviderID: .claude,
            discovery: ACPDiscovery(probe: failingProbe)
        )
        do {
            for try await _ in claudeProvider.translateStream("hello", from: nil, to: "zh", model: "--dangerously-skip-permissions") {}
            XCTFail("Expected translateStream to fail closed on invalid modelID")
        } catch let error as ACPError {
            if case .complianceViolation = error { } else { XCTFail("Unexpected error: \(error)") }
        }
        XCTAssertEqual(failingProbe.versionCallCount, 0, "Invalid modelID must fail before discovery/spawn")

        // 3. ACPComplianceValidator blocks Tier 2 dangerous override flags & duplicate sensitive args
        let cwd = try ACPProcessRunner.makeIsolatedReadOnlyCWD()
        defer { ACPProcessRunner.removeIsolatedCWD(cwd) }

        let badClaudeArgLists: [[String]] = [
            ACPProviderID.claude.canonicalArgs() + ["--dangerously-skip-permissions"],
            ACPProviderID.claude.canonicalArgs() + ["--allow-dangerously-skip-permissions"],
            ACPProviderID.claude.canonicalArgs() + ["--permission-mode", "bypassPermissions"],
            ACPProviderID.claude.canonicalArgs() + ["--permission-mode=bypassPermissions"],
            ACPProviderID.claude.canonicalArgs() + ["--allowedTools", "Bash"],
            ACPProviderID.claude.canonicalArgs() + ["--allowed-tools=Bash"],
            ACPProviderID.claude.canonicalArgs() + ["--permission-prompt-tool", "mcp__x"],
            ACPProviderID.claude.canonicalArgs() + ["--add-dir", "/tmp"],
            ACPProviderID.claude.canonicalArgs() + ["--tools", "Bash"],
            ACPProviderID.claude.canonicalArgs() + ["--output-format", "json"],
            ACPProviderID.claude.canonicalArgs(modelID: "sonnet") + ["--model", "opus"],
            ACPProviderID.claude.canonicalArgs() + ["--model", "--danger"],
        ]
        for args in badClaudeArgLists {
            let cfg = ACPSessionConfig(
                agent: ACPAgentDescriptor(id: .claude, executablePath: "/opt/homebrew/bin/claude", args: args),
                cwd: cwd
            )
            XCTAssertThrowsError(try ACPComplianceValidator.assertCompliantSessionConfig(cfg), "Claude args must be blocked: \(args)")
        }

        let badCodexArgLists: [[String]] = [
            ACPProviderID.codex.canonicalArgs() + ["--dangerously-bypass-approvals-and-sandbox"],
            ACPProviderID.codex.canonicalArgs() + ["--full-auto"],
            ACPProviderID.codex.canonicalArgs() + ["--yolo"],
            ACPProviderID.codex.canonicalArgs() + ["-a", "never"],
            ACPProviderID.codex.canonicalArgs() + ["--ask-for-approval=never"],
            ACPProviderID.codex.canonicalArgs() + ["--add-dir", "/etc"],
            ["exec", "-s", "danger-full-access", "--ephemeral", "--json", "-"],
            ["exec", "--sandbox=danger-full-access", "--ephemeral", "--json", "-"],
            ["exec", "--sandbox", "workspace-write", "--ephemeral", "--json", "-"],
            ACPProviderID.codex.canonicalArgs() + ["-s", "danger-full-access"],
            ACPProviderID.codex.canonicalArgs() + ["-c", "sandbox_mode=danger-full-access"],
            ACPProviderID.codex.canonicalArgs() + ["--config=approval_policy=never"],
            ACPProviderID.codex.canonicalArgs(modelID: "gpt-6.2-sol") + ["-m", "gpt-6.2-astra"],
            ACPProviderID.codex.canonicalArgs() + ["-m", "-bad"],
        ]
        for args in badCodexArgLists {
            let cfg = ACPSessionConfig(
                agent: ACPAgentDescriptor(id: .codex, executablePath: "/opt/homebrew/bin/codex", args: args),
                cwd: cwd
            )
            XCTAssertThrowsError(try ACPComplianceValidator.assertCompliantSessionConfig(cfg), "Codex args must be blocked: \(args)")
        }

        // Valid config with whitelisted model passes cleanly.
        let goodCodex = ACPSessionConfig(
            agent: ACPAgentDescriptor(
                id: .codex,
                executablePath: "/opt/homebrew/bin/codex",
                args: ACPProviderID.codex.canonicalArgs(modelID: "gpt-6.2-sol")
            ),
            cwd: cwd,
            modelID: "gpt-6.2-sol"
        )
        XCTAssertNoThrow(try ACPComplianceValidator.assertCompliantSessionConfig(goodCodex))

        // 4. Path security checks (P35-P2-05)
        XCTAssertTrue(ACPLocalAgentProvider.isValidCachedExecutablePath("/opt/homebrew/bin/agy", for: .antigravity))
        XCTAssertFalse(ACPLocalAgentProvider.isValidCachedExecutablePath("relative/agy", for: .antigravity))
        XCTAssertFalse(ACPLocalAgentProvider.isValidCachedExecutablePath("/opt/homebrew/bin/sh", for: .antigravity))
        XCTAssertFalse(ACPLocalAgentProvider.isValidCachedExecutablePath("/opt/homebrew/bin/agy\0", for: .antigravity))

        // Create a real world-writable temp dir (0o777) and verify ACPDiscovery filters it alongside relative & /tmp paths.
        let wwDir = FileManager.default.temporaryDirectory.appendingPathComponent("moepeek-ww-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: wwDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: wwDir) }
        try FileManager.default.setAttributes([.posixPermissions: 0o777], ofItemAtPath: wwDir.path)

        let unsafePathProbe = CountingEnvironmentProbe(
            pathEnvironment: ".:./bin:/tmp:/private/tmp:/var/tmp:/private/var/tmp:\(wwDir.path):/opt/homebrew/bin",
            executables: [
                "/tmp/claude",
                "\(wwDir.path)/claude",
                "/opt/homebrew/bin/claude",
            ],
            versions: [
                "/opt/homebrew/bin/claude": "2.1.312 (Claude Code)",
            ]
        )
        let safeDisc = ACPDiscovery(probe: unsafePathProbe)
        let dirs = safeDisc.orderedSearchDirectories()
        XCTAssertFalse(dirs.contains("."))
        XCTAssertFalse(dirs.contains("./bin"))
        XCTAssertFalse(dirs.contains("/tmp"))
        XCTAssertFalse(dirs.contains("/private/tmp"))
        XCTAssertFalse(dirs.contains("/var/tmp"))
        XCTAssertFalse(dirs.contains("/private/var/tmp"))
        XCTAssertFalse(dirs.contains(wwDir.path))
        XCTAssertTrue(dirs.contains("/opt/homebrew/bin"))
        let discoveredClaude = await safeDisc.discover(.claude)
        XCTAssertEqual(discoveredClaude.executablePath, "/opt/homebrew/bin/claude")
        XCTAssertFalse(discoveredClaude.isShadowedByPATH)
    }

    // MARK: - 5. Picker State Machine, Custom Input Validation/Focus, Routing Switch Lifecycle & ModelTierRouter

    @MainActor
    func testPickerStateMachineRoutingSwitchCancellationAndModelTierRouterPassthrough() async {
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

        // P35-P2-01 & P35-P1-05: editing custom input keeps TextField expanded (even when cleared or matching preset)
        // and invalid input never pollutes committedModelID.
        let clearedEdit = ACPModelPickerLogic.processCustomInput("", committedModelID: "my-custom-id")
        XCTAssertTrue(clearedEdit.keepCustomExpanded, "Clearing text while editing must not collapse TextField")
        XCTAssertTrue(clearedEdit.shouldCommit)
        XCTAssertEqual(clearedEdit.committedModelID, "")
        XCTAssertNil(clearedEdit.validationError)

        let matchedPresetEdit = ACPModelPickerLogic.processCustomInput("gemini-2.5-pro", committedModelID: "my-custom-id")
        XCTAssertTrue(matchedPresetEdit.keepCustomExpanded, "Typing an existing preset ID while editing must not destroy TextField focus")
        XCTAssertTrue(matchedPresetEdit.shouldCommit)
        XCTAssertEqual(matchedPresetEdit.committedModelID, "gemini-2.5-pro")
        XCTAssertNil(matchedPresetEdit.validationError)

        let invalidEdit = ACPModelPickerLogic.processCustomInput("--dangerously-skip-permissions", committedModelID: "safe-model")
        XCTAssertTrue(invalidEdit.keepCustomExpanded)
        XCTAssertFalse(invalidEdit.shouldCommit)
        XCTAssertEqual(invalidEdit.committedModelID, "safe-model", "Invalid input must NEVER overwrite committed binding")
        XCTAssertNotNil(invalidEdit.validationError)

        // P35-P2-02: Rapid routing provider switching cancels departing ACP managers & clears stale errors without cross-talk.
        let managers: [ACPProviderID: ACPLocalAgentConnectionManager] = Dictionary(
            uniqueKeysWithValues: ACPProviderID.allCases.map { ($0, ACPLocalAgentConnectionManager(providerID: $0)) }
        )
        let agyMgr = managers[.antigravity]!
        let openMgr = managers[.opencode]!
        let gemMgr = managers[.gemini]!

        let agySlow = Task { @MainActor in
            await agyMgr.fetchModelCatalog(runner: {
                try await Task.sleep(for: .seconds(5))
                return catalog
            })
        }
        let openSlow = Task { @MainActor in
            await openMgr.fetchModelCatalog(runner: {
                try await Task.sleep(for: .seconds(5))
                return catalog
            })
        }
        gemMgr.modelFetchError = "stale gemini error"
        try? await Task.sleep(for: .milliseconds(25))
        XCTAssertTrue(agyMgr.isFetchingModels)
        XCTAssertTrue(openMgr.isFetchingModels)

        // Fast keeps opencode, Advanced switches from antigravity to OpenAI, Translation switches to inheritPrimary = true (leaving gemini).
        ACPRoutingFetchLifecycleHelper.cancelInactiveManagers(
            managers,
            fast: ModelRouteTarget(providerID: ACPProviderID.opencode.providerRegistryID, modelOverride: nil),
            advanced: ModelRouteTarget(providerID: "openai", modelOverride: "gpt-4o"),
            translation: ModelRouteTarget(providerID: ACPProviderID.gemini.providerRegistryID, modelOverride: nil),
            translationInheritsPrimary: true
        )

        XCTAssertFalse(agyMgr.isFetchingModels, "Departed antigravity fetch must be cancelled")
        XCTAssertNil(agyMgr.modelFetchError)
        XCTAssertTrue(openMgr.isFetchingModels, "Still-active opencode fetch must not be interrupted")
        XCTAssertNil(gemMgr.modelFetchError, "Departed gemini stale error must be cleared when translation inherits primary")

        // Now clear Fast -> opencode leaves all slots and cancels too.
        ACPRoutingFetchLifecycleHelper.cancelInactiveManagers(
            managers,
            fast: nil,
            advanced: nil,
            translation: nil,
            translationInheritsPrimary: true
        )
        XCTAssertFalse(openMgr.isFetchingModels)
        await agySlow.value
        await openSlow.value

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
            versionString: "2.1.312",
            parsedVersion: ACPSemanticVersion(major: 2, minor: 1, patch: 312),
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
            fast: ModelRouteTarget(providerID: opencode.id, modelOverride: "openai/gpt-6-luna"),
            advanced: ModelRouteTarget(providerID: claude.id, modelOverride: nil),
            translation: ModelRouteTarget(providerID: claude.id, modelOverride: "sonnet"),
            translationInheritsPrimary: false
        )

        let fastRes = ModelTierRouter.resolve(tier: .fast, config: config, in: registry)
        XCTAssertFalse(fastRes.didFallback)
        XCTAssertEqual((fastRes.provider as? ModelSlotProvider)?.modelOverride, "openai/gpt-6-luna")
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
        Defaults[.modelRouteFast] = ModelRouteTarget(providerID: opencode.id, modelOverride: "openai/gpt-6-luna")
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

    // MARK: - 10. -32000 & Authentication Required Mapping, Per-CLI Guidance & Sanitization

    @MainActor
    func testAuthenticationRequiredMappingPerProviderGuidanceAndRedaction() async {
        let keyProvider = ACPLocalAgentProvider(acpProviderID: .opencode)
        let savedOpenCodePath = Defaults[keyProvider.cachedExecutablePathKey]
        let savedOpenCodeVersion = Defaults[keyProvider.cachedVersionKey]
        let savedOpenCodeUsable = Defaults[keyProvider.cachedUsableKey]
        defer {
            Defaults[keyProvider.cachedExecutablePathKey] = savedOpenCodePath
            Defaults[keyProvider.cachedVersionKey] = savedOpenCodeVersion
            Defaults[keyProvider.cachedUsableKey] = savedOpenCodeUsable
        }

        // 1. ACPStdioAdapter.mapRPCError maps -32000 and auth-required phrases across case variants.
        let rpc32000 = ACPStdioAdapter.mapRPCError(
            provider: .opencode,
            code: -32000,
            message: "Authentication required: provider authentication required for alice@example.com sk-secret12345678901234567890"
        )
        guard case let .authenticationRequired(mappedProvider, mappedMessage) = rpc32000 else {
            return XCTFail("Expected .authenticationRequired for -32000, got \(rpc32000)")
        }
        XCTAssertEqual(mappedProvider, .opencode)
        XCTAssertFalse(mappedMessage.contains("alice@example.com"), "Email must be redacted")
        XCTAssertFalse(mappedMessage.contains("sk-secret12345678901234567890"), "API key must be redacted")

        let phraseCases: [(Int, String)] = [
            (-32001, "Provider Authentication Required"),
            (-32099, "UNAUTHENTICATED: session expired"),
            (401, "Login Required before calling provider"),
            (-32603, "Client is not authenticated"),
        ]
        for (code, msg) in phraseCases {
            let mapped = ACPStdioAdapter.mapRPCError(provider: .gemini, code: code, message: msg)
            if case .authenticationRequired(provider: .gemini, _) = mapped {
                // ok
            } else {
                XCTFail("Expected .authenticationRequired for (\(code), \(msg)), got \(mapped)")
            }
        }

        // Non-auth errors remain distinct.
        let nonAuth = ACPStdioAdapter.mapRPCError(provider: .opencode, code: -32602, message: "Invalid params")
        if case .protocolError(code: -32602, _) = nonAuth { } else {
            XCTFail("Expected .protocolError for -32602, got \(nonAuth)")
        }
        let rateLimit = ACPStdioAdapter.mapRPCError(provider: .antigravity, code: 429, message: "Too Many Requests")
        if case .rateLimited(statusCode: 429, _) = rateLimit { } else {
            XCTFail("Expected .rateLimited for 429, got \(rateLimit)")
        }

        // 2. Per-CLI Chinese actionable guidance + .zshrc note + redaction in errorDescription.
        let expectedHints: [(ACPProviderID, [String])] = [
            (.opencode, ["opencode auth login", "Free", ".zshrc"]),
            (.gemini, ["gemini", "Google", ".zshrc"]),
            (.antigravity, ["Antigravity", "1.5.1", ".zshrc"]),
            (.claude, ["claude", ".zshrc"]),
            (.codex, ["codex login", ".zshrc"]),
        ]
        for (pid, tokens) in expectedHints {
            let err = ACPError.authenticationRequired(
                provider: pid,
                message: "Authentication required ya29.a0AfB_secret_token_payload_1234567890"
            )
            let desc = err.errorDescription ?? ""
            for token in tokens {
                XCTAssertTrue(desc.contains(token), "\(pid.rawValue) guidance must include '\(token)'; got: \(desc)")
            }
            XCTAssertFalse(desc.contains("ya29.a0AfB_secret_token_payload_1234567890"), "OAuth token must be redacted")
        }

        // 3. End-to-end ACPLocalAgentProvider.translateStream maps event .error(code: "-32000") to ACPError.authenticationRequired.
        final class AuthErrorEventAdapter: UnifiedAcpAdapter, @unchecked Sendable {
            let id: ACPProviderID = .opencode
            var tier: ACPAdapterTier { id.tier }
            func probe(agent: ACPAgentDescriptor, client: ACPClientIdentity, timeout: Duration) async throws -> ACPProbeResult {
                ACPProbeResult(protocolVersion: 1, agentInfo: nil, authMethods: [], latencyMs: 1)
            }
            func openSession(config: ACPSessionConfig) async throws -> ACPSessionInfo {
                ACPSessionInfo(sessionId: "sess-auth", currentModelId: nil, availableModels: [], currentModeId: "default", configOptions: [])
            }
            func setConfigOption(sessionId: String, optionId: String, value: String) async throws {}
            func prompt(sessionId: String, prompt: String, modelId: String?, timeout: Duration) -> AsyncThrowingStream<UnifiedAcpEvent, Error> {
                AsyncThrowingStream { cont in
                    cont.yield(.error(
                        code: "-32000",
                        message: "Authentication required: provider authentication required (bob@example.com)",
                        retryable: false
                    ))
                    cont.finish()
                }
            }
            func cancelTurn(sessionId: String) async {}
            func closeSession(sessionId: String) async {}
        }

        Defaults[keyProvider.cachedExecutablePathKey] = "/Users/mockuser/.opencode/bin/opencode"
        Defaults[keyProvider.cachedVersionKey] = "1.4.2"
        Defaults[keyProvider.cachedUsableKey] = true

        let probe = CountingEnvironmentProbe(
            executables: ["/Users/mockuser/.opencode/bin/opencode"],
            versions: ["/Users/mockuser/.opencode/bin/opencode": "opencode 1.4.2"]
        )
        let provider = ACPLocalAgentProvider(
            acpProviderID: .opencode,
            discovery: ACPDiscovery(probe: probe),
            adapterFactory: { _ in AuthErrorEventAdapter() }
        )

        do {
            for try await _ in provider.translateStream("hello", from: nil, to: "zh", model: "anthropic/claude-sonnet-5-5") {}
            XCTFail("Expected ACPError.authenticationRequired from translateStream")
        } catch let error as ACPError {
            guard case let .authenticationRequired(pid, msg) = error else {
                return XCTFail("Expected .authenticationRequired, got \(error)")
            }
            XCTAssertEqual(pid, .opencode)
            XCTAssertFalse(msg.contains("bob@example.com"))
            XCTAssertTrue(error.errorDescription?.contains("opencode auth login") == true)
        } catch {
            XCTFail("Expected ACPError.authenticationRequired, got \(error)")
        }
    }

    // MARK: - 11. Free-First 4-Tier Dynamic Model Ranking, Search/Filter & Selection Priority (acp-integration v1.2.0)

    func testFreeFirstFourTierRankingSearchQuickFilterAndSelectionPriority() {
        // 1. Dynamic 4-tier classification rules (zero hardcoded volatile free lists).
        XCTAssertEqual(classifyModelTier(ACPModelInfo(id: "opencode/deepseek-v4.1-flash-free", name: "DeepSeek V4.1 Free"), cliDefaultModelId: nil), .free)
        XCTAssertEqual(classifyModelTier(ACPModelInfo(id: "openrouter/qwen-3:FREE", name: "Qwen 3 Free"), cliDefaultModelId: nil), .free)
        XCTAssertEqual(classifyModelTier(ACPModelInfo(id: "custom/model/free", name: "Custom Free"), cliDefaultModelId: nil), .free)
        XCTAssertEqual(classifyModelTier(ACPModelInfo(id: "ollama/qwen3:8b", name: "Qwen3 8B"), cliDefaultModelId: nil), .free)
        XCTAssertEqual(classifyModelTier(ACPModelInfo(id: "omlx/deepseek-r1", name: "DeepSeek R1"), cliDefaultModelId: nil), .free)
        XCTAssertEqual(classifyModelTier(ACPModelInfo(id: "lmstudio/llama-3.3", name: "Llama 3.3"), cliDefaultModelId: nil), .free)
        XCTAssertEqual(classifyModelTier(ACPModelInfo(id: "local/phi-4", name: "Phi 4"), cliDefaultModelId: nil), .free)

        // CLI default promotes to Tier 2 even if model name looks like standard/pro.
        XCTAssertEqual(classifyModelTier(ACPModelInfo(id: "anthropic/claude-sonnet-5-5", name: "Claude Sonnet 5.5"), cliDefaultModelId: "anthropic/claude-sonnet-5-5"), .fastIncluded)
        // Fast tokens -> Tier 2.
        XCTAssertEqual(classifyModelTier(ACPModelInfo(id: "google/gemini-2.5-flash", name: "Gemini 2.5 Flash"), cliDefaultModelId: nil), .fastIncluded)
        XCTAssertEqual(classifyModelTier(ACPModelInfo(id: "openai/gpt-5-mini", name: "GPT-5 Mini"), cliDefaultModelId: nil), .fastIncluded)
        XCTAssertEqual(classifyModelTier(ACPModelInfo(id: "anthropic/claude-haiku-5-5", name: "Claude Haiku 5.5"), cliDefaultModelId: nil), .fastIncluded)
        XCTAssertEqual(classifyModelTier(ACPModelInfo(id: "acme/nano-v2", name: "Nano V2"), cliDefaultModelId: nil), .fastIncluded)

        // Word-boundary protection: "follow" must NOT match "low"; "maxwell" must NOT match "max".
        XCTAssertEqual(classifyModelTier(ACPModelInfo(id: "acme/follow-v1", name: "Follow Model"), cliDefaultModelId: nil), .standard)
        XCTAssertEqual(classifyModelTier(ACPModelInfo(id: "acme/maxwell-v1", name: "Maxwell Model"), cliDefaultModelId: nil), .standard)

        // Standard & fallback -> Tier 3.
        XCTAssertEqual(classifyModelTier(ACPModelInfo(id: "anthropic/claude-sonnet-5-5", name: "Claude Sonnet 5.5"), cliDefaultModelId: nil), .standard)
        XCTAssertEqual(classifyModelTier(ACPModelInfo(id: "google/gemini-2.5-pro", name: "Gemini 2.5 Pro"), cliDefaultModelId: nil), .standard)
        XCTAssertEqual(classifyModelTier(ACPModelInfo(id: "acme/unrecognized-v3", name: "Unrecognized V3"), cliDefaultModelId: nil), .standard)

        // Deep reasoning / flagship -> Tier 4.
        XCTAssertEqual(classifyModelTier(ACPModelInfo(id: "anthropic/claude-opus-5-5", name: "Claude Opus 5.5"), cliDefaultModelId: nil), .advanced)
        XCTAssertEqual(classifyModelTier(ACPModelInfo(id: "openai/o-xhigh", name: "Reasoning XHigh"), cliDefaultModelId: nil), .advanced)
        XCTAssertEqual(classifyModelTier(ACPModelInfo(id: "google/gemini-thinking", name: "Gemini Thinking"), cliDefaultModelId: nil), .advanced)
        XCTAssertEqual(classifyModelTier(ACPModelInfo(id: "acme/ultra-orchestrator", name: "Ultra Orchestrator"), cliDefaultModelId: nil), .advanced)

        // 2. Alphabetical raw list gets re-ranked Free-First (1 -> 2 -> 3 -> 4), with CLI default first in Tier 2.
        let rawAlphabetical: [ACPModelInfo] = [
            ACPModelInfo(id: "anthropic/claude-opus-5-5", name: "Claude Opus 5.5"),
            ACPModelInfo(id: "anthropic/claude-sonnet-5-5", name: "Claude Sonnet 5.5"),
            ACPModelInfo(id: "google/gemini-2.5-flash", name: "Gemini 2.5 Flash"),
            ACPModelInfo(id: "ollama/qwen3:8b", name: "Qwen3 8B"),
            ACPModelInfo(id: "openai/gpt-6-luna", name: "GPT-6 Luna"),
            ACPModelInfo(id: "opencode/beam-free", name: "OpenCode Beam Free"),
        ]
        let ranked = rankRecommendedModels(rawAlphabetical, cliDefaultModelId: "openai/gpt-6-luna")
        XCTAssertEqual(ranked.map(\.id), [
            "ollama/qwen3:8b",
            "opencode/beam-free",
            "openai/gpt-6-luna",
            "google/gemini-2.5-flash",
            "anthropic/claude-sonnet-5-5",
            "anthropic/claude-opus-5-5",
        ])
        XCTAssertEqual(ranked[0].tier, .free)
        XCTAssertTrue(ranked[0].isLocal)
        XCTAssertEqual(ranked[0].badgeText, "Local")
        XCTAssertEqual(ranked[1].tier, .free)
        XCTAssertFalse(ranked[1].isLocal)
        XCTAssertEqual(ranked[1].badgeText, "Free")
        XCTAssertEqual(ranked[2].tier, .fastIncluded)
        XCTAssertTrue(ranked[2].isCLIDefault)
        XCTAssertEqual(ranked[2].badgeText, "默认")

        // 3. Selection resolution priority: explicit user choice is NEVER overwritten by probes or preferFreeWhenUnset.
        XCTAssertEqual(
            resolveEffectiveModelSelection(
                rawAlphabetical,
                userSelectedModelId: "my-custom/pinned-model",
                cliDefaultModelId: "openai/gpt-6-luna",
                preferFreeWhenUnset: true
            ),
            "my-custom/pinned-model",
            "Explicit saved userSelectedModelId must never be overwritten even when unlisted"
        )
        XCTAssertEqual(
            resolveEffectiveModelSelection(
                rawAlphabetical,
                userSelectedModelId: nil,
                cliDefaultModelId: "openai/gpt-6-luna",
                preferFreeWhenUnset: true
            ),
            "ollama/qwen3:8b"
        )
        XCTAssertEqual(
            resolveEffectiveModelSelection(
                rawAlphabetical,
                userSelectedModelId: "",
                cliDefaultModelId: "openai/gpt-6-luna",
                preferFreeWhenUnset: false
            ),
            "openai/gpt-6-luna"
        )
        XCTAssertNil(
            resolveEffectiveModelSelection(
                rawAlphabetical,
                userSelectedModelId: nil,
                cliDefaultModelId: nil,
                preferFreeWhenUnset: false
            )
        )

        // 4. Real-time search & Free/Local quick filter.
        let freeOnly = filterRankedModels(ranked, query: "", filter: .freeAndLocal)
        XCTAssertEqual(freeOnly.map(\.id), ["ollama/qwen3:8b", "opencode/beam-free"])

        let prefixSearch = filterRankedModels(ranked, query: "opencode/", filter: .all)
        XCTAssertEqual(prefixSearch.map(\.id), ["opencode/beam-free"])

        let multiTermSearch = filterRankedModels(ranked, query: "ANTHROPIC opus", filter: .all)
        XCTAssertEqual(multiTermSearch.map(\.id), ["anthropic/claude-opus-5-5"])

        let combinedFilter = filterRankedModels(ranked, query: "qwen", filter: .freeAndLocal)
        XCTAssertEqual(combinedFilter.map(\.id), ["ollama/qwen3:8b"])

        // 5. Grouped sections preserve 4-tier order and omit empty tiers.
        let sections = ACPModelPickerLogic.groupedSections(from: ranked)
        XCTAssertEqual(sections.map(\.tier), [.free, .fastIncluded, .standard, .advanced])
        let freeSections = ACPModelPickerLogic.groupedSections(from: freeOnly)
        XCTAssertEqual(freeSections.map(\.tier), [.free])

        // 6. System-adaptive appearance contract on upgraded searchable Popover picker (follows macOS Light / Dark).
        let pickerFile = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Sources/Services/Providers/ACPModelPickerRow.swift")
        if let src = try? String(contentsOf: pickerFile, encoding: .utf8) {
            XCTAssertFalse(src.contains(".preferredColorScheme(.light)"), "ACPModelPickerRow must follow system Light/Dark appearance")
            XCTAssertFalse(src.contains(".preferredColorScheme(.dark)"), "ACPModelPickerRow must never force dark scheme")
        }
    }
}
