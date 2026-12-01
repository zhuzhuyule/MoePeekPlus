import AppKit
import CoreGraphics
import Defaults
import Foundation
import SwiftUI
import Testing
@testable import MoePeekPlus

@Suite(.serialized)
@MainActor
struct Phase1ActionAndOCRTests {

    // MARK: - Session Cache & Explain / Ask Lifecycle (AC-P1-03)

    @Test func sessionCacheReturns0msHitAcrossSlotSwitchesAndClearsOnDismiss() async throws {
        let provider = CountingMockLLMProvider(id: "mock-llm", displayName: "MockGPT", model: "gpt-4o", response: "Mock explanation")
        let coordinator = makeCoordinator(providers: [provider])

        coordinator.translate("Hello world")
        try await waitUntil { coordinator.allFinished }
        let translateCalls = provider.callCount

        coordinator.selectAction(.explain)
        try await waitUntil { !coordinator.explainState.isStreaming && coordinator.explainState != .idle }
        #expect(coordinator.explainState == .completed(text: "Mock explanation"))
        #expect(provider.callCount == translateCalls + 1)

        // Switch away to Translate and back to Explain -> 0ms cache hit, NO extra network call!
        coordinator.selectAction(.translate)
        coordinator.selectAction(.explain)
        #expect(coordinator.explainState == .completed(text: "Mock explanation"))
        #expect(provider.callCount == translateCalls + 1)
        #expect(coordinator.sessionCache.count == 1)

        // Ephemeral Ask turn
        coordinator.selectAction(.ask)
        try await waitUntil { !coordinator.askSummaryState.isStreaming && coordinator.askSummaryState != .idle }
        coordinator.submitAskFollowUp("详细说说？")
        try await waitUntil { !coordinator.isActionStreaming }
        #expect(coordinator.askTurns.count == 1)

        // Dismiss destroys cache, turns, pin state, and resets active action
        coordinator.isPinned = true
        coordinator.dismiss()
        #expect(coordinator.sessionCache.isEmpty)
        #expect(coordinator.askTurns.isEmpty)
        #expect(coordinator.explainState == .idle)
        #expect(coordinator.askSummaryState == .idle)
        #expect(!coordinator.isPinned)
        #expect(coordinator.activeAction == .translate)
    }

    @Test func erroredStreamDoesNotPolluteSessionCache() async throws {
        let failingProvider = CountingMockLLMProvider(
            id: "failing-llm",
            displayName: "FailLLM",
            model: "gpt-4o",
            errorToThrow: TranslationError.apiError(statusCode: 500, message: "Server error")
        )
        let coordinator = makeCoordinator(providers: [failingProvider])

        coordinator.translate("Some text")
        coordinator.selectAction(.explain)
        try await waitUntil { !coordinator.explainState.isStreaming && coordinator.explainState != .idle }

        if case .error = coordinator.explainState {
            // Expected
        } else {
            Issue.record("Expected explainState to be .error")
        }
        #expect(coordinator.sessionCache.isEmpty)
    }

    // MARK: - Screenshot Compression, Apple Vision Empty Image & Memory Release (AC-P1-04 & AC-P1-06)

    @Test func capturedScreenshotCompressesLongEdgeTo2048AndHashesDeterministically() throws {
        let largeImage = try makeSolidCGImage(width: 3000, height: 1500)
        let first = try CapturedScreenshot.from(cgImage: largeImage)
        let second = try CapturedScreenshot.from(cgImage: largeImage)

        #expect(first.pixelWidth == 2048)
        #expect(first.pixelHeight == 1024)
        #expect(!first.jpegData.isEmpty)
        #expect(first.imageHash == second.imageHash)
        #expect(first.dimensionsLabel == "2048 × 1024")
    }

    @Test func appleVisionOCRReturnsEmptyStringWithoutErrorForBlankImage() async throws {
        let blankImage = try makeSolidCGImage(width: 240, height: 160)
        let screenshot = try CapturedScreenshot.from(cgImage: blankImage)
        let provider = AppleVisionOCRProvider()

        let result = try await provider.recognize(screenshot: screenshot)
        #expect(result.engine == .appleVision)
        #expect(result.isEmpty)
        #expect(result.text.isEmpty)
        #expect(result.durationMs >= 1)
    }

    // MARK: - VLM Multimodal Payload & Non-Vision Pre-Flight Guard (AC-P1-05)

    @Test func openAIAndAnthropicBuildMultimodalImageRequestsWithVLMTimeout() throws {
        let sampleImageData = Data([0xFF, 0xD8, 0xFF, 0xE0, 0x01, 0x02])

        let openAI = OpenAICompatibleProvider(
            id: "test-openai-vlm",
            displayName: "TestOpenAI",
            defaultBaseURL: "https://api.example.com/v1",
            defaultModel: "gpt-4o"
        )
        Defaults[openAI.apiKeyKey] = "sk-test-key"
        defer { OpenAICompatibleProvider.cleanupDefaults(for: openAI.id) }

        let openAIRequest = try TranslationRequestContext.$systemPromptOverride.withValue("VLM SYS") {
            try TranslationRequestContext.$userPromptOverride.withValue("Describe chart") {
                try TranslationRequestContext.$imagePayload.withValue(sampleImageData) {
                    try openAI.buildRequest(text: "ignored", sourceLang: nil, targetLang: "zh-Hans", model: "gpt-4o")
                }
            }
        }
        #expect(openAIRequest.timeoutInterval == 45)
        let openAIBody = try JSONSerialization.jsonObject(with: try #require(openAIRequest.httpBody)) as? [String: Any]
        let openAIMessages = try #require(openAIBody?["messages"] as? [[String: Any]])
        let userContent = try #require(openAIMessages.last?["content"] as? [[String: Any]])
        #expect(userContent.count == 2)
        #expect(userContent[0]["type"] as? String == "text")
        #expect(userContent[1]["type"] as? String == "image_url")
        let imageURLObj = try #require(userContent[1]["image_url"] as? [String: String])
        #expect(imageURLObj["url"]?.hasPrefix("data:image/jpeg;base64,") == true)

        let anthropic = AnthropicProvider()
        let prevAntKey = Defaults[anthropic.apiKeyKey]
        Defaults[anthropic.apiKeyKey] = "sk-ant-test"
        defer { Defaults[anthropic.apiKeyKey] = prevAntKey }

        let antRequest = try TranslationRequestContext.$systemPromptOverride.withValue("VLM SYS") {
            try TranslationRequestContext.$userPromptOverride.withValue("Describe chart") {
                try TranslationRequestContext.$imagePayload.withValue(sampleImageData) {
                    try anthropic.buildRequest(text: "ignored", sourceLang: nil, targetLang: "zh-Hans", model: "claude-sonnet-4-5-20250929")
                }
            }
        }
        #expect(antRequest.timeoutInterval == 45)
        let antBody = try JSONSerialization.jsonObject(with: try #require(antRequest.httpBody)) as? [String: Any]
        let antMessages = try #require(antBody?["messages"] as? [[String: Any]])
        let antContent = try #require(antMessages.first?["content"] as? [[String: Any]])
        #expect(antContent.count == 2)
        #expect(antContent[0]["type"] as? String == "image")
        #expect(antContent[1]["type"] as? String == "text")
    }

    @Test func nonVisionModelGuardBlocksNetworkWithZeroCallsAndSupportsSwitchToVisionModel() async throws {
        #expect(!VisionCapabilityChecker.heuristicSupportsVision(modelID: "deepseek-chat"))
        #expect(!VisionCapabilityChecker.heuristicSupportsVision(modelID: "deepseek-r1"))
        #expect(!VisionCapabilityChecker.heuristicSupportsVision(modelID: "glm-4-flash"))
        #expect(VisionCapabilityChecker.heuristicSupportsVision(modelID: "gpt-4o"))
        #expect(VisionCapabilityChecker.heuristicSupportsVision(modelID: "claude-sonnet-4-5-20250929"))
        #expect(VisionCapabilityChecker.heuristicSupportsVision(modelID: "qwen2.5-vl-72b"))

        let textOnlyProvider = CountingMockLLMProvider(id: "deepseek", displayName: "DeepSeek", model: "deepseek-chat", response: "Should never run")
        let visionProvider = CountingMockLLMProvider(id: "openai", displayName: "OpenAI", model: "gpt-4o", response: "Chart summary")

        let screenshot = CapturedScreenshot.fromJPEGData(Data([0xFF, 0xD8, 0xFF, 0xD9]), pixelWidth: 800, pixelHeight: 600)
        let coordinator = makeCoordinator(
            providers: [textOnlyProvider, visionProvider],
            enabledIDs: ["deepseek"],
            captureScreenshot: { screenshot },
            ocrProvider: StubOCRProvider(result: OCRResult(text: "Revenue Q4", engine: .appleVision, durationMs: 42))
        )

        let outcome = await coordinator.performPureOCR(silentCopyPreferred: false)
        #expect(outcome == .presentPopup)

        // Phase 4 Vision decoupling:
        // (1) When only a non-vision provider is configured, VLM Direct triggers VisionGuard with 0 requests.
        let textOnlyCoordinator = makeCoordinator(
            providers: [textOnlyProvider],
            enabledIDs: ["deepseek"],
            captureScreenshot: { screenshot },
            ocrProvider: StubOCRProvider(result: OCRResult(text: "Revenue Q4", engine: .appleVision, durationMs: 42))
        )
        _ = await textOnlyCoordinator.performPureOCR(silentCopyPreferred: false)
        textOnlyCoordinator.handoffFromPureOCR(to: .ask, forceVLMDirect: true)
        #expect(textOnlyProvider.callCount == 0)
        let lonelyGuard = try #require(textOnlyCoordinator.visionGuardState)
        #expect(lonelyGuard.currentModelID == "deepseek-chat")
        #expect(lonelyGuard.hasOCRText)

        // (2) When a non-vision provider is explicitly overridden for Ask VLM Direct while a vision provider exists,
        //     VisionGuard blocks network with 0 calls and offers 1-click switch to the vision provider.
        coordinator.selectVisionProvider(id: "deepseek")
        coordinator.handoffFromPureOCR(to: .ask, forceVLMDirect: true)
        #expect(textOnlyProvider.callCount == 0)
        #expect(visionProvider.callCount == 0)
        let guardState = try #require(coordinator.visionGuardState)
        #expect(guardState.currentModelID == "deepseek-chat")
        #expect(guardState.hasOCRText)
        #expect(guardState.availableVisionProviders.contains(where: { $0.providerID == "openai" }))

        // 1-click switch to configured Vision provider executes VLM with imagePayload attached
        coordinator.selectVisionProvider(id: "openai")
        try await waitUntil { !coordinator.askSummaryState.isStreaming && coordinator.askSummaryState != .idle }
        #expect(textOnlyProvider.callCount == 0)
        #expect(visionProvider.callCount == 1)
        #expect(visionProvider.lastImagePayload == screenshot.jpegData)
        #expect(coordinator.visionGuardState == nil)
        #expect(coordinator.askSummaryState == .completed(text: "Chart summary"))
    }

    // MARK: - Pure OCR Flow, Silent Copy, Empty Image Guide & Selection Handoff (AC-P1-06 & AC-P1-07)

    @Test func pureOCRPopupsWithoutAutoTranslatingAndReleasesScreenshotOnDismiss() async throws {
        let provider = CountingMockLLMProvider(id: "openai", displayName: "OpenAI", model: "gpt-4o", response: "translated")
        let screenshot = CapturedScreenshot.fromJPEGData(Data([0x01, 0x02, 0x03]), pixelWidth: 640, pixelHeight: 400)
        let coordinator = makeCoordinator(
            providers: [provider],
            captureScreenshot: { screenshot },
            ocrProvider: StubOCRProvider(result: OCRResult(text: "Line 1\nLine 2", engine: .appleVision, durationMs: 88))
        )

        let outcome = await coordinator.performPureOCR(silentCopyPreferred: false)
        #expect(outcome == .presentPopup)
        #expect(coordinator.activeAction == .pureOCR)
        #expect(coordinator.sourceText == "Line 1\nLine 2")
        #expect(coordinator.capturedScreenshot == screenshot)
        #expect(coordinator.ocrResult?.durationMs == 88)
        #expect(provider.callCount == 0) // Never auto-translates!

        // Selection-prioritized handoff preserves screenshot in memory
        coordinator.pureOCRSelectedText = "Line 2"
        coordinator.handoffFromPureOCR(to: .explain)
        try await waitUntil { !coordinator.explainState.isStreaming && coordinator.explainState != .idle }
        #expect(coordinator.activeAction == .explain)
        #expect(coordinator.sourceText == "Line 2")
        #expect(coordinator.capturedScreenshot == screenshot)

        // Dismiss releases screenshot immediately
        coordinator.dismiss()
        #expect(coordinator.capturedScreenshot == nil)
        #expect(coordinator.ocrResult == nil)
    }

    @Test func pureOCRSilentCopyReleasesScreenshotAndEmptyImageDowngradesToGuide() async throws {
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        let screenshot = CapturedScreenshot.fromJPEGData(Data([0xAA, 0xBB]), pixelWidth: 500, pixelHeight: 300)

        // Case 1: Silent copy enabled + non-empty text -> copies to pasteboard, no popup, releases image
        let silentCoordinator = makeCoordinator(
            providers: [],
            captureScreenshot: { screenshot },
            ocrProvider: StubOCRProvider(result: OCRResult(text: "Extracted OCR", engine: .appleVision, durationMs: 30)),
            pasteboard: pasteboard
        )
        let silentOutcome = await silentCoordinator.performPureOCR(silentCopyPreferred: true)
        #expect(silentOutcome == .silentCopied(characterCount: 13))
        #expect(silentCoordinator.phase == .idle)
        #expect(silentCoordinator.capturedScreenshot == nil)
        #expect(pasteboard.string(forType: .string) == "Extracted OCR")

        // Case 2: Silent copy enabled + empty image -> NEVER silent-drops or red-errors; downgrades to OCR_IMAGE_ONLY guide!
        let emptyCoordinator = makeCoordinator(
            providers: [],
            captureScreenshot: { screenshot },
            ocrProvider: StubOCRProvider(result: OCRResult(text: "", engine: .appleVision, durationMs: 25)),
            pasteboard: pasteboard
        )
        let emptyOutcome = await emptyCoordinator.performPureOCR(silentCopyPreferred: true)
        #expect(emptyOutcome == .presentEmptyImageGuide)
        #expect(emptyCoordinator.phase == .active)
        #expect(emptyCoordinator.activeAction == .pureOCR)
        #expect(emptyCoordinator.globalError == nil)
        #expect(emptyCoordinator.capturedScreenshot == screenshot)
        #expect(emptyCoordinator.askInputMode == .vlmDirect)
    }

    // MARK: - Conflict-Free Shortcuts & Layered Esc (AC-P1-03 & AC-P1-06)

    @Test func conflictFreeShortcutMatching() {
        // ⌘1~⌘4 -> 4 action slots
        #expect(PopupPanelShortcut.match(keyCode: 18, charactersIgnoringModifiers: "1", modifiers: .command, hasActiveTextSelection: false) == .selectSlot(.translate))
        #expect(PopupPanelShortcut.match(keyCode: 19, charactersIgnoringModifiers: "2", modifiers: .command, hasActiveTextSelection: false) == .selectSlot(.explain))
        #expect(PopupPanelShortcut.match(keyCode: 20, charactersIgnoringModifiers: "3", modifiers: .command, hasActiveTextSelection: false) == .selectSlot(.ask))
        #expect(PopupPanelShortcut.match(keyCode: 21, charactersIgnoringModifiers: "4", modifiers: .command, hasActiveTextSelection: false) == .selectSlot(.pureOCR))

        // ⌘⇧1~⌘⇧9 -> provider card copy (even when Shift shifts "1" to "!")
        #expect(PopupPanelShortcut.match(keyCode: 18, charactersIgnoringModifiers: "!", modifiers: [.command, .shift], hasActiveTextSelection: false) == .copyProviderCard(0))
        #expect(PopupPanelShortcut.match(keyCode: 25, charactersIgnoringModifiers: "(", modifiers: [.command, .shift], hasActiveTextSelection: false) == .copyProviderCard(8))

        // ⌘C respects native text selection
        #expect(PopupPanelShortcut.match(keyCode: 8, charactersIgnoringModifiers: "c", modifiers: .command, hasActiveTextSelection: true) == nil)
        #expect(PopupPanelShortcut.match(keyCode: 8, charactersIgnoringModifiers: "c", modifiers: .command, hasActiveTextSelection: false) == .quickCopy)

        // ⌘⇧C, ⌘⇧N, ⌘↵, ⌘P, ⌘E
        #expect(PopupPanelShortcut.match(keyCode: 8, charactersIgnoringModifiers: "C", modifiers: [.command, .shift], hasActiveTextSelection: true) == .copyFullResult)
        #expect(PopupPanelShortcut.match(keyCode: 45, charactersIgnoringModifiers: "N", modifiers: [.command, .shift], hasActiveTextSelection: false) == .copyCleanedResult)
        #expect(PopupPanelShortcut.match(keyCode: 36, charactersIgnoringModifiers: "\r", modifiers: .command, hasActiveTextSelection: false) == .copyAndClose)
        #expect(PopupPanelShortcut.match(keyCode: 35, charactersIgnoringModifiers: "p", modifiers: .command, hasActiveTextSelection: false) == .togglePin)
        #expect(PopupPanelShortcut.match(keyCode: 14, charactersIgnoringModifiers: "e", modifiers: .command, hasActiveTextSelection: false) == .toggleSourceCollapsed)

        // IME marked text suppresses interception
        #expect(PopupPanelShortcut.match(keyCode: 36, charactersIgnoringModifiers: "\r", modifiers: .command, hasActiveTextSelection: false, hasMarkedText: true) == nil)
    }

    @Test func layeredEscapeClosesPopoverFirstThenMainPanel() {
        let panel = PopupPanel(contentRect: NSRect(x: 0, y: 0, width: 420, height: 320))
        defer { panel.orderOut(nil) }

        var popoverOpen = true
        var panelDismissed = false
        let monitor = PopupDismissMonitor(
            panel: panel,
            isPinned: { true },
            onEscape: {
                if popoverOpen {
                    popoverOpen = false
                    return true
                }
                return false
            },
            onDismiss: {
                panelDismissed = true
            }
        )

        // 1st Esc closes popover only
        monitor.handleEscapeKey()
        #expect(!popoverOpen)
        #expect(!panelDismissed)

        // 2nd Esc closes panel even when pinned
        monitor.handleEscapeKey()
        #expect(panelDismissed)
    }

    // MARK: - Helpers

    private func makeCoordinator(
        providers: [any TranslationProvider],
        enabledIDs: Set<String>? = nil,
        captureScreenshot: @escaping @MainActor () async throws -> CapturedScreenshot = {
            CapturedScreenshot.fromJPEGData(Data([0xFF, 0xD8, 0xFF, 0xD9]), pixelWidth: 320, pixelHeight: 200)
        },
        ocrProvider: any OCRProvider = StubOCRProvider(result: OCRResult(text: "OCR", engine: .appleVision, durationMs: 10)),
        pasteboard: NSPasteboard = .withUniqueName()
    ) -> TranslationCoordinator {
        let ids = enabledIDs ?? Set(providers.map(\.id))
        let registry = TranslationProviderRegistry(
            providers: providers,
            enabledProviderIDs: { ids },
            providerOrder: { providers.map(\.id) },
            onDemandProviderIDs: { [] }
        )
        return TranslationCoordinator(
            permissionManager: Phase1MockPermissions(),
            registry: registry,
            captureScreenshot: captureScreenshot,
            ocrProvider: ocrProvider,
            ocrPasteboard: pasteboard
        )
    }

    private func waitUntil(timeoutMs: Int = 2000, condition: () -> Bool) async throws {
        let steps = max(1, timeoutMs / 10)
        for _ in 0..<steps {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    private func makeSolidCGImage(width: Int, height: Int) throws -> CGImage {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            throw OCRError.captureReadFailed
        }
        ctx.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        guard let image = ctx.makeImage() else { throw OCRError.captureReadFailed }
        return image
    }
}

@MainActor
private final class Phase1MockPermissions: PermissionChecking {
    let isAccessibilityGranted = true
    let isScreenRecordingGranted = true
}

private struct StubOCRProvider: OCRProvider {
    let engineKind: OCREngineKind = .appleVision
    let result: OCRResult

    func recognize(screenshot: CapturedScreenshot) async throws -> OCRResult {
        result
    }
}

private final class CountingMockLLMProvider: ParallelModelProvider, @unchecked Sendable {
    let id: String
    let displayName: String
    let iconSystemName = "brain"
    let supportsStreaming = true
    let isAvailable = true
    let modelKey: Defaults.Key<String>
    let enabledModelsKey: Defaults.Key<Set<String>>

    private let response: String
    private let errorToThrow: Error?
    private(set) var callCount = 0
    private(set) var lastImagePayload: Data?

    init(
        id: String,
        displayName: String,
        model: String,
        response: String = "ok",
        errorToThrow: Error? = nil
    ) {
        self.id = id
        self.displayName = displayName
        self.modelKey = Defaults.Key<String>("test_phase1_model_\(id)_\(UUID().uuidString)", default: model)
        self.enabledModelsKey = Defaults.Key<Set<String>>("test_phase1_enabled_\(id)_\(UUID().uuidString)", default: [])
        self.response = response
        self.errorToThrow = errorToThrow
    }

    @MainActor var isConfigured: Bool { true }

    func translateStream(
        _ text: String,
        from sourceLang: String?,
        to targetLang: String
    ) -> AsyncThrowingStream<String, Error> {
        translateStream(text, from: sourceLang, to: targetLang, model: Defaults[modelKey])
    }

    func translateStream(
        _ text: String,
        from sourceLang: String?,
        to targetLang: String,
        model: String
    ) -> AsyncThrowingStream<String, Error> {
        callCount += 1
        lastImagePayload = TranslationRequestContext.imagePayload
        let responseText = response
        let err = errorToThrow
        return AsyncThrowingStream { continuation in
            if let err {
                continuation.finish(throwing: err)
            } else {
                continuation.yield(responseText)
                continuation.finish()
            }
        }
    }

    @MainActor func makeSettingsView() -> AnyView { AnyView(EmptyView()) }
}
