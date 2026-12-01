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

    private let state = OSAllocatedUnfairLock(initialState: (calls: 0, lastImage: Data?.none, lastSystemPrompt: String?.none))

    var callCount: Int { state.withLock { $0.calls } }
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
          "defaultBaseURL": "https://llm.ause.cc/v1",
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
            defaultBaseURL: "https://llm.ause.cc/v1",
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
            name: "Ause VLM",
            defaultBaseURL: "https://llm.ause.cc/v1",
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
                baseURL: "https://llm.ause.cc/v1",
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
            name: "Ause VLM",
            defaultBaseURL: "https://llm.ause.cc/v1",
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
            customBaseURL: "https://llm.ause.cc/v1",
            customProviderKind: .openAICompatible,
            customDisplayName: "自建 Ause 视觉接口"
        )
        let indepRes = ModelTierRouter.resolveVision(config: ModelTierConfig(vision: indepTarget), in: registry)
        let indepSlot = try XCTUnwrap(indepRes.provider as? ModelSlotProvider)
        XCTAssertEqual(indepSlot.endpointOverride?.apiKeyAccount, KeychainSecretStore.visionRouteAPIKeyAccount)
        XCTAssertEqual(indepSlot.endpointOverride?.baseURL, "https://llm.ause.cc/v1")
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
        // Endpoint classification including self-hosted llm.ause.cc & private LAN (non-loopback)
        XCTAssertTrue(ProviderEndpointURL.isSelfHostedOrPrivateEndpoint("https://llm.ause.cc/v1"))
        XCTAssertTrue(ProviderEndpointURL.isSelfHostedOrPrivateEndpoint("https://gw.ause.cc/ocr"))
        XCTAssertTrue(ProviderEndpointURL.isSelfHostedOrPrivateEndpoint("http://192.168.1.50:8080/v1"))
        XCTAssertTrue(ProviderEndpointURL.isLoopbackHost("http://127.0.0.1:11434/v1"))
        XCTAssertFalse(ProviderEndpointURL.isSelfHostedOrPrivateEndpoint("http://127.0.0.1:11434/v1"))
        XCTAssertFalse(ProviderEndpointURL.isSelfHostedOrPrivateEndpoint("https://api.openai.com/v1"))

        // PrivacyBadgeKind.forOCREngine(.vlmModel, endpointURL:)
        XCTAssertEqual(
            PrivacyBadgeKind.forOCREngine(.vlmModel, endpointURL: "http://127.0.0.1:11434/v1"),
            .localModel
        )
        XCTAssertEqual(
            PrivacyBadgeKind.forOCREngine(.vlmModel, endpointURL: "https://llm.ause.cc/v1"),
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
}
