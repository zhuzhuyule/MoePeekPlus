import AppKit
import Defaults
import Foundation
import SwiftUI
import Testing
@testable import MoePeekPlus

@Suite("Phase 1.5 Module A — SmartIntentRouter & LocalMicroDataDetector")
struct SmartIntentRouterTests {
    private let defaultConfig = SmartIntentConfig(
        isEnabled: true,
        foreignLanguageThreshold: 0.80,
        useFrontmostAppContext: true,
        targetLanguage: "zh-Hans"
    )

    // MARK: - Screenshot Branches

    @Test func screenshotUnderTwoEffectiveCharsRoutesToAskWithVLMConfirm() {
        for emptySample in ["", "   \n\t ", "—", "1", "• ! ?"] {
            let decision = SmartIntentRouter.route(
                text: emptySample,
                source: .screenshot,
                config: defaultConfig
            )
            #expect(decision.recommendedSlot == .ask)
            #expect(decision.suggestVLMDirect)
            #expect(decision.effectiveCharacterCount < 2)
        }
    }

    @Test func screenshotCodeAndErrorTracesRouteToExplainErrorEvenWhenEnglish() {
        let samples = [
            "Traceback (most recent call last):\n  File \"app.py\", line 42, in main\n    raise ValueError('bad input')",
            "Fatal error: Unexpectedly found nil while unwrapping an Optional value\nMain.swift:128:15",
            "NullPointerException: Cannot invoke method on null object at line 88",
            #"{"service": "ocr-gateway", "status": 502, "retry": true}"#,
            "server:\n  host: 127.0.0.1\n  port: 8080\n  tls: false",
            "func fetchUser(id: String) async throws -> User { return try await client.get(id) }",
        ]

        for sample in samples {
            let decision = SmartIntentRouter.route(
                text: sample,
                source: .screenshot,
                config: defaultConfig
            )
            #expect(decision.isCodeOrError, "Expected code/error for: \(sample)")
            #expect(decision.recommendedSlot == .explain)
            #expect(decision.promptStyle == .explainError)
            #expect(!decision.suggestVLMDirect)
        }
    }

    @Test func screenshotForeignRatioThresholdBoundaryAndCustomThreshold() {
        // 8 English letters + 2 Chinese chars = 80% foreign
        let exactlyEighty = "abcdefgh中文"
        let atBoundary = SmartIntentRouter.route(
            text: exactlyEighty,
            source: .screenshot,
            config: SmartIntentConfig(foreignLanguageThreshold: 0.80, targetLanguage: "zh-Hans")
        )
        #expect(abs(atBoundary.foreignCharacterRatio - 0.80) < 0.001)
        #expect(atBoundary.recommendedSlot == .translate)

        // 7 English letters + 3 Chinese chars = 70% foreign -> below 80% -> Pure OCR
        let seventyPercent = "abcdefg中文字"
        let belowDefault = SmartIntentRouter.route(
            text: seventyPercent,
            source: .screenshot,
            config: SmartIntentConfig(foreignLanguageThreshold: 0.80, targetLanguage: "zh-Hans")
        )
        #expect(abs(belowDefault.foreignCharacterRatio - 0.70) < 0.001)
        #expect(belowDefault.recommendedSlot == .pureOCR)

        // Lower threshold to 65% -> same 70% text routes to Translate
        let lowered = SmartIntentRouter.route(
            text: seventyPercent,
            source: .screenshot,
            config: SmartIntentConfig(foreignLanguageThreshold: 0.65, targetLanguage: "zh-Hans")
        )
        #expect(lowered.recommendedSlot == .translate)

        // Pure Chinese screenshot -> Pure OCR (never wastes a translate request)
        let chineseScreenshot = SmartIntentRouter.route(
            text: "这是一段全中文的界面截图文字，不需要自动翻译。",
            source: .screenshot,
            config: defaultConfig
        )
        #expect(chineseScreenshot.recommendedSlot == .pureOCR)
        #expect(chineseScreenshot.foreignCharacterRatio < 0.05)
    }

    // MARK: - Selection Branches

    @Test func selectionForeignDictionaryVsFullTranslation() {
        // 1–2 foreign words -> concise dictionary prompt
        let singleWord = SmartIntentRouter.route(
            text: "ephemeral",
            source: .selection,
            config: defaultConfig
        )
        #expect(singleWord.recommendedSlot == .translate)
        #expect(singleWord.promptStyle == .conciseDictionary)

        let twoWords = SmartIntentRouter.route(
            text: "graceful degradation",
            source: .selection,
            config: defaultConfig
        )
        #expect(twoWords.recommendedSlot == .translate)
        #expect(twoWords.promptStyle == .conciseDictionary)

        // Multi-word sentence -> standard translation
        let sentence = SmartIntentRouter.route(
            text: "Swift concurrency enforces strict data-race safety at compile time.",
            source: .selection,
            config: defaultConfig
        )
        #expect(sentence.recommendedSlot == .translate)
        #expect(sentence.promptStyle == .standard)
    }

    @Test func selectionTargetLanguageShortExplainVsLongSummary() {
        let shortChinese = SmartIntentRouter.route(
            text: "什么是零拷贝技术？",
            source: .selection,
            config: defaultConfig
        )
        #expect(shortChinese.recommendedSlot == .explain)
        #expect(shortChinese.promptStyle == .standard)

        let longChinese = String(repeating: "在现代分布式系统中，服务降级与熔断机制用于保护核心链路免受级联故障影响。", count: 6)
        let longDecision = SmartIntentRouter.route(
            text: longChinese,
            source: .selection,
            config: defaultConfig
        )
        #expect(longDecision.effectiveCharacterCount > 150)
        #expect(longDecision.recommendedSlot == .explain)
        #expect(longDecision.promptStyle == .keyPointsSummary)
    }

    // MARK: - Frontmost App Context Fine-Tuning

    @Test func frontmostAppContextTunesDeveloperAndReaderApps() {
        // Code identifier in Xcode / Cursor / JetBrains -> Explain
        for devBundle in [
            "com.apple.dt.Xcode",
            "com.apple.Terminal",
            "com.microsoft.VSCode",
            "com.todesktop.230313mzl4w4u92",
            "com.jetbrains.intellij",
        ] {
            let decision = SmartIntentRouter.route(
                text: "NSWorkspace.shared",
                source: .selection,
                config: defaultConfig,
                frontmostBundleID: devBundle
            )
            #expect(decision.appCategory == .developer)
            #expect(decision.recommendedSlot == .explain)
        }

        // Borderline 75% foreign text: Reader (Safari/Preview) lowers threshold -> Translate
        let borderlineText = "abcdefghijklmno中文测试字" // 15 Latin / 20 total = 75%
        let readerDecision = SmartIntentRouter.route(
            text: borderlineText,
            source: .selection,
            config: SmartIntentConfig(foreignLanguageThreshold: 0.80, useFrontmostAppContext: true, targetLanguage: "zh-Hans"),
            frontmostBundleID: "com.apple.Safari"
        )
        #expect(readerDecision.appCategory == .reader)
        #expect(readerDecision.recommendedSlot == .translate)

        // When frontmost app context toggle is disabled -> category is neutral and 75% < 80% -> Explain
        let neutralDecision = SmartIntentRouter.route(
            text: borderlineText,
            source: .selection,
            config: SmartIntentConfig(foreignLanguageThreshold: 0.80, useFrontmostAppContext: false, targetLanguage: "zh-Hans"),
            frontmostBundleID: "com.apple.Safari"
        )
        #expect(neutralDecision.appCategory == .neutral)
        #expect(neutralDecision.recommendedSlot == .explain)
    }

    @Test func smartModeDisabledFallsBackSmoothly() {
        let disabledConfig = SmartIntentConfig(isEnabled: false)
        let screenshotDecision = SmartIntentRouter.route(
            text: "Hello world from an English screenshot",
            source: .screenshot,
            config: disabledConfig
        )
        #expect(screenshotDecision.recommendedSlot == .pureOCR)

        let selectionDecision = SmartIntentRouter.route(
            text: "一段中文划词内容",
            source: .selection,
            config: disabledConfig
        )
        #expect(selectionDecision.recommendedSlot == .translate)
    }

    // MARK: - Local Micro-Data Detector

    @Test func detectsUnixTimestampsInBeijingTime() {
        // 1700000000 -> 2023-11-15 06:13:20 CST (UTC+8)
        let itemsSec = LocalMicroDataDetector.detect(in: "event_ts=1700000000")
        #expect(itemsSec.contains(.unixTimestamp(
            raw: "1700000000",
            formattedBeijingTime: "2023-11-15 06:13:20 CST",
            isMilliseconds: false
        )))

        // 1700000000000 (13-digit ms) -> 2023-11-15 06:13:20 CST
        let itemsMs = LocalMicroDataDetector.detect(in: "createdAt: 1700000000000")
        #expect(itemsMs.contains(.unixTimestamp(
            raw: "1700000000000",
            formattedBeijingTime: "2023-11-15 06:13:20 CST",
            isMilliseconds: true
        )))
    }

    @Test func detectsHexColorsURLsAndFilePaths() {
        let hexItems = LocalMicroDataDetector.detect(in: "Accent #2563EB and short #0f8")
        #expect(hexItems.contains(.hexColor(raw: "#2563EB", normalizedHex: "#2563EB", red: 37, green: 99, blue: 235)))
        #expect(hexItems.contains(.hexColor(raw: "#0f8", normalizedHex: "#00FF88", red: 0, green: 255, blue: 136)))

        let urlItems = LocalMicroDataDetector.detect(in: "Docs: https://ocr.example.com/v1/ocr, check it!")
        #expect(urlItems.contains(.url(raw: "https://ocr.example.com/v1/ocr", normalizedURL: "https://ocr.example.com/v1/ocr")))

        let pathItems = LocalMicroDataDetector.detect(in: "Log saved at /Users/zac/logs/app.log and ~/Library/Preferences/test.plist")
        #expect(pathItems.contains(where: {
            if case let .filePath(raw, _) = $0 { return raw == "/Users/zac/logs/app.log" }
            return false
        }))
        #expect(pathItems.contains(where: {
            if case let .filePath(raw, expanded) = $0 {
                return raw == "~/Library/Preferences/test.plist" && !expanded.hasPrefix("~")
            }
            return false
        }))
    }

    // MARK: - Coordinator Smart OCR Integration

    @MainActor
    @Test func smartOCRRoutesChartToAskVLMConfirmWithoutUnwantedLLMCalls() async {
        let provider = SmartTestLLMProvider()
        let registry = TranslationProviderRegistry(
            providers: [provider],
            enabledProviderIDs: { [provider.id] },
            providerOrder: { [provider.id] },
            onDemandProviderIDs: { [] }
        )
        let screenshot = CapturedScreenshot.fromJPEGData(Data([0xFF, 0xD8, 0xFF, 0xD9]), pixelWidth: 400, pixelHeight: 300)
        let coordinator = TranslationCoordinator(
            permissionManager: SmartTestPermissions(),
            registry: registry,
            captureScreenshot: { screenshot },
            ocrProvider: SmartStubOCRProvider(text: ""),
            frontmostBundleIDProvider: { "com.apple.Safari" }
        )

        let outcome = await coordinator.performSmartOCR(
            silentCopyPreferred: false,
            applySmartRouting: true,
            config: defaultConfig
        )
        #expect(outcome == .presentEmptyImageGuide)
        #expect(coordinator.activeAction == .ask)
        #expect(coordinator.smartDecision?.suggestVLMDirect == true)
        #expect(provider.callCount == 0)
    }
}

@MainActor
private final class SmartTestPermissions: PermissionChecking {
    let isAccessibilityGranted = true
    let isScreenRecordingGranted = true
}

private struct SmartStubOCRProvider: OCRProvider {
    let engineKind: OCREngineKind = .appleVision
    let text: String
    func recognize(screenshot: CapturedScreenshot) async throws -> OCRResult {
        OCRResult(text: text, engine: .appleVision, durationMs: 12)
    }
}

private final class SmartTestLLMProvider: TranslationProvider, @unchecked Sendable {
    let id = "smart-test-llm"
    let displayName = "Smart Test LLM"
    let iconSystemName = "brain"
    var category: ProviderCategory { .llm }
    let supportsStreaming = true
    let isAvailable = true
    @MainActor var isConfigured: Bool { true }
    private(set) var callCount = 0

    func translateStream(_ text: String, from sourceLang: String?, to targetLang: String) -> AsyncThrowingStream<String, Error> {
        callCount += 1
        return AsyncThrowingStream { continuation in
            continuation.yield("ok")
            continuation.finish()
        }
    }

    @MainActor func makeSettingsView() -> AnyView { AnyView(EmptyView()) }
}
