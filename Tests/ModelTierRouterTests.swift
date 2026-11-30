import Foundation
import SwiftUI
@testable import MoePeekPlus
import XCTest

@MainActor
final class ModelTierRouterTests: XCTestCase {
    func testFastAndAdvancedRoutingWithModelOverride() {
        let fastLLM = StubRoutingProvider(id: "openai", displayName: "OpenAI", category: .llm, configured: true)
        let advLLM = StubRoutingProvider(id: "anthropic", displayName: "Anthropic", category: .llm, configured: true)
        let deepl = StubRoutingProvider(id: "deepl", displayName: "DeepL", category: .traditional, configured: true)
        let registry = TranslationProviderRegistry(providers: [fastLLM, advLLM, deepl])

        let config = ModelTierConfig(
            fast: ModelRouteTarget(providerID: "openai", modelOverride: "gpt-4o-mini"),
            advanced: ModelRouteTarget(providerID: "anthropic", modelOverride: "claude-sonnet-4"),
            translation: ModelRouteTarget(providerID: "deepl", modelOverride: nil)
        )

        let fastRes = ModelTierRouter.resolve(tier: .fast, config: config, in: registry, requireLLM: true)
        XCTAssertFalse(fastRes.didFallback)
        XCTAssertNil(fastRes.fallbackNotice)
        XCTAssertEqual(fastRes.provider?.id, "openai:gpt-4o-mini")

        let advRes = ModelTierRouter.resolve(tier: .advanced, config: config, in: registry, requireLLM: true)
        XCTAssertFalse(advRes.didFallback)
        XCTAssertEqual(advRes.provider?.id, "anthropic:claude-sonnet-4")

        let transRes = ModelTierRouter.resolve(tier: .translation, config: config, in: registry, requireLLM: false)
        XCTAssertFalse(transRes.didFallback)
        XCTAssertEqual(transRes.provider?.id, "deepl")
    }

    func testUnconfiguredAdvancedTierFallsBackGracefullyWithNotice() {
        let fastLLM = StubRoutingProvider(id: "openai", displayName: "OpenAI", category: .llm, configured: true)
        let registry = TranslationProviderRegistry(providers: [fastLLM])

        let config = ModelTierConfig(fast: nil, advanced: nil, translation: nil)

        let fastRes = ModelTierRouter.resolve(tier: .fast, config: config, in: registry, requireLLM: true)
        XCTAssertFalse(fastRes.didFallback)
        XCTAssertNil(fastRes.fallbackNotice)
        XCTAssertEqual(fastRes.provider?.id, "openai")

        let advRes = ModelTierRouter.resolve(tier: .advanced, config: config, in: registry, requireLLM: true)
        XCTAssertTrue(advRes.didFallback)
        XCTAssertNotNil(advRes.fallbackNotice)
        XCTAssertEqual(advRes.provider?.id, "openai")
    }

    func testBrokenTargetFallsBackWhenProviderUnconfigured() {
        let fallbackLLM = StubRoutingProvider(id: "deepseek", displayName: "DeepSeek", category: .llm, configured: true)
        let disabledLLM = StubRoutingProvider(id: "openai", displayName: "OpenAI", category: .llm, configured: false)
        let registry = TranslationProviderRegistry(providers: [disabledLLM, fallbackLLM])

        let config = ModelTierConfig(
            fast: ModelRouteTarget(providerID: "openai", modelOverride: nil),
            advanced: ModelRouteTarget(providerID: "missing_id", modelOverride: nil),
            translation: ModelRouteTarget(providerID: "openai", modelOverride: nil)
        )

        let fastRes = ModelTierRouter.resolve(tier: .fast, config: config, in: registry, requireLLM: true)
        XCTAssertTrue(fastRes.didFallback)
        XCTAssertEqual(fastRes.provider?.id, "deepseek")

        let advRes = ModelTierRouter.resolve(tier: .advanced, config: config, in: registry, requireLLM: true)
        XCTAssertTrue(advRes.didFallback)
        XCTAssertEqual(advRes.provider?.id, "deepseek")

        let transRes = ModelTierRouter.resolve(tier: .translation, config: config, in: registry, requireLLM: false)
        XCTAssertTrue(transRes.didFallback)
        XCTAssertEqual(transRes.provider?.id, "deepseek")
    }

    func testExplainTierToggleSwitchesProviderAndCaches() async throws {
        let fastLLM = StubRoutingProvider(id: "fast_llm", displayName: "FastLLM", category: .llm, configured: true, responseText: "fast-explain")
        let advLLM = StubRoutingProvider(id: "adv_llm", displayName: "AdvLLM", category: .llm, configured: true, responseText: "adv-explain")
        let registry = TranslationProviderRegistry(providers: [fastLLM, advLLM])

        let config = ModelTierConfig(
            fast: ModelRouteTarget(providerID: "fast_llm", modelOverride: nil),
            advanced: ModelRouteTarget(providerID: "adv_llm", modelOverride: nil),
            translation: nil
        )
        let coordinator = TranslationCoordinator(
            permissionManager: StubPermissionChecker(),
            registry: registry,
            modelTierConfigProvider: { config }
        )

        coordinator.translate("What is a closure?")
        coordinator.selectAction(.explain)
        try await Task.sleep(for: .milliseconds(60))

        XCTAssertEqual(coordinator.explainTier, .fast)
        XCTAssertEqual(coordinator.explainState, .completed(text: "fast-explain"))
        XCTAssertEqual(fastLLM.callCount, 1)

        coordinator.switchExplainTier(.advanced)
        try await Task.sleep(for: .milliseconds(60))

        XCTAssertEqual(coordinator.explainTier, .advanced)
        XCTAssertEqual(coordinator.explainState, .completed(text: "adv-explain"))
        XCTAssertEqual(advLLM.callCount, 1)

        // Switching back to fast hits session cache (0 additional calls)
        coordinator.switchExplainTier(.fast)
        XCTAssertEqual(coordinator.explainState, .completed(text: "fast-explain"))
        XCTAssertEqual(fastLLM.callCount, 1)
    }

    func testDedicatedTranslationAndConcurrentComparisonBar() async throws {
        let primary = StubRoutingProvider(id: "deepl", displayName: "DeepL", category: .traditional, configured: true, responseText: "你好世界")
        let compare = StubRoutingProvider(id: "openai", displayName: "OpenAI", category: .llm, configured: true, responseText: "世界你好")
        let registry = TranslationProviderRegistry(providers: [primary, compare])

        let config = ModelTierConfig(
            fast: nil,
            advanced: nil,
            translation: ModelRouteTarget(providerID: "deepl", modelOverride: nil)
        )
        let coordinator = TranslationCoordinator(
            permissionManager: StubPermissionChecker(),
            registry: registry,
            modelTierConfigProvider: { config }
        )

        coordinator.translate("Hello world")
        try await Task.sleep(for: .milliseconds(60))

        XCTAssertEqual(coordinator.activeSlots.map(\.id), ["deepl"])
        XCTAssertEqual(coordinator.providerStates["deepl"], .completed(text: "你好世界"))
        XCTAssertEqual(coordinator.comparisonCandidates.map(\.id), ["openai"])

        // Toggle comparison provider concurrently — primary stays completed with 1 call
        coordinator.toggleComparisonProvider(compare)
        try await Task.sleep(for: .milliseconds(60))

        XCTAssertEqual(coordinator.activeSlots.map(\.id), ["deepl", "openai"])
        XCTAssertEqual(coordinator.providerStates["openai"], .completed(text: "世界你好"))
        XCTAssertEqual(primary.callCount, 1)
        XCTAssertEqual(compare.callCount, 1)

        // Toggling again removes the comparison card cleanly
        coordinator.toggleComparisonProvider(compare)
        XCTAssertEqual(coordinator.activeSlots.map(\.id), ["deepl"])
        XCTAssertNil(coordinator.providerStates["openai"])
    }
}

@MainActor
private final class StubPermissionChecker: PermissionChecking {
    var isAccessibilityGranted: Bool { true }
    var isScreenRecordingGranted: Bool { true }
    func refresh() {}
}

private final class StubRoutingProvider: TranslationProvider, @unchecked Sendable {
    let id: String
    let displayName: String
    let category: ProviderCategory
    let configured: Bool
    let responseText: String
    private(set) var callCount = 0

    init(
        id: String,
        displayName: String,
        category: ProviderCategory,
        configured: Bool,
        responseText: String = "ok"
    ) {
        self.id = id
        self.displayName = displayName
        self.category = category
        self.configured = configured
        self.responseText = responseText
    }

    var iconSystemName: String { "sparkles" }
    var supportsStreaming: Bool { true }
    var isAvailable: Bool { true }
    @MainActor var isConfigured: Bool { configured }

    func translateStream(
        _ text: String,
        from sourceLang: String?,
        to targetLang: String
    ) -> AsyncThrowingStream<String, Error> {
        callCount += 1
        let output = responseText
        return AsyncThrowingStream { continuation in
            continuation.yield(output)
            continuation.finish()
        }
    }

    @MainActor func makeSettingsView() -> AnyView { AnyView(EmptyView()) }
}
