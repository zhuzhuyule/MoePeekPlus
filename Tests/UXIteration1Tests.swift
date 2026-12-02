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

        let previousToolbarConfig = Defaults[.popupToolbarConfig]
        defer { Defaults[.popupToolbarConfig] = previousToolbarConfig }
        Defaults[.popupToolbarConfig] = .default

        let customExplain = "CUSTOM_EXPLAIN_SYSTEM_PROMPT"
        ActionPromptTemplates.setCustomPrompt(customExplain, for: .explain)
        XCTAssertTrue(ActionPromptTemplates.isCustomized(.explain))
        XCTAssertEqual(ActionPromptTemplates.explainSystemPrompt, customExplain)
        ActionPromptTemplates.resetCustomPrompt(for: .explain)
        XCTAssertFalse(ActionPromptTemplates.isCustomized(.explain))
        XCTAssertEqual(ActionPromptTemplates.explainSystemPrompt, ActionPromptTemplates.defaultExplainSystemPrompt)

        let customExplainKISS = "CUSTOM_EXPLAIN_KISS_SYSTEM_PROMPT"
        ActionPromptTemplates.setCustomPrompt(customExplainKISS, for: .explainKISS)
        XCTAssertTrue(ActionPromptTemplates.isCustomized(.explainKISS))
        XCTAssertEqual(ActionPromptTemplates.explainKISSSystemPrompt, customExplainKISS)

        // Dictionary prompt substitutes {targetLang} even when customized.
        ActionPromptTemplates.setCustomPrompt("Define in {targetLang} concisely.", for: .conciseDictionary)
        XCTAssertEqual(
            ActionPromptTemplates.conciseDictionarySystemPrompt(targetLang: "ja"),
            "Define in Japanese concisely."
        )

        // Verify TranslationCoordinator actually passes customized default-lens (KISS) prompt at runtime, then reverts on reset.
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
        XCTAssertEqual(spy.lastCapturedSystemPrompt, customExplainKISS)

        ActionPromptTemplates.resetCustomPrompt(for: .explainKISS)
        XCTAssertFalse(ActionPromptTemplates.isCustomized(.explainKISS))
        XCTAssertEqual(ActionPromptTemplates.explainKISSSystemPrompt, ActionPromptTemplates.defaultExplainKISSSystemPrompt)

        _ = await coordinator.triggerCapsuleAction(.explain, text: "Swift actors")
        await waitUntil {
            if spy.callCount >= 2, case .completed = coordinator.explainState { return true }
            return false
        }
        XCTAssertEqual(spy.lastCapturedSystemPrompt, ActionPromptTemplates.defaultExplainKISSSystemPrompt)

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
            OpenAICompatibleTTSProvider.resolvedSpeechURL(from: "https://tts.example.com/tts/v1")?.absoluteString,
            "https://tts.example.com/tts/v1/audio/speech"
        )
        XCTAssertEqual(
            OpenAICompatibleTTSProvider.resolvedSpeechURL(from: "https://tts.example.com/tts-audio8-oai/v1/")?.absoluteString,
            "https://tts.example.com/tts-audio8-oai/v1/audio/speech"
        )
        XCTAssertEqual(
            OpenAICompatibleTTSProvider.resolvedSpeechURL(from: "https://tts.example.com/tts")?.absoluteString,
            "https://tts.example.com/tts/v1/audio/speech"
        )
        XCTAssertEqual(
            OpenAICompatibleTTSProvider.resolvedSpeechURL(from: "https://tts.example.com/tts/v1/audio/speech")?.absoluteString,
            "https://tts.example.com/tts/v1/audio/speech"
        )

        // LAN / Tailscale HTTP (with /v1, without /v1, already /audio/speech)
        XCTAssertEqual(
            OpenAICompatibleTTSProvider.resolvedSpeechURL(from: "http://100.64.0.2:18090/v1")?.absoluteString,
            "http://100.64.0.2:18090/v1/audio/speech"
        )
        XCTAssertEqual(
            OpenAICompatibleTTSProvider.resolvedSpeechURL(from: "http://100.64.0.2:18090")?.absoluteString,
            "http://100.64.0.2:18090/v1/audio/speech"
        )
        XCTAssertEqual(
            OpenAICompatibleTTSProvider.resolvedSpeechURL(from: "http://100.64.0.2:18090/audio/speech")?.absoluteString,
            "http://100.64.0.2:18090/audio/speech"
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
            "https://tts.example.com/tts/v1\r\nX-Injected: 1",
            "https://tts.example.com/tts/v1\n",
            "https://tts.example.com/tts/v1\0",
            "https://tts.example.com/tts/v1%0d%0aInjected",
            "https://tts.example.com/tts/v1%00",
        ]
        for bad in invalidURLs {
            XCTAssertNil(
                OpenAICompatibleTTSProvider.resolvedSpeechURL(from: bad),
                "Expected invalid TTS URL to be rejected: \(bad)"
            )
        }
    }

    func testOpenAITTSAudioValidationAndErrorRedaction() async throws {
        let validURL = URL(string: "https://tts.example.com/tts/v1/audio/speech")!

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
            baseURLProvider: { "http://100.64.0.2:18090" },
            modelProvider: { "tts-1" },
            voiceProvider: { "yunxi" },
            timeoutSeconds: 2.0
        )

        try await openAITTS.speak("Hello LAN TTS", language: "en", accent: .american, rate: 1.0)
        XCTAssertEqual(capturedURL.get(), "http://100.64.0.2:18090/v1/audio/speech")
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
            customBaseURL: "http://100.64.0.2:18090/v1",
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


    // MARK: - Fix Round #1 Regression Suite (P1-01..04 & P2-01..05)

    /// Group A (DEF-UX1-P1-01 + DEF-UX1-P2-01/02/03):
    /// 1. Chunked streaming > 10 MiB (unknown expectedContentLength = -1) aborts mid-stream without consuming all chunks.
    /// 2. Declared Content-Length > 10 MiB aborts before body download.
    /// 3. Oversized non-2xx error body caps at 2 KiB and redacts active API key.
    /// 4. Short timeout on stalled TTS server triggers automatic fallback to silent mock Apple TTS.
    func testTTSStreamingOOMEarlyAbortAndTimeoutAutoFallback() async throws {
        let session = makeMockSession()
        let secretStore = KeychainSecretStore(service: "com.moepeekplus.test.fix1.tts.\(UUID().uuidString)", backend: InMemorySecretBackend())
        let account = "tts_fix1_secret"
        let activeSecret = "sk-live-fix1-stream-secret-999999"
        secretStore.setSecret(activeSecret, forKey: account)

        defer {
            MockUXURLProtocol.reset()
            session.invalidateAndCancel()
            secretStore.deleteSecret(forKey: account)
        }

        let speechURL = try XCTUnwrap(OpenAICompatibleTTSProvider.resolvedSpeechURL(from: "https://tts.example.com/tts/v1"))
        let request = try OpenAICompatibleTTSProvider.buildRequest(
            baseURL: "https://tts.example.com/tts/v1",
            model: "tts-1",
            voice: "yunxi",
            text: "Hello streaming guard",
            rate: 1.0,
            apiKey: activeSecret,
            timeout: 5.0
        )

        // 1. Unknown-length chunked stream > 10 MiB (16 x 1 MiB chunks) -> must abort mid-stream at chunk 11
        let deliveredChunks = AtomicCounter()
        let stopLoadingCalls = AtomicCounter()
        let oneMiB = Data(repeating: 0xAA, count: 1024 * 1024)
        let unknownLengthResponse = try XCTUnwrap(
            HTTPURLResponse(
                url: speechURL,
                statusCode: 200,
                httpVersion: "HTTP/1.1",
                headerFields: ["Content-Type": "audio/mpeg"]
            )
        )
        MockUXURLProtocol.streamConfig = MockUXStreamConfig(
            response: unknownLengthResponse,
            chunks: Array(repeating: oneMiB, count: 16),
            chunkDelayMs: 5,
            deliveredChunks: deliveredChunks,
            stopLoadingCalls: stopLoadingCalls
        )

        do {
            _ = try await OpenAICompatibleTTSProvider.fetchBoundedAudioData(
                request: request,
                session: session,
                redactingAPIKey: activeSecret
            )
            XCTFail("Expected > 10 MiB chunked stream to abort early")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("10 MiB"), "Unexpected error: \(error)")
        }
        // Must have aborted before reading all 16 chunks
        XCTAssertLessThan(deliveredChunks.value, 16, "Streaming guard should abort before draining all 16 MiB")

        // 2. Declared Content-Length > 10 MiB -> rejects in response header callback before body download
        MockUXURLProtocol.reset()
        let headerRejectDelivered = AtomicCounter()
        let oversizedHeaderResponse = try XCTUnwrap(
            HTTPURLResponse(
                url: speechURL,
                statusCode: 200,
                httpVersion: "HTTP/1.1",
                headerFields: [
                    "Content-Type": "audio/mpeg",
                    "Content-Length": String(OpenAICompatibleTTSProvider.maxAudioBytes + 4096),
                ]
            )
        )
        MockUXURLProtocol.streamConfig = MockUXStreamConfig(
            response: oversizedHeaderResponse,
            chunks: [Data(repeating: 0xBB, count: 64 * 1024)],
            chunkDelayMs: 10,
            deliveredChunks: headerRejectDelivered,
            stopLoadingCalls: AtomicCounter()
        )
        do {
            _ = try await OpenAICompatibleTTSProvider.fetchBoundedAudioData(
                request: request,
                session: session,
                redactingAPIKey: activeSecret
            )
            XCTFail("Expected declared Content-Length > 10 MiB to abort in response header check")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("10 MiB"), "Unexpected error: \(error)")
        }

        // 3. Oversized HTTP 500 body -> caps at 2 KiB and redacts active API key
        MockUXURLProtocol.reset()
        let errorChunk = Data(("upstream failure with token \(activeSecret) " + String(repeating: "x", count: 4_096)).utf8)
        let http500 = try XCTUnwrap(
            HTTPURLResponse(url: speechURL, statusCode: 500, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "text/plain"])
        )
        MockUXURLProtocol.streamConfig = MockUXStreamConfig(
            response: http500,
            chunks: [errorChunk, errorChunk, errorChunk],
            chunkDelayMs: 5,
            deliveredChunks: AtomicCounter(),
            stopLoadingCalls: AtomicCounter()
        )
        do {
            _ = try await OpenAICompatibleTTSProvider.fetchBoundedAudioData(
                request: request,
                session: session,
                redactingAPIKey: activeSecret
            )
            XCTFail("Expected HTTP 500 to fail")
        } catch {
            let desc = error.localizedDescription
            XCTAssertTrue(desc.contains("HTTP 500"))
            XCTAssertFalse(desc.contains(activeSecret), "Active API key must be redacted from error body")
        }

        // 4. Short timeout on stalled TTS server -> TTSCoordinator automatically falls back to silent mock Apple TTS
        MockUXURLProtocol.reset()
        MockUXURLProtocol.stallIndefinitely = true
        let mockPlayer = SilentMockTTSAudioPlayer()
        let mockApple = SilentMockAppleTTSProvider()
        let openAITTS = OpenAICompatibleTTSProvider(
            session: session,
            secretStore: secretStore,
            apiKeyAccount: account,
            audioPlayerFactory: { mockPlayer },
            baseURLProvider: { "https://tts.example.com/tts/v1" },
            modelProvider: { "tts-1" },
            voiceProvider: { "yunxi" },
            timeoutSeconds: 0.15
        )
        let savedTTSProvider = Defaults[.ttsProvider]
        defer { Defaults[.ttsProvider] = savedTTSProvider }
        Defaults[.ttsProvider] = OpenAICompatibleTTSProvider.providerID
        let registry = TTSProviderRegistry(providers: [mockApple, openAITTS])
        let coordinator = TTSCoordinator(registry: registry)
        coordinator.speak("Timeout fallback check", language: "en")
        await waitUntil(timeoutSeconds: 2.0) {
            mockApple.speakCount == 1 && coordinator.playbackState == .idle
        }
        XCTAssertEqual(mockApple.speakCount, 1, "Stalled OpenAI TTS timeout should auto-fallback to Apple TTS")
        XCTAssertTrue(mockPlayer.playedPayloads.isEmpty)
        XCTAssertEqual(coordinator.playbackState, .idle)
    }

    /// Group B (DEF-UX1-P1-03 + cooperative cancellation):
    /// Rapid `speak("A") -> speak("B") -> stop()` must NOT wipe Task B handle,
    /// must cancel Task B cleanly, and must NEVER spuriously fall back to Apple TTS.
    func testTTSCoordinatorRapidSpeakSpeakStopZeroSpuriousFallback() async throws {
        let controllable = ControllableMockTTSProvider(id: OpenAICompatibleTTSProvider.providerID)
        let mockApple = SilentMockAppleTTSProvider()
        let savedTTSProvider = Defaults[.ttsProvider]
        defer { Defaults[.ttsProvider] = savedTTSProvider }
        Defaults[.ttsProvider] = OpenAICompatibleTTSProvider.providerID
        let registry = TTSProviderRegistry(providers: [mockApple, controllable])
        let coordinator = TTSCoordinator(registry: registry)

        // Rapid sequence: speak("A") -> speak("B") -> stop()
        coordinator.speak("A", language: "en")
        await waitUntil(timeoutSeconds: 1.0) { controllable.startedTexts.contains("A") }

        coordinator.speak("B", language: "en")
        await waitUntil(timeoutSeconds: 1.0) { controllable.startedTexts.contains("B") }

        coordinator.stop()

        // Allow any stale Task A / Task B catch blocks to drain
        try? await Task.sleep(for: .milliseconds(150))

        XCTAssertEqual(mockApple.speakCount, 0, "stop() after rapid speak(A)->speak(B) must NEVER trigger Apple TTS fallback")
        XCTAssertEqual(coordinator.playbackState, .idle)
        XCTAssertNil(coordinator.currentText)
        XCTAssertGreaterThanOrEqual(controllable.stopCount, 2)

        // Also verify cooperative cancellation on real OpenAICompatibleTTSProvider with stalled URLProtocol
        let session = makeMockSession()
        let secretStore = KeychainSecretStore(service: "com.moepeekplus.test.fix1.cancel.\(UUID().uuidString)", backend: InMemorySecretBackend())
        defer {
            MockUXURLProtocol.reset()
            session.invalidateAndCancel()
        }
        let stopLoadingCounter = AtomicCounter()
        MockUXURLProtocol.stallIndefinitely = true
        MockUXURLProtocol.onStopLoadingCounter = stopLoadingCounter

        let openAITTS = OpenAICompatibleTTSProvider(
            session: session,
            secretStore: secretStore,
            apiKeyAccount: "cancel_acct",
            audioPlayerFactory: { SilentMockTTSAudioPlayer() },
            baseURLProvider: { "https://tts.example.com/tts/v1" },
            modelProvider: { "tts-1" },
            voiceProvider: { "yunxi" },
            timeoutSeconds: 10.0
        )
        let mockApple2 = SilentMockAppleTTSProvider()
        let registry2 = TTSProviderRegistry(providers: [mockApple2, openAITTS])
        let coordinator2 = TTSCoordinator(registry: registry2)

        coordinator2.speak("First", language: "en")
        try? await Task.sleep(for: .milliseconds(40))
        coordinator2.speak("Second", language: "en")
        try? await Task.sleep(for: .milliseconds(40))
        coordinator2.stop()

        await waitUntil(timeoutSeconds: 1.5) { stopLoadingCounter.value >= 1 }
        try? await Task.sleep(for: .milliseconds(100))

        XCTAssertGreaterThanOrEqual(stopLoadingCounter.value, 1, "Outer cancellation must propagate to URLSessionDataTask")
        XCTAssertEqual(mockApple2.speakCount, 0, "Cancelled TTS request must NEVER fall back to Apple TTS")
        XCTAssertEqual(coordinator2.playbackState, .idle)
    }

    /// DEF-UX1-P1-03 same-tick regression:
    /// Calling `speak(...)` followed immediately by `stop()` on the same MainActor tick (before the
    /// spawned Task body runs) must NOT overwrite `.idle` with `.loading` or trigger Apple TTS fallback.
    func testTTSCoordinatorSameTickSpeakStopDoesNotStickLoading() async {
        let savedTTSProvider = Defaults[.ttsProvider]
        defer { Defaults[.ttsProvider] = savedTTSProvider }
        Defaults[.ttsProvider] = OpenAICompatibleTTSProvider.providerID

        let controllable = ControllableMockTTSProvider(id: OpenAICompatibleTTSProvider.providerID)
        let mockApple = SilentMockAppleTTSProvider()
        let registry = TTSProviderRegistry(providers: [mockApple, controllable])
        let coordinator = TTSCoordinator(registry: registry)

        // Case 1: speak("A") -> stop() in the exact same tick
        coordinator.speak("A", language: "en")
        coordinator.stop()
        await Task.yield()
        await Task.yield()

        XCTAssertEqual(coordinator.playbackState, .idle, "Same-tick speak->stop must remain .idle")
        XCTAssertFalse(coordinator.isPlaying)
        XCTAssertNil(coordinator.currentText)
        XCTAssertEqual(mockApple.speakCount, 0)
        XCTAssertTrue(controllable.startedTexts.isEmpty)

        // Case 2: speak("A") -> speak("B") -> stop() in the exact same tick
        coordinator.speak("A", language: "en")
        coordinator.speak("B", language: "en")
        coordinator.stop()
        await Task.yield()
        await Task.yield()

        XCTAssertEqual(coordinator.playbackState, .idle, "Same-tick speak(A)->speak(B)->stop must remain .idle")
        XCTAssertFalse(coordinator.isPlaying)
        XCTAssertNil(coordinator.currentText)
        XCTAssertEqual(mockApple.speakCount, 0)
        XCTAssertTrue(controllable.startedTexts.isEmpty)
    }

    /// Group C (DEF-UX1-P1-02):
    /// Parallel inherited models must deduplicate unconditionally even when `entries` already contains `defaultModel`,
    /// while preserving independent endpoint overrides and blocking duplicate/default custom inputs in UI validation.
    func testParallelInheritedModelDeduplicationAndValidation() {
        let providerID = "test_parallel_dedup_\(UUID().uuidString.prefix(8))"
        let provider = OpenAICompatibleProvider(
            id: providerID,
            displayName: "Dedup OpenAI",
            defaultBaseURL: "https://api.example.com/v1",
            defaultModel: "gpt-4o",
            isCustom: true
        )
        defer { OpenAICompatibleProvider.cleanupDefaults(for: providerID) }

        Defaults[provider.modelKey] = "gpt-4o"
        provider.setAPIKey("sk-dedup-test")

        let dupDefault1 = ParallelModelEntry(modelID: "gpt-4o", inheritPrimaryAPI: true, providerKind: .openAICompatible)
        let dupDefault2 = ParallelModelEntry(modelID: "gpt-4o", inheritPrimaryAPI: true, providerKind: .openAICompatible)
        let dupMini1 = ParallelModelEntry(modelID: "gpt-4o-mini", inheritPrimaryAPI: true, providerKind: .openAICompatible)
        let dupMini2 = ParallelModelEntry(modelID: "gpt-4o-mini", inheritPrimaryAPI: true, providerKind: .openAICompatible)
        let independentSameModel = ParallelModelEntry(
            modelID: "gpt-4o",
            displayName: "Independent GPT-4o",
            inheritPrimaryAPI: false,
            providerKind: .openAICompatible,
            overrideBaseURL: "https://other.example.com/v1"
        )
        Defaults[provider.parallelEntriesKey] = [dupDefault1, dupDefault2, dupMini1, dupMini2, independentSameModel]

        let registry = TranslationProviderRegistry(
            providers: [provider],
            enabledProviderIDs: { [providerID] },
            providerOrder: { [providerID] },
            onDemandProviderIDs: { [] }
        )
        let slots = registry.enabledSlots.compactMap { $0 as? ModelSlotProvider }

        // Expect exactly 3 unique slots: primary gpt-4o once, inherited gpt-4o-mini once, independent override once
        XCTAssertEqual(slots.count, 3)
        XCTAssertEqual(Set(slots.map(\.id)).count, slots.count, "Slot IDs must be strictly unique")
        XCTAssertEqual(slots.filter { $0.endpointOverride == nil }.map(\.modelOverride), ["gpt-4o", "gpt-4o-mini"])
        XCTAssertEqual(slots.filter { $0.endpointOverride != nil }.count, 1)

        // UI custom input validation blocks defaultModel and existing inherited duplicates
        let existing = [dupMini1]
        XCTAssertEqual(
            ParallelModelsList.validateCustomInheritedModel("  ", defaultModel: "gpt-4o", existingEntries: existing),
            .empty
        )
        XCTAssertEqual(
            ParallelModelsList.validateCustomInheritedModel("gpt-4o", defaultModel: "gpt-4o", existingEntries: existing),
            .duplicatesDefaultModel
        )
        XCTAssertEqual(
            ParallelModelsList.validateCustomInheritedModel("gpt-4o-mini", defaultModel: "gpt-4o", existingEntries: existing),
            .duplicatesExistingEntry
        )
        XCTAssertEqual(
            ParallelModelsList.validateCustomInheritedModel("gpt-4.1", defaultModel: "gpt-4o", existingEntries: existing),
            .valid("gpt-4.1")
        )
        let fullEntries = (0..<maxParallelModels).map {
            ParallelModelEntry(modelID: "m-\($0)", inheritPrimaryAPI: true, providerKind: .openAICompatible)
        }
        XCTAssertEqual(
            ParallelModelsList.validateCustomInheritedModel("m-extra", defaultModel: "gpt-4o", existingEntries: fullEntries),
            .limitReached
        )
    }

    /// Group D (DEF-UX1-P1-04 + OCR Picker / Advanced Disclosure + P2-01/02/03 security boundaries):
    /// 1. Legacy upgrade with `modelRouteTranslation != nil` and absent `modelRouteTranslationInheritPrimary`
    ///    syncs persisted default to `false` across both `ModelTierConfig.fromDefaults()` and `ModelRoutingSettingsView`.
    /// 2. Fresh install without `modelRouteTranslation` defaults to `true`.
    /// 3. OCR engine selection round-trips all 4 options and advanced DisclosureGroup defaults collapsed.
    /// 4. Security boundaries: HTML BOM/invalid UTF-8/XHTML, API key control characters, TTS URL whitespace/credentials.
    func testLegacyUpgradeMigrationOCRSelectionAndSecurityBoundaries() throws {
        let savedTranslation = Defaults[.modelRouteTranslation]
        let inheritKeyName = Defaults.Keys.modelRouteTranslationInheritPrimary.name
        let savedInheritPersisted = Bundle.main.bundleIdentifier.flatMap {
            UserDefaults.standard.persistentDomain(forName: $0)?[inheritKeyName]
        }
        defer {
            Defaults[.modelRouteTranslation] = savedTranslation
            if let savedInheritPersisted {
                UserDefaults.standard.set(savedInheritPersisted, forKey: inheritKeyName)
            } else {
                UserDefaults.standard.removeObject(forKey: inheritKeyName)
            }
        }

        // 1a. Legacy upgrade path via ModelTierConfig.fromDefaults()
        let legacyTarget = ModelRouteTarget(providerID: "openai", modelOverride: "gpt-4o-mini")
        Defaults[.modelRouteTranslation] = legacyTarget
        UserDefaults.standard.removeObject(forKey: inheritKeyName)

        let upgradedConfig = ModelTierConfig.fromDefaults()
        XCTAssertFalse(upgradedConfig.translationInheritsPrimary, "Legacy dedicated translation target must not be overridden on upgrade")
        if let bundleID = Bundle.main.bundleIdentifier {
            XCTAssertEqual(
                UserDefaults.standard.persistentDomain(forName: bundleID)?[inheritKeyName] as? Bool,
                false,
                "Migration must persist false so UI toggle matches runtime"
            )
        }
        XCTAssertFalse(Defaults[.modelRouteTranslationInheritPrimary])

        // 1b. Explicit user toggle back ON persists true even when legacyTarget remains stored
        Defaults[.modelRouteTranslationInheritPrimary] = true
        XCTAssertTrue(ModelTierConfig.fromDefaults().translationInheritsPrimary)

        // 1c. Legacy upgrade path triggered directly by opening ModelRoutingSettingsView before fromDefaults()
        UserDefaults.standard.removeObject(forKey: inheritKeyName)
        let emptyRegistry = TranslationProviderRegistry(
            providers: [],
            enabledProviderIDs: { [] },
            providerOrder: { [] },
            onDemandProviderIDs: { [] }
        )
        _ = ModelRoutingSettingsView(registry: emptyRegistry)
        XCTAssertFalse(Defaults[.modelRouteTranslationInheritPrimary], "Opening ModelRoutingSettingsView must sync legacy upgrade state to false")

        // 1d. Fresh install (no dedicated translation target, no explicit key) -> defaults ON (true)
        Defaults[.modelRouteTranslation] = nil
        UserDefaults.standard.removeObject(forKey: inheritKeyName)
        let freshConfig = ModelTierConfig.fromDefaults()
        XCTAssertTrue(freshConfig.translationInheritsPrimary)

        // 2. OCR engine selection mapping & advanced DisclosureGroup default collapsed
        XCTAssertFalse(GeneralSettingsView.defaultOCRAdvancedExpanded, "OCR advanced DisclosureGroup must default collapsed")
        XCTAssertEqual(
            GeneralSettingsView.OCREngineSelection.resolve(strategy: .appleVisionOnly, preset: .indra),
            .appleVision
        )
        XCTAssertEqual(
            GeneralSettingsView.OCREngineSelection.resolve(strategy: .gatewayFirst, preset: .indra),
            .custom
        )
        XCTAssertEqual(
            GeneralSettingsView.OCREngineSelection.resolve(strategy: .gatewayFirst, preset: .rapidOCR),
            .custom
        )
        XCTAssertEqual(
            GeneralSettingsView.OCREngineSelection.resolve(strategy: .gatewayFirst, preset: .custom),
            .custom
        )
        XCTAssertEqual(GeneralSettingsView.OCREngineSelection.appleVision.routingTarget.strategy, .appleVisionOnly)
        XCTAssertEqual(GeneralSettingsView.OCREngineSelection.vlmModel.routingTarget.strategy, .vlmFirst)
        XCTAssertEqual(GeneralSettingsView.OCREngineSelection.custom.routingTarget.strategy, .gatewayFirst)
        XCTAssertEqual(GeneralSettingsView.OCREngineSelection.custom.routingTarget.preset, .custom)

        // 3. P2-01: Robust HTML detection (UTF-8 BOM, invalid UTF-8 tail bytes, XML+XHTML, application/xhtml+xml)
        let bomHTML = Data([0xEF, 0xBB, 0xBF]) + Data("  <!DOCTYPE html><html><body>Login</body></html>".utf8)
        XCTAssertTrue(OpenAICompatibleTTSProvider.looksLikeHTMLPayload(bomHTML))

        let htmlWithInvalidUTF8Tail = Data("<html><body>403".utf8) + Data([0xFF, 0xFE, 0x80])
        XCTAssertTrue(OpenAICompatibleTTSProvider.looksLikeHTMLPayload(htmlWithInvalidUTF8Tail))

        let xhtmlPayload = Data("<?xml version=\"1.0\"?><html xmlns=\"http://www.w3.org/1999/xhtml\"><body>Denied</body></html>".utf8)
        XCTAssertTrue(OpenAICompatibleTTSProvider.looksLikeHTMLPayload(xhtmlPayload))

        let speechURL = try XCTUnwrap(OpenAICompatibleTTSProvider.resolvedSpeechURL(from: "https://tts.example.com/tts/v1"))
        let xhtmlResp = try XCTUnwrap(
            HTTPURLResponse(
                url: speechURL,
                statusCode: 200,
                httpVersion: "HTTP/1.1",
                headerFields: ["Content-Type": "application/xhtml+xml; charset=utf-8"]
            )
        )
        XCTAssertThrowsError(
            try OpenAICompatibleTTSProvider.validateAudioResponse(data: Data([0x49, 0x44, 0x33, 0x03]), response: xhtmlResp)
        )

        // 4. P2-02: API key control character filtering
        XCTAssertEqual(ProviderEndpointURL.normalizedAPIKey("  sk-valid-key-123  \n"), "sk-valid-key-123")
        XCTAssertNil(ProviderEndpointURL.normalizedAPIKey("\0sk-null-prefix"))
        XCTAssertNil(ProviderEndpointURL.normalizedAPIKey("\u{000B}sk-vtab-prefix"))
        XCTAssertNil(ProviderEndpointURL.normalizedAPIKey("sk-key\r\nX-Injected: evil"))
        XCTAssertNil(ProviderEndpointURL.normalizedAPIKey("sk-key\u{007F}"))
        XCTAssertNil(ProviderEndpointURL.normalizedAPIKey("   \t\r\n  "))

        // 5. P2-03: TTS URL internal whitespace & embedded credentials rejection
        XCTAssertNil(OpenAICompatibleTTSProvider.resolvedSpeechURL(from: "https://tts.example.com/tts v1"))
        XCTAssertNil(OpenAICompatibleTTSProvider.resolvedSpeechURL(from: "https://tts.example.com/tts\u{00A0}v1"))
        XCTAssertNil(OpenAICompatibleTTSProvider.resolvedSpeechURL(from: "https://user:pass@tts.example.com/tts/v1"))
        XCTAssertNil(OpenAICompatibleTTSProvider.resolvedSpeechURL(from: "http://token@127.0.0.1:8080/v1"))
    }

    func testOpenAITTSDiscoveryURLResolutionAndParsers() {
        // 1. Discovery URL normalization matches resolvedSpeechURL guardrails
        XCTAssertEqual(
            OpenAICompatibleTTSProvider.resolvedModelsURL(from: "https://tts.example.com/tts/v1")?.absoluteString,
            "https://tts.example.com/tts/v1/models"
        )
        XCTAssertEqual(
            OpenAICompatibleTTSProvider.resolvedModelsURL(from: "https://tts.example.com/tts")?.absoluteString,
            "https://tts.example.com/tts/v1/models"
        )
        XCTAssertEqual(
            OpenAICompatibleTTSProvider.resolvedModelsURL(from: "https://tts.example.com/tts/v1/audio/speech")?.absoluteString,
            "https://tts.example.com/tts/v1/models"
        )
        XCTAssertEqual(
            OpenAICompatibleTTSProvider.resolvedModelsURL(from: "http://100.64.0.2:18090/audio/speech")?.absoluteString,
            "http://100.64.0.2:18090/models"
        )
        XCTAssertEqual(
            OpenAICompatibleTTSProvider.resolvedVoiceDiscoveryURLs(from: "https://tts.example.com/tts/v1").map(\.absoluteString),
            ["https://tts.example.com/tts/v1/audio/voices", "https://tts.example.com/tts/v1/voices"]
        )
        XCTAssertNil(OpenAICompatibleTTSProvider.resolvedModelsURL(from: "file:///etc/passwd"))
        XCTAssertNil(OpenAICompatibleTTSProvider.resolvedModelsURL(from: "https://user:pass@tts.example.com/tts/v1"))
        XCTAssertTrue(OpenAICompatibleTTSProvider.resolvedVoiceDiscoveryURLs(from: "https://tts.example.com/tts/v1\r\n").isEmpty)

        // 2. Models parser & TTS classifier
        let mixedModelsJSON = Data(#"{"object":"list","data":[{"id":"gpt-4o"},{"id":"tts-1"},{"id":"tts-1-hd"},{"id":"whisper-1"},{"id":"kokoro-v1"},{"id":"tts-1"}]}"#.utf8)
        let parsedModels = OpenAICompatibleTTSProvider.parseModelsResponse(mixedModelsJSON)
        XCTAssertEqual(parsedModels, ["gpt-4o", "kokoro-v1", "tts-1", "tts-1-hd", "whisper-1"])
        let ttsOnly = parsedModels.filter { OpenAICompatibleTTSProvider.isLikelyTTSModel($0) }
        XCTAssertEqual(ttsOnly, ["kokoro-v1", "tts-1", "tts-1-hd"])

        // 3. Voices parser supports string array, object array, and dictionary map
        let objectVoicesJSON = Data(#"{"voices":[{"ShortName":"zh-CN-YunxiNeural","FriendlyName":"云希","Locale":"zh-CN","Gender":"Male"},{"id":"xiaoxiao","name":"晓晓","locale":"zh-CN"}]}"#.utf8)
        let objVoices = OpenAICompatibleTTSProvider.parseVoicesResponse(objectVoicesJSON)
        XCTAssertEqual(objVoices.map(\.id), ["zh-CN-YunxiNeural", "xiaoxiao"])
        XCTAssertEqual(objVoices.first?.displayName, "云希")
        XCTAssertEqual(objVoices.first?.detail, "zh-CN · Male")
        XCTAssertTrue(objVoices.allSatisfy(\.isFromGateway))

        let stringVoicesJSON = Data(#"{"voices":["alloy","nova","alloy"]}"#.utf8)
        XCTAssertEqual(OpenAICompatibleTTSProvider.parseVoicesResponse(stringVoicesJSON).map(\.id), ["alloy", "nova"])

        let mapVoicesJSON = Data(#"{"voices":{"yunxi":"zh-CN-YunxiNeural","zh_default":"Default ZH"}}"#.utf8)
        let mapVoices = OpenAICompatibleTTSProvider.parseVoicesResponse(mapVoicesJSON)
        XCTAssertEqual(mapVoices.map(\.id), ["yunxi", "zh_default"])
        XCTAssertEqual(mapVoices.first?.detail, "zh-CN-YunxiNeural")
    }

    func testOpenAITTSDiscoveryManagerHappyPathFallbackAndAuthRedaction() async throws {
        let session = makeMockSession()
        defer {
            MockUXURLProtocol.reset()
            session.invalidateAndCancel()
        }

        let manager = OpenAITTSDiscoveryManager(session: session, timeout: .seconds(5))
        let testSecret = "sk-tts-discover-secret-99887766"

        // 1. Happy path: /models returns mixed list, /audio/voices returns 404, fallback /voices returns voices
        let capturedAuth = LockedBox<String?>(nil)
        MockUXURLProtocol.handler = { request in
            capturedAuth.set(request.value(forHTTPHeaderField: "Authorization"))
            let path = request.url?.path ?? ""
            if path.hasSuffix("/models") {
                let resp = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!
                return (resp, Data(#"{"data":[{"id":"gpt-4o"},{"id":"tts-1"},{"id":"gpt-4o-mini-tts"}]}"#.utf8))
            }
            if path.hasSuffix("/audio/voices") {
                let resp = HTTPURLResponse(url: request.url!, statusCode: 404, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!
                return (resp, Data(#"{"error":"not found"}"#.utf8))
            }
            if path.hasSuffix("/voices") {
                let resp = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!
                return (resp, Data(#"{"voices":[{"id":"yunxi","name":"云希","locale":"zh-CN"},{"id":"xiaoxiao","name":"晓晓","locale":"zh-CN"}]}"#.utf8))
            }
            let resp = HTTPURLResponse(url: request.url!, statusCode: 404, httpVersion: nil, headerFields: nil)!
            return (resp, Data())
        }

        var autoFilledModel: String?
        var autoFilledVoice: String?
        await manager.discover(baseURL: "https://tts.example.com/tts/v1", apiKey: testSecret) { model, voice in
            autoFilledModel = model
            autoFilledVoice = voice
        }

        XCTAssertFalse(manager.isDiscovering)
        XCTAssertFalse(manager.statusIsError)
        XCTAssertEqual(capturedAuth.get(), "Bearer \(testSecret)")
        XCTAssertEqual(manager.discoveredTTSModels, ["gpt-4o-mini-tts", "tts-1"])
        XCTAssertEqual(manager.discoveredAllModels, ["gpt-4o", "gpt-4o-mini-tts", "tts-1"])
        XCTAssertEqual(manager.discoveredVoices.map(\.id), ["yunxi", "xiaoxiao"])
        XCTAssertEqual(autoFilledModel, "gpt-4o-mini-tts")
        XCTAssertEqual(autoFilledVoice, "yunxi")

        // 2. Standard OpenAI gateway: /models succeeds, both voice endpoints return 404 -> non-error success
        MockUXURLProtocol.handler = { request in
            let path = request.url?.path ?? ""
            if path.hasSuffix("/models") {
                let resp = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!
                return (resp, Data(#"{"data":[{"id":"tts-1"},{"id":"tts-1-hd"}]}"#.utf8))
            }
            let resp = HTTPURLResponse(url: request.url!, statusCode: 404, httpVersion: nil, headerFields: nil)!
            return (resp, Data())
        }

        await manager.discover(baseURL: "https://api.openai.com/v1", apiKey: testSecret)
        XCTAssertFalse(manager.statusIsError)
        XCTAssertEqual(manager.discoveredTTSModels, ["tts-1", "tts-1-hd"])
        XCTAssertTrue(manager.discoveredVoices.isEmpty)
        XCTAssertNotNil(manager.statusMessage)

        // 3. HTTP 401 on gateway -> reports auth error without leaking API key
        MockUXURLProtocol.handler = { request in
            let resp = HTTPURLResponse(url: request.url!, statusCode: 401, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!
            return (resp, Data("Invalid key \(testSecret)".utf8))
        }
        manager.clear()
        await manager.discover(baseURL: "https://tts.example.com/tts/v1", apiKey: testSecret)
        XCTAssertTrue(manager.statusIsError)
        XCTAssertTrue(manager.statusMessage?.contains("401") == true)
        XCTAssertFalse(manager.statusMessage?.contains(testSecret) == true)

        // 4. TTSCoordinator fallback sets sanitized lastFallbackNotice and clears on stop()
        let fallbackSecret = "sk-fallback-secret-11223344"
        MockUXURLProtocol.handler = { request in
            let resp = HTTPURLResponse(url: request.url!, statusCode: 401, httpVersion: nil, headerFields: nil)!
            return (resp, Data("Unauthorized token \(fallbackSecret)".utf8))
        }
        let secretStore = KeychainSecretStore(service: "com.moepeekplus.test.tts.notice.\(UUID().uuidString)", backend: InMemorySecretBackend())
        secretStore.setSecret(fallbackSecret, forKey: "notice_acct")
        let openAITTS = OpenAICompatibleTTSProvider(
            session: session,
            secretStore: secretStore,
            apiKeyAccount: "notice_acct",
            audioPlayerFactory: { SilentMockTTSAudioPlayer() },
            baseURLProvider: { "https://tts.example.com/tts/v1" },
            modelProvider: { "tts-1" },
            voiceProvider: { "yunxi" },
            timeoutSeconds: 2.0
        )
        let savedTTSProvider = Defaults[.ttsProvider]
        defer { Defaults[.ttsProvider] = savedTTSProvider }
        Defaults[.ttsProvider] = OpenAICompatibleTTSProvider.providerID
        let mockApple = SilentMockAppleTTSProvider()
        let coordinator = TTSCoordinator(registry: TTSProviderRegistry(providers: [mockApple, openAITTS]))

        coordinator.speak("Fallback notice test", language: "zh-Hans")
        await waitUntil(timeoutSeconds: 2.0) {
            mockApple.speakCount == 1 && coordinator.playbackState == .idle
        }
        let notice = try XCTUnwrap(coordinator.lastFallbackNotice)
        XCTAssertTrue(notice.contains("401"))
        XCTAssertFalse(notice.contains(fallbackSecret), "Fallback notice must never leak API keys")
        coordinator.stop()
        XCTAssertNil(coordinator.lastFallbackNotice)
    }

    func testOpenAITTSDiscoveryHTMLRejectionOversizeAbortAndSameTickCancel() async throws {
        let session = makeMockSession()
        defer {
            MockUXURLProtocol.reset()
            session.invalidateAndCancel()
        }

        let manager = OpenAITTSDiscoveryManager(session: session, timeout: .seconds(5))

        // 1. HTTP 200 HTML payload rejected cleanly
        MockUXURLProtocol.handler = { request in
            let resp = HTTPURLResponse(
                url: request.url!,
                statusCode: 200,
                httpVersion: nil,
                headerFields: ["Content-Type": "text/html; charset=utf-8"]
            )!
            return (resp, Data("<!DOCTYPE html><html><body>Login</body></html>".utf8))
        }
        await manager.discover(baseURL: "https://tts.example.com/tts/v1", apiKey: "")
        XCTAssertTrue(manager.statusIsError)
        XCTAssertTrue(manager.discoveredAllModels.isEmpty)
        XCTAssertTrue(manager.discoveredVoices.isEmpty)

        // 2. Oversized > 2 MiB response rejected cleanly without OOM
        MockUXURLProtocol.handler = { request in
            let resp = HTTPURLResponse(
                url: request.url!,
                statusCode: 200,
                httpVersion: nil,
                headerFields: [
                    "Content-Type": "application/json",
                    "Content-Length": String(OpenAICompatibleTTSProvider.maxDiscoveryBytes + 4096),
                ]
            )!
            return (resp, Data("{}".utf8))
        }
        manager.clear()
        await manager.discover(baseURL: "https://tts.example.com/tts/v1", apiKey: "")
        XCTAssertTrue(manager.statusIsError)
        XCTAssertTrue(manager.discoveredAllModels.isEmpty)

        // 3. Same-tick startDiscovery -> cancel() leaves state clean and never invokes onAutoFillIfEmpty
        MockUXURLProtocol.handler = { request in
            let resp = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!
            return (resp, Data(#"{"data":[{"id":"tts-1"}]}"#.utf8))
        }
        manager.clear()
        var autoFillCalled = false
        let task = manager.startDiscovery(baseURL: "https://tts.example.com/tts/v1", apiKey: "") { _, _ in
            autoFillCalled = true
        }
        XCTAssertTrue(manager.isDiscovering)
        // Same-URL clearIfBaseURLChanged must NOT cancel the active discovery
        manager.clearIfBaseURLChanged("https://tts.example.com/tts/v1")
        XCTAssertTrue(manager.isDiscovering)
        // Changing to a different URL immediately cancels and clears
        manager.clearIfBaseURLChanged("https://tts.example.com/tts-audio8-oai/v1")
        XCTAssertFalse(manager.isDiscovering)
        await task?.value
        XCTAssertFalse(autoFillCalled, "Cancelled discovery must never invoke onAutoFillIfEmpty")
        XCTAssertTrue(manager.discoveredAllModels.isEmpty)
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

private struct MockUXStreamConfig: @unchecked Sendable {
    let response: HTTPURLResponse
    let chunks: [Data]
    let chunkDelayMs: Int
    let deliveredChunks: AtomicCounter
    let stopLoadingCalls: AtomicCounter
}

private final class MockUXURLProtocol: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var _handler: (@Sendable (URLRequest) throws -> (HTTPURLResponse, Data))?
    nonisolated(unsafe) private static var _stallIndefinitely = false
    nonisolated(unsafe) private static var _streamConfig: MockUXStreamConfig?
    nonisolated(unsafe) private static var _onStopLoadingCounter: AtomicCounter?

    private let streamLock = NSLock()
    private var isStopped = false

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

    static var streamConfig: MockUXStreamConfig? {
        get {
            lock.lock()
            defer { lock.unlock() }
            return _streamConfig
        }
        set {
            lock.lock()
            _streamConfig = newValue
            lock.unlock()
        }
    }

    static var onStopLoadingCounter: AtomicCounter? {
        get {
            lock.lock()
            defer { lock.unlock() }
            return _onStopLoadingCounter
        }
        set {
            lock.lock()
            _onStopLoadingCounter = newValue
            lock.unlock()
        }
    }

    static func reset() {
        lock.lock()
        _handler = nil
        _stallIndefinitely = false
        _streamConfig = nil
        _onStopLoadingCounter = nil
        lock.unlock()
    }

    override class func canInit(with _: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    private func stopped() -> Bool {
        streamLock.lock()
        defer { streamLock.unlock() }
        return isStopped
    }

    override func startLoading() {
        if Self.stallIndefinitely {
            // Intentionally do not respond; rely on cancellation / hard timeout.
            return
        }
        if let config = Self.streamConfig {
            client?.urlProtocol(self, didReceive: config.response, cacheStoragePolicy: .notAllowed)
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                guard let self else { return }
                for chunk in config.chunks {
                    if self.stopped() { return }
                    config.deliveredChunks.increment()
                    self.client?.urlProtocol(self, didLoad: chunk)
                    if config.chunkDelayMs > 0 {
                        Thread.sleep(forTimeInterval: Double(config.chunkDelayMs) / 1000.0)
                    }
                }
                if !self.stopped() {
                    self.client?.urlProtocolDidFinishLoading(self)
                }
            }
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

    override func stopLoading() {
        streamLock.lock()
        isStopped = true
        streamLock.unlock()
        Self.streamConfig?.stopLoadingCalls.increment()
        Self.onStopLoadingCounter?.increment()
    }
}

private final class ControllableMockTTSProvider: TTSProvider, @unchecked Sendable {
    let id: String
    let displayName = "Controllable Mock TTS"
    let iconSystemName = "waveform"
    let isAvailable = true
    @MainActor var isConfigured: Bool { true }

    @MainActor private(set) var startedTexts: [String] = []
    @MainActor private(set) var stopCount = 0
    @MainActor private var activeContinuations: [CheckedContinuation<Void, Error>] = []

    init(id: String) {
        self.id = id
    }

    @MainActor func speak(
        _ text: String,
        language _: String,
        accent _: TTSAccent,
        rate _: Float
    ) async throws {
        startedTexts.append(text)
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
                if Task.isCancelled {
                    cont.resume(throwing: CancellationError())
                } else {
                    activeContinuations.append(cont)
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                self?.failAllPending(with: CancellationError())
            }
        }
    }

    @MainActor func stop() {
        stopCount += 1
        failAllPending(with: CancellationError())
    }

    @MainActor private func failAllPending(with error: Error) {
        let pending = activeContinuations
        activeContinuations.removeAll()
        for cont in pending {
            cont.resume(throwing: error)
        }
    }

    @MainActor func makeSettingsView() -> AnyView { AnyView(EmptyView()) }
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
