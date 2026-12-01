import AppKit
import Defaults
import Foundation
import SwiftUI
import XCTest
@testable import MoePeekPlus

@MainActor
final class UXIteration1Tests: XCTestCase {
    // MARK: - Task 1: Loading Stuck Bug, Hard Timeout, Single-Flight Cancel & Race Guards

    func testURLSessionsHaveBoundedTimeouts() {
        XCTAssertGreaterThan(translationURLSession.configuration.timeoutIntervalForRequest, 0)
        XCTAssertLessThanOrEqual(translationURLSession.configuration.timeoutIntervalForRequest, 60)
        XCTAssertLessThanOrEqual(translationURLSession.configuration.timeoutIntervalForResource, 120)

        XCTAssertGreaterThan(connectionCheckURLSession.configuration.timeoutIntervalForRequest, 0)
        XCTAssertLessThanOrEqual(connectionCheckURLSession.configuration.timeoutIntervalForRequest, 20)
        XCTAssertLessThanOrEqual(connectionCheckURLSession.configuration.timeoutIntervalForResource, 30)
        XCTAssertFalse(connectionCheckURLSession.configuration.waitsForConnectivity)
    }

    func testOpenAIConnectionManagerAlwaysResetsLoadingOnSuccessErrorDecodeAndTimeout() async {
        let session = makeMockSession()
        defer {
            MockUXURLProtocol.reset()
            session.invalidateAndCancel()
        }
        let manager = OpenAIConnectionManager(
            session: session,
            fetchTimeout: .milliseconds(120),
            testTimeout: .milliseconds(120)
        )

        // 1. Success
        MockUXURLProtocol.handler = { request in
            let url = request.url!
            if url.path.hasSuffix("/models") {
                return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!,
                        Data(#"{"data":[{"id":"gpt-4o-mini"},{"id":"gpt-4o"}]}"#.utf8))
            }
            return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!,
                    Data(#"{"choices":[{"message":{"content":"Hi"}}]}"#.utf8))
        }
        await manager.fetchModels(baseURL: "https://api.example.com/v1", apiKey: "sk-test")
        XCTAssertFalse(manager.isFetchingModels)
        XCTAssertEqual(manager.fetchedModels, ["gpt-4o", "gpt-4o-mini"])
        XCTAssertNil(manager.modelFetchError)

        await manager.testConnection(baseURL: "https://api.example.com/v1", apiKey: "sk-test", model: "gpt-4o-mini")
        XCTAssertFalse(manager.isTestingConnection)
        if case .success = manager.testResult {} else {
            XCTFail("Expected testConnection success, got \(String(describing: manager.testResult))")
        }

        // 2. HTTP 500 error & invalid JSON decode error
        MockUXURLProtocol.handler = { request in
            let url = request.url!
            return (HTTPURLResponse(url: url, statusCode: 500, httpVersion: nil, headerFields: nil)!,
                    Data(#"{"error":{"message":"server down"}}"#.utf8))
        }
        await manager.fetchModels(baseURL: "https://api.example.com/v1", apiKey: "sk-test")
        XCTAssertFalse(manager.isFetchingModels)
        XCTAssertNotNil(manager.modelFetchError)

        await manager.testConnection(baseURL: "https://api.example.com/v1", apiKey: "sk-test", model: "gpt-4o-mini")
        XCTAssertFalse(manager.isTestingConnection)
        if case .failure(let msg) = manager.testResult {
            XCTAssertTrue(msg.contains("500"))
        } else {
            XCTFail("Expected HTTP 500 failure")
        }

        MockUXURLProtocol.handler = { request in
            let url = request.url!
            return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!,
                    Data("not-json".utf8))
        }
        await manager.fetchModels(baseURL: "https://api.example.com/v1", apiKey: "sk-test")
        XCTAssertFalse(manager.isFetchingModels)
        XCTAssertNotNil(manager.modelFetchError)

        // 3. Stalled endpoint -> hard timeout triggers and reliably resets loading flags
        MockUXURLProtocol.stallIndefinitely = true
        await manager.fetchModels(baseURL: "https://api.example.com/v1", apiKey: "sk-test")
        XCTAssertFalse(manager.isFetchingModels)
        XCTAssertNotNil(manager.modelFetchError)

        await manager.testConnection(baseURL: "https://api.example.com/v1", apiKey: "sk-test", model: "gpt-4o-mini")
        XCTAssertFalse(manager.isTestingConnection)
        if case .failure = manager.testResult {} else {
            XCTFail("Expected timeout failure, got \(String(describing: manager.testResult))")
        }
    }

    func testOpenAIConnectionManagerRapidEditsCancelStaleInFlightRequestsWithoutStuckLoading() async {
        let session = makeMockSession()
        defer {
            MockUXURLProtocol.reset()
            session.invalidateAndCancel()
        }
        let manager = OpenAIConnectionManager(
            session: session,
            fetchTimeout: .seconds(5),
            testTimeout: .seconds(5)
        )

        MockUXURLProtocol.stallIndefinitely = true
        let staleFetch = Task {
            await manager.fetchModels(baseURL: "https://slow-old.example.com/v1", apiKey: "sk-old")
        }
        let staleTest = Task {
            await manager.testConnection(baseURL: "https://slow-old.example.com/v1", apiKey: "sk-old", model: "old-model")
        }

        try? await Task.sleep(for: .milliseconds(30))
        XCTAssertTrue(manager.isFetchingModels)
        XCTAssertTrue(manager.isTestingConnection)

        // Simulating rapid baseURL / apiKey edit: clearModels() must cancel in-flight and reset flags immediately.
        manager.clearModels()
        XCTAssertFalse(manager.isFetchingModels)
        XCTAssertFalse(manager.isTestingConnection)

        // Immediately start a fresh request against a fast endpoint — must NOT be dropped by stale guard.
        MockUXURLProtocol.stallIndefinitely = false
        MockUXURLProtocol.handler = { request in
            let url = request.url!
            return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!,
                    Data(#"{"data":[{"id":"fresh-model"}]}"#.utf8))
        }
        await manager.fetchModels(baseURL: "https://fast-new.example.com/v1", apiKey: "sk-new")

        _ = await staleFetch.value
        _ = await staleTest.value

        XCTAssertFalse(manager.isFetchingModels)
        XCTAssertFalse(manager.isTestingConnection)
        XCTAssertEqual(manager.fetchedModels, ["fresh-model"])
        XCTAssertNil(manager.modelFetchError)
    }

    func testAnthropicConnectionManagerPaginationCycleGuardAndTimeoutReset() async {
        let session = makeMockSession()
        defer {
            MockUXURLProtocol.reset()
            session.invalidateAndCancel()
        }
        let manager = AnthropicConnectionManager(
            session: session,
            fetchTimeout: .milliseconds(150),
            testTimeout: .milliseconds(150)
        )

        // Repeating cursor cycle guard: must break after seeing duplicate last_id instead of 50 pages.
        let requestCounter = AtomicCounter()
        MockUXURLProtocol.handler = { request in
            requestCounter.increment()
            let url = request.url!
            return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!,
                    Data(#"{"data":[{"id":"claude-sonnet-4-5"}],"has_more":true,"last_id":"cursor-loop"}"#.utf8))
        }
        await manager.fetchModels(baseURL: "https://api.anthropic.com", apiKey: "sk-ant-test")
        XCTAssertFalse(manager.isFetchingModels)
        XCTAssertEqual(manager.fetchedModels, ["claude-sonnet-4-5"])
        XCTAssertLessThanOrEqual(requestCounter.value, 2)

        // Hard timeout resets loading flags cleanly.
        MockUXURLProtocol.stallIndefinitely = true
        await manager.fetchModels(baseURL: "https://api.anthropic.com", apiKey: "sk-ant-test")
        XCTAssertFalse(manager.isFetchingModels)
        XCTAssertNotNil(manager.modelFetchError)

        await manager.testConnection(baseURL: "https://api.anthropic.com", apiKey: "sk-ant-test", model: "claude-sonnet-4-5")
        XCTAssertFalse(manager.isTestingConnection)
        if case .failure = manager.testResult {} else {
            XCTFail("Expected Anthropic timeout failure")
        }
    }

    func testLocalLLMConnectionManagerTimeoutAndCancelResetLoading() async {
        let session = makeMockSession()
        defer {
            MockUXURLProtocol.reset()
            session.invalidateAndCancel()
        }
        let manager = LocalLLMConnectionManager(
            session: session,
            fetchTimeout: .milliseconds(100),
            testTimeout: .milliseconds(100)
        )

        // Slow fetcher hits hard timeout -> isFetchingModels returns to false.
        await manager.fetchModels(silent: false, fetcher: {
            try await Task.sleep(for: .seconds(5))
            return ["never"]
        })
        XCTAssertFalse(manager.isFetchingModels)
        XCTAssertTrue(manager.availableModels.isEmpty)

        // Rapid cancel via clearModels() resets both flags immediately.
        MockUXURLProtocol.stallIndefinitely = true
        let task = Task {
            await manager.testConnection(baseURL: "http://127.0.0.1:11434", serverCheckPath: "/api/tags")
        }
        try? await Task.sleep(for: .milliseconds(25))
        XCTAssertTrue(manager.isTestingConnection)
        manager.clearModels()
        XCTAssertFalse(manager.isTestingConnection)
        _ = await task.value
        XCTAssertFalse(manager.isTestingConnection)
    }

    // MARK: - Task 2: Parallel Model Inheritance, Toggle Override, Keychain Isolation & PrivacyBadge

    func testLegacyEnabledModelsLosslessMigrationAndPrimaryConfigIsolation() {
        let providerID = "test_parallel_mig_\(UUID().uuidString.prefix(8))"
        let provider = OpenAICompatibleProvider(
            id: providerID,
            displayName: "TestOAI",
            defaultBaseURL: "https://primary.example.com/v1",
            defaultModel: "gpt-4o-mini",
            isCustom: true
        )
        defer { OpenAICompatibleProvider.cleanupDefaults(for: providerID) }

        provider.setAPIKey("sk-primary-secret")
        Defaults[provider.enabledModelsKey] = ["gpt-4o", "o3-mini"]

        // Legacy enabledModels seamlessly resolves as inheritPrimaryAPI = true entries.
        let resolvedBefore = provider.resolvedParallelEntries()
        XCTAssertEqual(resolvedBefore.map(\.modelID), ["gpt-4o", "o3-mini"])
        XCTAssertTrue(resolvedBefore.allSatisfy(\.inheritPrimaryAPI))

        // In-place migration preserves entries and does not alter primary config.
        let migrated = provider.migrateLegacyParallelModelsIfNeeded()
        XCTAssertEqual(migrated.map(\.modelID), ["gpt-4o", "o3-mini"])
        XCTAssertTrue(migrated.allSatisfy(\.inheritPrimaryAPI))
        XCTAssertEqual(Defaults[provider.baseURLKey], "https://primary.example.com/v1")
        XCTAssertEqual(Defaults[provider.modelKey], "gpt-4o-mini")
        XCTAssertEqual(provider.rawAPIKey, "sk-primary-secret")

        // Deleting all parallel entries leaves primary provider intact.
        Defaults[provider.parallelEntriesKey] = []
        XCTAssertEqual(Defaults[provider.baseURLKey], "https://primary.example.com/v1")
        XCTAssertEqual(Defaults[provider.modelKey], "gpt-4o-mini")
        XCTAssertEqual(provider.rawAPIKey, "sk-primary-secret")
    }

    func testParallelOverrideRequestBuildingExecutionKeychainIsolationAndCleanup() async throws {
        let providerID = "test_parallel_ov_\(UUID().uuidString.prefix(8))"
        let provider = OpenAICompatibleProvider(
            id: providerID,
            displayName: "PrimaryLocal",
            defaultBaseURL: "http://127.0.0.1:11434/v1",
            defaultModel: "qwen2.5:7b",
            isCustom: true
        )
        defer { OpenAICompatibleProvider.cleanupDefaults(for: providerID) }

        let backend = InMemorySecretBackend()
        let isolatedStore = KeychainSecretStore(service: "test.parallel.service", backend: backend)

        let openAIEntry = ParallelModelEntry(
            modelID: "deepseek-chat",
            displayName: "DeepSeek Direct",
            inheritPrimaryAPI: false,
            providerKind: .openAICompatible,
            overrideBaseURL: "https://api.deepseek.com/v1"
        )
        let anthropicEntry = ParallelModelEntry(
            modelID: "claude-sonnet-4-5-20250929",
            displayName: "Claude Override",
            inheritPrimaryAPI: false,
            providerKind: .anthropic,
            overrideBaseURL: "https://api.anthropic.com"
        )
        let inheritedEntry = ParallelModelEntry(
            modelID: "llama3.2:latest",
            inheritPrimaryAPI: true,
            providerKind: .openAICompatible
        )

        let deepSeekSecret = "sk-deepseek-isolated-secret-999"
        let claudeSecret = "sk-ant-isolated-secret-888"
        openAIEntry.setOverrideAPIKey(deepSeekSecret, providerID: providerID, store: isolatedStore)
        anthropicEntry.setOverrideAPIKey(claudeSecret, providerID: providerID, store: isolatedStore)

        // Also store in shared store to verify cleanupDefaults purges Keychain secrets.
        openAIEntry.setOverrideAPIKey(deepSeekSecret, providerID: providerID)
        Defaults[provider.parallelEntriesKey] = [inheritedEntry, openAIEntry, anthropicEntry]

        // SECURITY RED LINE: Verify zero plaintext API key in encoded entry or UserDefaults.
        let encoded = try JSONEncoder().encode([inheritedEntry, openAIEntry, anthropicEntry])
        let encodedString = String(decoding: encoded, as: UTF8.self)
        XCTAssertFalse(encodedString.contains(deepSeekSecret))
        XCTAssertFalse(encodedString.contains(claudeSecret))
        if let rawDefaultsObj = UserDefaults.standard.object(forKey: provider.parallelEntriesKey.name) {
            let dump = String(describing: rawDefaultsObj)
            XCTAssertFalse(dump.contains(deepSeekSecret))
            XCTAssertFalse(dump.contains(claudeSecret))
        }

        // Verify slot expansion in TranslationProviderRegistry.
        let registry = TranslationProviderRegistry(
            providers: [provider],
            enabledProviderIDs: { [providerID] },
            providerOrder: { [providerID] },
            onDemandProviderIDs: { [] }
        )
        let slots = registry.enabledSlots.compactMap { $0 as? ModelSlotProvider }
        XCTAssertEqual(slots.count, 4) // default + 1 inherited + 2 overrides
        XCTAssertEqual(slots[0].modelOverride, "qwen2.5:7b")
        XCTAssertNil(slots[0].endpointOverride)
        XCTAssertEqual(slots[1].modelOverride, "llama3.2:latest")
        XCTAssertNil(slots[1].endpointOverride)
        XCTAssertEqual(slots[2].modelOverride, "deepseek-chat")
        XCTAssertEqual(slots[2].displayName, "DeepSeek Direct")
        XCTAssertNotNil(slots[2].endpointOverride)
        XCTAssertEqual(slots[3].modelOverride, "claude-sonnet-4-5-20250929")
        XCTAssertEqual(slots[3].displayName, "Claude Override")
        XCTAssertEqual(slots[3].endpointOverride?.providerKind, .anthropic)

        // Verify OpenAI-compatible override request construction & streaming execution.
        let session = makeMockSession()
        defer {
            MockUXURLProtocol.reset()
            session.invalidateAndCancel()
        }

        let openAISlot = ModelSlotProvider(
            inner: provider,
            modelOverride: openAIEntry.modelID,
            endpointOverride: ParallelEndpointOverride(
                entryID: openAIEntry.id,
                baseURL: openAIEntry.overrideBaseURL,
                apiKeyAccount: openAIEntry.apiKeyAccount(for: providerID),
                providerKind: .openAICompatible,
                displayName: openAIEntry.displayName
            ),
            overrideSession: session,
            overrideSecretStore: isolatedStore
        )
        let oaiReq = try openAISlot.buildOverrideRequest(text: "Hello", sourceLang: "en", targetLang: "zh-Hans")
        XCTAssertEqual(oaiReq.url?.absoluteString, "https://api.deepseek.com/v1/chat/completions")
        XCTAssertEqual(oaiReq.value(forHTTPHeaderField: "Authorization"), "Bearer \(deepSeekSecret)")

        MockUXURLProtocol.handler = { request in
            XCTAssertEqual(request.url?.absoluteString, "https://api.deepseek.com/v1/chat/completions")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer \(deepSeekSecret)")
            let sse = "data: {\"choices\":[{\"delta\":{\"content\":\"你好\"}}]}\n\ndata: [DONE]\n\n"
            return (HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!,
                    Data(sse.utf8))
        }
        var oaiCollected = ""
        for try await chunk in openAISlot.translateStream("Hello", from: "en", to: "zh-Hans") {
            oaiCollected += chunk
        }
        XCTAssertEqual(oaiCollected, "你好")

        // Verify Anthropic override request construction & streaming execution.
        let anthropicSlot = ModelSlotProvider(
            inner: provider,
            modelOverride: anthropicEntry.modelID,
            endpointOverride: ParallelEndpointOverride(
                entryID: anthropicEntry.id,
                baseURL: anthropicEntry.overrideBaseURL,
                apiKeyAccount: anthropicEntry.apiKeyAccount(for: providerID),
                providerKind: .anthropic,
                displayName: anthropicEntry.displayName
            ),
            overrideSession: session,
            overrideSecretStore: isolatedStore
        )
        let antReq = try anthropicSlot.buildOverrideRequest(text: "Hello", sourceLang: "en", targetLang: "zh-Hans")
        XCTAssertEqual(antReq.url?.absoluteString, "https://api.anthropic.com/v1/messages")
        XCTAssertEqual(antReq.value(forHTTPHeaderField: "x-api-key"), claudeSecret)
        XCTAssertEqual(antReq.value(forHTTPHeaderField: "anthropic-version"), AnthropicProvider.apiVersion)

        MockUXURLProtocol.handler = { request in
            XCTAssertEqual(request.url?.absoluteString, "https://api.anthropic.com/v1/messages")
            XCTAssertEqual(request.value(forHTTPHeaderField: "x-api-key"), claudeSecret)
            let sse = """
            event: content_block_delta
            data: {"type":"content_block_delta","delta":{"type":"text_delta","text":"世界"}}

            event: message_stop
            data: {"type":"message_stop"}

            """
            return (HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!,
                    Data(sse.utf8))
        }
        var antCollected = ""
        for try await chunk in anthropicSlot.translateStream("World", from: "en", to: "zh-Hans") {
            antCollected += chunk
        }
        XCTAssertEqual(antCollected, "世界")

        // Cleanup removes parallel entry Keychain secrets too.
        XCTAssertEqual(openAIEntry.overrideAPIKey(providerID: providerID), deepSeekSecret)
        OpenAICompatibleProvider.cleanupDefaults(for: providerID)
        XCTAssertEqual(openAIEntry.overrideAPIKey(providerID: providerID), "")
    }

    func testPrivacyBadgeUsesEffectiveBaseURLForParallelOverrides() {
        let localPrimaryID = "test_priv_local_\(UUID().uuidString.prefix(8))"
        let cloudPrimaryID = "test_priv_cloud_\(UUID().uuidString.prefix(8))"
        let localPrimary = OpenAICompatibleProvider(
            id: localPrimaryID,
            displayName: "Local",
            defaultBaseURL: "http://localhost:11434/v1",
            defaultModel: "qwen2.5",
            isCustom: true
        )
        let cloudPrimary = OpenAICompatibleProvider(
            id: cloudPrimaryID,
            displayName: "Cloud",
            defaultBaseURL: "https://api.openai.com/v1",
            defaultModel: "gpt-4o-mini",
            isCustom: true
        )
        defer {
            OpenAICompatibleProvider.cleanupDefaults(for: localPrimaryID)
            OpenAICompatibleProvider.cleanupDefaults(for: cloudPrimaryID)
        }

        // Primary localhost + inherited -> .localModel
        let inheritedLocalSlot = ModelSlotProvider(inner: localPrimary, modelOverride: "llama3")
        XCTAssertEqual(PrivacyBadgeKind.forProvider(inheritedLocalSlot), .localModel)

        // Primary localhost + parallel override public cloud -> MUST be .cloudLLM (not .localModel)
        let cloudOverrideSlot = ModelSlotProvider(
            inner: localPrimary,
            modelOverride: "gpt-4o",
            endpointOverride: ParallelEndpointOverride(
                entryID: UUID(),
                baseURL: "https://api.openai.com/v1",
                apiKeyAccount: "acc1",
                providerKind: .openAICompatible
            )
        )
        XCTAssertEqual(PrivacyBadgeKind.forProvider(cloudOverrideSlot), .cloudLLM)
        XCTAssertEqual(PrivacyBadgeKind.forProvider(cloudOverrideSlot, isVLMDirect: true), .vlmImageOutbound)

        // Primary public cloud + parallel override localhost -> MUST be .localModel (not .cloudLLM)
        let localOverrideSlot = ModelSlotProvider(
            inner: cloudPrimary,
            modelOverride: "qwen2.5:7b",
            endpointOverride: ParallelEndpointOverride(
                entryID: UUID(),
                baseURL: "http://127.0.0.1:11434/v1",
                apiKeyAccount: "acc2",
                providerKind: .openAICompatible
            )
        )
        XCTAssertEqual(PrivacyBadgeKind.forProvider(localOverrideSlot), .localModel)

        // Primary public cloud + parallel override private LAN -> .selfHostedGateway
        let lanOverrideSlot = ModelSlotProvider(
            inner: cloudPrimary,
            modelOverride: "vllm-qwen",
            endpointOverride: ParallelEndpointOverride(
                entryID: UUID(),
                baseURL: "http://192.168.1.50:8000/v1",
                apiKeyAccount: "acc3",
                providerKind: .openAICompatible
            )
        )
        XCTAssertEqual(PrivacyBadgeKind.forProvider(lanOverrideSlot), .selfHostedGateway(label: nil))
    }

    // MARK: - Task 3: System Prompts Unification, Custom Overrides & Reset

    func testUnifiedTranslationPromptsAndActionPromptOverridesAndReset() async {
        let previousCustomPrompts = Defaults[.customActionSystemPrompts]
        defer { Defaults[.customActionSystemPrompts] = previousCustomPrompts }
        ActionPromptTemplates.resetAllCustomPrompts()

        // All 4 LLM provider types share the unified default translation prompt with {targetLang}.
        let openAI = OpenAICompatibleProvider(id: "openai", displayName: "OpenAI", defaultBaseURL: "https://api.openai.com/v1", defaultModel: "gpt-4o-mini")
        let anthropic = AnthropicProvider()
        let ollama = OllamaProvider()
        let lmStudio = LMStudioProvider()

        XCTAssertEqual(openAI.systemPromptKey.defaultValue, ActionPromptTemplates.defaultTranslationSystemPrompt)
        XCTAssertEqual(anthropic.systemPromptKey.defaultValue, ActionPromptTemplates.defaultTranslationSystemPrompt)
        XCTAssertEqual(ollama.systemPromptKey.defaultValue, ActionPromptTemplates.defaultTranslationSystemPrompt)
        XCTAssertEqual(lmStudio.systemPromptKey.defaultValue, ActionPromptTemplates.defaultTranslationSystemPrompt)
        XCTAssertTrue(ActionPromptTemplates.defaultTranslationSystemPrompt.contains("{targetLang}"))

        // Blank provider prompt falls back cleanly to built-in default with substituted language.
        let resolved = openAI.resolveSystemPrompt(template: "   \n  ", targetLang: "zh-Hans")
        XCTAssertTrue(resolved.contains("Simplified Chinese"))
        XCTAssertFalse(resolved.contains("{targetLang}"))

        // All 7 built-in action prompts support edit, blank fallback, and single/all reset.
        for kind in BuiltInActionPromptKind.allCases {
            XCTAssertFalse(kind.defaultPrompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            XCTAssertFalse(ActionPromptTemplates.isCustomized(kind))
        }

        let customExplain = "CUSTOM_EXPLAIN_SYSTEM_PROMPT"
        ActionPromptTemplates.setCustomPrompt(customExplain, for: .explain)
        XCTAssertTrue(ActionPromptTemplates.isCustomized(.explain))
        XCTAssertEqual(ActionPromptTemplates.explainSystemPrompt, customExplain)

        // Dictionary prompt substitutes {targetLang} even when customized.
        ActionPromptTemplates.setCustomPrompt("Define in {targetLang} concisely.", for: .conciseDictionary)
        XCTAssertEqual(
            ActionPromptTemplates.conciseDictionarySystemPrompt(targetLang: "ja"),
            "Define in Japanese concisely."
        )

        // Verify TranslationCoordinator actually passes customized prompt at runtime, then reverts on reset.
        let spy = PromptCapturingMockProvider()
        let registry = TranslationProviderRegistry(
            providers: [spy],
            enabledProviderIDs: { [spy.id] },
            providerOrder: { [spy.id] },
            onDemandProviderIDs: { [] }
        )
        let coordinator = TranslationCoordinator(
            permissionManager: UXMockPermissions(),
            registry: registry
        )

        _ = await coordinator.triggerCapsuleAction(.explain, text: "Swift structured concurrency")
        await waitUntil {
            if case .completed = coordinator.explainState { return true }
            return false
        }
        XCTAssertEqual(spy.lastCapturedSystemPrompt, customExplain)

        ActionPromptTemplates.resetCustomPrompt(for: .explain)
        XCTAssertFalse(ActionPromptTemplates.isCustomized(.explain))
        XCTAssertEqual(ActionPromptTemplates.explainSystemPrompt, ActionPromptTemplates.defaultExplainSystemPrompt)

        _ = await coordinator.triggerCapsuleAction(.explain, text: "Swift actors")
        await waitUntil {
            if spy.callCount >= 2, case .completed = coordinator.explainState { return true }
            return false
        }
        XCTAssertEqual(spy.lastCapturedSystemPrompt, ActionPromptTemplates.defaultExplainSystemPrompt)

        // Batch reset clears remaining customizations.
        XCTAssertTrue(ActionPromptTemplates.hasAnyCustomization)
        ActionPromptTemplates.resetAllCustomPrompts()
        XCTAssertFalse(ActionPromptTemplates.hasAnyCustomization)
    }

    // MARK: - Task 4: Unified Light Settings Views Mount Without Crashing

    func testUnifiedLightSettingsViewsRenderOffscreenCleanly() {
        let registry = TranslationProviderRegistry.builtIn()
        let ttsRegistry = TTSProviderRegistry(providers: [AppleTTSProvider()])
        let ttsCoordinator = TTSCoordinator(registry: ttsRegistry)

        let views: [AnyView] = [
            AnyView(ModelRoutingSettingsView(registry: registry)),
            AnyView(ExcludedAppsSettingsView()),
            AnyView(ProviderOrderSettingsView(registry: registry)),
            AnyView(TTSSettingsView(registry: ttsRegistry, translationRegistry: registry, coordinator: ttsCoordinator)),
            AnyView(AboutSettingsView(updaterController: nil)),
            AnyView(ServiceSettingsView(registry: registry)),
        ]

        for view in views {
            let hosting = NSHostingView(rootView: view)
            hosting.frame = NSRect(x: 0, y: 0, width: 720, height: 560)
            hosting.layoutSubtreeIfNeeded()
        }
    }

    // MARK: - Task 5: Custom OpenAI-Compatible TTS (Silent Headless Tests)

    func testOpenAITTSURLNormalizationAndSecurityValidation() {
        // Public HTTPS presets & variations
        XCTAssertEqual(
            OpenAICompatibleTTSProvider.resolvedSpeechURL(from: "https://gw.ause.cc/tts/v1")?.absoluteString,
            "https://gw.ause.cc/tts/v1/audio/speech"
        )
        XCTAssertEqual(
            OpenAICompatibleTTSProvider.resolvedSpeechURL(from: "https://gw.ause.cc/tts-audio8-oai/v1/")?.absoluteString,
            "https://gw.ause.cc/tts-audio8-oai/v1/audio/speech"
        )
        XCTAssertEqual(
            OpenAICompatibleTTSProvider.resolvedSpeechURL(from: "https://gw.ause.cc/tts")?.absoluteString,
            "https://gw.ause.cc/tts/v1/audio/speech"
        )
        XCTAssertEqual(
            OpenAICompatibleTTSProvider.resolvedSpeechURL(from: "https://gw.ause.cc/tts/v1/audio/speech")?.absoluteString,
            "https://gw.ause.cc/tts/v1/audio/speech"
        )

        // LAN / Tailscale HTTP (with /v1, without /v1, already /audio/speech)
        XCTAssertEqual(
            OpenAICompatibleTTSProvider.resolvedSpeechURL(from: "http://100.64.0.15:18090/v1")?.absoluteString,
            "http://100.64.0.15:18090/v1/audio/speech"
        )
        XCTAssertEqual(
            OpenAICompatibleTTSProvider.resolvedSpeechURL(from: "http://100.64.0.15:18090")?.absoluteString,
            "http://100.64.0.15:18090/v1/audio/speech"
        )
        XCTAssertEqual(
            OpenAICompatibleTTSProvider.resolvedSpeechURL(from: "http://100.64.0.15:18090/audio/speech")?.absoluteString,
            "http://100.64.0.15:18090/audio/speech"
        )

        // Strictly reject unsafe schemes, empty host, and control chars
        let invalidURLs = [
            "",
            "   ",
            "file:///etc/passwd",
            "javascript:alert(1)",
            "ftp://example.com/v1",
            "data:audio/mp3;base64,AAAA",
            "http:///v1",
            "https://gw.ause.cc/tts/v1\r\nX-Injected: 1",
            "https://gw.ause.cc/tts/v1\n",
            "https://gw.ause.cc/tts/v1\0",
            "https://gw.ause.cc/tts/v1%0d%0aInjected",
            "https://gw.ause.cc/tts/v1%00",
        ]
        for bad in invalidURLs {
            XCTAssertNil(
                OpenAICompatibleTTSProvider.resolvedSpeechURL(from: bad),
                "Expected invalid TTS URL to be rejected: \(bad)"
            )
        }
    }

    func testOpenAITTSAudioValidationAndErrorRedaction() async throws {
        let validURL = URL(string: "https://gw.ause.cc/tts/v1/audio/speech")!

        // 1. Valid audio response succeeds
        let okResponse = HTTPURLResponse(
            url: validURL,
            statusCode: 200,
            httpVersion: nil,
            headerFields: ["Content-Type": "audio/mpeg"]
        )!
        let audioBytes = Data([0x49, 0x44, 0x33, 0x03, 0x00, 0x01])
        let validated = try OpenAICompatibleTTSProvider.validateAudioResponse(data: audioBytes, response: okResponse)
        XCTAssertEqual(validated, audioBytes)

        // 2. HTTP 200 text/html rejected
        let htmlHeaderResp = HTTPURLResponse(
            url: validURL,
            statusCode: 200,
            httpVersion: nil,
            headerFields: ["Content-Type": "text/html; charset=utf-8"]
        )!
        XCTAssertThrowsError(
            try OpenAICompatibleTTSProvider.validateAudioResponse(data: Data("<html>login</html>".utf8), response: htmlHeaderResp)
        )

        // 3. HTTP 200 HTML payload disguised as octet-stream rejected
        let disguisedResp = HTTPURLResponse(
            url: validURL,
            statusCode: 200,
            httpVersion: nil,
            headerFields: ["Content-Type": "application/octet-stream"]
        )!
        XCTAssertThrowsError(
            try OpenAICompatibleTTSProvider.validateAudioResponse(
                data: Data("  <!DOCTYPE html><html><body>Auth Required</body></html>".utf8),
                response: disguisedResp
            )
        )

        // 4. Oversized (> 10 MiB) payload rejected
        let oversized = Data(repeating: 0xAA, count: OpenAICompatibleTTSProvider.maxAudioBytes + 1)
        XCTAssertThrowsError(
            try OpenAICompatibleTTSProvider.validateAudioResponse(data: oversized, response: okResponse)
        )

        // 5. Non-2xx error body truncated & redacted (Bearer, sk-*, and custom echoed token)
        let customSecret = "my_custom_tts_gateway_secret_9988"
        let skSecret = "sk-live-secret9876543210abcdef"
        let bearerSecret = "Bearer eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiIxMjM0NTYifQ.sig_secret_value_1234"
        let errBody = Data("Unauthorized: invalid token \(customSecret), key=\(skSecret), auth=\(bearerSecret) \(String(repeating: "x", count: 500))".utf8)
        let errResp = HTTPURLResponse(url: validURL, statusCode: 401, httpVersion: nil, headerFields: nil)!

        do {
            _ = try OpenAICompatibleTTSProvider.validateAudioResponse(
                data: errBody,
                response: errResp,
                redactingAPIKey: customSecret
            )
            XCTFail("Expected non-2xx to throw")
        } catch {
            let desc = error.localizedDescription
            XCTAssertFalse(desc.contains(customSecret))
            XCTAssertFalse(desc.contains(skSecret))
            XCTAssertFalse(desc.contains("sig_secret_value_1234"))
            XCTAssertTrue(desc.contains("[REDACTED]"))
            XCTAssertLessThan(desc.count, 260)
        }
    }

    func testOpenAITTSKeychainIsolationAndFallbackToSilentAppleTTS() async throws {
        // Default TTS provider remains AppleTTSProvider; builtIn registers both
        let builtIn = TTSProviderRegistry.builtIn()
        XCTAssertEqual(Defaults.Keys.ttsProvider.defaultValue, AppleTTSProvider.providerID)
        XCTAssertNotNil(builtIn.provider(withID: AppleTTSProvider.providerID))
        XCTAssertNotNil(builtIn.provider(withID: OpenAICompatibleTTSProvider.providerID))

        let savedTTSProvider = Defaults[.ttsProvider]
        defer { Defaults[.ttsProvider] = savedTTSProvider }

        // Isolated in-memory Keychain backend (no system Keychain dialogs, zero UserDefaults plaintext)
        let testSuiteName = "moepeekplus.test.tts.\(UUID().uuidString)"
        let testDefaults = UserDefaults(suiteName: testSuiteName)!
        defer { testDefaults.removePersistentDomain(forName: testSuiteName) }

        let secretStore = KeychainSecretStore(
            service: "com.moepeekplus.test.tts",
            backend: InMemorySecretBackend(),
            defaults: testDefaults,
            defaultsSuiteName: testSuiteName
        )
        let ttsSecret = "sk-live-tts-keychain-only-9876543210"
        secretStore.setSecret(ttsSecret, forKey: KeychainSecretStore.openAITTSAPIKeyAccount)

        // Mount OpenAICompatibleTTSSettingsView offscreen -> Keychain secret preserved, zero UserDefaults leak
        let settingsHost = NSHostingView(
            rootView: OpenAICompatibleTTSSettingsView(
                secretStore: secretStore,
                apiKeyAccount: KeychainSecretStore.openAITTSAPIKeyAccount
            )
        )
        settingsHost.frame = NSRect(x: 0, y: 0, width: 520, height: 320)
        settingsHost.layoutSubtreeIfNeeded()
        XCTAssertEqual(secretStore.secret(forKey: KeychainSecretStore.openAITTSAPIKeyAccount), ttsSecret)
        XCTAssertNil(testDefaults.object(forKey: KeychainSecretStore.openAITTSAPIKeyAccount))
        XCTAssertNil(UserDefaults.standard.object(forKey: KeychainSecretStore.openAITTSAPIKeyAccount))

        // 1. Verify happy path sends normalized URL & Bearer header and plays through silent mock player
        let session = makeMockSession()
        defer {
            MockUXURLProtocol.reset()
            session.invalidateAndCancel()
        }

        let capturedAuth = LockedBox<String?>(nil)
        let capturedURL = LockedBox<String?>(nil)
        MockUXURLProtocol.handler = { request in
            capturedAuth.set(request.value(forHTTPHeaderField: "Authorization"))
            capturedURL.set(request.url?.absoluteString)
            let resp = HTTPURLResponse(
                url: request.url!,
                statusCode: 200,
                httpVersion: nil,
                headerFields: ["Content-Type": "audio/mpeg"]
            )!
            return (resp, Data([0xFF, 0xFB, 0x90, 0x64]))
        }

        let mockPlayer = SilentMockTTSAudioPlayer()
        let openAITTS = OpenAICompatibleTTSProvider(
            session: session,
            secretStore: secretStore,
            apiKeyAccount: KeychainSecretStore.openAITTSAPIKeyAccount,
            audioPlayerFactory: { mockPlayer },
            baseURLProvider: { "http://100.64.0.15:18090" },
            modelProvider: { "tts-1" },
            voiceProvider: { "yunxi" },
            timeoutSeconds: 2.0
        )

        try await openAITTS.speak("Hello LAN TTS", language: "en", accent: .american, rate: 1.0)
        XCTAssertEqual(capturedURL.get(), "http://100.64.0.15:18090/v1/audio/speech")
        XCTAssertEqual(capturedAuth.get(), "Bearer \(ttsSecret)")
        XCTAssertEqual(mockPlayer.playedPayloads.count, 1)

        // 2. Verify automatic fallback to silent Apple TTS when OpenAI TTS returns HTML / 500
        //    and verify coordinator.stop() reaches the fallback Apple provider (`activePlaybackProvider`).
        MockUXURLProtocol.handler = { request in
            let resp = HTTPURLResponse(
                url: request.url!,
                statusCode: 200,
                httpVersion: nil,
                headerFields: ["Content-Type": "text/html"]
            )!
            return (resp, Data("<html>Gateway Error</html>".utf8))
        }

        let silentApple = SilentMockAppleTTSProvider(suspendUntilStopped: true)
        let registry = TTSProviderRegistry(providers: [silentApple, openAITTS])
        Defaults[.ttsProvider] = OpenAICompatibleTTSProvider.providerID
        let coordinator = TTSCoordinator(registry: registry)

        coordinator.speak("Fallback test", language: "en")
        await waitUntil {
            silentApple.speakCount == 1 && coordinator.playbackState == .playing(providerID: AppleTTSProvider.providerID)
        }
        XCTAssertEqual(silentApple.speakCount, 1)
        XCTAssertEqual(coordinator.playbackState, .playing(providerID: AppleTTSProvider.providerID))

        coordinator.stop()
        XCTAssertEqual(silentApple.stopCount, 1)
        XCTAssertEqual(coordinator.playbackState, .idle)
    }

    // MARK: - Task 6: OCR Simplification & Dedicated Translation Model Inheritance

    func testDedicatedTranslationModelInheritAndOverrideWithKeychainAndPrivacyBadge() throws {
        let primaryOpenAI = OpenAICompatibleProvider(
            id: "openai",
            displayName: "OpenAI",
            defaultBaseURL: "https://api.openai.com/v1",
            defaultModel: "gpt-4o-mini"
        )
        let savedOpenAIKey = KeychainSecretStore.shared.secret(forKey: primaryOpenAI.apiKeyKey.name)
        let savedPrimaryModel = Defaults[primaryOpenAI.modelKey]
        defer {
            KeychainSecretStore.shared.setSecret(savedOpenAIKey, forKey: primaryOpenAI.apiKeyKey.name)
            Defaults[primaryOpenAI.modelKey] = savedPrimaryModel
        }
        KeychainSecretStore.shared.setSecret("sk-primary-test-key-1234567890", forKey: primaryOpenAI.apiKeyKey.name)
        Defaults[primaryOpenAI.modelKey] = "gpt-4o-mini"

        let registry = TranslationProviderRegistry(
            providers: [primaryOpenAI],
            enabledProviderIDs: { [primaryOpenAI.id] },
            providerOrder: { [primaryOpenAI.id] },
            onDemandProviderIDs: { [] }
        )

        // 1. Default inherit toggle = true ignores any stored draft target & inherits primary models
        let draftTarget = ModelRouteTarget(
            providerID: ModelRouteTarget.customEndpointProviderID,
            modelOverride: "deepseek-chat",
            customBaseURL: "https://api.deepseek.com/v1",
            customProviderKind: .openAICompatible
        )
        let inheritConfig = ModelTierConfig(
            fast: nil,
            advanced: nil,
            translation: draftTarget,
            translationInheritsPrimary: true
        )
        let inheritRes = ModelTierRouter.resolve(tier: .translation, config: inheritConfig, in: registry, requireLLM: false)
        XCTAssertNil(inheritRes.provider)
        XCTAssertFalse(inheritRes.didFallback)

        // 2. Toggle OFF with existing provider + model override
        let existingOverrideConfig = ModelTierConfig(
            fast: nil,
            advanced: nil,
            translation: ModelRouteTarget(providerID: "openai", modelOverride: "gpt-4.1-mini"),
            translationInheritsPrimary: false
        )
        let existingRes = ModelTierRouter.resolve(tier: .translation, config: existingOverrideConfig, in: registry, requireLLM: false)
        XCTAssertFalse(existingRes.didFallback)
        let existingSlot = try XCTUnwrap(existingRes.provider as? ModelSlotProvider)
        XCTAssertEqual(existingSlot.modelOverride, "gpt-4.1-mini")

        // 3. Toggle OFF with independent custom endpoint -> Keychain isolation + PrivacyBadgeKind accuracy
        let testSuiteName = "moepeekplus.test.route.\(UUID().uuidString)"
        let testDefaults = UserDefaults(suiteName: testSuiteName)!
        defer { testDefaults.removePersistentDomain(forName: testSuiteName) }

        let secretStore = KeychainSecretStore(
            service: "com.moepeekplus.test.route",
            backend: InMemorySecretBackend(),
            defaults: testDefaults,
            defaultsSuiteName: testSuiteName
        )
        let dedicatedSecret = "sk-dedicated-translation-secret-99887766"
        secretStore.setSecret(dedicatedSecret, forKey: KeychainSecretStore.translationRouteAPIKeyAccount)

        // Verify ModelRouteTarget Codable representation never contains API key
        let encoded = try JSONEncoder().encode(draftTarget)
        XCTAssertFalse(String(decoding: encoded, as: UTF8.self).contains(dedicatedSecret))
        XCTAssertNil(testDefaults.object(forKey: KeychainSecretStore.translationRouteAPIKeyAccount))
        XCTAssertNil(UserDefaults.standard.object(forKey: KeychainSecretStore.translationRouteAPIKeyAccount))

        // Cloud endpoint -> .cloudLLM + Authorization Bearer from Keychain
        let cloudConfig = ModelTierConfig(
            translation: draftTarget,
            translationInheritsPrimary: false
        )
        let cloudRes = ModelTierRouter.resolve(
            tier: .translation,
            config: cloudConfig,
            in: registry,
            requireLLM: false,
            secretStore: secretStore
        )
        XCTAssertFalse(cloudRes.didFallback)
        let cloudSlot = try XCTUnwrap(cloudRes.provider as? ModelSlotProvider)
        XCTAssertEqual(cloudSlot.effectiveBaseURL, "https://api.deepseek.com/v1")
        XCTAssertEqual(PrivacyBadgeKind.forProvider(cloudSlot), .cloudLLM)
        let cloudReq = try cloudSlot.buildOverrideRequest(text: "Hello", sourceLang: "en", targetLang: "zh-Hans")
        XCTAssertEqual(cloudReq.url?.absoluteString, "https://api.deepseek.com/v1/chat/completions")
        XCTAssertEqual(cloudReq.value(forHTTPHeaderField: "Authorization"), "Bearer \(dedicatedSecret)")

        // Local loopback endpoint -> .localModel
        let localTarget = ModelRouteTarget(
            providerID: ModelRouteTarget.customEndpointProviderID,
            modelOverride: "qwen2.5:14b",
            customBaseURL: "http://127.0.0.1:11434/v1",
            customProviderKind: .openAICompatible
        )
        let localRes = ModelTierRouter.resolve(
            tier: .translation,
            config: ModelTierConfig(translation: localTarget, translationInheritsPrimary: false),
            in: registry,
            requireLLM: false,
            secretStore: secretStore
        )
        let localSlot = try XCTUnwrap(localRes.provider as? ModelSlotProvider)
        XCTAssertEqual(PrivacyBadgeKind.forProvider(localSlot), .localModel)

        // Tailscale / self-hosted gateway endpoint -> .selfHostedGateway
        let gatewayTarget = ModelRouteTarget(
            providerID: ModelRouteTarget.customEndpointProviderID,
            modelOverride: "claude-sonnet-4-5-20250929",
            customBaseURL: "http://100.64.0.15:18090/v1",
            customProviderKind: .anthropic
        )
        let gwRes = ModelTierRouter.resolve(
            tier: .translation,
            config: ModelTierConfig(translation: gatewayTarget, translationInheritsPrimary: false),
            in: registry,
            requireLLM: false,
            secretStore: secretStore
        )
        let gwSlot = try XCTUnwrap(gwRes.provider as? ModelSlotProvider)
        XCTAssertEqual(PrivacyBadgeKind.forProvider(gwSlot), .selfHostedGateway(label: nil))
        let gwReq = try gwSlot.buildOverrideRequest(text: "Hello", sourceLang: "en", targetLang: "zh-Hans")
        XCTAssertEqual(gwReq.value(forHTTPHeaderField: "x-api-key"), dedicatedSecret)

        // Offscreen render check for GeneralSettingsView & ModelRoutingSettingsView preserves Keychain secrets
        let routingHost = NSHostingView(rootView: ModelRoutingSettingsView(registry: registry, secretStore: secretStore))
        routingHost.frame = NSRect(x: 0, y: 0, width: 720, height: 640)
        routingHost.layoutSubtreeIfNeeded()
        XCTAssertEqual(secretStore.secret(forKey: KeychainSecretStore.translationRouteAPIKeyAccount), dedicatedSecret)

        let generalHost = NSHostingView(rootView: GeneralSettingsView())
        generalHost.frame = NSRect(x: 0, y: 0, width: 720, height: 840)
        generalHost.layoutSubtreeIfNeeded()
    }

    // MARK: - Helpers

    private func makeMockSession() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockUXURLProtocol.self]
        return URLSession(configuration: config)
    }

    private func waitUntil(timeoutSeconds: Double = 2.0, condition: @escaping @MainActor () -> Bool) async {
        let deadline = Date().addingTimeInterval(timeoutSeconds)
        while Date() < deadline {
            if condition() { return }
            try? await Task.sleep(for: .milliseconds(20))
        }
    }
}

private final class AtomicCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var _value = 0

    func increment() {
        lock.lock()
        _value += 1
        lock.unlock()
    }

    var value: Int {
        lock.lock()
        defer { lock.unlock() }
        return _value
    }
}

private final class PromptCapturingMockProvider: TranslationProvider, @unchecked Sendable {
    let id = "mock_prompt_spy"
    let displayName = "MockSpy"
    let iconSystemName = "brain"
    let category: ProviderCategory = .llm
    let supportsStreaming = true
    let isAvailable = true
    @MainActor var isConfigured: Bool { true }

    private let lock = NSLock()
    private var _lastCapturedSystemPrompt: String?
    private var _callCount = 0

    var lastCapturedSystemPrompt: String? {
        lock.lock()
        defer { lock.unlock() }
        return _lastCapturedSystemPrompt
    }

    var callCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return _callCount
    }

    func translateStream(
        _ text: String,
        from _: String?,
        to targetLang: String
    ) -> AsyncThrowingStream<String, Error> {
        let prompt = resolveSystemPrompt(template: ActionPromptTemplates.defaultTranslationSystemPrompt, targetLang: targetLang)
        lock.lock()
        _lastCapturedSystemPrompt = prompt
        _callCount += 1
        lock.unlock()
        return singleResultStream { "ok:\(text)" }
    }

    @MainActor func makeSettingsView() -> AnyView { AnyView(EmptyView()) }
}

private final class MockUXURLProtocol: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var _handler: (@Sendable (URLRequest) throws -> (HTTPURLResponse, Data))?
    nonisolated(unsafe) private static var _stallIndefinitely = false

    static var handler: (@Sendable (URLRequest) throws -> (HTTPURLResponse, Data))? {
        get {
            lock.lock()
            defer { lock.unlock() }
            return _handler
        }
        set {
            lock.lock()
            _handler = newValue
            lock.unlock()
        }
    }

    static var stallIndefinitely: Bool {
        get {
            lock.lock()
            defer { lock.unlock() }
            return _stallIndefinitely
        }
        set {
            lock.lock()
            _stallIndefinitely = newValue
            lock.unlock()
        }
    }

    static func reset() {
        lock.lock()
        _handler = nil
        _stallIndefinitely = false
        lock.unlock()
    }

    override class func canInit(with _: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        if Self.stallIndefinitely {
            // Intentionally do not respond; rely on cancellation / hard timeout.
            return
        }
        guard let handler = Self.handler else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        do {
            let (response, data) = try handler(request)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}

private final class UXMockPermissions: PermissionChecking {
    let isAccessibilityGranted = true
    let isScreenRecordingGranted = true
}

private final class LockedBox<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: T

    init(_ value: T) {
        self.value = value
    }

    func set(_ newValue: T) {
        lock.lock()
        value = newValue
        lock.unlock()
    }

    func get() -> T {
        lock.lock()
        defer { lock.unlock() }
        return value
    }
}

private final class SilentMockTTSAudioPlayer: TTSAudioPlayer, @unchecked Sendable {
    private(set) var playedPayloads: [Data] = []
    private(set) var stopCount = 0

    @MainActor func play(data: Data) async throws {
        playedPayloads.append(data)
    }

    @MainActor func stop() {
        stopCount += 1
    }
}

private final class SilentMockAppleTTSProvider: TTSProvider, @unchecked Sendable {
    let id = AppleTTSProvider.providerID
    let displayName = "Mock Silent Apple TTS"
    let iconSystemName = "apple.logo"
    let isAvailable = true
    @MainActor var isConfigured: Bool { true }

    private let suspendUntilStopped: Bool
    @MainActor private(set) var speakCount = 0
    @MainActor private(set) var stopCount = 0
    @MainActor private var continuation: CheckedContinuation<Void, Never>?

    init(suspendUntilStopped: Bool = false) {
        self.suspendUntilStopped = suspendUntilStopped
    }

    @MainActor func speak(
        _: String,
        language _: String,
        accent _: TTSAccent,
        rate _: Float
    ) async throws {
        speakCount += 1
        guard suspendUntilStopped else { return }
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            self.continuation = cont
        }
    }

    @MainActor func stop() {
        stopCount += 1
        continuation?.resume()
        continuation = nil
    }

    @MainActor func makeSettingsView() -> AnyView { AnyView(EmptyView()) }
}
