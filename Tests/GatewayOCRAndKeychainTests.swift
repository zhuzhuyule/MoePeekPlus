import AppKit
import Foundation
import SwiftUI
@testable import MoePeekPlus
import XCTest

@MainActor
final class GatewayOCRAndKeychainTests: XCTestCase {
    private var isolatedDefaultsSuiteName: String!
    private var isolatedDefaults: UserDefaults!

    override func setUp() async throws {
        try await super.setUp()
        isolatedDefaultsSuiteName = "com.zac.MoePeekPlus.tests.\(UUID().uuidString)"
        isolatedDefaults = UserDefaults(suiteName: isolatedDefaultsSuiteName)!
        MockOCRURLProtocol.reset()
    }

    override func tearDown() async throws {
        MockOCRURLProtocol.reset()
        if let suite = isolatedDefaultsSuiteName {
            UserDefaults.standard.removePersistentDomain(forName: suite)
        }
        try await super.tearDown()
    }

    private func makeMockSession() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockOCRURLProtocol.self]
        return URLSession(configuration: config)
    }

    private func sampleScreenshot() -> CapturedScreenshot {
        let fakeJPEG = Data([0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10, 0x4A, 0x46, 0x49, 0x46, 0xFF, 0xD9])
        return CapturedScreenshot.fromJPEGData(fakeJPEG, pixelWidth: 320, pixelHeight: 180)
    }

    // MARK: - HQ-89 Gateway OCR & Fallback

    func testGatewayOCRBuildsMultipartWithTokenAndParsesMultipleFormats() async throws {
        let screenshot = sampleScreenshot()
        let session = makeMockSession()
        let testEndpoint = "https://ocr.example.com/v1/ocr"

        MockOCRURLProtocol.setHandler { request in
            XCTAssertEqual(request.url?.absoluteString, testEndpoint)
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertEqual(request.value(forHTTPHeaderField: "X-Gw-Token"), "gw-secret-token")
            let contentType = request.value(forHTTPHeaderField: "Content-Type") ?? ""
            XCTAssertTrue(contentType.hasPrefix("multipart/form-data; boundary="))

            let body = Self.readBody(from: request)
            let bodyString = String(decoding: body, as: UTF8.self)
            XCTAssertTrue(bodyString.contains("name=\"file\"; filename=\"screenshot.jpg\""))
            XCTAssertTrue(bodyString.contains("Content-Type: image/jpeg"))

            let response = HTTPURLResponse(
                url: request.url!,
                statusCode: 200,
                httpVersion: nil,
                headerFields: ["Content-Type": "application/json"]
            )!
            let payload = Data("{\"data\":{\"markdown\":\"# Invoice 2026\\nTotal: $99\"}}".utf8)
            return (response, payload)
        }

        let provider = GatewayOCRProvider(
            endpointURLString: testEndpoint,
            engineKind: .gatewayIndra,
            gatewayToken: "gw-secret-token",
            session: session
        )
        let result = try await provider.recognize(screenshot: screenshot)
        XCTAssertEqual(result.engine, .gatewayIndra)
        XCTAssertEqual(result.text, "# Invoice 2026\nTotal: $99")
        XCTAssertNil(result.fallbackNotice)

        // Verify resilient parser across additional payload shapes
        XCTAssertEqual(try GatewayOCRProvider.extractText(from: Data("{\"text\":\"hello\"}".utf8)), "hello")
        XCTAssertEqual(
            try GatewayOCRProvider.extractText(from: Data("{\"lines\":[{\"text\":\"A\"},{\"text\":\"B\"}]}".utf8)),
            "A\nB"
        )
        XCTAssertEqual(
            try GatewayOCRProvider.extractText(from: Data("{\"results\":[{\"text\":\"Line1\"},{\"text\":\"Line2\"}]}".utf8)),
            "Line1\nLine2"
        )
        XCTAssertEqual(
            try GatewayOCRProvider.extractText(from: Data("Plain text OCR output".utf8)),
            "Plain text OCR output"
        )
    }

    func testOCRServiceRouterAppleVisionDefaultMakesZeroNetworkCalls() async throws {
        let local = StubLocalOCRProvider(output: "local vision result")
        let networkCalled = LockedFlag()
        MockOCRURLProtocol.setHandler { request in
            networkCalled.setTrue()
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (response, Data("{\"text\":\"remote\"}".utf8))
        }

        let router = OCRServiceRouter(
            localProvider: local,
            strategyProvider: { .appleVisionOnly },
            presetProvider: { .indra },
            customURLProvider: { "" },
            tokenProvider: { "" },
            session: makeMockSession()
        )

        let result = try await router.recognize(screenshot: sampleScreenshot())
        XCTAssertFalse(networkCalled.value)
        XCTAssertEqual(result.engine, .appleVision)
        XCTAssertEqual(result.text, "local vision result")
        XCTAssertNil(result.fallbackNotice)
    }

    func testOCRServiceRouterFallsBackToAppleVisionOnHTTP500AndTimeout() async throws {
        let local = StubLocalOCRProvider(output: "fallback vision text")
        let photoEndpoint = "https://ocr.example.com/v1/ocr/photo"

        // Case 1: HTTP 500 from custom OCR gateway
        MockOCRURLProtocol.setHandler { request in
            XCTAssertEqual(request.url?.absoluteString, photoEndpoint)
            let response = HTTPURLResponse(url: request.url!, statusCode: 500, httpVersion: nil, headerFields: nil)!
            return (response, Data("upstream error".utf8))
        }

        let router500 = OCRServiceRouter(
            localProvider: local,
            strategyProvider: { .gatewayFirst },
            presetProvider: { .custom },
            customURLProvider: { photoEndpoint },
            tokenProvider: { "tok" },
            session: makeMockSession()
        )
        let res500 = try await router500.recognize(screenshot: sampleScreenshot())
        XCTAssertEqual(res500.engine, .appleVision)
        XCTAssertEqual(res500.text, "fallback vision text")
        XCTAssertNotNil(res500.fallbackNotice)
        XCTAssertTrue(res500.fallbackNotice?.contains("500") == true)

        // Case 2: Network timeout from custom HTTP endpoint
        MockOCRURLProtocol.setError(URLError(.timedOut))
        let routerTimeout = OCRServiceRouter(
            localProvider: local,
            strategyProvider: { .gatewayFirst },
            presetProvider: { .custom },
            customURLProvider: { "http://127.0.0.1:8080/v1/ocr" },
            tokenProvider: { "" },
            session: makeMockSession()
        )
        let resTimeout = try await routerTimeout.recognize(screenshot: sampleScreenshot())
        XCTAssertEqual(resTimeout.engine, .appleVision)
        XCTAssertEqual(resTimeout.text, "fallback vision text")
        XCTAssertNotNil(resTimeout.fallbackNotice)
    }

    func testGatewayOCRRejectsOversizedPayloadAndHTMLAndTriggersAppleVisionFallback() async throws {
        let local = StubLocalOCRProvider(output: "apple vision safe fallback")
        let screenshot = sampleScreenshot()

        // Case 1: Payload > 4MB throws .unreadablePayload and falls back to Apple Vision
        let oversizedData = Data(repeating: 0x41, count: GatewayOCRProvider.maxResponseBytes + 1)
        XCTAssertThrowsError(try GatewayOCRProvider.extractText(from: oversizedData)) { error in
            XCTAssertEqual(error as? GatewayOCRError, .unreadablePayload)
        }
        MockOCRURLProtocol.setHandler { request in
            let response = HTTPURLResponse(
                url: request.url!,
                statusCode: 200,
                httpVersion: nil,
                headerFields: ["Content-Type": "text/plain"]
            )!
            return (response, oversizedData)
        }
        let oversizedEndpoint = "https://ocr.example.com/v1/ocr"
        let oversizedProvider = GatewayOCRProvider(
            endpointURLString: oversizedEndpoint,
            engineKind: .gatewayCustom,
            gatewayToken: "tok",
            session: makeMockSession()
        )
        do {
            _ = try await oversizedProvider.recognize(screenshot: screenshot)
            XCTFail("Expected unreadablePayload for oversized body")
        } catch let error as GatewayOCRError {
            XCTAssertEqual(error, .unreadablePayload)
        }
        let routerOversized = OCRServiceRouter(
            localProvider: local,
            strategyProvider: { .gatewayFirst },
            presetProvider: { .custom },
            customURLProvider: { oversizedEndpoint },
            tokenProvider: { "tok" },
            session: makeMockSession()
        )
        let fallbackOversized = try await routerOversized.recognize(screenshot: screenshot)
        XCTAssertEqual(fallbackOversized.engine, .appleVision)
        XCTAssertEqual(fallbackOversized.text, "apple vision safe fallback")
        XCTAssertNotNil(fallbackOversized.fallbackNotice)

        // Case 2: Content-Type: text/html (even on HTTP 200) throws .unreadablePayload and falls back
        MockOCRURLProtocol.setHandler { request in
            let response = HTTPURLResponse(
                url: request.url!,
                statusCode: 200,
                httpVersion: nil,
                headerFields: ["Content-Type": "text/html; charset=utf-8"]
            )!
            return (response, Data("Gateway Maintenance Page".utf8))
        }
        do {
            _ = try await oversizedProvider.recognize(screenshot: screenshot)
            XCTFail("Expected unreadablePayload for text/html Content-Type")
        } catch let error as GatewayOCRError {
            XCTAssertEqual(error, .unreadablePayload)
        }
        let fallbackHTMLHeader = try await routerOversized.recognize(screenshot: screenshot)
        XCTAssertEqual(fallbackHTMLHeader.engine, .appleVision)
        XCTAssertEqual(fallbackHTMLHeader.text, "apple vision safe fallback")
        XCTAssertNotNil(fallbackHTMLHeader.fallbackNotice)

        // Case 3: <!DOCTYPE html> / <html> response body with text/plain Content-Type throws .unreadablePayload and falls back
        for htmlBody in [
            "<!DOCTYPE html><html><body>502 Bad Gateway</body></html>",
            "   \n<html><head><title>Login</title></head><body>Auth Required</body></html>",
        ] {
            XCTAssertThrowsError(try GatewayOCRProvider.extractText(from: Data(htmlBody.utf8))) { error in
                XCTAssertEqual(error as? GatewayOCRError, .unreadablePayload)
            }
            MockOCRURLProtocol.setHandler { request in
                let response = HTTPURLResponse(
                    url: request.url!,
                    statusCode: 200,
                    httpVersion: nil,
                    headerFields: ["Content-Type": "text/plain"]
                )!
                return (response, Data(htmlBody.utf8))
            }
            let fallbackHTMLBody = try await routerOversized.recognize(screenshot: screenshot)
            XCTAssertEqual(fallbackHTMLBody.engine, .appleVision)
            XCTAssertEqual(fallbackHTMLBody.text, "apple vision safe fallback")
            XCTAssertNotNil(fallbackHTMLBody.fallbackNotice)
        }
    }

    // MARK: - MED-01 KeychainSecretStore Migration & Plaintext Cleanup

    func testKeychainSecretStoreMigratesLegacyUserDefaultsAndCleansPlaintext() {
        let backend = InMemorySecretBackend()
        let store = KeychainSecretStore(
            service: "com.zac.MoePeekPlus.test",
            backend: backend,
            defaults: isolatedDefaults,
            defaultsSuiteName: isolatedDefaultsSuiteName
        )

        isolatedDefaults.set("sk-legacy-openai-123", forKey: "provider_openai_apiKey")
        isolatedDefaults.set("gw-token-abc", forKey: KeychainSecretStore.ocrGatewayTokenAccount)
        isolatedDefaults.set("sk-custom-999", forKey: "provider_custom_1_apiKey")

        store.migrateAllKnownLegacySecrets(customProviderIDs: ["custom_1"])

        // Plaintext keys MUST be removed from UserDefaults persistent domain
        let persistent = isolatedDefaults.persistentDomain(forName: isolatedDefaultsSuiteName) ?? [:]
        XCTAssertNil(persistent["provider_openai_apiKey"])
        XCTAssertNil(persistent[KeychainSecretStore.ocrGatewayTokenAccount])
        XCTAssertNil(persistent["provider_custom_1_apiKey"])

        // Secrets MUST be intact in Keychain backend
        XCTAssertEqual(store.secret(forKey: "provider_openai_apiKey"), "sk-legacy-openai-123")
        XCTAssertEqual(store.secret(forKey: KeychainSecretStore.ocrGatewayTokenAccount), "gw-token-abc")
        XCTAssertEqual(store.secret(forKey: "provider_custom_1_apiKey"), "sk-custom-999")

        // Updating and clearing secrets
        store.setSecret("sk-rotated", forKey: "provider_openai_apiKey", legacyDefaultsKey: "provider_openai_apiKey")
        XCTAssertEqual(store.secret(forKey: "provider_openai_apiKey"), "sk-rotated")
        XCTAssertNil(isolatedDefaults.persistentDomain(forName: isolatedDefaultsSuiteName)?["provider_openai_apiKey"])

        store.setSecret("   ", forKey: "provider_openai_apiKey", legacyDefaultsKey: "provider_openai_apiKey")
        XCTAssertEqual(store.secret(forKey: "provider_openai_apiKey"), "")
    }

    func testOpenAIAndAnthropicSettingsViewsPreserveKeychainSecretsOnMount() {
        let testProviderID = "openai_regression_\(UUID().uuidString.prefix(8))"
        let openAI = OpenAICompatibleProvider(
            id: testProviderID,
            displayName: "OpenAI Regression",
            defaultBaseURL: "https://api.openai.com/v1",
            defaultModel: "gpt-4o-mini"
        )
        let anthropic = AnthropicProvider()
        let previousAnthropicKey = anthropic.rawAPIKey

        defer {
            openAI.setAPIKey("")
            OpenAICompatibleProvider.cleanupDefaults(for: testProviderID)
            anthropic.setAPIKey(previousAnthropicKey)
        }

        let expectedOpenAIKey = "sk-openai-keychain-preserved-123"
        let expectedAnthropicKey = "sk-ant-keychain-preserved-456"
        openAI.setAPIKey(expectedOpenAIKey)
        anthropic.setAPIKey(expectedAnthropicKey)

        // Confirm plaintext keys are absent from UserDefaults persistent domain (Defaults.Key only
        // registers "" in the volatile registration domain, which previously caused
        // Defaults.publisher(provider.apiKeyKey) to emit "" on mount and wipe Keychain).
        if let bundleID = Bundle.main.bundleIdentifier {
            let persistent = UserDefaults.standard.persistentDomain(forName: bundleID) ?? [:]
            XCTAssertNil(persistent["provider_\(testProviderID)_apiKey"])
            XCTAssertNil(persistent["provider_anthropic_apiKey"])
        }
        XCTAssertEqual(UserDefaults.standard.string(forKey: "provider_\(testProviderID)_apiKey") ?? "", "")
        XCTAssertEqual(UserDefaults.standard.string(forKey: "provider_anthropic_apiKey") ?? "", "")

        let views: [AnyView] = [
            AnyView(OpenAIConfigFields(provider: openAI, compact: false)),
            AnyView(OpenAIConfigFields(provider: openAI, compact: true)),
            AnyView(AnthropicSettingsView())
        ]

        // Mount offscreen without ordering any window on screen (zero desktop interference).
        var offscreenWindows: [NSWindow] = []
        for view in views {
            let hosting = NSHostingView(rootView: view)
            hosting.frame = NSRect(x: 0, y: 0, width: 520, height: 420)
            let window = NSWindow(
                contentRect: NSRect(x: -10000, y: -10000, width: 520, height: 420),
                styleMask: [.titled],
                backing: .buffered,
                defer: true
            )
            window.isReleasedWhenClosed = false
            window.contentView = hosting
            hosting.layoutSubtreeIfNeeded()
            offscreenWindows.append(window)
        }

        RunLoop.main.run(until: Date().addingTimeInterval(0.08))
        for window in offscreenWindows {
            window.contentView?.layoutSubtreeIfNeeded()
        }
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        offscreenWindows.removeAll()

        XCTAssertEqual(openAI.rawAPIKey, expectedOpenAIKey, "OpenAIConfigFields must not wipe Keychain API key on mount")
        XCTAssertEqual(anthropic.rawAPIKey, expectedAnthropicKey, "AnthropicSettingsView must not wipe Keychain API key on mount")
        if let bundleID = Bundle.main.bundleIdentifier {
            let persistent = UserDefaults.standard.persistentDomain(forName: bundleID) ?? [:]
            XCTAssertNil(persistent["provider_\(testProviderID)_apiKey"])
            XCTAssertNil(persistent["provider_anthropic_apiKey"])
        }
        XCTAssertEqual(UserDefaults.standard.string(forKey: "provider_\(testProviderID)_apiKey") ?? "", "")
        XCTAssertEqual(UserDefaults.standard.string(forKey: "provider_anthropic_apiKey") ?? "", "")
    }

    func testTraditionalProviderSettingsViewsPreserveKeychainSecretsOnMount() {
        let deepL = DeepLProvider()
        let deepLX = DeepLXProvider()
        let baidu = BaiduTranslateProvider()
        let caiyun = CaiyunProvider()
        let niuTrans = NiuTransProvider()

        let previousDeepL = deepL.rawAPIKey
        let previousDeepLX = deepLX.rawAuthToken
        let previousBaidu = baidu.rawSecretKey
        let previousCaiyun = caiyun.rawToken
        let previousNiuTrans = niuTrans.rawAPIKey

        defer {
            deepL.setAPIKey(previousDeepL)
            deepLX.setAuthToken(previousDeepLX)
            baidu.setSecretKey(previousBaidu)
            caiyun.setToken(previousCaiyun)
            niuTrans.setAPIKey(previousNiuTrans)
        }

        deepL.setAPIKey("deepl-secret:fx")
        deepLX.setAuthToken("deeplx-bearer-token")
        baidu.setSecretKey("baidu-secret-key")
        caiyun.setToken("caiyun-secret-token")
        niuTrans.setAPIKey("niutrans-secret-key")

        let views: [AnyView] = [
            deepL.makeSettingsView(),
            deepLX.makeSettingsView(),
            baidu.makeSettingsView(),
            caiyun.makeSettingsView(),
            niuTrans.makeSettingsView()
        ]

        var offscreenWindows: [NSWindow] = []
        for view in views {
            let hosting = NSHostingView(rootView: view)
            hosting.frame = NSRect(x: 0, y: 0, width: 520, height: 360)
            let window = NSWindow(
                contentRect: NSRect(x: -10000, y: -10000, width: 520, height: 360),
                styleMask: [.titled],
                backing: .buffered,
                defer: true
            )
            window.isReleasedWhenClosed = false
            window.contentView = hosting
            hosting.layoutSubtreeIfNeeded()
            offscreenWindows.append(window)
        }

        RunLoop.main.run(until: Date().addingTimeInterval(0.08))
        offscreenWindows.removeAll()

        XCTAssertEqual(deepL.rawAPIKey, "deepl-secret:fx")
        XCTAssertEqual(deepLX.rawAuthToken, "deeplx-bearer-token")
        XCTAssertEqual(baidu.rawSecretKey, "baidu-secret-key")
        XCTAssertEqual(caiyun.rawToken, "caiyun-secret-token")
        XCTAssertEqual(niuTrans.rawAPIKey, "niutrans-secret-key")
    }

    // MARK: - P2-01 Local VLM Detection & Multimodal Requests

    func testLocalVLMHeuristicWithOllamaTags() {
        let visionModels = [
            "qwen2.5vl:7b",
            "qwen2.5-vl:latest",
            "qwen3-vl:8b-q4_K_M",
            "qwen3.5:9b",
            "gemma3:12b-it-qat",
            "llama3.2-vision:11b",
            "moondream:latest",
            "bakllava:7b",
            "llava:13b",
            "minicpm-v:8b",
            "granite3.2-vision:2b",
            "mlx-community/Qwen2.5-VL-7B-Instruct-4bit",
        ]
        for model in visionModels {
            XCTAssertTrue(
                VisionCapabilityChecker.heuristicSupportsVision(modelID: model),
                "Expected vision support for local VLM: \(model)"
            )
        }

        let textOnlyModels = [
            "qwen2.5-coder:7b",
            "deepseek-r1:14b",
            "llama3.2:3b",
            "mistral-7b:instruct",
            "gpt-3.5-turbo",
            "o3-mini",
        ]
        for model in textOnlyModels {
            XCTAssertFalse(
                VisionCapabilityChecker.heuristicSupportsVision(modelID: model),
                "Expected text-only for: \(model)"
            )
        }
    }

    func testOllamaAndLMStudioBuildMultimodalImageRequests() throws {
        let jpeg = sampleScreenshot().jpegData
        let expectedPrefix = "data:image/jpeg;base64,\(jpeg.base64EncodedString())"

        let ollama = OllamaProvider()
        let lmStudio = LMStudioProvider()

        try TranslationRequestContext.$systemPromptOverride.withValue("Analyze screenshot") {
            try TranslationRequestContext.$userPromptOverride.withValue("What is shown?") {
                try TranslationRequestContext.$imagePayload.withValue(jpeg) {
                    let ollamaReq = try ollama.buildRequest("ignored", from: nil, to: "zh-Hans", model: "qwen2.5vl:7b")
                    let lmReq = try lmStudio.buildRequest("ignored", from: nil, to: "zh-Hans", model: "gemma3:12b")

                    for req in [ollamaReq, lmReq] {
                        let json = try XCTUnwrap(
                            JSONSerialization.jsonObject(with: try XCTUnwrap(req.httpBody)) as? [String: Any]
                        )
                        let messages = try XCTUnwrap(json["messages"] as? [[String: Any]])
                        XCTAssertEqual(messages.count, 2)
                        XCTAssertEqual(messages[0]["content"] as? String, "Analyze screenshot")
                        let parts = try XCTUnwrap(messages[1]["content"] as? [[String: Any]])
                        XCTAssertEqual(parts.count, 2)
                        XCTAssertEqual(parts[0]["type"] as? String, "text")
                        XCTAssertEqual(parts[0]["text"] as? String, "What is shown?")
                        XCTAssertEqual(parts[1]["type"] as? String, "image_url")
                        let imageURL = try XCTUnwrap(parts[1]["image_url"] as? [String: Any])
                        XCTAssertEqual(imageURL["url"] as? String, expectedPrefix)
                    }
                }
            }
        }
    }

    // MARK: - P2-02 ActionSlotBarView Zero-Clip Across 280..440pt Breakpoints

    func testActionSlotBarFitsSingleRowAcrossAllBreakpoints() {
        let widths: [CGFloat] = [280, 320, 360, 380, 384, 388, 420, 440]

        XCTAssertEqual(ActionSlotBarView.density(for: 280), .iconOnly)
        XCTAssertEqual(ActionSlotBarView.density(for: 320), .iconOnly)
        XCTAssertEqual(ActionSlotBarView.density(for: 360), .compact)
        XCTAssertEqual(ActionSlotBarView.density(for: 380), .compact)
        XCTAssertEqual(ActionSlotBarView.density(for: 384), .compact)
        XCTAssertEqual(ActionSlotBarView.density(for: 388), .compact)
        XCTAssertEqual(ActionSlotBarView.density(for: 420), .fullSlotsIconCopy)
        XCTAssertEqual(ActionSlotBarView.density(for: 440), .full)

        for width in widths {
            let view = ActionSlotBarView(
                activeSlot: .translate,
                isPinned: false,
                canCopy: true,
                copyButtonTitle: "复制",
                containerWidth: width,
                onSelectSlot: { _ in },
                onQuickCopy: {},
                onOpenHistory: {},
                onTogglePin: {},
                onOpenSettings: {}
            )
            .preferredColorScheme(.light)

            let hosting = NSHostingView(rootView: view)
            hosting.frame = NSRect(x: 0, y: 0, width: width, height: 30)
            hosting.layoutSubtreeIfNeeded()

            let fitting = hosting.fittingSize
            XCTAssertLessThanOrEqual(
                fitting.width,
                width + 0.5,
                "ActionSlotBarView overflowed at width \(width)pt (fittingWidth=\(fitting.width))"
            )
            XCTAssertLessThanOrEqual(
                fitting.height,
                32,
                "ActionSlotBarView wrapped onto multiple rows at width \(width)pt (fittingHeight=\(fitting.height))"
            )
        }
    }

    // MARK: - Privacy Badges

    func testPrivacyBadgeMapping() {
        XCTAssertEqual(PrivacyBadgeKind.forOCREngine(.appleVision), .localVision)
        XCTAssertEqual(PrivacyBadgeKind.forOCREngine(.gatewayIndra), .selfHostedGateway(label: "自有网关 · Indra"))
        XCTAssertEqual(PrivacyBadgeKind.forOCREngine(.gatewayRapidOCR), .selfHostedGateway(label: "自有网关 · RapidOCR"))
        XCTAssertEqual(PrivacyBadgeKind.forProvider(OllamaProvider(), isVLMDirect: true), .localModel)
        XCTAssertEqual(PrivacyBadgeKind.forProvider(LMStudioProvider(), isVLMDirect: false), .localModel)
        XCTAssertEqual(PrivacyBadgeKind.forProvider(AnthropicProvider(), isVLMDirect: false), .cloudLLM)
        XCTAssertEqual(PrivacyBadgeKind.forProvider(AnthropicProvider(), isVLMDirect: true), .vlmImageOutbound)
    }

    nonisolated private static func readBody(from request: URLRequest) -> Data {
        if let body = request.httpBody {
            return body
        }
        guard let stream = request.httpBodyStream else { return Data() }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while stream.hasBytesAvailable {
            let count = stream.read(&buffer, maxLength: buffer.count)
            if count > 0 {
                data.append(buffer, count: count)
            } else {
                break
            }
        }
        return data
    }
}

private struct StubLocalOCRProvider: OCRProvider {
    let output: String
    var engineKind: OCREngineKind { .appleVision }

    func recognize(screenshot: CapturedScreenshot) async throws -> OCRResult {
        OCRResult(text: output, engine: .appleVision, durationMs: 12)
    }
}

private final class MockOCRURLProtocol: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    private nonisolated(unsafe) static var handler: (@Sendable (URLRequest) throws -> (HTTPURLResponse, Data))?
    private nonisolated(unsafe) static var forcedError: Error?

    static func reset() {
        lock.lock()
        handler = nil
        forcedError = nil
        lock.unlock()
    }

    static func setHandler(_ newHandler: @escaping @Sendable (URLRequest) throws -> (HTTPURLResponse, Data)) {
        lock.lock()
        handler = newHandler
        forcedError = nil
        lock.unlock()
    }

    static func setError(_ error: Error) {
        lock.lock()
        handler = nil
        forcedError = error
        lock.unlock()
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.lock.lock()
        let currentHandler = Self.handler
        let currentError = Self.forcedError
        Self.lock.unlock()

        if let currentError {
            client?.urlProtocol(self, didFailWithError: currentError)
            return
        }
        guard let currentHandler else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        do {
            let (response, data) = try currentHandler(request)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}

private final class LockedFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var flag = false

    func setTrue() {
        lock.lock()
        flag = true
        lock.unlock()
    }

    var value: Bool {
        lock.lock()
        defer { lock.unlock() }
        return flag
    }
}
