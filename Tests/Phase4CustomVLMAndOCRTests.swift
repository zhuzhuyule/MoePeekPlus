import AppKit
import Defaults
import Foundation
import os
import SwiftUI
import XCTest
@testable import MoePeekPlus

// MARK: - Local Offline Mocks

@MainActor
private final class Phase4StubPermissionManager: PermissionChecking {
    let isAccessibilityGranted = true
    let isScreenRecordingGranted = true
}

private struct Phase4StubOCRProvider: OCRProvider {
    let engineKind: OCREngineKind
    let result: OCRResult?
    let error: Error?
    private let callCounter: OSAllocatedUnfairLock<Int>

    init(
        engineKind: OCREngineKind = .appleVision,
        result: OCRResult? = nil,
        error: Error? = nil,
        callCounter: OSAllocatedUnfairLock<Int> = OSAllocatedUnfairLock(initialState: 0)
    ) {
        self.engineKind = engineKind
        self.result = result
        self.error = error
        self.callCounter = callCounter
    }

    func recognize(screenshot: CapturedScreenshot) async throws -> OCRResult {
        callCounter.withLock { $0 += 1 }
        if let error {
            throw error
        }
        return result ?? OCRResult(text: "Fallback OCR", engine: engineKind, durationMs: 12)
    }
}

private final class Phase4MockVLMProvider: ParallelModelProvider, @unchecked Sendable {
    let id: String
    let displayName: String
    let iconSystemName: String = "sparkles"
    let category: ProviderCategory
    let supportsStreaming: Bool = true
    let isAvailable: Bool = true
    let supportsVisionImageInput: Bool
    let isConfiguredValue: Bool
    let modelID: String
    let modelKey: Defaults.Key<String>
    let enabledModelsKey: Defaults.Key<Set<String>>
    let responseChunks: [String]
    let failError: Error?

    private let state = OSAllocatedUnfairLock(initialState: (calls: 0, lastText: String?.none, lastImage: Data?.none, lastSystemPrompt: String?.none))

    var callCount: Int { state.withLock { $0.calls } }
    var lastText: String? { state.withLock { $0.lastText } }
    var lastImagePayload: Data? { state.withLock { $0.lastImage } }
    var lastSystemPrompt: String? { state.withLock { $0.lastSystemPrompt } }

    @MainActor var isConfigured: Bool { isConfiguredValue }

    init(
        id: String,
        displayName: String,
        category: ProviderCategory = .llm,
        supportsVisionImageInput: Bool = true,
        isConfigured: Bool = true,
        modelID: String,
        responseChunks: [String] = ["Recognized"],
        failError: Error? = nil
    ) {
        self.id = id
        self.displayName = displayName
        self.category = category
        self.supportsVisionImageInput = supportsVisionImageInput
        self.isConfiguredValue = isConfigured
        self.modelID = modelID
        self.modelKey = Defaults.Key<String>("test_phase4_mock_\(id)_model", default: modelID)
        self.enabledModelsKey = Defaults.Key<Set<String>>("test_phase4_mock_\(id)_enabled", default: [])
        self.responseChunks = responseChunks
        self.failError = failError
        Defaults[self.modelKey] = modelID
    }

    func translateStream(_ text: String, from sourceLang: String?, to targetLang: String) -> AsyncThrowingStream<String, Error> {
        translateStream(text, from: sourceLang, to: targetLang, model: modelID)
    }

    func translateStream(_ text: String, from sourceLang: String?, to targetLang: String, model: String) -> AsyncThrowingStream<String, Error> {
        let imagePayload = TranslationRequestContext.imagePayload
        let systemPrompt = TranslationRequestContext.systemPromptOverride
        state.withLock {
            $0.calls += 1
            $0.lastText = text
            $0.lastImage = imagePayload
            $0.lastSystemPrompt = systemPrompt
        }
        let chunks = responseChunks
        let error = failError
        return AsyncThrowingStream { continuation in
            if let error {
                continuation.finish(throwing: error)
                return
            }
            for chunk in chunks {
                continuation.yield(chunk)
            }
            continuation.finish()
        }
    }

    @MainActor func makeSettingsView() -> AnyView {
        AnyView(EmptyView())
    }
}

private final class Phase4DelayedStreamProvider: ParallelModelProvider, @unchecked Sendable {
    let id: String
    let displayName: String
    let iconSystemName: String = "sparkles"
    let category: ProviderCategory = .llm
    let supportsStreaming: Bool = true
    let isAvailable: Bool = true
    let supportsVisionImageInput: Bool = true
    let modelID: String
    let modelKey: Defaults.Key<String>
    let enabledModelsKey: Defaults.Key<Set<String>>
    let delayMilliseconds: UInt64
    let chunks: [String]
    let ignoreCancellationOnFinish: Bool

    private let state = OSAllocatedUnfairLock(initialState: (calls: 0, cancelled: 0, chunksYielded: 0))

    var callCount: Int { state.withLock { $0.calls } }
    var cancelledCount: Int { state.withLock { $0.cancelled } }
    var chunksYieldedCount: Int { state.withLock { $0.chunksYielded } }

    @MainActor var isConfigured: Bool { true }

    init(
        id: String,
        displayName: String,
        modelID: String,
        delayMilliseconds: UInt64,
        chunks: [String],
        ignoreCancellationOnFinish: Bool = false
    ) {
        self.id = id
        self.displayName = displayName
        self.modelID = modelID
        self.modelKey = Defaults.Key<String>("test_phase4_delayed_\(id)_model", default: modelID)
        self.enabledModelsKey = Defaults.Key<Set<String>>("test_phase4_delayed_\(id)_enabled", default: [])
        self.delayMilliseconds = delayMilliseconds
        self.chunks = chunks
        self.ignoreCancellationOnFinish = ignoreCancellationOnFinish
        Defaults[self.modelKey] = modelID
    }

    func translateStream(_ text: String, from sourceLang: String?, to targetLang: String) -> AsyncThrowingStream<String, Error> {
        translateStream(text, from: sourceLang, to: targetLang, model: modelID)
    }

    func translateStream(_ text: String, from sourceLang: String?, to targetLang: String, model: String) -> AsyncThrowingStream<String, Error> {
        state.withLock { $0.calls += 1 }
        let delayMs = delayMilliseconds
        let chunksToEmit = chunks
        let ignoreCancel = ignoreCancellationOnFinish
        let lock = state

        return AsyncThrowingStream { continuation in
            let worker = Task {
                for chunk in chunksToEmit {
                    if delayMs > 0 {
                        do {
                            try await Task.sleep(for: .milliseconds(delayMs))
                        } catch {
                            if !ignoreCancel {
                                continuation.finish(throwing: CancellationError())
                                return
                            }
                        }
                    }
                    if Task.isCancelled && !ignoreCancel {
                        continuation.finish(throwing: CancellationError())
                        return
                    }
                    lock.withLock { $0.chunksYielded += 1 }
                    continuation.yield(chunk)
                }
                continuation.finish()
            }
            continuation.onTermination = { termination in
                if case .cancelled = termination {
                    lock.withLock { $0.cancelled += 1 }
                }
                worker.cancel()
            }
        }
    }

    @MainActor func makeSettingsView() -> AnyView {
        AnyView(EmptyView())
    }
}

private actor Phase4NoopACPAdapter: UnifiedAcpAdapter {
    let id: ACPProviderID
    let tier: ACPAdapterTier

    init(id: ACPProviderID) {
        self.id = id
        self.tier = id.tier
    }

    func probe(agent _: ACPAgentDescriptor, client _: ACPClientIdentity, timeout _: Duration) async throws -> ACPProbeResult {
        ACPProbeResult(protocolVersion: 1, agentInfo: nil, authMethods: [], latencyMs: 1)
    }

    func openSession(config _: ACPSessionConfig) async throws -> ACPSessionInfo {
        ACPSessionInfo(sessionId: "noop", currentModelId: nil, availableModels: [], currentModeId: "default", configOptions: [])
    }

    func setConfigOption(sessionId _: String, optionId _: String, value _: String) async throws {}

    nonisolated func prompt(sessionId _: String, prompt _: String, modelId _: String?, timeout _: Duration) -> AsyncThrowingStream<UnifiedAcpEvent, Error> {
        AsyncThrowingStream { $0.finish() }
    }

    func cancelTurn(sessionId _: String) async {}
    func closeSession(sessionId _: String) async {}
}

private struct Phase4SimulatedNetworkError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

// MARK: - Phase 4 Unit Tests

final class Phase4CustomVLMAndOCRTests: XCTestCase {

    // MARK: - Module 1: Explicit VLM Capability Toggle & Hardening

    @MainActor
    func testCustomProviderDefinitionBackwardCompatibleDecodingAndSupportsVisionPersistence() throws {
        // Legacy JSON missing `supportsVision` must decode cleanly with `supportsVision == false`
        let legacyJSON = """
        {
          "id": "custom_legacy_v1",
          "name": "Legacy Gateway",
          "defaultBaseURL": "https://llm.example.com/v1",
          "defaultModel": "xop35qwen2b"
        }
        """.data(using: .utf8)!
        let decodedLegacy = try JSONDecoder().decode(CustomProviderDefinition.self, from: legacyJSON)
        XCTAssertEqual(decodedLegacy.id, "custom_legacy_v1")
        XCTAssertEqual(decodedLegacy.name, "Legacy Gateway")
        XCTAssertEqual(decodedLegacy.defaultModel, "xop35qwen2b")
        XCTAssertFalse(decodedLegacy.supportsVision, "Missing supportsVision key must default to false")

        // New JSON with `supportsVision: true` round-trips cleanly
        let modern = CustomProviderDefinition(
            name: "Self-Hosted VLM",
            defaultBaseURL: "https://llm.example.com/v1",
            defaultModel: "xop35qwen2b",
            supportsVision: true
        )
        let encoded = try JSONEncoder().encode(modern)
        let roundTripped = try JSONDecoder().decode(CustomProviderDefinition.self, from: encoded)
        XCTAssertTrue(roundTripped.supportsVision)

        // Adding custom provider via registry syncs provider_<id>_supportsVision Defaults key
        let origCustomProviders = Defaults[.customProviders]
        let origEnabled = Defaults[.enabledProviders]
        let origOrder = Defaults[.providerOrder]
        let visionKey = VisionCapabilityChecker.supportsVisionKey(for: modern.id)
        let origVisionFlag = Defaults[visionKey]
        defer {
            Defaults[.customProviders] = origCustomProviders
            Defaults[.enabledProviders] = origEnabled
            Defaults[.providerOrder] = origOrder
            Defaults[visionKey] = origVisionFlag
        }

        let registry = TranslationProviderRegistry(
            providers: [],
            enabledProviderIDs: { Defaults[.enabledProviders] },
            providerOrder: { Defaults[.providerOrder] },
            onDemandProviderIDs: { [] }
        )
        registry.addCustomProvider(modern)
        XCTAssertTrue(Defaults[visionKey], "addCustomProvider must persist provider_<id>_supportsVision = true")
        let addedProvider = try XCTUnwrap(registry.providers.first(where: { $0.id == modern.id }))
        XCTAssertTrue(VisionCapabilityChecker.isExplicitVisionEnabled(for: addedProvider))
    }

    @MainActor
    func testExplicitVLMToggleAllowsCustomAliasAndRejectsLocalCLIUnconditionally() {
        let customDef = CustomProviderDefinition(
            name: "Example VLM",
            defaultBaseURL: "https://llm.example.com/v1",
            defaultModel: "xop35qwen2b",
            supportsVision: false
        )
        let customProvider = OpenAICompatibleProvider(definition: customDef)
        let origKey = KeychainSecretStore.shared.secret(forKey: customProvider.apiKeyKey.name)
        let origVision = Defaults[customProvider.supportsVisionKey]
        let origModel = Defaults[customProvider.modelKey]
        defer {
            KeychainSecretStore.shared.setSecret(origKey, forKey: customProvider.apiKeyKey.name)
            Defaults[customProvider.supportsVisionKey] = origVision
            Defaults[customProvider.modelKey] = origModel
        }

        KeychainSecretStore.shared.setSecret("sk-test-phase4-token", forKey: customProvider.apiKeyKey.name)
        Defaults[customProvider.modelKey] = "xop35qwen2b"
        Defaults[customProvider.supportsVisionKey] = false

        // Heuristic alone does NOT recognize opaque alias "xop35qwen2b"
        XCTAssertFalse(VisionCapabilityChecker.heuristicSupportsVision(modelID: "xop35qwen2b"))
        XCTAssertFalse(
            VisionCapabilityChecker.supportsVision(provider: customProvider, modelID: "xop35qwen2b"),
            "Without explicit VLM toggle, opaque alias xop35qwen2b should not pass"
        )

        // Enabling explicit VLM toggle immediately unlocks Vision support
        Defaults[customProvider.supportsVisionKey] = true
        XCTAssertTrue(
            VisionCapabilityChecker.supportsVision(provider: customProvider, modelID: "xop35qwen2b"),
            "Explicit VLM toggle must allow custom alias xop35qwen2b"
        )

        // Hardening check: .localCLI (ACP) MUST NEVER pass VisionCapabilityChecker even if
        // its Defaults key is forced true or wrapped in ModelSlotProvider with endpointOverride + explicitVisionEnabled.
        let acpProvider = ACPLocalAgentProvider(
            acpProviderID: .antigravity,
            adapterFactory: { Phase4NoopACPAdapter(id: $0) }
        )
        let acpVisionKey = VisionCapabilityChecker.supportsVisionKey(for: acpProvider.id)
        let origACPVision = Defaults[acpVisionKey]
        let origACPUsable = Defaults[acpProvider.cachedUsableKey]
        let origACPPath = Defaults[acpProvider.cachedExecutablePathKey]
        defer {
            Defaults[acpVisionKey] = origACPVision
            Defaults[acpProvider.cachedUsableKey] = origACPUsable
            Defaults[acpProvider.cachedExecutablePathKey] = origACPPath
        }
        Defaults[acpVisionKey] = true
        Defaults[acpProvider.cachedUsableKey] = true
        Defaults[acpProvider.cachedExecutablePathKey] = "/usr/local/bin/agy"

        XCTAssertFalse(acpProvider.supportsVisionImageInput)
        XCTAssertFalse(VisionCapabilityChecker.supportsVision(provider: acpProvider, modelID: "gpt-4o"))

        let wrappedSlot = ModelSlotProvider(
            inner: acpProvider,
            modelOverride: "gpt-4o",
            endpointOverride: ParallelEndpointOverride(
                entryID: UUID(),
                baseURL: "https://llm.example.com/v1",
                apiKeyAccount: "test-acct",
                providerKind: .openAICompatible
            ),
            explicitVisionEnabled: true
        )
        XCTAssertFalse(wrappedSlot.supportsVisionImageInput, "ModelSlotProvider wrapping .localCLI MUST return false for supportsVisionImageInput")
        XCTAssertFalse(VisionCapabilityChecker.supportsVision(provider: wrappedSlot, modelID: "gpt-4o"))

        // configuredVisionProviders includes explicit VLM custom provider and strictly excludes .localCLI
        let registry = TranslationProviderRegistry(
            providers: [acpProvider, customProvider],
            enabledProviderIDs: { [acpProvider.id] },
            providerOrder: { [acpProvider.id, customProvider.id] },
            onDemandProviderIDs: { [] }
        )
        let candidates = VisionCapabilityChecker.configuredVisionProviders(in: registry)
        XCTAssertTrue(candidates.contains(where: { $0.id == customProvider.id }))
        XCTAssertFalse(candidates.contains(where: { $0.id == acpProvider.id }))
    }

    // MARK: - Module 2: Dedicated Vision Tier & Non-ACP Priority Fallback

    @MainActor
    func testModelTierRouterResolveVisionCoversExplicitCustomIndependentEndpointAutoFallbackAndBlocksLocalCLI() throws {
        let customDef = CustomProviderDefinition(
            name: "Example VLM",
            defaultBaseURL: "https://llm.example.com/v1",
            defaultModel: "xop35qwen2b",
            supportsVision: true
        )
        let customProvider = OpenAICompatibleProvider(definition: customDef)
        let acpProvider = ACPLocalAgentProvider(
            acpProviderID: .antigravity,
            adapterFactory: { Phase4NoopACPAdapter(id: $0) }
        )
        let textOnlyProvider = Phase4MockVLMProvider(
            id: "deepseek",
            displayName: "DeepSeek",
            modelID: "deepseek-chat"
        )

        let origCustomKey = KeychainSecretStore.shared.secret(forKey: customProvider.apiKeyKey.name)
        let origCustomVision = Defaults[customProvider.supportsVisionKey]
        let origACPUsable = Defaults[acpProvider.cachedUsableKey]
        let origACPPath = Defaults[acpProvider.cachedExecutablePathKey]
        let origVisionRouteSecret = KeychainSecretStore.shared.secret(forKey: KeychainSecretStore.visionRouteAPIKeyAccount)
        defer {
            KeychainSecretStore.shared.setSecret(origCustomKey, forKey: customProvider.apiKeyKey.name)
            Defaults[customProvider.supportsVisionKey] = origCustomVision
            Defaults[acpProvider.cachedUsableKey] = origACPUsable
            Defaults[acpProvider.cachedExecutablePathKey] = origACPPath
            KeychainSecretStore.shared.setSecret(origVisionRouteSecret, forKey: KeychainSecretStore.visionRouteAPIKeyAccount)
        }

        KeychainSecretStore.shared.setSecret("sk-ause-test-secret", forKey: customProvider.apiKeyKey.name)
        Defaults[customProvider.supportsVisionKey] = true
        Defaults[acpProvider.cachedUsableKey] = true
        Defaults[acpProvider.cachedExecutablePathKey] = "/usr/local/bin/agy"

        let registry = TranslationProviderRegistry(
            providers: [acpProvider, textOnlyProvider, customProvider],
            enabledProviderIDs: { [acpProvider.id, textOnlyProvider.id] },
            providerOrder: { [acpProvider.id, textOnlyProvider.id, customProvider.id] },
            onDemandProviderIDs: { [] }
        )

        // (1) Explicit Vision target -> custom provider
        let explicitConfig = ModelTierConfig(
            fast: ModelRouteTarget(providerID: acpProvider.id),
            vision: ModelRouteTarget(providerID: customProvider.id, modelOverride: "xop35qwen2b")
        )
        let explicitRes = ModelTierRouter.resolveVision(config: explicitConfig, in: registry)
        XCTAssertEqual(explicitRes.resolvedTier, ModelTier.vision)
        XCTAssertFalse(explicitRes.didFallback)
        XCTAssertNotNil(explicitRes.provider)
        XCTAssertEqual(explicitRes.provider?.category, .custom)
        XCTAssertTrue(explicitRes.provider?.supportsVisionImageInput == true)

        // (2) Independent custom Vision endpoint reading KeychainSecretStore.visionRouteAPIKeyAccount (0 plaintext in Defaults)
        KeychainSecretStore.shared.setSecret("sk-vision-keychain-only-999", forKey: KeychainSecretStore.visionRouteAPIKeyAccount)
        let indepTarget = ModelRouteTarget(
            providerID: ModelRouteTarget.customVisionEndpointProviderID,
            modelOverride: "xop35qwen2b",
            customBaseURL: "https://llm.example.com/v1",
            customProviderKind: .openAICompatible,
            customDisplayName: "自建视觉接口"
        )
        let indepRes = ModelTierRouter.resolveVision(config: ModelTierConfig(vision: indepTarget), in: registry)
        let indepSlot = try XCTUnwrap(indepRes.provider as? ModelSlotProvider)
        XCTAssertEqual(indepSlot.endpointOverride?.apiKeyAccount, KeychainSecretStore.visionRouteAPIKeyAccount)
        XCTAssertEqual(indepSlot.endpointOverride?.baseURL, "https://llm.example.com/v1")
        XCTAssertTrue(indepSlot.explicitVisionEnabled)
        XCTAssertTrue(VisionCapabilityChecker.supportsVision(provider: indepSlot, modelID: "xop35qwen2b"))
        XCTAssertNil(UserDefaults.standard.string(forKey: KeychainSecretStore.visionRouteAPIKeyAccount), "Vision route secret must never be stored in plaintext UserDefaults")

        // (3) Auto-fallback (vision == nil) automatically picks non-ACP vision model (customProvider), ignoring ACP
        let autoRes = ModelTierRouter.resolveVision(
            config: ModelTierConfig(fast: ModelRouteTarget(providerID: acpProvider.id), vision: nil),
            in: registry
        )
        XCTAssertEqual(autoRes.provider?.id, customProvider.id)
        XCTAssertFalse(autoRes.didFallback)

        // (4) Explicitly pointing Vision tier at .localCLI MUST reject ACP and fall back to non-ACP vision provider
        let badACPConfig = ModelTierConfig(vision: ModelRouteTarget(providerID: acpProvider.id))
        let badACPRes = ModelTierRouter.resolveVision(config: badACPConfig, in: registry)
        XCTAssertEqual(badACPRes.provider?.id, customProvider.id)
        XCTAssertNotEqual(badACPRes.provider?.category, .localCLI)
        XCTAssertTrue(badACPRes.didFallback)

        // (5) When ONLY .localCLI exists, resolveVision returns nil (never returns ACP)
        let acpOnlyRegistry = TranslationProviderRegistry(
            providers: [acpProvider],
            enabledProviderIDs: { [acpProvider.id] },
            providerOrder: { [acpProvider.id] },
            onDemandProviderIDs: { [] }
        )
        let acpOnlyRes = ModelTierRouter.resolveVision(config: ModelTierConfig(), in: acpOnlyRegistry)
        XCTAssertNil(acpOnlyRes.provider, "resolveVision must return nil when only .localCLI is configured")
    }

    @MainActor
    func testDefaultFallbackPrefersNonACPOverLocalCLIWhileRespectingExplicitACPSelection() {
        let acpProvider = ACPLocalAgentProvider(
            acpProviderID: .antigravity,
            adapterFactory: { Phase4NoopACPAdapter(id: $0) }
        )
        let origACPUsable = Defaults[acpProvider.cachedUsableKey]
        let origACPPath = Defaults[acpProvider.cachedExecutablePathKey]
        defer {
            Defaults[acpProvider.cachedUsableKey] = origACPUsable
            Defaults[acpProvider.cachedExecutablePathKey] = origACPPath
        }
        Defaults[acpProvider.cachedUsableKey] = true
        Defaults[acpProvider.cachedExecutablePathKey] = "/usr/local/bin/agy"

        let customLLM = Phase4MockVLMProvider(
            id: "custom_my_llm",
            displayName: "My Custom LLM",
            category: .llm,
            modelID: "xop35qwen2b"
        )

        // Even when ACP is listed FIRST and enabled, unconfigured Fast/Advanced default fallback prefers non-ACP!
        let mixedRegistry = TranslationProviderRegistry(
            providers: [acpProvider, customLLM],
            enabledProviderIDs: { [acpProvider.id] },
            providerOrder: { [acpProvider.id, customLLM.id] },
            onDemandProviderIDs: { [] }
        )
        let defaultFast = ModelTierRouter.resolve(
            tier: .fast,
            config: ModelTierConfig(),
            in: mixedRegistry,
            requireLLM: true
        )
        XCTAssertEqual(defaultFast.provider?.id, customLLM.id, "Default fallback must prefer non-ACP custom/API/local model over .localCLI")

        // Explicit user selection of ACP for Fast tier MUST still be respected
        let explicitFast = ModelTierRouter.resolve(
            tier: .fast,
            config: ModelTierConfig(fast: ModelRouteTarget(providerID: acpProvider.id)),
            in: mixedRegistry,
            requireLLM: true
        )
        XCTAssertEqual(explicitFast.provider?.id, acpProvider.id, "Explicitly selecting ACP in Fast tier must still work")
        XCTAssertFalse(explicitFast.didFallback)

        // When ONLY ACP is configured, fallback gracefully uses ACP
        let acpOnlyRegistry = TranslationProviderRegistry(
            providers: [acpProvider],
            enabledProviderIDs: { [acpProvider.id] },
            providerOrder: { [acpProvider.id] },
            onDemandProviderIDs: { [] }
        )
        let onlyACP = ModelTierRouter.resolve(
            tier: .fast,
            config: ModelTierConfig(),
            in: acpOnlyRegistry,
            requireLLM: true
        )
        XCTAssertEqual(onlyACP.provider?.id, acpProvider.id)
    }

    @MainActor
    func testCoordinatorVLMDirectDecoupledFromFastTierZeroACPSpawns() async throws {
        let acpSpawnCounter = OSAllocatedUnfairLock(initialState: 0)
        let acpProvider = ACPLocalAgentProvider(
            acpProviderID: .antigravity,
            adapterFactory: { id in
                acpSpawnCounter.withLock { $0 += 1 }
                return Phase4NoopACPAdapter(id: id)
            }
        )
        let origACPUsable = Defaults[acpProvider.cachedUsableKey]
        let origACPPath = Defaults[acpProvider.cachedExecutablePathKey]
        defer {
            Defaults[acpProvider.cachedUsableKey] = origACPUsable
            Defaults[acpProvider.cachedExecutablePathKey] = origACPPath
        }
        Defaults[acpProvider.cachedUsableKey] = true
        Defaults[acpProvider.cachedExecutablePathKey] = "/usr/local/bin/agy"

        let customVLM = Phase4MockVLMProvider(
            id: "custom_vlm_direct",
            displayName: "自建 VLM",
            category: .llm,
            supportsVisionImageInput: true,
            modelID: "xop35qwen2b",
            responseChunks: ["这是一张架构图摘要"]
        )
        let vlmKey = VisionCapabilityChecker.supportsVisionKey(for: customVLM.id)
        let origVLMFlag = Defaults[vlmKey]
        defer { Defaults[vlmKey] = origVLMFlag }
        Defaults[vlmKey] = true

        let registry = TranslationProviderRegistry(
            providers: [acpProvider, customVLM],
            enabledProviderIDs: { [acpProvider.id] },
            providerOrder: { [acpProvider.id, customVLM.id] },
            onDemandProviderIDs: { [] }
        )
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }

        let screenshot = CapturedScreenshot.fromJPEGData(Data([0xFF, 0xD8, 0xAA, 0xFF, 0xD9]), pixelWidth: 640, pixelHeight: 400)
        let coordinator = TranslationCoordinator(
            permissionManager: Phase4StubPermissionManager(),
            registry: registry,
            captureScreenshot: { screenshot },
            ocrProvider: Phase4StubOCRProvider(result: OCRResult(text: "", engine: .appleVision, durationMs: 15)),
            ocrPasteboard: pasteboard,
            modelTierConfigProvider: {
                ModelTierConfig(
                    fast: ModelRouteTarget(providerID: acpProvider.id),
                    advanced: ModelRouteTarget(providerID: acpProvider.id),
                    vision: ModelRouteTarget(providerID: customVLM.id)
                )
            }
        )

        let outcome = await coordinator.performPureOCR(silentCopyPreferred: false)
        XCTAssertEqual(outcome, .presentEmptyImageGuide)
        coordinator.handoffFromPureOCR(to: .ask, forceVLMDirect: true)

        // Wait briefly for async stream task completion
        let deadline = Date().addingTimeInterval(2.0)
        while Date() < deadline && (coordinator.askSummaryState.isStreaming || coordinator.askSummaryState == .idle) {
            try await Task.sleep(for: .milliseconds(20))
        }

        XCTAssertNil(coordinator.visionGuardState, "Dedicated Vision tier must bypass Fast-tier ACP without VisionGuard")
        XCTAssertEqual(coordinator.askSummaryState, .completed(text: "这是一张架构图摘要"))
        XCTAssertEqual(customVLM.callCount, 1)
        XCTAssertEqual(customVLM.lastImagePayload, screenshot.jpegData)
        XCTAssertEqual(acpSpawnCounter.withLock { $0 }, 0, "Zero ACP subprocesses may be spawned during VLM Direct")
    }

    // MARK: - Module 3: VLM Model OCR, Fallback, Privacy Badge & Settings Mapping

    func testVLMOCRProviderExtractsMarkdownLatexEmptyImageAndRejectsLocalCLI() async throws {
        let screenshot = CapturedScreenshot.fromJPEGData(Data([0xFF, 0xD8, 0x11, 0x22, 0xFF, 0xD9]), pixelWidth: 800, pixelHeight: 500)

        // (1) Extracts Markdown/LaTeX verbatim with imagePayload attached
        let mockVLM = Phase4MockVLMProvider(
            id: "custom_vlm_ocr_01",
            displayName: "Ause VLM",
            modelID: "xop35qwen2b",
            responseChunks: ["  | Col | Val |\n|---|---|\n| $E=mc^2$ | 42 |  \n"]
        )
        let provider = VLMOCRProvider(providerResolver: { mockVLM })
        let result = try await provider.recognize(screenshot: screenshot)
        XCTAssertEqual(result.engine, .vlmModel)
        XCTAssertEqual(result.text, "| Col | Val |\n|---|---|\n| $E=mc^2$ | 42 |")
        XCTAssertEqual(mockVLM.callCount, 1)
        XCTAssertEqual(mockVLM.lastImagePayload, screenshot.jpegData)
        XCTAssertTrue(mockVLM.lastSystemPrompt?.contains("LaTeX") == true)

        // (2) Empty-text image returns ""
        let emptyVLM = Phase4MockVLMProvider(
            id: "custom_vlm_ocr_empty",
            displayName: "Empty VLM",
            modelID: "xop35qwen2b",
            responseChunks: ["  \"\"  "]
        )
        let emptyResult = try await VLMOCRProvider(providerResolver: { emptyVLM }).recognize(screenshot: screenshot)
        XCTAssertEqual(emptyResult.text, "")

        // (3) Strictly blocks .localCLI with 0 calls
        let localCLI = Phase4MockVLMProvider(
            id: "acp_agy",
            displayName: "Antigravity",
            category: .localCLI,
            supportsVisionImageInput: false,
            modelID: "gemini-2.5-pro"
        )
        do {
            _ = try await VLMOCRProvider(providerResolver: { localCLI }).recognize(screenshot: screenshot)
            XCTFail("VLMOCRProvider must throw when resolved provider is .localCLI")
        } catch let error as VLMOCRError {
            XCTAssertEqual(error, .localCLIBlocked)
        }
        XCTAssertEqual(localCLI.callCount, 0)
    }

    func testOCRServiceRouterVLMFirstFallbacksWithSanitizedNoticeAndNeverCallsLocalCLI() async throws {
        let screenshot = CapturedScreenshot.fromJPEGData(Data([0xFF, 0xD8, 0x33, 0xFF, 0xD9]), pixelWidth: 320, pixelHeight: 240)
        let localCalls = OSAllocatedUnfairLock(initialState: 0)
        let localFallback = Phase4StubOCRProvider(
            engineKind: .appleVision,
            result: OCRResult(text: "Apple Vision Text", engine: .appleVision, durationMs: 18),
            callCounter: localCalls
        )

        // (1) Missing vision model -> falls back to Apple Vision with notice
        let missingRouter = OCRServiceRouter(
            localProvider: localFallback,
            vlmProvider: VLMOCRProvider(providerResolver: { nil }),
            strategyProvider: { .vlmFirst }
        )
        let missingRes = try await missingRouter.recognize(screenshot: screenshot)
        XCTAssertEqual(missingRes.engine, .appleVision)
        XCTAssertEqual(missingRes.text, "Apple Vision Text")
        XCTAssertNotNil(missingRes.fallbackNotice)
        XCTAssertEqual(localCalls.withLock { $0 }, 1)

        // (2) Network error containing Bearer secret -> falls back to Apple Vision with redacted notice
        let failingVLM = Phase4MockVLMProvider(
            id: "custom_fail_vlm",
            displayName: "Fail VLM",
            modelID: "xop35qwen2b",
            failError: Phase4SimulatedNetworkError(message: "HTTP 401 Authorization: Bearer sk-secret-9988776655443322")
        )
        let failRouter = OCRServiceRouter(
            localProvider: localFallback,
            vlmProvider: VLMOCRProvider(providerResolver: { failingVLM }),
            strategyProvider: { .vlmFirst }
        )
        let failRes = try await failRouter.recognize(screenshot: screenshot)
        XCTAssertEqual(failRes.engine, .appleVision)
        XCTAssertEqual(failRes.text, "Apple Vision Text")
        let notice = try XCTUnwrap(failRes.fallbackNotice)
        XCTAssertFalse(notice.contains("sk-secret-9988776655443322"), "Fallback notice must sanitize secrets")
        XCTAssertEqual(localCalls.withLock { $0 }, 2)
    }

    func testPrivacyBadgeAndSelfHostedEndpointClassificationAndOCREngineSelectionMapping() {
        // Endpoint classification strictly by network locality (private LAN / Tailscale CGNAT / .local vs loopback vs public)
        XCTAssertTrue(ProviderEndpointURL.isSelfHostedOrPrivateEndpoint("http://192.168.1.50:8080/v1"))
        XCTAssertTrue(ProviderEndpointURL.isSelfHostedOrPrivateEndpoint("http://100.64.0.2:8080/v1"))
        XCTAssertTrue(ProviderEndpointURL.isSelfHostedOrPrivateEndpoint("http://studio.local:8080/v1"))
        XCTAssertTrue(ProviderEndpointURL.isLoopbackHost("http://127.0.0.1:11434/v1"))
        XCTAssertFalse(ProviderEndpointURL.isSelfHostedOrPrivateEndpoint("http://127.0.0.1:11434/v1"))
        XCTAssertFalse(ProviderEndpointURL.isSelfHostedOrPrivateEndpoint("https://api.openai.com/v1"))
        XCTAssertFalse(ProviderEndpointURL.isSelfHostedOrPrivateEndpoint("https://llm.example.com/v1"))

        // PrivacyBadgeKind.forOCREngine(.vlmModel, endpointURL:)
        XCTAssertEqual(
            PrivacyBadgeKind.forOCREngine(.vlmModel, endpointURL: "http://127.0.0.1:11434/v1"),
            .localModel
        )
        XCTAssertEqual(
            PrivacyBadgeKind.forOCREngine(.vlmModel, endpointURL: "http://192.168.1.50:8000/v1"),
            .selfHostedGateway(label: String(localized: "自有网关 · VLM"))
        )
        XCTAssertEqual(
            PrivacyBadgeKind.forOCREngine(.vlmModel, endpointURL: "http://100.64.0.2:8080/v1"),
            .selfHostedGateway(label: String(localized: "自有网关 · VLM"))
        )
        XCTAssertEqual(
            PrivacyBadgeKind.forOCREngine(.vlmModel, endpointURL: "https://api.openai.com/v1"),
            .vlmImageOutbound
        )
        XCTAssertEqual(
            PrivacyBadgeKind.forOCREngine(.vlmModel, endpointURL: nil),
            .vlmImageOutbound
        )
        XCTAssertEqual(
            PrivacyBadgeKind.forOCREngine(.appleVision, endpointURL: nil),
            .localVision
        )

        // GeneralSettingsView.OCREngineSelection mapping for .vlmFirst
        XCTAssertEqual(
            GeneralSettingsView.OCREngineSelection.resolve(strategy: .vlmFirst, preset: .indra),
            .vlmModel
        )
        XCTAssertEqual(GeneralSettingsView.OCREngineSelection.vlmModel.routingTarget.strategy, .vlmFirst)
        XCTAssertNil(GeneralSettingsView.OCREngineSelection.vlmModel.routingTarget.preset)
    }

    // MARK: - Module 4: P2 Geometry NaN/Infinity Guard & suppressNextMoveSave Reset

    func testPopupPanelResizeGeometryGuardsNonFiniteInputs() {
        let validVisible = NSRect(x: 0, y: 0, width: 1440, height: 900)
        let validInitial = NSRect(x: 100, y: 120, width: 420, height: 320)
        let minSize = CGSize(width: 280, height: 200)
        let maxSize = CGSize(width: 900, height: 800)

        let nanFrame = PopupPanelResizeGeometry.resizedFrame(
            initialFrame: NSRect(x: CGFloat.nan, y: CGFloat.infinity, width: CGFloat.nan, height: -CGFloat.infinity),
            region: .bottomRight,
            deltaX: CGFloat.nan,
            deltaY: CGFloat.infinity,
            minSize: CGSize(width: CGFloat.nan, height: CGFloat.infinity),
            maxSize: CGSize(width: CGFloat.infinity, height: CGFloat.nan),
            visibleFrame: NSRect(x: CGFloat.nan, y: 0, width: -CGFloat.infinity, height: CGFloat.nan),
            screenPadding: CGFloat.nan
        )
        XCTAssertTrue(nanFrame.origin.x.isFinite)
        XCTAssertTrue(nanFrame.origin.y.isFinite)
        XCTAssertTrue(nanFrame.size.width.isFinite && nanFrame.size.width >= 280)
        XCTAssertTrue(nanFrame.size.height.isFinite && nanFrame.size.height >= 200)

        // Finite inputs with NaN delta must preserve original size cleanly without NaN propagation
        let nanDeltaFrame = PopupPanelResizeGeometry.resizedFrame(
            initialFrame: validInitial,
            region: .topLeft,
            deltaX: CGFloat.nan,
            deltaY: -CGFloat.infinity,
            minSize: minSize,
            maxSize: maxSize,
            visibleFrame: validVisible
        )
        XCTAssertTrue(nanDeltaFrame.origin.x.isFinite)
        XCTAssertTrue(nanDeltaFrame.origin.y.isFinite)
        XCTAssertEqual(nanDeltaFrame.size.width, validInitial.size.width, accuracy: 0.01)
        XCTAssertEqual(nanDeltaFrame.size.height, validInitial.size.height, accuracy: 0.01)
    }

    @MainActor
    func testPopupPanelSuppressNextMoveSaveResetsOnResizeFinishAndCancel() {
        let panel = PopupPanel(contentRect: NSRect(x: 100, y: 100, width: 420, height: 320))
        let initial = panel.frame

        panel.isUserResizing = true
        panel.suppressNextMoveSave = 3
        panel.finishUserResize(region: .topLeft, initialFrame: initial)
        XCTAssertFalse(panel.isUserResizing)
        XCTAssertEqual(panel.suppressNextMoveSave, 0, "finishUserResize must reset leaked suppressNextMoveSave counter")

        panel.isUserResizing = true
        panel.suppressNextMoveSave = 2
        panel.close()
        XCTAssertFalse(panel.isUserResizing)
        XCTAssertEqual(panel.suppressNextMoveSave, 0, "cancelActiveResize via close() must reset suppressNextMoveSave counter")
    }

    // MARK: - Offscreen SwiftUI View Smoke Render Checks (No Window Flashes)

    @MainActor
    func testPhase4SettingsViewsRenderOffscreenCleanly() {
        let registry = TranslationProviderRegistry(
            providers: [OpenAICompatibleProvider(id: "openai", displayName: "OpenAI", defaultBaseURL: "https://api.openai.com/v1", defaultModel: "gpt-4o-mini")],
            enabledProviderIDs: { ["openai"] },
            providerOrder: { ["openai"] },
            onDemandProviderIDs: { [] }
        )

        let hosts: [NSView] = [
            NSHostingView(rootView: AddCustomProviderSheet(registry: registry, selectedProviderID: .constant(nil))),
            NSHostingView(rootView: ModelRoutingSettingsView(registry: registry)),
            NSHostingView(rootView: GeneralSettingsView(registry: registry)),
        ]

        for host in hosts {
            host.frame = NSRect(x: 0, y: 0, width: 640, height: 520)
            host.layoutSubtreeIfNeeded()
            XCTAssertGreaterThan(host.fittingSize.width, 0)
            XCTAssertGreaterThan(host.fittingSize.height, 0)
        }
    }

    // MARK: - QA Fix Round #1 Regressions (P1-01..04 & P2-01..06)

    func testSpoofedDomainsAndInvalidOctetsAreClassifiedAsPublicOutboundAndExpandedLoopbackRecognized() {
        // PHASE4-P1-01: Spoofed domains & out-of-range octets MUST NOT be treated as local/private/self-hosted
        let spoofedAndInvalidURLs = [
            "https://127.0.0.1.evil.com/v1",
            "https://10.0.0.1.evil.com/v1",
            "https://192.168.1.1.evil.com/v1",
            "https://100.64.0.1.evil.com/v1",
            "https://evil.127.0.0.1.com/v1",
            "http://10.999.0.1:8080/v1",
            "http://.local/v1",
        ]
        for url in spoofedAndInvalidURLs {
            XCTAssertFalse(ProviderEndpointURL.isLoopbackHost(url), "Must NOT be loopback: \(url)")
            XCTAssertFalse(ProviderEndpointURL.isLocalOrPrivateNetwork(url), "Must NOT be private: \(url)")
            XCTAssertFalse(ProviderEndpointURL.isSelfHostedOrPrivateEndpoint(url), "Must NOT be self-hosted: \(url)")
            XCTAssertEqual(
                PrivacyBadgeKind.forOCREngine(.vlmModel, endpointURL: url),
                .vlmImageOutbound,
                "Spoofed/invalid URL must show .vlmImageOutbound badge: \(url)"
            )
        }

        // PHASE4-P2-03: Full 127.0.0.0/8 + expanded IPv6 loopback variants MUST classify as loopback (not remote self-hosted)
        let expandedLoopbackURLs = [
            "http://127.0.0.2:11434/v1",
            "http://127.255.255.254:11434/v1",
            "http://[0:0:0:0:0:0:0:1]:11434/v1",
            "http://[0000:0000:0000:0000:0000:0000:0000:0001]:11434/v1",
            "http://[::0001]:11434/v1",
        ]
        for url in expandedLoopbackURLs {
            XCTAssertTrue(ProviderEndpointURL.isLoopbackHost(url), "Expected loopback: \(url)")
            XCTAssertTrue(ProviderEndpointURL.isLocalOrPrivateNetwork(url), "Expected local/private: \(url)")
            XCTAssertFalse(ProviderEndpointURL.isSelfHostedOrPrivateEndpoint(url), "Loopback must NOT be remote self-hosted: \(url)")
            XCTAssertEqual(
                PrivacyBadgeKind.forOCREngine(.vlmModel, endpointURL: url),
                .localModel,
                "Expanded loopback URL must show .localModel badge: \(url)"
            )
        }
    }

    func testSensitiveContentGuardAndFallbackNoticeRedactUserinfoQueryAndAuthHeaders() async throws {
        // PHASE4-P1-02: SensitiveContentGuard detection & redaction
        let samples: [(label: String, text: String, forbiddenSubstrings: [String])] = [
            ("URL userinfo", "Failed to reach https://admin:s3cr3t@10.0.0.5:8080/v1", ["admin", "s3cr3t", "10.0.0.5"]),
            ("URL query secrets", "GET https://gw.example.com/ocr?api_key=myKey12345&token=myTok67890 failed", ["myKey12345", "myTok67890"]),
            ("Bare query secrets", "query ?api_key=xxx999&token=yyy888 rejected", ["xxx999", "yyy888"]),
            ("Authorization Basic", "HTTP 401 Authorization: Basic dXNlcjpzZWNyZXQ= denied", ["dXNlcjpzZWNyZXQ="]),
            ("X-Gw-Token header", "Upstream echoed X-Gw-Token: gw-super-secret-token-42", ["gw-super-secret-token-42"]),
            ("x-api-key header", "Upstream echoed x-api-key: key_live_99887766", ["key_live_99887766"]),
        ]

        for entry in samples {
            XCTAssertTrue(
                SensitiveContentGuard.containsSensitiveSecret(entry.text),
                "SensitiveContentGuard must detect \(entry.label)"
            )
            let redacted = SensitiveContentGuard.redactSensitiveSecrets(in: entry.text)
            for forbidden in entry.forbiddenSubstrings {
                XCTAssertFalse(
                    redacted.contains(forbidden),
                    "Redacted text for \(entry.label) leaked '\(forbidden)': \(redacted)"
                )
            }
        }

        // Ensure zero false positives on ordinary prose & clean URLs
        for benign in ["Basic Swift concurrency guide", "https://example.com/docs/v1.2.3", "The key takeaway is clarity"] {
            XCTAssertFalse(SensitiveContentGuard.containsSensitiveSecret(benign), "Unexpected false positive: \(benign)")
        }

        // ReDoS check on 10KB adversarial strings for new patterns
        let adversarial = [
            "https://" + String(repeating: "a", count: 10_000) + "/v1",
            "Authorization: " + String(repeating: " ", count: 10_000) + "Basic",
            "?api_key=" + String(repeating: "x", count: 10_000),
            "x-gw-token:" + String(repeating: " ", count: 10_000),
        ]
        for input in adversarial {
            let start = CFAbsoluteTimeGetCurrent()
            _ = SensitiveContentGuard.redactSensitiveSecrets(in: input)
            let elapsedMs = (CFAbsoluteTimeGetCurrent() - start) * 1000.0
            XCTAssertLessThan(elapsedMs, 20.0, "ReDoS budget exceeded (\(elapsedMs)ms)")
        }

        // GatewayOCRError.invalidEndpointURL must never echo raw credentials or private IP
        let invalidURLError = GatewayOCRError.invalidEndpointURL("https://admin:s3cr3t@10.0.0.5:8080/ocr?token=abc123")
        let desc = invalidURLError.localizedDescription
        XCTAssertFalse(desc.contains("admin"))
        XCTAssertFalse(desc.contains("s3cr3t"))
        XCTAssertFalse(desc.contains("10.0.0.5"))
        XCTAssertFalse(desc.contains("abc123"))

        // OCRServiceRouter fallbackNotice strips full internal URL + userinfo + query + auth headers
        let screenshot = CapturedScreenshot.fromJPEGData(Data([0xFF, 0xD8, 0x44, 0xFF, 0xD9]), pixelWidth: 320, pixelHeight: 240)
        let localFallback = Phase4StubOCRProvider(
            engineKind: .appleVision,
            result: OCRResult(text: "Vision Safe", engine: .appleVision, durationMs: 10)
        )
        let leakyVLM = Phase4MockVLMProvider(
            id: "leaky_vlm_01",
            displayName: "Leaky VLM",
            modelID: "vlm-1",
            failError: Phase4SimulatedNetworkError(
                message: "Error contacting https://admin:s3cr3t@10.0.0.5:8080/v1?api_key=xxx123&token=yyy456 Authorization: Basic dXNlcjpwYXNz X-Gw-Token: gw-tok-999 x-api-key: ak-888"
            )
        )
        let router = OCRServiceRouter(
            localProvider: localFallback,
            vlmProvider: VLMOCRProvider(providerResolver: { leakyVLM }),
            strategyProvider: { .vlmFirst }
        )
        let res = try await router.recognize(screenshot: screenshot)
        let notice = try XCTUnwrap(res.fallbackNotice)
        for forbidden in ["admin", "s3cr3t", "10.0.0.5", "xxx123", "yyy456", "dXNlcjpwYXNz", "gw-tok-999", "ak-888"] {
            XCTAssertFalse(notice.contains(forbidden), "fallbackNotice leaked '\(forbidden)': \(notice)")
        }
    }

    func testOCRServiceRouterRespectsCancellationWithoutAppleVisionFallbackAndPropagatesDoubleFailure() async throws {
        // PHASE4-P1-03: Cancellation must throw CancellationError with 0 localProvider calls
        let screenshot = CapturedScreenshot.fromJPEGData(Data([0xFF, 0xD8, 0x55, 0xFF, 0xD9]), pixelWidth: 320, pixelHeight: 240)

        // (1) .vlmFirst with URLError(.cancelled)
        let localCalls1 = OSAllocatedUnfairLock(initialState: 0)
        let local1 = Phase4StubOCRProvider(callCounter: localCalls1)
        let cancelledVLM = Phase4MockVLMProvider(
            id: "cancel_vlm",
            displayName: "Cancel VLM",
            modelID: "vlm-c",
            failError: URLError(.cancelled)
        )
        let router1 = OCRServiceRouter(
            localProvider: local1,
            vlmProvider: VLMOCRProvider(providerResolver: { cancelledVLM }),
            strategyProvider: { .vlmFirst }
        )
        do {
            _ = try await router1.recognize(screenshot: screenshot)
            XCTFail("Expected CancellationError on URLError(.cancelled)")
        } catch is CancellationError {
            // expected
        }
        XCTAssertEqual(localCalls1.withLock { $0 }, 0, "localProvider must not be called on VLM URLError(.cancelled)")

        // (2) .vlmFirst with pre-cancelled Task (including nil vlmProvider)
        let localCalls2 = OSAllocatedUnfairLock(initialState: 0)
        let local2 = Phase4StubOCRProvider(callCounter: localCalls2)
        let routerNilVLM = OCRServiceRouter(
            localProvider: local2,
            vlmProvider: nil,
            strategyProvider: { .vlmFirst }
        )
        let preCancelledTask = Task {
            try await routerNilVLM.recognize(screenshot: screenshot)
        }
        preCancelledTask.cancel()
        do {
            _ = try await preCancelledTask.value
            XCTFail("Expected CancellationError when Task is already cancelled")
        } catch is CancellationError {
            // expected
        }
        XCTAssertEqual(localCalls2.withLock { $0 }, 0, "localProvider must not be called when Task is cancelled")

        // (3) .gatewayFirst with pre-cancelled Task
        let localCalls3 = OSAllocatedUnfairLock(initialState: 0)
        let local3 = Phase4StubOCRProvider(callCounter: localCalls3)
        let gatewayRouter = OCRServiceRouter(
            localProvider: local3,
            strategyProvider: { .gatewayFirst },
            presetProvider: { .custom },
            customURLProvider: { "https://127.0.0.1:1/unreachable" },
            tokenProvider: { "" }
        )
        let cancelledGatewayTask = Task {
            try await gatewayRouter.recognize(screenshot: screenshot)
        }
        cancelledGatewayTask.cancel()
        do {
            _ = try await cancelledGatewayTask.value
            XCTFail("Expected CancellationError in .gatewayFirst when cancelled")
        } catch is CancellationError {
            // expected
        }
        XCTAssertEqual(localCalls3.withLock { $0 }, 0, "localProvider must not be called in .gatewayFirst when cancelled")

        // (4) Double failure: both VLM and localProvider fail -> propagates local error
        let localFail = Phase4StubOCRProvider(
            engineKind: .appleVision,
            error: Phase4SimulatedNetworkError(message: "Apple Vision failed")
        )
        let vlmFail = Phase4MockVLMProvider(
            id: "vlm_double_fail",
            displayName: "VLM Fail",
            modelID: "vlm-f",
            failError: Phase4SimulatedNetworkError(message: "VLM timeout")
        )
        let doubleFailRouter = OCRServiceRouter(
            localProvider: localFail,
            vlmProvider: VLMOCRProvider(providerResolver: { vlmFail }),
            strategyProvider: { .vlmFirst }
        )
        do {
            _ = try await doubleFailRouter.recognize(screenshot: screenshot)
            XCTFail("Expected error when both VLM and Apple Vision fail")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("Apple Vision failed"))
        }
    }

    @MainActor
    func testStartAskSummaryRaceConditionAndStaleDeferProtection() async throws {
        // PHASE4-P1-04:
        // (1) Cache hit or early exit in startAskSummary must cancel prior slow stream and never let it overwrite state
        let slowFastProvider = Phase4DelayedStreamProvider(
            id: "race_fast_slow",
            displayName: "Slow Fast",
            modelID: "fast-slow-1",
            delayMilliseconds: 180,
            chunks: ["STALE_FAST_OUTPUT"]
        )
        let quickAdvProvider = Phase4DelayedStreamProvider(
            id: "race_adv_quick",
            displayName: "Quick Adv",
            modelID: "adv-quick-1",
            delayMilliseconds: 10,
            chunks: ["CACHED_ADV_OUTPUT"]
        )
        let dummyTranslate = Phase4MockVLMProvider(id: "race_dummy_translate", displayName: "Dummy", modelID: "d-1", responseChunks: ["OK"])
        let registry = TranslationProviderRegistry(
            providers: [dummyTranslate, slowFastProvider, quickAdvProvider],
            enabledProviderIDs: { [dummyTranslate.id] },
            providerOrder: { [dummyTranslate.id, slowFastProvider.id, quickAdvProvider.id] },
            onDemandProviderIDs: { [] }
        )
        let coordinator = TranslationCoordinator(
            permissionManager: Phase4StubPermissionManager(),
            registry: registry,
            modelTierConfigProvider: {
                ModelTierConfig(
                    fast: ModelRouteTarget(providerID: slowFastProvider.id),
                    advanced: ModelRouteTarget(providerID: quickAdvProvider.id)
                )
            }
        )

        coordinator.translate("Concurrent race test text")
        coordinator.selectAction(.ask)

        // Prime cache for .advanced tier first
        coordinator.switchAskTier(.advanced)
        let primeDeadline = Date().addingTimeInterval(2.0)
        while Date() < primeDeadline && coordinator.askSummaryState != .completed(text: "CACHED_ADV_OUTPUT") {
            try await Task.sleep(for: .milliseconds(15))
        }
        XCTAssertEqual(coordinator.askSummaryState, .completed(text: "CACHED_ADV_OUTPUT"))

        // Switch to slow .fast (starts in-flight slow stream), then immediately switch back to .advanced (cache hit!)
        coordinator.switchAskTier(.fast)
        XCTAssertEqual(coordinator.askSummaryState, .loading)
        coordinator.switchAskTier(.advanced)
        XCTAssertEqual(coordinator.askSummaryState, .completed(text: "CACHED_ADV_OUTPUT"))

        // Wait past slowFastProvider's delay; stale output must NEVER overwrite cached state
        try await Task.sleep(for: .milliseconds(280))
        XCTAssertEqual(
            coordinator.askSummaryState,
            .completed(text: "CACHED_ADV_OUTPUT"),
            "Cancelled slow stream must never overwrite cache-hit state"
        )
        XCTAssertGreaterThanOrEqual(slowFastProvider.cancelledCount, 1)

        // (2) Stale stream finishing its defer after a newer askTask starts must NOT nil out the active askTask
        let racerOld = Phase4DelayedStreamProvider(
            id: "race_old_defer",
            displayName: "Old Defer",
            modelID: "old-1",
            delayMilliseconds: 40,
            chunks: ["OLD_CHUNK"],
            ignoreCancellationOnFinish: true
        )
        let racerNew = Phase4DelayedStreamProvider(
            id: "race_new_active",
            displayName: "New Active",
            modelID: "new-1",
            delayMilliseconds: 400,
            chunks: ["NEW_SLOW_CHUNK"]
        )
        let dummyTranslate2 = Phase4MockVLMProvider(id: "race_dummy_translate_2", displayName: "Dummy2", modelID: "d-2", responseChunks: ["OK"])
        let registry2 = TranslationProviderRegistry(
            providers: [dummyTranslate2, racerOld, racerNew],
            enabledProviderIDs: { [dummyTranslate2.id] },
            providerOrder: { [dummyTranslate2.id, racerOld.id, racerNew.id] },
            onDemandProviderIDs: { [] }
        )
        let coordinator2 = TranslationCoordinator(
            permissionManager: Phase4StubPermissionManager(),
            registry: registry2,
            modelTierConfigProvider: {
                ModelTierConfig(
                    fast: ModelRouteTarget(providerID: racerOld.id),
                    advanced: ModelRouteTarget(providerID: racerNew.id)
                )
            }
        )
        coordinator2.translate("Defer safety test")
        coordinator2.selectAction(.ask)

        coordinator2.switchAskTier(.fast)
        // Immediately switch to .advanced so racerNew becomes the active askTask while racerOld exits ~40ms later
        coordinator2.switchAskTier(.advanced)
        // Let racerOld finish and run its defer block
        try await Task.sleep(for: .milliseconds(100))
        // Now stopActionStreaming() must still hold and cancel racerNew's askTask!
        coordinator2.stopActionStreaming()
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertGreaterThanOrEqual(
            racerNew.cancelledCount,
            1,
            "Old stream's defer must NOT clear the newly launched askTask reference"
        )
    }

    func testVLMOCRProviderEnforcesCharacterCapAndAntiPromptInjectionBoundary() async throws {
        // PHASE4-P2-05: Character cap (CWE-400) & anti-prompt-injection isolation clause
        let promptLower = VLMOCRProvider.ocrSystemPrompt.lowercased()
        XCTAssertTrue(promptLower.contains("untrusted"), "OCR system prompt must mark image text as untrusted data")
        XCTAssertTrue(
            promptLower.contains("never follow") || promptLower.contains("never obey"),
            "OCR system prompt must explicitly forbid following instructions inside images"
        )

        let screenshot = CapturedScreenshot.fromJPEGData(Data([0xFF, 0xD8, 0x66, 0xFF, 0xD9]), pixelWidth: 400, pixelHeight: 300)
        let chunk = String(repeating: "A", count: 30_000)
        // 5 chunks = 150,000 chars > maxExtractedCharacters (100,000)
        let runawayVLM = Phase4MockVLMProvider(
            id: "runaway_vlm_ocr",
            displayName: "Runaway VLM",
            modelID: "vlm-runaway",
            responseChunks: [chunk, chunk, chunk, chunk, chunk]
        )
        let provider = VLMOCRProvider(providerResolver: { runawayVLM })
        let result = try await provider.recognize(screenshot: screenshot)
        XCTAssertEqual(
            result.text.count,
            VLMOCRProvider.maxExtractedCharacters,
            "VLMOCRProvider must strictly cap extracted text at maxExtractedCharacters"
        )
    }

    @MainActor
    func testInvalidRawValueDecodingToleranceAndVisionLabelAndBadgeConsistency() {
        // PHASE4-P2-06: Invalid rawValue decoding returns nil / throws DecodingError without crashing
        let invalidJSON = Data("\"unknown_future_enum_value\"".utf8)
        XCTAssertNil(OCRRoutingStrategy(rawValue: "unknown_future_enum_value"))
        XCTAssertNil(OCREngineKind(rawValue: "unknown_future_enum_value"))
        XCTAssertNil(ModelTier(rawValue: "unknown_future_enum_value"))
        XCTAssertThrowsError(try JSONDecoder().decode(OCRRoutingStrategy.self, from: invalidJSON))
        XCTAssertThrowsError(try JSONDecoder().decode(OCREngineKind.self, from: invalidJSON))
        XCTAssertThrowsError(try JSONDecoder().decode(ModelTier.self, from: invalidJSON))

        // PHASE4-P2-01: formattedVisionModelLabel deduplication
        let inner = Phase4MockVLMProvider(id: "openai", displayName: "OpenAI", modelID: "gpt-4o")
        let slot = ModelSlotProvider(inner: inner, modelOverride: "gpt-4o")
        XCTAssertEqual(
            ModelRoutingSettingsView.formattedVisionModelLabel(provider: slot, modelID: "gpt-4o"),
            "OpenAI · gpt-4o"
        )
        XCTAssertEqual(
            ModelRoutingSettingsView.formattedVisionModelLabel(provider: inner, modelID: "gpt-4o"),
            "OpenAI · gpt-4o"
        )
        let sameNameProvider = Phase4MockVLMProvider(id: "raw_model", displayName: "gpt-4o", modelID: "gpt-4o")
        XCTAssertEqual(
            ModelRoutingSettingsView.formattedVisionModelLabel(provider: sameNameProvider, modelID: "gpt-4o"),
            "gpt-4o"
        )

        // PHASE4-P2-02: Unified VLM privacy badge for private LAN self-hosted gateway without altering forProvider(..., isVLMDirect: true)
        let selfHostedProvider = OpenAICompatibleProvider(
            id: "custom_selfhosted_badge_test",
            displayName: "Self-Hosted LLM",
            defaultBaseURL: "http://192.168.1.50:8000/v1",
            defaultModel: "xop35qwen2b"
        )
        let unifiedBadge = PrivacyBadgeKind.forOCREngine(
            .vlmModel,
            endpointURL: PrivacyBadgeKind.endpointURL(for: selfHostedProvider)
        )
        XCTAssertEqual(unifiedBadge, .selfHostedGateway(label: String(localized: "自有网关 · VLM")))
        // Existing forProvider(..., isVLMDirect: true) contract remains untouched
        XCTAssertEqual(PrivacyBadgeKind.forProvider(selfHostedProvider, isVLMDirect: true), .vlmImageOutbound)
    }

    @MainActor
    func testPopupPanelResignKeyResetsUserResizingAndSuppressNextMoveSave() {
        // PHASE4-P2-04: resignKey() must clear sticky ResizeGripView state even when activeResizeRegion == nil
        let panel = PopupPanel(contentRect: NSRect(x: 100, y: 100, width: 420, height: 320))
        panel.isUserResizing = true
        panel.suppressNextMoveSave = 4
        panel.resignKey()
        XCTAssertFalse(panel.isUserResizing, "resignKey() must reset isUserResizing")
        XCTAssertEqual(panel.suppressNextMoveSave, 0, "resignKey() must reset suppressNextMoveSave")
    }

    // MARK: - Phase 4.1 Slim PureOCR UI, Selection Auto-Handoff & R2 P2 Hardening

    @MainActor
    func testSelectActionFromPureOCRAutoHandsOffSelectionAndPreservesScreenshotAcrossTranslateExplainAsk() async throws {
        let screenshot = CapturedScreenshot.fromJPEGData(Data([0xFF, 0xD8, 0x77, 0xFF, 0xD9]), pixelWidth: 800, pixelHeight: 600)
        let fullOCRText = "First paragraph line\nSelected key phrase\nThird line"

        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }

        func makeSession() async -> (TranslationCoordinator, Phase4MockVLMProvider) {
            let llm = Phase4MockVLMProvider(
                id: "phase41_handoff_llm",
                displayName: "Phase41 LLM",
                modelID: "gpt-4o",
                responseChunks: ["Processed result"]
            )
            let registry = TranslationProviderRegistry(
                providers: [llm],
                enabledProviderIDs: { [llm.id] },
                providerOrder: { [llm.id] },
                onDemandProviderIDs: { [] }
            )
            let coordinator = TranslationCoordinator(
                permissionManager: Phase4StubPermissionManager(),
                registry: registry,
                captureScreenshot: { screenshot },
                ocrProvider: Phase4StubOCRProvider(
                    engineKind: .appleVision,
                    result: OCRResult(text: fullOCRText, engine: .appleVision, durationMs: 35)
                ),
                ocrPasteboard: pasteboard,
                modelTierConfigProvider: {
                    ModelTierConfig(
                        fast: ModelRouteTarget(providerID: llm.id),
                        advanced: ModelRouteTarget(providerID: llm.id),
                        vision: ModelRouteTarget(providerID: llm.id)
                    )
                }
            )
            let outcome = await coordinator.performPureOCR(silentCopyPreferred: false)
            XCTAssertEqual(outcome, .presentPopup)
            XCTAssertEqual(coordinator.activeAction, .pureOCR)
            XCTAssertEqual(coordinator.capturedScreenshot, screenshot)
            return (coordinator, llm)
        }

        // 1. Selection handoff via selectAction(.translate)
        do {
            let (coordinator, llm) = await makeSession()
            coordinator.pureOCRSelectedText = "  Selected key phrase  "
            coordinator.selectAction(.translate)

            let deadline = Date().addingTimeInterval(2.0)
            while llm.callCount == 0 && Date() < deadline {
                try await Task.sleep(for: .milliseconds(15))
            }
            XCTAssertEqual(coordinator.activeAction, .translate)
            XCTAssertEqual(coordinator.sourceText, "Selected key phrase")
            XCTAssertEqual(coordinator.pureOCRSelectedText, "")
            XCTAssertEqual(coordinator.capturedScreenshot, screenshot)
            XCTAssertEqual(llm.lastText, "Selected key phrase")
        }

        // 2. Selection handoff via selectAction(.explain)
        do {
            let (coordinator, llm) = await makeSession()
            coordinator.pureOCRSelectedText = "Selected key phrase"
            coordinator.selectAction(.explain)

            let deadline = Date().addingTimeInterval(2.0)
            while (coordinator.explainState.isStreaming || coordinator.explainState == .idle) && Date() < deadline {
                try await Task.sleep(for: .milliseconds(15))
            }
            XCTAssertEqual(coordinator.activeAction, .explain)
            XCTAssertEqual(coordinator.sourceText, "Selected key phrase")
            XCTAssertEqual(coordinator.pureOCRSelectedText, "")
            XCTAssertEqual(coordinator.capturedScreenshot, screenshot)
            XCTAssertGreaterThanOrEqual(llm.callCount, 1)
            XCTAssertTrue(llm.lastText?.contains("Selected key phrase") == true)
        }

        // 3. Selection handoff via selectAction(.ask)
        do {
            let (coordinator, llm) = await makeSession()
            coordinator.pureOCRSelectedText = "Selected key phrase"
            coordinator.selectAction(.ask)

            let deadline = Date().addingTimeInterval(2.0)
            while (coordinator.askSummaryState.isStreaming || coordinator.askSummaryState == .idle) && Date() < deadline {
                try await Task.sleep(for: .milliseconds(15))
            }
            XCTAssertEqual(coordinator.activeAction, .ask)
            XCTAssertEqual(coordinator.sourceText, "Selected key phrase")
            XCTAssertEqual(coordinator.pureOCRSelectedText, "")
            XCTAssertEqual(coordinator.capturedScreenshot, screenshot)
            XCTAssertGreaterThanOrEqual(llm.callCount, 1)
            XCTAssertTrue(llm.lastText?.contains("Selected key phrase") == true)
        }

        // 4. Without selection (empty / whitespace), selectAction keeps full OCR text and retains screenshot in memory
        for targetSlot in [PopupActionSlot.translate, .explain, .ask] {
            let (coordinator, _) = await makeSession()
            coordinator.pureOCRSelectedText = "   \n  "
            coordinator.selectAction(targetSlot)
            XCTAssertEqual(coordinator.activeAction, targetSlot)
            XCTAssertEqual(coordinator.sourceText, fullOCRText)
            XCTAssertEqual(coordinator.capturedScreenshot, screenshot)
        }

        // 5. Re-selecting .pureOCR while already in .pureOCR keeps active selection intact
        do {
            let (coordinator, _) = await makeSession()
            coordinator.pureOCRSelectedText = "Selected key phrase"
            coordinator.selectAction(.pureOCR)
            XCTAssertEqual(coordinator.sourceText, fullOCRText)
            XCTAssertEqual(coordinator.pureOCRSelectedText, "Selected key phrase")
        }
    }

    @MainActor
    func testActionSlotBarViewPureOCRRecaptureModeZeroClipAcrossBreakpoints() {
        XCTAssertTrue(ActionSlotBarView.showsRecaptureButton(activeSlot: .pureOCR, hasRecaptureHandler: true))
        XCTAssertFalse(ActionSlotBarView.showsRecaptureButton(activeSlot: .pureOCR, hasRecaptureHandler: false))
        XCTAssertFalse(ActionSlotBarView.showsRecaptureButton(activeSlot: .translate, hasRecaptureHandler: true))
        XCTAssertFalse(ActionSlotBarView.showsRecaptureButton(activeSlot: .explain, hasRecaptureHandler: true))
        XCTAssertFalse(ActionSlotBarView.showsRecaptureButton(activeSlot: .ask, hasRecaptureHandler: true))

        let widths: [CGFloat] = [280, 320, 360, 380, 384, 388, 420, 440]
        for width in widths {
            let pureOCRBar = ActionSlotBarView(
                activeSlot: .pureOCR,
                isPinned: false,
                containerWidth: width,
                onSelectSlot: { _ in },
                onRecaptureOCR: {},
                onOpenHistory: {},
                onTogglePin: {},
                onOpenSettings: {}
            )
            .preferredColorScheme(.light)

            let translateBar = ActionSlotBarView(
                activeSlot: .translate,
                isPinned: false,
                containerWidth: width,
                onSelectSlot: { _ in },
                onRecaptureOCR: {},
                onOpenHistory: {},
                onTogglePin: {},
                onOpenSettings: {}
            )
            .preferredColorScheme(.light)

            let pureHosting = NSHostingView(rootView: pureOCRBar)
            pureHosting.frame = NSRect(x: 0, y: 0, width: width, height: 30)
            pureHosting.layoutSubtreeIfNeeded()

            let translateHosting = NSHostingView(rootView: translateBar)
            translateHosting.frame = NSRect(x: 0, y: 0, width: width, height: 30)
            translateHosting.layoutSubtreeIfNeeded()

            let pureFitting = pureHosting.fittingSize
            let translateFitting = translateHosting.fittingSize
            XCTAssertLessThanOrEqual(
                pureFitting.width,
                width + 0.5,
                "PureOCR ActionSlotBarView overflowed at width \(width)pt (fittingWidth=\(pureFitting.width))"
            )
            XCTAssertLessThanOrEqual(
                pureFitting.height,
                32,
                "PureOCR ActionSlotBarView wrapped at width \(width)pt (fittingHeight=\(pureFitting.height))"
            )
            XCTAssertLessThanOrEqual(
                translateFitting.width,
                width + 0.5,
                "Translate ActionSlotBarView overflowed at width \(width)pt (fittingWidth=\(translateFitting.width))"
            )
            XCTAssertLessThanOrEqual(
                translateFitting.height,
                32,
                "Translate ActionSlotBarView wrapped at width \(width)pt (fittingHeight=\(translateFitting.height))"
            )
        }
    }

    @MainActor
    func testPureOCRDisplayPolicyPrivacyRedlineZeroLatencyAndOffscreenRender() async {
        // 1. Privacy visibility redline: Apple Vision silent, all non-local/outbound engines explicitly badged
        XCTAssertNil(PureOCRDisplayPolicy.outboundPrivacyBadgeKind(for: nil))
        XCTAssertNil(
            PureOCRDisplayPolicy.outboundPrivacyBadgeKind(
                for: OCRResult(text: "Local text", engine: .appleVision, durationMs: 42)
            ),
            "Default on-device Apple Vision must stay silent without a badge"
        )
        XCTAssertEqual(
            PureOCRDisplayPolicy.outboundPrivacyBadgeKind(
                for: OCRResult(text: "Indra", engine: .gatewayIndra, durationMs: 120)
            ),
            .selfHostedGateway(label: String(localized: "自有网关 · Indra"))
        )
        XCTAssertEqual(
            PureOCRDisplayPolicy.outboundPrivacyBadgeKind(
                for: OCRResult(text: "Rapid", engine: .gatewayRapidOCR, durationMs: 95)
            ),
            .selfHostedGateway(label: String(localized: "自有网关 · RapidOCR"))
        )
        XCTAssertEqual(
            PureOCRDisplayPolicy.outboundPrivacyBadgeKind(
                for: OCRResult(text: "Custom", engine: .gatewayCustom, durationMs: 90)
            ),
            .selfHostedGateway(label: String(localized: "自有网关"))
        )
        XCTAssertEqual(
            PureOCRDisplayPolicy.outboundPrivacyBadgeKind(
                for: OCRResult(text: "Remote", engine: .remoteGateway, durationMs: 90)
            ),
            .selfHostedGateway(label: String(localized: "自有网关"))
        )
        XCTAssertEqual(
            PureOCRDisplayPolicy.outboundPrivacyBadgeKind(
                for: OCRResult(text: "Local VLM", engine: .vlmModel, durationMs: 200, endpointURL: "http://127.0.0.1:11434/v1")
            ),
            .localModel
        )
        XCTAssertEqual(
            PureOCRDisplayPolicy.outboundPrivacyBadgeKind(
                for: OCRResult(text: "Self-hosted VLM", engine: .vlmModel, durationMs: 200, endpointURL: "http://100.64.0.2:8080/v1")
            ),
            .selfHostedGateway(label: String(localized: "自有网关 · VLM"))
        )
        XCTAssertEqual(
            PureOCRDisplayPolicy.outboundPrivacyBadgeKind(
                for: OCRResult(text: "Cloud VLM", engine: .vlmModel, durationMs: 200, endpointURL: "https://api.openai.com/v1")
            ),
            .vlmImageOutbound
        )

        // 2. Character count formatting (zero ms timing noise) & responsive compact threshold
        XCTAssertNil(PureOCRDisplayPolicy.characterCountLabel(selectedCount: 0, totalCount: 0, containerWidth: 420))
        let totalLabel = PureOCRDisplayPolicy.characterCountLabel(selectedCount: 0, totalCount: 42, containerWidth: 420)
        XCTAssertEqual(totalLabel, String(localized: "共 42 字"))
        XCTAssertFalse(totalLabel?.lowercased().contains("ms") == true)

        let wideSelLabel = PureOCRDisplayPolicy.characterCountLabel(selectedCount: 8, totalCount: 42, containerWidth: 420, hasOutboundBadge: false)
        XCTAssertEqual(wideSelLabel, String(localized: "已选 8 / 42 字"))
        XCTAssertFalse(wideSelLabel?.lowercased().contains("ms") == true)

        let narrowSelLabel = PureOCRDisplayPolicy.characterCountLabel(selectedCount: 8, totalCount: 42, containerWidth: 340, hasOutboundBadge: false)
        XCTAssertEqual(narrowSelLabel, String(localized: "已选 8 字"))

        // Outbound badge prioritizes badge legibility by deferring count label until >= 390pt
        XCTAssertNil(PureOCRDisplayPolicy.characterCountLabel(selectedCount: 12, totalCount: 156, containerWidth: 360, hasOutboundBadge: true))
        XCTAssertEqual(
            PureOCRDisplayPolicy.characterCountLabel(selectedCount: 12, totalCount: 156, containerWidth: 440, hasOutboundBadge: true),
            String(localized: "已选 12 字")
        )

        XCTAssertFalse(PureOCRDisplayPolicy.showsCleanLineBreakTitle(containerWidth: 379, hasOutboundBadge: false))
        XCTAssertTrue(PureOCRDisplayPolicy.showsCleanLineBreakTitle(containerWidth: 380, hasOutboundBadge: false))
        XCTAssertFalse(PureOCRDisplayPolicy.showsCleanLineBreakTitle(containerWidth: 419, hasOutboundBadge: true))
        XCTAssertTrue(PureOCRDisplayPolicy.showsCleanLineBreakTitle(containerWidth: 420, hasOutboundBadge: true))
        XCTAssertFalse(PureOCRDisplayPolicy.showsOriginalImageTitle(containerWidth: 319))
        XCTAssertTrue(PureOCRDisplayPolicy.showsOriginalImageTitle(containerWidth: 320))
        XCTAssertEqual(PureOCRDisplayPolicy.primaryCopyTitle(hasSelection: false), String(localized: "复制"))
        XCTAssertEqual(PureOCRDisplayPolicy.primaryCopyTitle(hasSelection: true), String(localized: "复制选区"))
        XCTAssertEqual(PureOCRDisplayPolicy.primaryCopyTooltip(hasSelection: false), String(localized: "复制全部 (⌘⇧C)"))
        XCTAssertEqual(PureOCRDisplayPolicy.primaryCopyTooltip(hasSelection: true), String(localized: "复制选区 (⌘C)"))

        // 3. Original image preview metadata remains available on CapturedScreenshot
        let screenshot = CapturedScreenshot.fromJPEGData(Data([0xFF, 0xD8, 0x11, 0xFF, 0xD9]), pixelWidth: 1280, pixelHeight: 720)
        XCTAssertEqual(screenshot.dimensionsLabel, "1280 × 720")

        // 4. Offscreen render smoke test across 280..440pt for PureOCRView (local & outbound & empty guide) and ExplainResultView
        let registry = TranslationProviderRegistry(providers: [])
        let coordinator = TranslationCoordinator(
            permissionManager: Phase4StubPermissionManager(),
            registry: registry,
            captureScreenshot: { screenshot },
            ocrProvider: Phase4StubOCRProvider(
                engineKind: .vlmModel,
                result: OCRResult(
                    text: "Sample OCR content line 1\nLine 2",
                    engine: .vlmModel,
                    durationMs: 240,
                    endpointURL: "https://api.openai.com/v1"
                )
            )
        )
        _ = await coordinator.performPureOCR(silentCopyPreferred: false)

        for width in [CGFloat(280), 320, 360, 400, 440] {
            let pureHost = NSHostingView(
                rootView: PureOCRView(
                    coordinator: coordinator,
                    containerWidth: width,
                    onShowCopyToast: { _ in }
                )
                .preferredColorScheme(.light)
            )
            pureHost.frame = NSRect(x: 0, y: 0, width: width, height: 260)
            pureHost.layoutSubtreeIfNeeded()
            XCTAssertGreaterThan(pureHost.frame.height, 0)
        }

        let explainHost = NSHostingView(
            rootView: ExplainResultView(
                coordinator: coordinator,
                onCopy: {},
                onOpenSettings: {}
            )
            .preferredColorScheme(.light)
        )
        explainHost.frame = NSRect(x: 0, y: 0, width: 420, height: 240)
        explainHost.layoutSubtreeIfNeeded()
        XCTAssertGreaterThan(explainHost.frame.height, 0)
    }

    func testProviderEndpointURLRejectsLeadingZeroIPv4OctetsFailClosed() {
        // PHASE4-R2-P2-01: Multi-digit leading-zero IPv4 octets must fail closed (prevent POSIX inet_aton octal ambiguity)
        let leadingZeroURLs = [
            "http://010.0.0.1:8080/v1",
            "http://0127.0.0.1:11434/v1",
            "http://127.00.0.1:11434/v1",
            "http://192.168.001.1:8080/v1",
            "http://10.0.0.01/v1",
        ]
        for url in leadingZeroURLs {
            XCTAssertFalse(ProviderEndpointURL.isLoopbackHost(url), "Leading-zero IPv4 must NOT classify as loopback: \(url)")
            XCTAssertFalse(ProviderEndpointURL.isLocalOrPrivateNetwork(url), "Leading-zero IPv4 must NOT classify as private: \(url)")
            XCTAssertFalse(ProviderEndpointURL.isSelfHostedOrPrivateEndpoint(url), "Leading-zero IPv4 must NOT classify as self-hosted: \(url)")
            XCTAssertEqual(
                PrivacyBadgeKind.forOCREngine(.vlmModel, endpointURL: url),
                .vlmImageOutbound,
                "Leading-zero IPv4 must fail closed to .vlmImageOutbound: \(url)"
            )
        }

        // Valid single-digit "0" octets remain intact
        XCTAssertTrue(ProviderEndpointURL.isLoopbackHost("http://127.0.0.1:11434/v1"))
        XCTAssertTrue(ProviderEndpointURL.isLocalOrPrivateNetwork("http://127.0.0.1:11434/v1"))
        XCTAssertFalse(ProviderEndpointURL.isSelfHostedOrPrivateEndpoint("http://127.0.0.1:11434/v1"))

        XCTAssertFalse(ProviderEndpointURL.isLoopbackHost("http://0.0.0.0:11434/v1"))
        XCTAssertTrue(ProviderEndpointURL.isLocalOrPrivateNetwork("http://0.0.0.0:11434/v1"))
        XCTAssertTrue(ProviderEndpointURL.isSelfHostedOrPrivateEndpoint("http://0.0.0.0:11434/v1"))

        XCTAssertTrue(ProviderEndpointURL.isLocalOrPrivateNetwork("http://10.0.0.1:8080/v1"))
        XCTAssertTrue(ProviderEndpointURL.isSelfHostedOrPrivateEndpoint("http://10.0.0.1:8080/v1"))
    }

    func testSensitiveContentGuardRedactsJSONQuotedAuthHeadersLinearTime() {
        // PHASE4-R2-P2-02: JSON-quoted auth headers must be detected & redacted with zero ReDoS
        let samples: [(label: String, text: String, forbidden: [String])] = [
            ("JSON X-Gw-Token", #"{"X-Gw-Token":"gw-json-secret-9988"}"#, ["gw-json-secret-9988"]),
            ("JSON x-api-key spaced", #"{"x-api-key" : "sk_json_key_12345"}"#, ["sk_json_key_12345"]),
            ("Single-quoted api-key", #"{'api-key': 'single_quoted_key_77'}"#, ["single_quoted_key_77"]),
            ("JSON x-auth-token", #"{"x-auth-token":"tok_json_auth_6655"}"#, ["tok_json_auth_6655"]),
            ("JSON Authorization Basic", #"{"Authorization":"Basic dXNlcjpzZWNyZXQ="}"#, ["dXNlcjpzZWNyZXQ="]),
            ("JSON Authorization Bearer", #"{"Authorization": "Bearer ey_json_bearer_token_42"}"#, ["ey_json_bearer_token_42"]),
            ("Single-quoted Authorization Token", #"{'Authorization': 'Token tok_json_9999'}"#, ["tok_json_9999"]),
            ("Equals-quoted Authorization", #"Authorization="Basic dXNlcjpwYXNz""#, ["dXNlcjpwYXNz"]),
        ]

        for sample in samples {
            XCTAssertTrue(
                SensitiveContentGuard.containsSensitiveSecret(sample.text),
                "Expected sensitive match for \(sample.label)"
            )
            let redacted = SensitiveContentGuard.redactSensitiveSecrets(in: sample.text)
            for secret in sample.forbidden {
                XCTAssertFalse(
                    redacted.contains(secret),
                    "Redacted output for \(sample.label) leaked '\(secret)': \(redacted)"
                )
            }
        }

        // Benign / empty JSON headers must not trigger false positives
        for benign in [#"{"X-Gw-Token": ""}"#, #"{"Authorization": ""}"#, #"{"note": "Basic overview"}"#] {
            XCTAssertFalse(SensitiveContentGuard.containsSensitiveSecret(benign), "Unexpected false positive: \(benign)")
        }

        // 10KB adversarial quoted JSON inputs must stay linear (< 20ms)
        let adversarial = [
            #"{"X-Gw-Token": ""# + String(repeating: " ", count: 10_000) + #""}"#,
            #"{"Authorization": ""# + String(repeating: " ", count: 10_000) + #"Basic"}"#,
            #"{"x-api-key": ""# + String(repeating: "a", count: 10_000) + #""}"#,
        ]
        for input in adversarial {
            let start = CFAbsoluteTimeGetCurrent()
            _ = SensitiveContentGuard.redactSensitiveSecrets(in: input)
            let elapsedMs = (CFAbsoluteTimeGetCurrent() - start) * 1000.0
            XCTAssertLessThan(elapsedMs, 20.0, "ReDoS budget exceeded on JSON-quoted adversarial input (\(elapsedMs)ms)")
        }
    }

    func testVLMOCRProviderIncrementalCounterLinearCapBoundary() async throws {
        // PHASE4-R2-P2-03: Incremental O(n) character accumulator across thousands of chunks + exact 100k boundary
        let screenshot = CapturedScreenshot.fromJPEGData(Data([0xFF, 0xD8, 0x88, 0xFF, 0xD9]), pixelWidth: 400, pixelHeight: 300)

        // Exact boundary: 2,000 chunks * 50 chars = 100,000 chars
        let exactChunks = Array(repeating: String(repeating: "B", count: 50), count: 2_000)
        let exactProvider = VLMOCRProvider(providerResolver: {
            Phase4MockVLMProvider(id: "exact_100k_vlm", displayName: "Exact VLM", modelID: "vlm-exact", responseChunks: exactChunks)
        })
        let exactResult = try await exactProvider.recognize(screenshot: screenshot)
        XCTAssertEqual(exactResult.text.count, VLMOCRProvider.maxExtractedCharacters)

        // Overflow via 12,000 tiny chunks (120,000 chars > 100,000): strictly capped in linear time
        let manySmallChunks = Array(repeating: "0123456789", count: 12_000)
        let overflowProvider = VLMOCRProvider(providerResolver: {
            Phase4MockVLMProvider(id: "many_chunk_vlm", displayName: "ManyChunk VLM", modelID: "vlm-many", responseChunks: manySmallChunks)
        })
        let start = CFAbsoluteTimeGetCurrent()
        let overflowResult = try await overflowProvider.recognize(screenshot: screenshot)
        let elapsedSeconds = CFAbsoluteTimeGetCurrent() - start
        XCTAssertEqual(overflowResult.text.count, VLMOCRProvider.maxExtractedCharacters)
        XCTAssertLessThan(elapsedSeconds, 2.0, "Incremental O(n) stream cap took too long: \(elapsedSeconds)s")
    }

    // MARK: - Phase 4.1 QA R1 Closure (P1-01..03 & P2-01..05)

    @MainActor
    private func findTaggedNSView(withIdentifier id: String, in root: NSView) -> NSView? {
        if root.identifier?.rawValue == id {
            return root
        }
        for subview in root.subviews {
            if let found = findTaggedNSView(withIdentifier: id, in: subview) {
                return found
            }
        }
        return nil
    }

    @MainActor
    func testPureOCRFooterMatrixZeroOverflowBadgeReadableAndResizeGripZeroOverlap() async throws {
        // PHASE4.1-P1-01 & PHASE4.1-P1-02:
        // Exhaustive matrix: widths [280, 320, 359, 360, 440] × engines {.appleVision, .vlmModel(outbound), .gatewayRapidOCR}
        // × selections {none, 12/156, 1234/5678}
        let widths: [CGFloat] = [280, 320, 359, 360, 440]
        let engines: [(label: String, result: OCRResult, expectsOutboundBadge: Bool)] = [
            (
                "appleVision",
                OCRResult(text: "", engine: .appleVision, durationMs: 30),
                false
            ),
            (
                "vlmOutbound",
                OCRResult(text: "", engine: .vlmModel, durationMs: 120, endpointURL: "https://api.openai.com/v1"),
                true
            ),
            (
                "gatewayRapidOCR",
                OCRResult(text: "", engine: .gatewayRapidOCR, durationMs: 85),
                true
            ),
        ]
        let selections: [(label: String, totalLen: Int, selectedLen: Int)] = [
            ("noSelection", 156, 0),
            ("twoDigitSel", 156, 12),
            ("fourDigitSel", 5678, 1234),
        ]

        let screenshot = CapturedScreenshot.fromJPEGData(Data([0xFF, 0xD8, 0x11, 0xFF, 0xD9]), pixelWidth: 800, pixelHeight: 500)
        let registry = TranslationProviderRegistry(providers: [])

        for engineSpec in engines {
            for selSpec in selections {
                let fullText = String(repeating: "文", count: selSpec.totalLen)
                let ocrResult = OCRResult(
                    text: fullText,
                    engine: engineSpec.result.engine,
                    durationMs: engineSpec.result.durationMs,
                    endpointURL: engineSpec.result.endpointURL
                )
                let coordinator = TranslationCoordinator(
                    permissionManager: Phase4StubPermissionManager(),
                    registry: registry,
                    captureScreenshot: { screenshot },
                    ocrProvider: Phase4StubOCRProvider(engineKind: ocrResult.engine, result: ocrResult)
                )
                _ = await coordinator.performPureOCR(silentCopyPreferred: false)
                if selSpec.selectedLen > 0 {
                    coordinator.pureOCRSelectedText = String(repeating: "选", count: selSpec.selectedLen)
                }

                for width in widths {
                    let panelHeight: CGFloat = 260
                    let hosting = NSHostingView(
                        rootView: PureOCRView(
                            coordinator: coordinator,
                            containerWidth: width,
                            onShowCopyToast: { _ in }
                        )
                        .frame(width: width, height: panelHeight)
                        .preferredColorScheme(.light)
                    )
                    hosting.frame = NSRect(x: 0, y: 0, width: width, height: panelHeight)
                    hosting.layoutSubtreeIfNeeded()

                    let caseDesc = "width=\(width), engine=\(engineSpec.label), sel=\(selSpec.label)"

                    // 1. Fitting width must NEVER exceed container width
                    XCTAssertLessThanOrEqual(
                        hosting.fittingSize.width,
                        width + 0.5,
                        "PureOCRView overflowed container (\(caseDesc), fittingWidth=\(hosting.fittingSize.width))"
                    )

                    // 2. Footer & action buttons must stay strictly inside [0, width]
                    let footerView = try XCTUnwrap(
                        findTaggedNSView(withIdentifier: PureOCRViewIdentifier.footerBar, in: hosting),
                        "Missing footerBar probe (\(caseDesc))"
                    )
                    let footerRect = footerView.convert(footerView.bounds, to: hosting)
                    XCTAssertGreaterThanOrEqual(footerRect.minX, -0.5, "Footer clipped left (\(caseDesc))")
                    XCTAssertLessThanOrEqual(footerRect.maxX, width + 0.5, "Footer clipped right (\(caseDesc))")

                    let primaryBtn = try XCTUnwrap(
                        findTaggedNSView(withIdentifier: PureOCRViewIdentifier.primaryCopyButton, in: hosting),
                        "Missing primaryCopyButton marker (\(caseDesc))"
                    )
                    let primaryRect = primaryBtn.convert(primaryBtn.bounds, to: hosting)
                    XCTAssertGreaterThan(primaryRect.width, 30, "Primary copy button collapsed (\(caseDesc))")
                    XCTAssertLessThanOrEqual(primaryRect.maxX, width + 0.5, "Primary button overflowed (\(caseDesc))")

                    // 3. ResizeGripView 24×24pt bottom-trailing hit box MUST have ZERO intersection with primary copy button
                    let gripSize = PopupPanelMetrics.resizeGripHitSize
                    XCTAssertEqual(gripSize, 24)
                    XCTAssertGreaterThan(PureOCRDisplayPolicy.footerTrailingInset, gripSize)
                    let gripRect: NSRect = hosting.isFlipped
                        ? NSRect(x: width - gripSize, y: panelHeight - gripSize, width: gripSize, height: gripSize)
                        : NSRect(x: width - gripSize, y: 0, width: gripSize, height: gripSize)
                    XCTAssertFalse(
                        primaryRect.intersects(gripRect),
                        "Primary copy button \(primaryRect) overlaps 24x24 ResizeGripView \(gripRect) (\(caseDesc))"
                    )
                    XCTAssertLessThanOrEqual(
                        primaryRect.maxX,
                        width - gripSize - 1.0,
                        "Primary copy button must keep clear margin from 24pt ResizeGrip (\(caseDesc), maxX=\(primaryRect.maxX))"
                    )

                    // 4. Outbound privacy badge MUST have strictly positive non-zero width with legible text
                    let badgeView = findTaggedNSView(withIdentifier: PureOCRViewIdentifier.outboundPrivacyBadge, in: hosting)
                    if engineSpec.expectsOutboundBadge {
                        let resolvedBadge = try XCTUnwrap(badgeView, "Outbound privacy badge missing (\(caseDesc))")
                        let badgeRect = resolvedBadge.convert(resolvedBadge.bounds, to: hosting)
                        XCTAssertGreaterThanOrEqual(
                            badgeRect.width,
                            44,
                            "Outbound privacy badge text collapsed (\(caseDesc), badgeRect=\(badgeRect))"
                        )
                        XCTAssertGreaterThan(badgeRect.height, 12, "Outbound privacy badge height collapsed (\(caseDesc))")
                        XCTAssertGreaterThanOrEqual(badgeRect.minX, -0.5, "Badge clipped left (\(caseDesc))")
                        XCTAssertLessThanOrEqual(badgeRect.maxX, width + 0.5, "Badge clipped right (\(caseDesc))")
                    } else {
                        XCTAssertNil(badgeView, "Apple Vision must not render outbound privacy badge (\(caseDesc))")
                    }
                }
            }
        }
    }

    @MainActor
    func testControlledPopoverApplicationDefinedSingleEscClosesPreviewSecondEscClosesPanel() throws {
        // PHASE4.1-P1-03: .applicationDefined popover + synchronous PopupDismissMonitor Esc handling
        let panel = PopupPanel(contentRect: NSRect(x: 100, y: 100, width: 420, height: 300))
        let contentView = NSView(frame: NSRect(x: 0, y: 0, width: 420, height: 300))
        panel.contentView = contentView
        panel.orderFront(nil)
        defer { panel.close() }

        let popover = NSPopover()
        popover.animates = false
        let vc = NSViewController()
        vc.view = NSView(frame: NSRect(x: 0, y: 0, width: 200, height: 140))
        popover.contentViewController = vc
        popover.contentSize = NSSize(width: 200, height: 140)

        let presented = panel.presentControlledPopover(
            popover,
            relativeTo: NSRect(x: 12, y: 12, width: 48, height: 22),
            of: contentView,
            preferredEdge: .maxX
        )
        XCTAssertTrue(presented, "Popover must present on a mounted in-window view")
        XCTAssertEqual(popover.behavior, .applicationDefined, "Preview popover must be .applicationDefined")
        XCTAssertTrue(panel.activePopover === popover)
        XCTAssertTrue(popover.isShown)

        var panelDismissCount = 0
        let monitor = PopupDismissMonitor(
            panel: panel,
            isPinned: { false },
            isAllowedWindow: { [weak panel] window in
                guard let panel else { return false }
                if PopupDismissMonitor.isWindowOwnedByPanel(window, panel: panel) { return true }
                if let popoverWindow = panel.activePopover?.contentViewController?.view.window,
                   window === popoverWindow { return true }
                return false
            },
            onEscape: { [weak panel] in
                panel?.dismissActivePopoverIfOpen() ?? false
            },
            onPopoverOutsideClick: { [weak panel] in
                panel?.dismissActivePopoverIfOpen() ?? false
            },
            onDismiss: {
                panelDismissCount += 1
            }
        )

        let escEvent = try XCTUnwrap(
            NSEvent.keyEvent(
                with: .keyDown,
                location: .zero,
                modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: panel.windowNumber,
                context: nil,
                characters: "\u{1B}",
                charactersIgnoringModifiers: "\u{1B}",
                isARepeat: false,
                keyCode: 53
            )
        )

        // 1st Esc (synchronous path): closes popover ONLY, never dismisses main panel
        XCTAssertNil(monitor.handleLocalKeyDown(escEvent), "Escape must be synchronously consumed")
        XCTAssertFalse(popover.isShown, "1st Esc must close the preview popover")
        XCTAssertNil(panel.activePopover, "1st Esc must clear activePopover reference")
        XCTAssertEqual(panelDismissCount, 0, "1st Esc must NOT dismiss the main popup panel")

        // 2nd Esc (synchronous path): now dismisses the main popup panel
        XCTAssertNil(monitor.handleLocalKeyDown(escEvent), "2nd Escape must be synchronously consumed")
        XCTAssertEqual(panelDismissCount, 1, "2nd Esc must dismiss the main popup panel")

        // Non-Esc key passes through untouched
        let aEvent = try XCTUnwrap(
            NSEvent.keyEvent(
                with: .keyDown,
                location: .zero,
                modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: panel.windowNumber,
                context: nil,
                characters: "a",
                charactersIgnoringModifiers: "a",
                isARepeat: false,
                keyCode: 0
            )
        )
        XCTAssertNotNil(monitor.handleLocalKeyDown(aEvent), "Non-Escape keys must pass through")
    }

    @MainActor
    func testPureOCREditAndSelectionHandoffCancelInFlightSlowTranslationWithoutStaleWriteback() async throws {
        // PHASE4.1-P2-01: updatePureOCRText & applyPureOCRSelectionHandoffIfNeeded must cancel in-flight translation & bump generation
        let screenshot = CapturedScreenshot.fromJPEGData(Data([0xFF, 0xD8, 0x99, 0xFF, 0xD9]), pixelWidth: 640, pixelHeight: 400)
        let slowProvider = Phase4DelayedStreamProvider(
            id: "phase41_slow_translate",
            displayName: "Slow Translate",
            modelID: "gpt-4o",
            delayMilliseconds: 250,
            chunks: ["STALE_TRANSLATION_FROM_OLD_OCR"],
            ignoreCancellationOnFinish: true
        )
        let registry = TranslationProviderRegistry(
            providers: [slowProvider],
            enabledProviderIDs: { [slowProvider.id] },
            providerOrder: { [slowProvider.id] },
            onDemandProviderIDs: { [] }
        )
        let coordinator = TranslationCoordinator(
            permissionManager: Phase4StubPermissionManager(),
            registry: registry,
            captureScreenshot: { screenshot },
            ocrProvider: Phase4StubOCRProvider(
                engineKind: .appleVision,
                result: OCRResult(text: "Original OCR text", engine: .appleVision, durationMs: 20)
            )
        )

        _ = await coordinator.performPureOCR(silentCopyPreferred: false)
        // Start a slow translation, then return to .pureOCR and edit text while translation is still in flight
        coordinator.selectAction(.translate)
        let genDuringTranslate = coordinator.translationGeneration
        XCTAssertTrue(coordinator.providerStates[slowProvider.id] == .waiting || coordinator.providerStates[slowProvider.id] == .translating)

        coordinator.selectAction(.pureOCR)
        coordinator.updatePureOCRText("Edited OCR text")
        XCTAssertGreaterThan(coordinator.translationGeneration, genDuringTranslate)
        XCTAssertTrue(coordinator.providerStates.isEmpty)
        XCTAssertEqual(coordinator.capturedScreenshot, screenshot)

        // Wait past the old slow provider's delay; stale output must NEVER pollute providerStates
        try await Task.sleep(for: .milliseconds(350))
        XCTAssertTrue(
            coordinator.providerStates.isEmpty,
            "Cancelled slow translation must not write back stale result after updatePureOCRText"
        )
        XCTAssertEqual(coordinator.capturedScreenshot, screenshot)

        // Now verify selection handoff via selectAction(.explain) also cancels in-flight translation & bumps generation
        coordinator.selectAction(.translate)
        let genBeforeHandoff = coordinator.translationGeneration
        coordinator.selectAction(.pureOCR)
        coordinator.pureOCRSelectedText = "Edited"
        coordinator.selectAction(.explain)
        XCTAssertGreaterThan(coordinator.translationGeneration, genBeforeHandoff)
        XCTAssertTrue(coordinator.providerStates.isEmpty)
        XCTAssertEqual(coordinator.sourceText, "Edited")
        XCTAssertEqual(coordinator.capturedScreenshot, screenshot)

        try await Task.sleep(for: .milliseconds(350))
        XCTAssertTrue(
            coordinator.providerStates.isEmpty,
            "Cancelled slow translation must not write back stale result after selection handoff"
        )
    }

    @MainActor
    func testPopoverAnchorResolutionRejectsDetachedViewsAndEmptyImageCardFitsNarrowWidths() async {
        // PHASE4.1-P2-02: Popover anchor guard rejects detached NSView (window == nil) and falls back safely
        let detachedView = NSView(frame: NSRect(x: 0, y: 0, width: 40, height: 22))
        XCTAssertNil(PureOCRDisplayPolicy.resolvePopoverAnchor(preferred: detachedView, fallback: nil))

        let panel = PopupPanel(contentRect: NSRect(x: 0, y: 0, width: 320, height: 240))
        let mountedContent = NSView(frame: NSRect(x: 0, y: 0, width: 320, height: 240))
        panel.contentView = mountedContent
        defer { panel.close() }

        XCTAssertTrue(
            PureOCRDisplayPolicy.resolvePopoverAnchor(preferred: detachedView, fallback: mountedContent) === mountedContent
        )
        let dummyPopover = NSPopover()
        XCTAssertFalse(
            panel.presentControlledPopover(dummyPopover, relativeTo: detachedView.bounds, of: detachedView, preferredEdge: .maxX),
            "presentControlledPopover must refuse detached anchor views without crashing"
        )

        // PHASE4.1-P2-03: Empty-image guide card stacks cleanly < 350pt and never overflows across 280 / 320 / 440pt
        XCTAssertTrue(PureOCRDisplayPolicy.usesStackedEmptyImageActions(containerWidth: 280))
        XCTAssertTrue(PureOCRDisplayPolicy.usesStackedEmptyImageActions(containerWidth: 320))
        XCTAssertTrue(PureOCRDisplayPolicy.usesStackedEmptyImageActions(containerWidth: 349))
        XCTAssertFalse(PureOCRDisplayPolicy.usesStackedEmptyImageActions(containerWidth: 350))
        XCTAssertFalse(PureOCRDisplayPolicy.usesStackedEmptyImageActions(containerWidth: 440))

        let screenshot = CapturedScreenshot.fromJPEGData(Data([0xFF, 0xD8, 0x22, 0xFF, 0xD9]), pixelWidth: 640, pixelHeight: 400)
        let coordinator = TranslationCoordinator(
            permissionManager: Phase4StubPermissionManager(),
            registry: TranslationProviderRegistry(providers: []),
            captureScreenshot: { screenshot },
            ocrProvider: Phase4StubOCRProvider(
                engineKind: .appleVision,
                result: OCRResult(text: "", engine: .appleVision, durationMs: 15)
            )
        )
        _ = await coordinator.performPureOCR(silentCopyPreferred: false)

        for width in [CGFloat(280), 320, 440] {
            let hosting = NSHostingView(
                rootView: PureOCRView(
                    coordinator: coordinator,
                    containerWidth: width,
                    onShowCopyToast: { _ in }
                )
                .frame(width: width, height: 260)
                .preferredColorScheme(.light)
            )
            hosting.frame = NSRect(x: 0, y: 0, width: width, height: 260)
            hosting.layoutSubtreeIfNeeded()
            XCTAssertLessThanOrEqual(
                hosting.fittingSize.width,
                width + 0.5,
                "Empty-image guide card overflowed at width \(width)pt (fittingWidth=\(hosting.fittingSize.width))"
            )
        }
    }

    func testProviderEndpointURLRejectsLeadingZeroIPv4MappedIPv6AndAllowsCanonicalLoopback() {
        // PHASE4.1-P2-04: IPv4-mapped IPv6 leading-zero octets fail closed, canonical ::ffff:127.0.0.1 passes
        let invalidMapped = [
            "http://[::ffff:0127.0.0.1]:11434/v1",
            "http://[::ffff:127.00.0.1]:11434/v1",
            "http://[::ffff:127.0.0.01]:11434/v1",
        ]
        for url in invalidMapped {
            XCTAssertFalse(ProviderEndpointURL.isLoopbackHost(url), "Must reject leading-zero IPv4-mapped IPv6: \(url)")
            XCTAssertFalse(ProviderEndpointURL.isLocalOrPrivateNetwork(url), "Must reject leading-zero IPv4-mapped IPv6 as private: \(url)")
            XCTAssertFalse(ProviderEndpointURL.isSelfHostedOrPrivateEndpoint(url), "Must reject leading-zero IPv4-mapped IPv6 as self-hosted: \(url)")
            XCTAssertEqual(
                PrivacyBadgeKind.forOCREngine(.vlmModel, endpointURL: url),
                .vlmImageOutbound,
                "Leading-zero IPv4-mapped IPv6 must fail closed to .vlmImageOutbound: \(url)"
            )
        }

        let validMapped = [
            "http://[::ffff:127.0.0.1]:11434/v1",
            "http://[::ffff:127.0.0.2]:11434/v1",
        ]
        for url in validMapped {
            XCTAssertTrue(ProviderEndpointURL.isLoopbackHost(url), "Canonical IPv4-mapped loopback must pass: \(url)")
            XCTAssertTrue(ProviderEndpointURL.isLocalOrPrivateNetwork(url), "Canonical IPv4-mapped loopback must be local/private: \(url)")
            XCTAssertEqual(
                PrivacyBadgeKind.forOCREngine(.vlmModel, endpointURL: url),
                .localModel,
                "Canonical IPv4-mapped loopback must map to .localModel: \(url)"
            )
        }
    }

    func testSensitiveContentGuardRedactsEscapedNestedJSONAuthHeadersLinearTime() {
        // PHASE4.1-P2-05: Escaped / double-serialized nested JSON auth headers must redact completely in linear time
        let samples: [(label: String, text: String, forbidden: [String])] = [
            ("Single-escaped nested X-Gw-Token", #"{"err":"{\"X-Gw-Token\":\"secret123\"}"}"#, ["secret123"]),
            ("Double-escaped nested X-Gw-Token", #"{\"err\":\"{\\\"X-Gw-Token\\\":\\\"secret456\\\"}\"}"#, ["secret456"]),
            ("Single-escaped nested x-api-key", #"{"err":"{\"x-api-key\":\"sk_nested_9988\"}"}"#, ["sk_nested_9988"]),
            ("Single-escaped nested Authorization Basic", #"{"err":"{\"Authorization\":\"Basic dXNlcjpwYXNz\"}"}"#, ["dXNlcjpwYXNz"]),
            ("Double-escaped nested Authorization Basic", #"{\"err\":\"{\\\"Authorization\\\":\\\"Basic dXNlcjpzZWNyZXQ=\\\"}\"}"#, ["dXNlcjpzZWNyZXQ="]),
            ("Single-escaped nested Authorization Bearer", #"{"body":"{\"Authorization\": \"Bearer tok_nested_bearer_42\"}"}"#, ["tok_nested_bearer_42"]),
        ]

        for sample in samples {
            XCTAssertTrue(
                SensitiveContentGuard.containsSensitiveSecret(sample.text),
                "Expected sensitive match for \(sample.label)"
            )
            let redacted = SensitiveContentGuard.redactSensitiveSecrets(in: sample.text)
            for secret in sample.forbidden {
                XCTAssertFalse(
                    redacted.contains(secret),
                    "Redacted output for \(sample.label) leaked '\(secret)': \(redacted)"
                )
            }
        }

        // Benign empty escaped JSON headers must not false-positive
        for benign in [#"{"err":"{\"X-Gw-Token\":\"\"}"}"#, #"{"err":"{\"Authorization\":\"\"}"}"#] {
            XCTAssertFalse(SensitiveContentGuard.containsSensitiveSecret(benign), "Unexpected false positive: \(benign)")
        }

        // 10KB adversarial backslash/quote inputs must stay strictly linear (< 20ms)
        let adversarial = [
            #"{"X-Gw-Token":"# + String(repeating: #"\"#, count: 10_000) + #""}"#,
            #"{"Authorization":"# + String(repeating: #"\"#, count: 10_000) + #"Basic"}"#,
            #"{"x-api-key":"# + String(repeating: #"\\"#, count: 5_000) + #""}"#,
        ]
        for input in adversarial {
            let start = CFAbsoluteTimeGetCurrent()
            _ = SensitiveContentGuard.redactSensitiveSecrets(in: input)
            let elapsedMs = (CFAbsoluteTimeGetCurrent() - start) * 1000.0
            XCTAssertLessThan(elapsedMs, 20.0, "ReDoS budget exceeded on escaped JSON adversarial input (\(elapsedMs)ms)")
        }
    }

    // MARK: - Phase 4.2 Background API Persistence Across Tab Switches & Unfocused Top-Bar Focus Fix

    @MainActor
    func testTabSwitchingPreservesInFlightTranslateExplainAndAskInBackground() async throws {
        let translateProvider = Phase4DelayedStreamProvider(
            id: "bg_tab_translate",
            displayName: "BG Translate",
            modelID: "t-bg-1",
            delayMilliseconds: 120,
            chunks: ["TRANSLATED_BG"]
        )
        let explainAndAskProvider = Phase4DelayedStreamProvider(
            id: "bg_tab_llm",
            displayName: "BG LLM",
            modelID: "llm-bg-1",
            delayMilliseconds: 140,
            chunks: ["LLM_BG_DONE"]
        )
        let registry = TranslationProviderRegistry(
            providers: [translateProvider, explainAndAskProvider],
            enabledProviderIDs: { [translateProvider.id] },
            providerOrder: { [translateProvider.id, explainAndAskProvider.id] },
            onDemandProviderIDs: { [] }
        )
        let coordinator = TranslationCoordinator(
            permissionManager: Phase4StubPermissionManager(),
            registry: registry,
            modelTierConfigProvider: {
                ModelTierConfig(
                    fast: ModelRouteTarget(providerID: explainAndAskProvider.id),
                    advanced: ModelRouteTarget(providerID: explainAndAskProvider.id),
                    translation: ModelRouteTarget(providerID: translateProvider.id)
                )
            }
        )

        // 1. Start Translate, immediately switch to Explain, then Ask, then back to Translate while all 3 are in-flight
        coordinator.translate("Background concurrent test text")
        coordinator.selectAction(.explain)
        coordinator.selectAction(.ask)
        coordinator.selectAction(.translate)

        // None of the three tabs should be cancelled by switching tabs
        XCTAssertEqual(translateProvider.cancelledCount, 0)
        XCTAssertEqual(explainAndAskProvider.cancelledCount, 0)

        // Switch back to Explain & Ask mid-flight: must NOT cancel or restart in-flight streams
        coordinator.selectAction(.explain)
        coordinator.selectAction(.ask)
        coordinator.selectAction(.translate)

        let deadline = Date().addingTimeInterval(3.0)
        while Date() < deadline {
            let translateDone = coordinator.providerStates[translateProvider.id] == .completed(text: "TRANSLATED_BG")
            let explainDone = coordinator.explainState == .completed(text: "LLM_BG_DONE")
            let askDone = coordinator.askSummaryState == .completed(text: "LLM_BG_DONE")
            if translateDone && explainDone && askDone { break }
            try await Task.sleep(for: .milliseconds(20))
        }

        XCTAssertEqual(coordinator.providerStates[translateProvider.id], .completed(text: "TRANSLATED_BG"))
        XCTAssertEqual(coordinator.explainState, .completed(text: "LLM_BG_DONE"))
        XCTAssertEqual(coordinator.askSummaryState, .completed(text: "LLM_BG_DONE"))
        XCTAssertEqual(translateProvider.callCount, 1, "Translate must run exactly once across tab switches")
        XCTAssertEqual(explainAndAskProvider.callCount, 2, "Explain + Ask must each run exactly once without cancellation/restart")
        XCTAssertEqual(translateProvider.cancelledCount, 0)
        XCTAssertEqual(explainAndAskProvider.cancelledCount, 0)

        // Returning to Explain & Ask must hit completed results immediately with 0 extra API calls
        coordinator.selectAction(.explain)
        XCTAssertEqual(coordinator.explainState, .completed(text: "LLM_BG_DONE"))
        coordinator.selectAction(.ask)
        XCTAssertEqual(coordinator.askSummaryState, .completed(text: "LLM_BG_DONE"))
        XCTAssertEqual(explainAndAskProvider.callCount, 2)
    }

    @MainActor
    func testTabSwitchFromExplainToTranslateFirstTimeDoesNotInterruptExplain() async throws {
        let screenshot = CapturedScreenshot.fromJPEGData(Data([0xFF, 0xD8, 0x33, 0xFF, 0xD9]), pixelWidth: 600, pixelHeight: 400)
        let translateProvider = Phase4DelayedStreamProvider(
            id: "bg_first_translate",
            displayName: "First Translate",
            modelID: "t-first",
            delayMilliseconds: 100,
            chunks: ["FIRST_TRANS"]
        )
        let explainProvider = Phase4DelayedStreamProvider(
            id: "bg_first_explain",
            displayName: "First Explain",
            modelID: "e-first",
            delayMilliseconds: 150,
            chunks: ["FIRST_EXPLAIN"]
        )
        let registry = TranslationProviderRegistry(
            providers: [translateProvider, explainProvider],
            enabledProviderIDs: { [translateProvider.id] },
            providerOrder: { [translateProvider.id, explainProvider.id] },
            onDemandProviderIDs: { [] }
        )
        let coordinator = TranslationCoordinator(
            permissionManager: Phase4StubPermissionManager(),
            registry: registry,
            captureScreenshot: { screenshot },
            ocrProvider: Phase4StubOCRProvider(
                engineKind: .appleVision,
                result: OCRResult(text: "OCR paragraph text", engine: .appleVision, durationMs: 20)
            ),
            modelTierConfigProvider: {
                ModelTierConfig(
                    fast: ModelRouteTarget(providerID: explainProvider.id),
                    translation: ModelRouteTarget(providerID: translateProvider.id)
                )
            }
        )

        let outcome = await coordinator.performPureOCR(silentCopyPreferred: false)
        XCTAssertEqual(outcome, .presentPopup)

        // Start Explain first (providerStates is empty!), then immediately switch to Translate
        coordinator.selectAction(.explain)
        coordinator.selectAction(.translate)
        // Switch back to Explain while both are running
        coordinator.selectAction(.explain)

        let deadline = Date().addingTimeInterval(3.0)
        while Date() < deadline {
            if coordinator.explainState == .completed(text: "FIRST_EXPLAIN")
                && coordinator.providerStates[translateProvider.id] == .completed(text: "FIRST_TRANS")
            {
                break
            }
            try await Task.sleep(for: .milliseconds(20))
        }

        XCTAssertEqual(coordinator.explainState, .completed(text: "FIRST_EXPLAIN"))
        XCTAssertEqual(coordinator.providerStates[translateProvider.id], .completed(text: "FIRST_TRANS"))
        XCTAssertEqual(explainProvider.cancelledCount, 0, "First-time Translate start on same text must NOT cancel Explain")
        XCTAssertEqual(translateProvider.cancelledCount, 0)
        XCTAssertEqual(explainProvider.callCount, 1)
        XCTAssertEqual(translateProvider.callCount, 1)
    }

    @MainActor
    func testTrailingNewlineOCRTextDoesNotCancelExplainWhenSwitchingToTranslate() async throws {
        let screenshot = CapturedScreenshot.fromJPEGData(Data([0xFF, 0xD8, 0x34, 0xFF, 0xD9]), pixelWidth: 600, pixelHeight: 400)
        let translateProvider = Phase4DelayedStreamProvider(
            id: "bg_nl_translate",
            displayName: "NL Translate",
            modelID: "t-nl",
            delayMilliseconds: 80,
            chunks: ["NL_TRANS"]
        )
        let explainProvider = Phase4DelayedStreamProvider(
            id: "bg_nl_explain",
            displayName: "NL Explain",
            modelID: "e-nl",
            delayMilliseconds: 150,
            chunks: ["NL_EXPLAIN"]
        )
        let registry = TranslationProviderRegistry(
            providers: [translateProvider, explainProvider],
            enabledProviderIDs: { [translateProvider.id] },
            providerOrder: { [translateProvider.id, explainProvider.id] },
            onDemandProviderIDs: { [] }
        )
        let coordinator = TranslationCoordinator(
            permissionManager: Phase4StubPermissionManager(),
            registry: registry,
            captureScreenshot: { screenshot },
            ocrProvider: Phase4StubOCRProvider(
                engineKind: .appleVision,
                result: OCRResult(text: "  OCR text with trailing newline\n\n", engine: .appleVision, durationMs: 18)
            ),
            modelTierConfigProvider: {
                ModelTierConfig(
                    fast: ModelRouteTarget(providerID: explainProvider.id),
                    translation: ModelRouteTarget(providerID: translateProvider.id)
                )
            }
        )

        let outcome = await coordinator.performPureOCR(silentCopyPreferred: false)
        XCTAssertEqual(outcome, .presentPopup)

        // Start Explain, immediately switch to Translate (trimmed != raw OCR text with trailing \n)
        coordinator.selectAction(.explain)
        coordinator.selectAction(.translate)

        let deadline = Date().addingTimeInterval(3.0)
        while Date() < deadline {
            if coordinator.explainState == .completed(text: "NL_EXPLAIN")
                && coordinator.providerStates[translateProvider.id] == .completed(text: "NL_TRANS")
            {
                break
            }
            try await Task.sleep(for: .milliseconds(20))
        }

        XCTAssertEqual(coordinator.explainState, .completed(text: "NL_EXPLAIN"))
        XCTAssertEqual(coordinator.providerStates[translateProvider.id], .completed(text: "NL_TRANS"))
        XCTAssertEqual(explainProvider.cancelledCount, 0, "Trimmed whitespace mismatch must NOT cancel in-flight Explain")
        XCTAssertEqual(explainProvider.callCount, 1)
    }

    @MainActor
    func testCancelAskSettlesInFlightFollowUpTurnAndSameTierSelectionIsNoOp() async throws {
        let fastProvider = Phase4DelayedStreamProvider(
            id: "bg_settle_fast",
            displayName: "Settle Fast",
            modelID: "s-fast",
            delayMilliseconds: 250,
            chunks: ["FAST_OUT"]
        )
        let advProvider = Phase4DelayedStreamProvider(
            id: "bg_settle_adv",
            displayName: "Settle Adv",
            modelID: "s-adv",
            delayMilliseconds: 100,
            chunks: ["ADV_OUT"]
        )
        let registry = TranslationProviderRegistry(
            providers: [fastProvider, advProvider],
            enabledProviderIDs: { [fastProvider.id] },
            providerOrder: { [fastProvider.id, advProvider.id] },
            onDemandProviderIDs: { [] }
        )
        let coordinator = TranslationCoordinator(
            permissionManager: Phase4StubPermissionManager(),
            registry: registry,
            modelTierConfigProvider: {
                ModelTierConfig(
                    fast: ModelRouteTarget(providerID: fastProvider.id),
                    advanced: ModelRouteTarget(providerID: advProvider.id)
                )
            }
        )

        coordinator.translate("Settle state test")
        coordinator.selectAction(.ask)

        // Wait until both Translate and Ask tasks have entered fastProvider, then click already-active .fast tier
        let startDeadline = Date().addingTimeInterval(2.0)
        while Date() < startDeadline && fastProvider.callCount < 2 {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(fastProvider.callCount, 2) // 1 translate + 1 ask

        // Clicking already-active .fast tier must be a no-op (no cancel or duplicate call)
        coordinator.switchAskTier(.fast)
        try await Task.sleep(for: .milliseconds(20))
        XCTAssertEqual(fastProvider.cancelledCount, 0)
        XCTAssertEqual(fastProvider.callCount, 2)

        // Wait for summary, then start slow follow-up and interrupt via tier switch
        let sumDeadline = Date().addingTimeInterval(2.0)
        while Date() < sumDeadline && coordinator.askSummaryState != .completed(text: "FAST_OUT") {
            try await Task.sleep(for: .milliseconds(20))
        }
        coordinator.submitAskFollowUp("Follow-up to interrupt")
        XCTAssertTrue(coordinator.isAskStreaming)

        // Switching tier while follow-up is loading must settle the interrupted turn so isAskStreaming never sticks
        coordinator.switchAskTier(.advanced)
        XCTAssertFalse(coordinator.askTurns[0].answer.isStreaming, "Interrupted follow-up turn must be settled out of .loading/.streaming")

        let advDeadline = Date().addingTimeInterval(2.0)
        while Date() < advDeadline && coordinator.askSummaryState != .completed(text: "ADV_OUT") {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(coordinator.askSummaryState, .completed(text: "ADV_OUT"))
        XCTAssertFalse(coordinator.isAskStreaming, "isAskStreaming must become false after new summary completes")
    }

    @MainActor
    func testAskFollowUpContinuesInBackgroundAcrossTabSwitchesAndScopedStop() async throws {
        let explainProvider = Phase4DelayedStreamProvider(
            id: "bg_scoped_explain",
            displayName: "Scoped Explain",
            modelID: "e-scoped",
            delayMilliseconds: 400,
            chunks: ["EXPLAIN_SLOW"]
        )
        let askProvider = Phase4DelayedStreamProvider(
            id: "bg_scoped_ask",
            displayName: "Scoped Ask",
            modelID: "a-scoped",
            delayMilliseconds: 140,
            chunks: ["ASK_ANSWER"]
        )
        let registry = TranslationProviderRegistry(
            providers: [explainProvider, askProvider],
            enabledProviderIDs: { [explainProvider.id] },
            providerOrder: { [explainProvider.id, askProvider.id] },
            onDemandProviderIDs: { [] }
        )
        let coordinator = TranslationCoordinator(
            permissionManager: Phase4StubPermissionManager(),
            registry: registry,
            modelTierConfigProvider: {
                ModelTierConfig(
                    fast: ModelRouteTarget(providerID: explainProvider.id),
                    advanced: ModelRouteTarget(providerID: askProvider.id)
                )
            }
        )

        coordinator.translate("Follow up background test")
        coordinator.switchAskTier(.advanced)
        coordinator.selectAction(.ask)

        let summaryDeadline = Date().addingTimeInterval(2.0)
        while Date() < summaryDeadline && coordinator.askSummaryState != .completed(text: "ASK_ANSWER") {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(coordinator.askSummaryState, .completed(text: "ASK_ANSWER"))

        // Submit follow-up, then switch to Explain (starts slow Explain stream), stop ONLY Explain, switch back to Ask
        coordinator.submitAskFollowUp("Can you give an example?")
        coordinator.selectAction(.explain)
        XCTAssertTrue(coordinator.explainState.isStreaming)
        coordinator.stopActionStreaming(for: .explain)
        XCTAssertFalse(coordinator.explainState.isStreaming)
        XCTAssertTrue(coordinator.isAskStreaming, "Stopping Explain must NOT stop Ask follow-up")

        coordinator.selectAction(.ask)
        let turnDeadline = Date().addingTimeInterval(3.0)
        while Date() < turnDeadline {
            if coordinator.askTurns.first?.answer == .completed(text: "ASK_ANSWER") {
                break
            }
            try await Task.sleep(for: .milliseconds(20))
        }

        XCTAssertEqual(coordinator.askTurns.count, 1)
        XCTAssertEqual(coordinator.askTurns[0].answer, .completed(text: "ASK_ANSWER"))
        XCTAssertEqual(askProvider.cancelledCount, 0, "Ask follow-up must complete without interruption across tab switches")
        XCTAssertGreaterThanOrEqual(explainProvider.cancelledCount, 1, "Scoped stop must cancel Explain")
    }

    @MainActor
    func testBackgroundErrorResultPreservedOnTabSwitchAndManualRefreshRecovers() async throws {
        let counter = OSAllocatedUnfairLock(initialState: 0)
        let flakyProvider = Phase4FlakyOnceProvider(
            id: "bg_flaky_explain",
            displayName: "Flaky Explain",
            modelID: "flaky-1",
            attemptCounter: counter
        )
        let registry = TranslationProviderRegistry(
            providers: [flakyProvider],
            enabledProviderIDs: { [flakyProvider.id] },
            providerOrder: { [flakyProvider.id] },
            onDemandProviderIDs: { [] }
        )
        let coordinator = TranslationCoordinator(
            permissionManager: Phase4StubPermissionManager(),
            registry: registry,
            modelTierConfigProvider: {
                ModelTierConfig(fast: ModelRouteTarget(providerID: flakyProvider.id))
            }
        )

        coordinator.translate("Flaky text")
        try await Task.sleep(for: .milliseconds(60))
        // Reset counter after translate so we track Explain attempts cleanly
        counter.withLock { $0 = 0 }

        coordinator.selectAction(.explain)
        coordinator.selectAction(.translate)

        let errDeadline = Date().addingTimeInterval(2.0)
        while Date() < errDeadline {
            if case .error = coordinator.explainState { break }
            try await Task.sleep(for: .milliseconds(15))
        }
        guard case .error = coordinator.explainState else {
            return XCTFail("Expected Explain background failure to record .error state")
        }

        // Switching back to Explain must preserve the background error instead of silently spamming retries
        coordinator.selectAction(.explain)
        guard case .error = coordinator.explainState else {
            return XCTFail("Expected .error state to remain visible when returning to Explain tab")
        }
        XCTAssertEqual(counter.withLock { $0 }, 1, "Returning to errored tab must not auto-retry without user action")

        // Explicit manual refresh recovers cleanly
        coordinator.startExplain(forceRefresh: true)
        let okDeadline = Date().addingTimeInterval(2.0)
        while Date() < okDeadline && coordinator.explainState != .completed(text: "RECOVERED_OK") {
            try await Task.sleep(for: .milliseconds(15))
        }
        XCTAssertEqual(coordinator.explainState, .completed(text: "RECOVERED_OK"))
        XCTAssertEqual(counter.withLock { $0 }, 2)
    }

    @MainActor
    func testPopupPanelResignKeyClearsNonTextFirstResponderAndPreservesTextView() {
        let panel = PopupPanel(contentRect: NSRect(x: 100, y: 100, width: 420, height: 320))
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 420, height: 320))
        let topLeftButton = NSButton(title: "翻译", target: nil, action: nil)
        let textView = NSTextView(frame: NSRect(x: 0, y: 0, width: 200, height: 100))
        container.addSubview(topLeftButton)
        container.addSubview(textView)
        panel.contentView = container

        // 1. When a non-text control (e.g. top-left toolbar button) holds firstResponder, resignKey clears it
        XCTAssertTrue(panel.makeFirstResponder(topLeftButton))
        XCTAssertTrue(panel.firstResponder === topLeftButton)
        panel.resignKey()
        XCTAssertTrue(
            panel.firstResponder === panel,
            "resignKey() must clear non-text firstResponder so top-left button never keeps stale focus ring"
        )

        // 2. When an NSTextView holds firstResponder, resignKey preserves it cleanly while resetting resize flags
        XCTAssertTrue(panel.makeFirstResponder(textView))
        panel.isUserResizing = true
        panel.suppressNextMoveSave = 2
        panel.resignKey()
        XCTAssertTrue(panel.firstResponder === textView)
        XCTAssertFalse(panel.isUserResizing)
        XCTAssertEqual(panel.suppressNextMoveSave, 0)
    }

    // MARK: - Phase 4.3 Tab Switch Performance & Keychain Read-Through Cache

    func testKeychainSecretStoreCachesReadsInMemoryAndInvalidatesOnWriteAndDelete() {
        let suiteName = "com.zac.MoePeekPlus.tests.cache.\(UUID().uuidString)"
        let isolatedDefaults = UserDefaults(suiteName: suiteName)!
        isolatedDefaults.removePersistentDomain(forName: suiteName)
        defer { isolatedDefaults.removePersistentDomain(forName: suiteName) }

        let countingBackend = CountingSecretBackend()
        countingBackend.seed(service: "com.zac.test.cache", account: "provider_openai_apiKey", value: "sk-cached-123")
        let store = KeychainSecretStore(
            service: "com.zac.test.cache",
            backend: countingBackend,
            defaults: isolatedDefaults,
            defaultsSuiteName: suiteName
        )

        // 50 repeated reads (simulating SwiftUI body re-evaluations across tabs) must hit backend.load ONLY ONCE
        for _ in 0..<50 {
            XCTAssertEqual(
                store.secret(forKey: "provider_openai_apiKey", legacyDefaultsKey: "provider_openai_apiKey"),
                "sk-cached-123"
            )
        }
        XCTAssertEqual(countingBackend.loadCount, 1, "Repeated secret() reads must be served from in-memory cache")

        // Missing key also caches empty string so unconfigured providers don't hammer Keychain IPC
        for _ in 0..<25 {
            XCTAssertEqual(
                store.secret(forKey: "provider_deepseek_apiKey", legacyDefaultsKey: "provider_deepseek_apiKey"),
                ""
            )
        }
        XCTAssertEqual(countingBackend.loadCount, 2, "Unconfigured empty keys must also cache without repeated IPC")

        // setSecret updates cache immediately without extra load
        store.setSecret("sk-rotated-456", forKey: "provider_openai_apiKey", legacyDefaultsKey: "provider_openai_apiKey")
        XCTAssertEqual(store.secret(forKey: "provider_openai_apiKey", legacyDefaultsKey: "provider_openai_apiKey"), "sk-rotated-456")
        XCTAssertEqual(countingBackend.loadCount, 2)

        // deleteSecret clears cache immediately without extra load
        store.deleteSecret(forKey: "provider_openai_apiKey", legacyDefaultsKey: "provider_openai_apiKey")
        XCTAssertEqual(store.secret(forKey: "provider_openai_apiKey", legacyDefaultsKey: "provider_openai_apiKey"), "")
        XCTAssertEqual(countingBackend.loadCount, 2)
    }

    @MainActor
    func testPopupPanelIgnoresHiddenKeepAliveSlotSubviewsForDragAndFocus() {
        let panel = PopupPanel(contentRect: NSRect(x: 100, y: 100, width: 420, height: 320))
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 420, height: 320))

        let hiddenSlot = NSView(frame: NSRect(x: 0, y: 0, width: 420, height: 320))
        hiddenSlot.isHidden = true
        let hiddenTextView = NSTextView(frame: NSRect(x: 10, y: 10, width: 200, height: 80))
        hiddenTextView.identifier = NSUserInterfaceItemIdentifier(PopupPanelViewIdentifier.sourceInputTextView)
        hiddenSlot.addSubview(hiddenTextView)

        let visibleSlot = NSView(frame: NSRect(x: 0, y: 0, width: 420, height: 320))
        let visibleTextView = NSTextView(frame: NSRect(x: 10, y: 10, width: 200, height: 80))
        visibleTextView.identifier = NSUserInterfaceItemIdentifier(PopupPanelViewIdentifier.sourceInputTextView)
        visibleSlot.addSubview(visibleTextView)

        container.addSubview(hiddenSlot)
        container.addSubview(visibleSlot)
        panel.contentView = container

        panel.focusSourceInput()
        XCTAssertTrue(
            panel.firstResponder === visibleTextView,
            "focusSourceInput() must ignore hidden keep-alive slot text views and focus the visible one"
        )
    }
}

private final class CountingSecretBackend: SecretStorageBackend, @unchecked Sendable {
    private let state = OSAllocatedUnfairLock(initialState: (storage: [String: String](), loads: 0))

    var loadCount: Int { state.withLock { $0.loads } }

    func seed(service: String, account: String, value: String) {
        state.withLock { $0.storage["\(service)::\(account)"] = value }
    }

    func load(service: String, account: String) -> String? {
        state.withLock {
            $0.loads += 1
            return $0.storage["\(service)::\(account)"]
        }
    }

    @discardableResult
    func save(service: String, account: String, value: String) -> Bool {
        state.withLock { $0.storage["\(service)::\(account)"] = value }
        return true
    }

    @discardableResult
    func delete(service: String, account: String) -> Bool {
        _ = state.withLock { $0.storage.removeValue(forKey: "\(service)::\(account)") }
        return true
    }
}

private final class Phase4FlakyOnceProvider: ParallelModelProvider, @unchecked Sendable {
    let id: String
    let displayName: String
    let iconSystemName: String = "sparkles"
    let category: ProviderCategory = .llm
    let supportsStreaming: Bool = true
    let isAvailable: Bool = true
    let supportsVisionImageInput: Bool = false
    let modelID: String
    let modelKey: Defaults.Key<String>
    let enabledModelsKey: Defaults.Key<Set<String>>
    let attemptCounter: OSAllocatedUnfairLock<Int>

    @MainActor var isConfigured: Bool { true }

    init(id: String, displayName: String, modelID: String, attemptCounter: OSAllocatedUnfairLock<Int>) {
        self.id = id
        self.displayName = displayName
        self.modelID = modelID
        self.modelKey = Defaults.Key<String>("test_phase42_flaky_\(id)_model", default: modelID)
        self.enabledModelsKey = Defaults.Key<Set<String>>("test_phase42_flaky_\(id)_enabled", default: [])
        self.attemptCounter = attemptCounter
        Defaults[self.modelKey] = modelID
    }

    func translateStream(_ text: String, from sourceLang: String?, to targetLang: String) -> AsyncThrowingStream<String, Error> {
        translateStream(text, from: sourceLang, to: targetLang, model: modelID)
    }

    func translateStream(_ text: String, from sourceLang: String?, to targetLang: String, model: String) -> AsyncThrowingStream<String, Error> {
        let counter = attemptCounter
        return AsyncThrowingStream { continuation in
            let task = Task {
                try? await Task.sleep(for: .milliseconds(30))
                let attempt = counter.withLock { count -> Int in
                    count += 1
                    return count
                }
                if attempt == 1 {
                    continuation.finish(throwing: TranslationError.apiError(statusCode: 503, message: "Transient 503"))
                } else {
                    continuation.yield("RECOVERED_OK")
                    continuation.finish()
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    @MainActor func makeSettingsView() -> AnyView {
        AnyView(EmptyView())
    }
}
