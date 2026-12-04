import AppKit
import Defaults
import Foundation
@testable import MoePeekPlus
import SwiftUI
import Testing

@MainActor
struct CodecWorkbenchTests {
    // MARK: - 1. All 13 Offline Codec Capabilities

    @Test func urlEncodeDecodeAndQueryStringSplit() {
        let encoded = CodecWorkbenchEngine.transform("中文 参数&a=1", mode: .urlEncode)
        #expect(encoded.hasValidOutput)
        #expect(encoded.output.contains("%E4%B8%AD%E6%96%87"))

        let query = "https://example.com/search?q=%E4%BA%BA%E5%B7%A5%E6%99%BA%E8%83%BD&lang=zh-CN"
        let decoded = CodecWorkbenchEngine.transform(query, mode: .urlDecode)
        #expect(decoded.hasValidOutput)
        #expect(decoded.output.contains("人工智能"))
        #expect(decoded.output.contains("q = 人工智能"))
        #expect(decoded.output.contains("lang = zh-CN"))

        let invalid = CodecWorkbenchEngine.transform("bad%ZZvalue", mode: .urlDecode)
        #expect(!invalid.hasValidOutput)
        #expect(invalid.errorMessage?.contains("百分号") == true)

        let invalidUTF8 = CodecWorkbenchEngine.transform("%FF%FE", mode: .urlDecode)
        #expect(!invalidUTF8.hasValidOutput)
        #expect(invalidUTF8.errorMessage?.contains("UTF-8") == true)
    }

    @Test func base64AndBase64URLWithAutoPadding() {
        let b64 = CodecWorkbenchEngine.transform("Hello MoePeekPlus+/?", mode: .base64Encode)
        #expect(b64.hasValidOutput)
        let decoded = CodecWorkbenchEngine.transform(b64.output, mode: .base64Decode)
        #expect(decoded.output == "Hello MoePeekPlus+/?")

        // Base64URL without '=' padding
        let b64url = CodecWorkbenchEngine.transform("Hello MoePeekPlus+/?", mode: .base64URLEncode)
        #expect(b64url.hasValidOutput)
        #expect(!b64url.output.contains("="))
        #expect(!b64url.output.contains("+"))
        #expect(!b64url.output.contains("/"))

        let decodedURL = CodecWorkbenchEngine.transform(b64url.output, mode: .base64Decode)
        #expect(decodedURL.output == "Hello MoePeekPlus+/?")

        let invalid = CodecWorkbenchEngine.transform("@@@not-base64@@@", mode: .base64Decode)
        #expect(!invalid.hasValidOutput)
        #expect(invalid.errorMessage?.contains("Base64") == true)
    }

    @Test func unicodeAndHexEscapeCodecs() {
        let uEnc = CodecWorkbenchEngine.transform("你好A", mode: .unicodeEncode)
        #expect(uEnc.output == #"\u4f60\u597dA"#)

        let uDec = CodecWorkbenchEngine.transform(#"\u4f60\u597d\u{1F680}"#, mode: .unicodeDecode)
        #expect(uDec.hasValidOutput)
        #expect(uDec.output == "你好\u{1F680}")

        let xEnc = CodecWorkbenchEngine.transform("Hi", mode: .hexEscapeEncode)
        #expect(xEnc.output == #"\x48\x69"#)

        let xDec = CodecWorkbenchEngine.transform(#"\xe4\xb8\xad\xe6\x96\x87"#, mode: .hexEscapeDecode)
        #expect(xDec.output == "中文")
    }

    @Test func hexBytesHTMLEntitiesAndStringEscape() {
        let hexEnc = CodecWorkbenchEngine.transform("Hello", mode: .hexEncode)
        #expect(hexEnc.output == "48 65 6c 6c 6f")
        #expect(CodecWorkbenchEngine.transform("48656c6c6f", mode: .hexDecode).output == "Hello")
        #expect(CodecWorkbenchEngine.transform("48 65 6c 6c 6f", mode: .hexDecode).output == "Hello")

        let htmlEnc = CodecWorkbenchEngine.transform(#"<a href="x">&'test'</a>"#, mode: .htmlEntityEncode)
        #expect(htmlEnc.output == "&lt;a href=&quot;x&quot;&gt;&amp;&#39;test&#39;&lt;/a&gt;")
        let htmlDec = CodecWorkbenchEngine.transform("&lt;div&gt;&#65;&#x42;&amp;&nbsp;&lt;/div&gt;", mode: .htmlEntityDecode)
        #expect(htmlDec.output == "<div>AB&\u{00A0}</div>")

        let strEnc = CodecWorkbenchEngine.transform("line1\n\"line2\"\t\\end", mode: .stringEscape)
        #expect(strEnc.output == #"line1\n\"line2\"\t\\end"#)
        let strDec = CodecWorkbenchEngine.transform(strEnc.output, mode: .stringUnescape)
        #expect(strDec.output == "line1\n\"line2\"\t\\end")
    }

    @Test func jsonPrettyMinifyJWTAndCookieFormatting() {
        let pretty = CodecWorkbenchEngine.transform(#"{"b":1,"a":2}"#, mode: .jsonPretty)
        #expect(pretty.hasValidOutput)
        #expect(pretty.output.contains("\"a\": 2"))
        #expect(pretty.output.contains("\n"))

        let minified = CodecWorkbenchEngine.transform(pretty.output, mode: .jsonMinify)
        #expect(minified.output == #"{"a":2,"b":1}"#)

        let badJSON = CodecWorkbenchEngine.transform("{broken", mode: .jsonPretty)
        #expect(!badJSON.hasValidOutput)
        #expect(badJSON.errorMessage?.contains("JSON") == true)

        // JWT offline decode with exp/iat/nbf and explicit unsigned notice
        let header = Data(#"{"alg":"HS256","typ":"JWT"}"#.utf8).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
        let payload = Data(#"{"sub":"u_1024","iat":1700000000,"exp":1900000000}"#.utf8).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
        let jwt = "\(header).\(payload).dummySignature12345"
        let jwtOut = CodecWorkbenchEngine.transform(jwt, mode: .jwtDecode)
        #expect(jwtOut.hasValidOutput)
        #expect(jwtOut.isSensitive == true)
        #expect(jwtOut.output.contains("未验签"))
        #expect(jwtOut.output.contains("u_1024"))
        #expect(jwtOut.output.contains("exp"))

        let cookieOut = CodecWorkbenchEngine.transform("Cookie: sid=abc; name=%E5%BC%A0%E4%B8%89", mode: .cookieFormat)
        #expect(cookieOut.hasValidOutput)
        #expect(cookieOut.output.contains("sid = abc"))
        #expect(cookieOut.output.contains("张三"))
    }

    @Test func digestsAndHMACRequireOnDemandSecret() {
        #expect(CodecWorkbenchEngine.transform("abc", mode: .md5).output == "900150983cd24fb0d6963f7d28e17f72")
        #expect(CodecWorkbenchEngine.transform("abc", mode: .sha1).output == "a9993e364706816aba3e25717850c26c9cd0d89d")
        #expect(CodecWorkbenchEngine.transform("abc", mode: .sha256).output == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")

        #expect(CodecWorkbenchMode.hmacSHA256.requiresSecretKey == true)
        #expect(CodecWorkbenchMode.sha256.requiresSecretKey == false)

        let missingKey = CodecWorkbenchEngine.transform("hello", mode: .hmacSHA256, secretKey: "")
        #expect(!missingKey.hasValidOutput)
        #expect(missingKey.errorMessage?.contains("密钥") == true)

        let hmac256 = CodecWorkbenchEngine.transform("The quick brown fox jumps over the lazy dog", mode: .hmacSHA256, secretKey: "key")
        #expect(hmac256.output == "f7bc83f430538424b13298e6aa6fb143ef4d59a14946175997479dbc2d1a3cd8")
        #expect(hmac256.isSensitive == true)

        let hmac1 = CodecWorkbenchEngine.transform("The quick brown fox jumps over the lazy dog", mode: .hmacSHA1, secretKey: "key")
        #expect(hmac1.output == "de7c9b85b8b78aa6bc8a7a36f70a90701c9db4d9")

        let hmacMD5 = CodecWorkbenchEngine.transform("The quick brown fox jumps over the lazy dog", mode: .hmacMD5, secretKey: "key")
        #expect(hmacMD5.output == "80070713463e7749b90c2dc24911e275")
    }

    @Test func rfc1952GzipCompressDecompressMagicHeaderAndBombGuard() throws {
        let sample = "Hello RFC 1952 GZIP 互通 FeHelper! " + String(repeating: "MoePeekPlus ", count: 20)
        let compressedOutcome = CodecWorkbenchEngine.transform(sample, mode: .gzipCompressBase64)
        #expect(compressedOutcome.hasValidOutput)
        #expect(compressedOutcome.output.hasPrefix("H4sI"))

        let rawGzip = try #require(CodecWorkbenchEngine.decodeBase64Flexible(compressedOutcome.output))
        #expect(rawGzip.count >= 10)
        #expect(rawGzip[0] == 0x1F)
        #expect(rawGzip[1] == 0x8B)

        let decompressedOutcome = CodecWorkbenchEngine.transform(compressedOutcome.output, mode: .gzipDecompressBase64)
        #expect(decompressedOutcome.hasValidOutput)
        #expect(decompressedOutcome.output == sample)

        // Truncated GZIP must produce clear error without crashing
        let truncatedB64 = rawGzip.prefix(6).base64EncodedString()
        let truncatedOutcome = CodecWorkbenchEngine.transform(truncatedB64, mode: .gzipDecompressBase64)
        #expect(!truncatedOutcome.hasValidOutput)
        #expect(truncatedOutcome.errorMessage?.contains("截断") == true || truncatedOutcome.errorMessage?.contains("损坏") == true)

        // Decompression bomb guard (test with a small maxOutputBytes limit)
        let bombPayload = Data(repeating: 0x41, count: 64 * 1024)
        let bombGzip = try CodecWorkbenchEngine.gzipCompressRFC1952(bombPayload)
        #expect(throws: Error.self) {
            _ = try CodecWorkbenchEngine.gzipDecompressRFC1952(bombGzip, maxOutputBytes: 4096)
        }
    }

    // MARK: - 2. Auto-Detection Priority & Boundary Cases

    @Test func autoDetectionPriorityOrder() throws {
        let jwtHeader = Data(#"{"alg":"HS256"}"#.utf8).base64EncodedString().replacingOccurrences(of: "=", with: "")
        let jwtPayload = Data(#"{"sub":"1"}"#.utf8).base64EncodedString().replacingOccurrences(of: "=", with: "")
        #expect(CodecWorkbenchEngine.detectMode(for: "\(jwtHeader).\(jwtPayload).sig").mode == .jwtDecode)
        #expect(CodecWorkbenchEngine.detectMode(for: #"{"a":1}"#).mode == .jsonPretty)
        #expect(CodecWorkbenchEngine.detectMode(for: #"\u4f60\u597d"#).mode == .unicodeDecode)
        #expect(CodecWorkbenchEngine.detectMode(for: #"\x48\x69"#).mode == .hexEscapeDecode)
        #expect(CodecWorkbenchEngine.detectMode(for: "%E4%B8%AD%E6%96%87").mode == .urlDecode)
        #expect(CodecWorkbenchEngine.detectMode(for: "foo=1&bar=2").mode == .urlDecode)

        let gzipB64 = try CodecWorkbenchEngine.gzipCompressRFC1952(Data("gzip test".utf8)).base64EncodedString()
        #expect(CodecWorkbenchEngine.detectMode(for: gzipB64).mode == .gzipDecompressBase64)
        #expect(CodecWorkbenchEngine.detectMode(for: Data("Hello World!".utf8).base64EncodedString()).mode == .base64Decode)
        #expect(CodecWorkbenchEngine.detectMode(for: "48 65 6c 6c 6f").mode == .hexDecode)

        let fallback = CodecWorkbenchEngine.detectMode(for: "plain text")
        #expect(fallback.mode == .urlEncode)
        #expect(fallback.isAutoDetected == false)
    }

    @Test func emptyInputAndLongOutputTruncationPreserveFullCopy() {
        let empty = CodecWorkbenchEngine.transform("   \n ", mode: .base64Decode)
        #expect(empty.isEmptyInput == true)
        #expect(empty.errorMessage == nil)
        #expect(!empty.hasValidOutput)

        let bigInput = String(repeating: "a", count: 60_000)
        let bigOutcome = CodecWorkbenchEngine.transform(bigInput, mode: .base64Encode)
        #expect(bigOutcome.hasValidOutput)
        #expect(bigOutcome.isTruncated == true)
        #expect(bigOutcome.previewOutput.count == CodecWorkbenchEngine.maxPreviewCharacterCount)
        #expect(bigOutcome.output.count > CodecWorkbenchEngine.maxPreviewCharacterCount)
    }

    // MARK: - 3. Smart Menu Convergence & Preview-First (No Blind Clipboard Write)

    @Test func smartMenuContainsCodecWorkbenchAndPreviewFirstNeverOverwritesClipboard() {
        let plainRes = SmartTrailingResolver.resolve(for: "Hello MoePeekPlus")
        #expect(plainRes.moreItems.count <= SmartTrailingResolver.maxMoreItems)
        #expect(plainRes.moreItems.contains(where: { $0.id == "codec-workbench" }))
        #expect(plainRes.moreItems.contains(where: { $0.id == "qr-code" }))

        let b64Sample = "SGVsbG8gTW9lUGVla1BsdXM="
        let b64Res = SmartTrailingResolver.resolve(for: b64Sample)
        #expect(b64Res.primary?.id == "decode-base64")
        if case let .openCodecWorkbench(mode, isAuto) = b64Res.primary?.operation {
            #expect(mode == .base64Decode)
            #expect(isAuto == true)
        } else {
            Issue.record("Expected decode-base64 to open Codec Workbench instead of blindly copying")
        }

        // Verify TriggerIconController does not write pasteboard on decode-base64
        let uniquePB = NSPasteboard.withUniqueName()
        defer { uniquePB.releaseGlobally() }
        uniquePB.clearContents()
        uniquePB.setString("ORIGINAL_CLIPBOARD", forType: .string)

        var workbenchRequests: [(String, CodecWorkbenchMode?, Bool)] = []
        let controller = TriggerIconController(
            pasteboard: uniquePB,
            suppressWindowOrdering: true,
            onPasteboardWrite: { _ in }
        )
        defer { controller.dismissSilently() }
        controller.onCodecWorkbenchRequested = { text, mode, isAuto in
            workbenchRequests.append((text, mode, isAuto))
        }

        controller.show(text: b64Sample, near: NSPoint(x: 200, y: 200), context: .selection)
        if let primary = controller.viewModel.smartResolution.primary {
            controller.triggerSmartActionForTesting(primary)
        }
        #expect(workbenchRequests.count == 1)
        #expect(workbenchRequests[0].0 == b64Sample)
        #expect(workbenchRequests[0].1 == .base64Decode)
        #expect(uniquePB.string(forType: .string) == "ORIGINAL_CLIPBOARD")
    }

    @MainActor
    private final class CodecTestPermissions: PermissionChecking {
        let isAccessibilityGranted = true
        let isScreenRecordingGranted = true
        func refresh() {}
    }

    @Test func coordinatorCopyCodecResultUsesSensitiveMarkersAndFullOutput() {
        let uniquePB = NSPasteboard.withUniqueName()
        defer { uniquePB.releaseGlobally() }

        let coordinator = TranslationCoordinator(
            permissionManager: CodecTestPermissions(),
            registry: TranslationProviderRegistry(providers: []),
            ocrPasteboard: uniquePB
        )
        let header = Data(#"{"alg":"HS256"}"#.utf8).base64EncodedString().replacingOccurrences(of: "=", with: "")
        let payload = Data(#"{"sub":"u_99"}"#.utf8).base64EncodedString().replacingOccurrences(of: "=", with: "")
        let jwt = "\(header).\(payload).sig123456"

        coordinator.prepareCodecWorkbenchMode(initialText: jwt)
        let firstSessionID = coordinator.codecWorkbenchSessionID
        #expect(coordinator.isCodecWorkbenchMode == true)
        #expect(coordinator.codecWorkbenchMode == .jwtDecode)
        #expect(coordinator.codecWorkbenchIsAutoDetected == true)
        #expect(coordinator.canReplaceSelection == false)

        // Re-entering prepareCodecWorkbenchMode refreshes codecWorkbenchSessionID so view @State resets cleanly
        coordinator.prepareCodecWorkbenchMode(initialText: #"{"k":1}"#)
        #expect(coordinator.codecWorkbenchSessionID != firstSessionID)
        #expect(coordinator.codecWorkbenchMode == .jsonPretty)

        // Restore JWT session for sensitive copy check
        coordinator.prepareCodecWorkbenchMode(initialText: jwt)

        let outcome = CodecWorkbenchEngine.transform(jwt, mode: .jwtDecode)
        let copied = coordinator.copyCodecWorkbenchResult(outcome)
        #expect(copied == outcome.output)
        #expect(uniquePB.string(forType: .string) == outcome.output)
        #expect(uniquePB.data(forType: NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")) != nil)
        #expect(uniquePB.data(forType: NSPasteboard.PasteboardType("org.nspasteboard.TransientType")) != nil)
    }

    // MARK: - 4. HMAC Secret Key Security Barrier & Flipped contentView hitTest Regression (Module E)

    private final class FlippedContentView: NSView {
        override var isFlipped: Bool { true }
    }

    @Test func hmacSecretKeyBarrierBlocksSelectionMonitorEvenWhenPlaintextAndFlippedHitTestIsAccurate() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 320, height: 300),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        let flippedContent = FlippedContentView(frame: NSRect(x: 0, y: 0, width: 320, height: 300))
        window.contentView = flippedContent

        // Place HMAC secret key container near TOP of flipped contentView: y = 20...50 (in flipped Y-down coords)
        // In window coords (Y-up, height 300), top y = 20...50 corresponds to window y = 250...280!
        let secretContainer = CodecSecretKeyContainerView(frame: NSRect(x: 20, y: 20, width: 200, height: 30))
        secretContainer.layoutSubtreeIfNeeded()
        flippedContent.addSubview(secretContainer)

        // Place an NSButton near BOTTOM of flipped contentView: y = 240...270 (window y = 30...60)
        let button = NSButton(frame: NSRect(x: 20, y: 240, width: 100, height: 30))
        flippedContent.addSubview(button)

        // Place a plain non-secure view in the middle: y = 130...160 (window y = 140...170)
        let plainTextView = NSTextView(frame: NSRect(x: 20, y: 130, width: 200, height: 30))
        flippedContent.addSubview(plainTextView)

        let topSecretWindowPoint = NSPoint(x: 80, y: 265)   // Hits secretContainer (top)
        let bottomButtonWindowPoint = NSPoint(x: 60, y: 45) // Hits button (bottom)
        let middlePlainWindowPoint = NSPoint(x: 80, y: 155) // Hits plainTextView (middle)

        // 1. Masked state: top hits secure barrier; bottom and middle do NOT
        #expect(SelectionMonitor.containsSecureTextHit(in: window, locationInWindow: topSecretWindowPoint) == true)
        #expect(SelectionMonitor.containsSecureTextHit(in: window, locationInWindow: bottomButtonWindowPoint) == false)
        #expect(SelectionMonitor.containsSecureTextHit(in: window, locationInWindow: middlePlainWindowPoint) == false)

        // 2. Toggle to plaintext field: MUST STILL be blocked by SelectionMonitorSecureBarrier!
        secretContainer.secureField.isHidden = true
        secretContainer.plainField.isHidden = false
        #expect(SelectionMonitor.isSecureTextHierarchy(startingAt: secretContainer.plainField) == true)
        #expect(SelectionMonitor.isSecureTextResponder(secretContainer.plainField) == true)
        #expect(SelectionMonitor.containsSecureTextHit(in: window, locationInWindow: topSecretWindowPoint) == true)

        // 3. AppDelegate.shouldIgnoreLocalSelection on flipped contentView:
        //    top (secret) -> ignored, bottom (button) -> ignored, middle (plain textView) -> allowed!
        #expect(
            AppDelegate.shouldIgnoreLocalSelection(
                in: window,
                locationInWindow: topSecretWindowPoint,
                ownsTriggerWindow: { _ in false }
            ) == true
        )
        #expect(
            AppDelegate.shouldIgnoreLocalSelection(
                in: window,
                locationInWindow: bottomButtonWindowPoint,
                ownsTriggerWindow: { _ in false }
            ) == true
        )
        #expect(
            AppDelegate.shouldIgnoreLocalSelection(
                in: window,
                locationInWindow: middlePlainWindowPoint,
                ownsTriggerWindow: { _ in false }
            ) == false
        )
    }

    // MARK: - 5. Gate 3 Security Audit Regressions (P0-1, P1-1, P2-1~P2-3)

    private struct MockCloudLLMProvider: TranslationProvider {
        let id: String
        let displayName: String
        let category: ProviderCategory = .llm
        let iconSystemName: String = "sparkles"
        let supportsStreaming: Bool = true
        let isAvailable: Bool = true
        @MainActor var isConfigured: Bool { true }

        func translateStream(
            _ text: String,
            from sourceLang: String?,
            to targetLang: String
        ) -> AsyncThrowingStream<String, Error> {
            AsyncThrowingStream { continuation in
                continuation.yield("ok")
                continuation.finish()
            }
        }

        @MainActor func makeSettingsView() -> AnyView { AnyView(EmptyView()) }
    }

    @Test func p0_1_codecAITargetResolutionAlignsWithAskSlotAndOverride() {
        let ollama = OllamaProvider()
        let originalBaseURL = Defaults[ollama.baseURLKey]
        let originalModel = Defaults[ollama.modelKey]
        defer {
            Defaults[ollama.baseURLKey] = originalBaseURL
            Defaults[ollama.modelKey] = originalModel
        }
        Defaults[ollama.baseURLKey] = "http://127.0.0.1:11434"
        Defaults[ollama.modelKey] = "qwen2.5:7b"

        let cloud = MockCloudLLMProvider(id: "mock-cloud-ask", displayName: "Mock Cloud Ask")
        let registry = TranslationProviderRegistry(
            providers: [ollama, cloud],
            enabledProviderIDs: { [ollama.id, cloud.id] },
            providerOrder: { [ollama.id, cloud.id] },
            onDemandProviderIDs: { [] }
        )

        let tierConfig = ModelTierConfig(
            fast: ModelRouteTarget(providerID: ollama.id),
            advanced: ModelRouteTarget(providerID: cloud.id)
        )

        let coordinator = TranslationCoordinator(
            permissionManager: CodecTestPermissions(),
            registry: registry,
            modelTierConfigProvider: { tierConfig }
        )

        // 1. Both Explain (.fast) and Ask (.fast) are local -> isCodecAITargetCloudLLM == false
        #expect(coordinator.explainTier == .fast)
        #expect(coordinator.askTier == .fast)
        #expect(coordinator.isCodecAITargetCloudLLM == false)

        // 2. Explain stays local (.fast), Ask switches to cloud (.advanced) -> MUST be true
        coordinator.switchAskTier(.advanced)
        #expect(coordinator.explainTier == .fast)
        #expect(coordinator.askTier == .advanced)
        #expect(coordinator.resolveCodecAITargetResolution().provider?.id == cloud.id)
        #expect(coordinator.isCodecAITargetCloudLLM == true)

        // 3. Switch Ask back to local (.fast), then apply askProviderOverrideID -> MUST be true
        coordinator.switchAskTier(.fast)
        #expect(coordinator.isCodecAITargetCloudLLM == false)
        coordinator.selectVisionProvider(id: cloud.id)
        #expect(coordinator.resolveCodecAITargetResolution().provider?.id == cloud.id)
        #expect(coordinator.isCodecAITargetCloudLLM == true)
    }

    @Test func p0_1_encodedWrappedCredentialsAndJWTRedactionNeverLeakRawSecrets() throws {
        let realSecret = "sk-proj-abc1234567890XYZ9876"

        // 1. Base64-wrapped sk-*
        let b64Secret = Data(realSecret.utf8).base64EncodedString()
        let b64Prepared = CodecWorkbenchEngine.prepareRedactedAIPayload(input: b64Secret, mode: .base64Decode)
        #expect(b64Prepared.usedOfflineDecodedOutput == true)
        #expect(b64Prepared.payload.contains("[REDACTED]"))
        #expect(!b64Prepared.payload.contains(b64Secret))
        #expect(!b64Prepared.payload.contains(realSecret))

        // 2. Hex-wrapped sk-*
        let hexSecret = Data(realSecret.utf8).map { String(format: "%02x", $0) }.joined()
        let hexPrepared = CodecWorkbenchEngine.prepareRedactedAIPayload(input: hexSecret, mode: .hexDecode)
        #expect(hexPrepared.usedOfflineDecodedOutput == true)
        #expect(hexPrepared.payload.contains("[REDACTED]"))
        #expect(!hexPrepared.payload.contains(hexSecret))
        #expect(!hexPrepared.payload.contains(realSecret))

        // 3. GZIP-Base64-wrapped sk-*
        let gzipSecret = try CodecWorkbenchEngine.gzipCompressRFC1952(Data(realSecret.utf8)).base64EncodedString()
        let gzipPrepared = CodecWorkbenchEngine.prepareRedactedAIPayload(input: gzipSecret, mode: .gzipDecompressBase64)
        #expect(gzipPrepared.usedOfflineDecodedOutput == true)
        #expect(gzipPrepared.payload.contains("[REDACTED]"))
        #expect(!gzipPrepared.payload.contains(gzipSecret))
        #expect(!gzipPrepared.payload.contains(realSecret))

        // 4. Unicode \u-wrapped sk-*
        let unicodeSecret = realSecret.unicodeScalars.map { String(format: "\\u%04x", $0.value) }.joined()
        let unicodePrepared = CodecWorkbenchEngine.prepareRedactedAIPayload(input: unicodeSecret, mode: .unicodeDecode)
        #expect(unicodePrepared.usedOfflineDecodedOutput == true)
        #expect(unicodePrepared.payload.contains("[REDACTED]"))
        #expect(!unicodePrepared.payload.contains(unicodeSecret))
        #expect(!unicodePrepared.payload.contains(realSecret))

        // 5. JWT decode mode redaction strips Signature and embedded secrets in Payload
        let jwtHeader = Data(#"{"alg":"HS256","typ":"JWT"}"#.utf8).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
        let jwtPayload = Data("{\"sub\":\"u_42\",\"apiKey\":\"\(realSecret)\"}".utf8).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
        let realSignature = "VerySecretSignatureValue987654321"
        let jwt = "\(jwtHeader).\(jwtPayload).\(realSignature)"

        let jwtPrepared = CodecWorkbenchEngine.prepareRedactedAIPayload(input: jwt, mode: .jwtDecode)
        #expect(jwtPrepared.usedOfflineDecodedOutput == true)
        #expect(jwtPrepared.payload.contains("Signature:\n[REDACTED]"))
        #expect(!jwtPrepared.payload.contains(realSignature))
        #expect(!jwtPrepared.payload.contains(realSecret))
        #expect(jwtPrepared.payload.contains("u_42"))

        // 6. Base64-wrapped JWT also strips Signature and never leaks raw base64 or signature
        let b64JWT = Data(jwt.utf8).base64EncodedString()
        let b64JWTPrepared = CodecWorkbenchEngine.prepareRedactedAIPayload(input: b64JWT, mode: .base64Decode)
        #expect(b64JWTPrepared.usedOfflineDecodedOutput == true)
        #expect(b64JWTPrepared.payload.contains("Signature:\n[REDACTED]"))
        #expect(!b64JWTPrepared.payload.contains(b64JWT))
        #expect(!b64JWTPrepared.payload.contains(realSignature))
        #expect(!b64JWTPrepared.payload.contains(realSecret))

        // 7. End-to-end handoffCodecWorkbenchToAI(redactSensitive: true) puts redacted text into sourceText
        let coordinator = TranslationCoordinator(
            permissionManager: CodecTestPermissions(),
            registry: TranslationProviderRegistry(providers: [])
        )
        let handedOff = coordinator.handoffCodecWorkbenchToAI(
            text: b64Secret,
            mode: .base64Decode,
            redactSensitive: true
        )
        #expect(handedOff == true)
        #expect(coordinator.sourceText.contains("[REDACTED]"))
        #expect(!coordinator.sourceText.contains(b64Secret))
        #expect(!coordinator.sourceText.contains(realSecret))
    }

    @Test func p1_1_plaintextHMACFieldExposesSecureSubroleBlocksCopyAndShortCircuitsTextSelectionManager() async {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 320, height: 120),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        let container = CodecSecretKeyContainerView(frame: NSRect(x: 16, y: 40, width: 240, height: 28))
        window.contentView?.addSubview(container)
        container.layoutSubtreeIfNeeded()

        // Toggle to plaintext visibility
        container.secureField.isHidden = true
        container.plainField.isHidden = false
        container.plainField.stringValue = "top-secret-hmac-key"

        // 1. Container, plainField, and plainField.cell MUST expose AXSecureTextField subrole
        #expect(container.accessibilitySubrole() == .secureTextField)
        #expect(container.plainField.accessibilitySubrole() == .secureTextField)
        #expect(container.plainField.cell?.accessibilitySubrole() == .secureTextField)

        // 2. Activating field editor sets AXSecureTextField on currentEditor()
        _ = window.makeFirstResponder(container.plainField)
        if let editor = container.plainField.currentEditor() {
            #expect(editor.accessibilitySubrole() == .secureTextField)
        }

        // 3. Copy (⌘C) and Cut (⌘X) are intercepted, while Paste (⌘V) is allowed
        if let copyEvent = NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: [.command],
            timestamp: 0,
            windowNumber: window.windowNumber,
            context: nil,
            characters: "c",
            charactersIgnoringModifiers: "c",
            isARepeat: false,
            keyCode: 8
        ) {
            #expect(CodecSecurePlainTextField.isCopyOrCutKeyEquivalent(copyEvent) == true)
            #expect(container.plainField.performKeyEquivalent(with: copyEvent) == true)
        }
        if let cutEvent = NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: [.command],
            timestamp: 0,
            windowNumber: window.windowNumber,
            context: nil,
            characters: "x",
            charactersIgnoringModifiers: "x",
            isARepeat: false,
            keyCode: 7
        ) {
            #expect(CodecSecurePlainTextField.isCopyOrCutKeyEquivalent(cutEvent) == true)
            #expect(container.plainField.performKeyEquivalent(with: cutEvent) == true)
        }
        if let pasteEvent = NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: [.command],
            timestamp: 0,
            windowNumber: window.windowNumber,
            context: nil,
            characters: "v",
            charactersIgnoringModifiers: "v",
            isARepeat: false,
            keyCode: 9
        ) {
            #expect(CodecSecurePlainTextField.isCopyOrCutKeyEquivalent(pasteEvent) == false)
        }

        // 4. TextSelectionManager short-circuits to nil when current app is active and plainField / editor is firstResponder
        let activeResponder = window.firstResponder ?? container.plainField
        #expect(TextSelectionManager.isBlockedByLocalSecureResponder(
            isCurrentAppActive: true,
            firstResponder: container.plainField
        ) == true)
        #expect(TextSelectionManager.isBlockedByLocalSecureResponder(
            isCurrentAppActive: true,
            firstResponder: activeResponder
        ) == true)
        #expect(TextSelectionManager.isBlockedByLocalSecureResponder(
            isCurrentAppActive: false,
            firstResponder: container.plainField
        ) == false)

        let grabbedText = await TextSelectionManager.grabSelectedText(
            isCurrentAppActive: true,
            firstResponder: activeResponder
        )
        #expect(grabbedText == nil)

        let grabbedDoc = await TextSelectionManager.grabSelectedDocument(
            isCurrentAppActive: true,
            firstResponder: activeResponder
        )
        #expect(grabbedDoc == nil)
    }

    @Test func p2_1_scrubSecretMemoryClearsFieldsUndoManagersAndFieldEditor() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 320, height: 120),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        let container = CodecSecretKeyContainerView(frame: NSRect(x: 16, y: 40, width: 240, height: 28))
        window.contentView?.addSubview(container)
        container.layoutSubtreeIfNeeded()

        container.secureField.isHidden = true
        container.plainField.isHidden = false
        container.secureField.stringValue = "secret-hmac-key"
        container.plainField.stringValue = "secret-hmac-key"
        _ = window.makeFirstResponder(container.plainField)

        let editor = container.plainField.currentEditor() as? NSTextView
        editor?.string = "secret-hmac-key-edited"
        editor?.undoManager?.registerUndo(withTarget: container) { _ in }

        container.scrubSecretMemory()

        #expect(container.secureField.stringValue.isEmpty)
        #expect(container.plainField.stringValue.isEmpty)
        #expect(container.plainField.currentEditor() == nil)
        #expect(container.secureField.currentEditor() == nil)
        if let editor {
            #expect(editor.string.isEmpty)
            #expect(editor.undoManager?.canUndo != true)
        }
        #expect(container.plainField.undoManager?.canUndo != true)
        #expect(container.secureField.undoManager?.canUndo != true)
    }

    @Test func p2_2_realtimeLargeInputThresholdPausesAutoTransformWhileAllowingManualTransform() {
        #expect(CodecWorkbenchEngine.maxRealtimeInputUTF8Bytes == 1 * 1024 * 1024)

        let exactLimit = String(repeating: "a", count: CodecWorkbenchEngine.maxRealtimeInputUTF8Bytes)
        #expect(CodecWorkbenchEngine.exceedsRealtimeThreshold(exactLimit) == false)

        let overLimit = exactLimit + "b"
        #expect(CodecWorkbenchEngine.exceedsRealtimeThreshold(overLimit) == true)

        // Manual transform still succeeds on > 1 MB payloads
        let manualDigest = CodecWorkbenchEngine.transform(overLimit, mode: .sha256)
        #expect(manualDigest.hasValidOutput)
        #expect(manualDigest.output.count == 64)
    }

    @Test func p2_3_translateSmartAndTranslateSelectionDisableReplaceWhenCurrentAppIsActive() async {
        // 1. Current app active -> canReplaceSelection MUST be false
        let activeCoordinator = TranslationCoordinator(
            permissionManager: CodecTestPermissions(),
            registry: TranslationProviderRegistry(providers: []),
            grabSelection: { RichSourceDocument.plain("hello from local window") },
            resolveSmart: { .selection(RichSourceDocument.plain("hello from local window")) },
            isCurrentAppActiveProvider: { true }
        )

        _ = await activeCoordinator.translateSmart(applySmartRouting: false)
        #expect(activeCoordinator.canReplaceSelection == false)

        _ = await activeCoordinator.translateSelection()
        #expect(activeCoordinator.canReplaceSelection == false)

        // 2. External app active -> canReplaceSelection remains true
        let externalCoordinator = TranslationCoordinator(
            permissionManager: CodecTestPermissions(),
            registry: TranslationProviderRegistry(providers: []),
            grabSelection: { RichSourceDocument.plain("hello from external app") },
            resolveSmart: { .selection(RichSourceDocument.plain("hello from external app")) },
            isCurrentAppActiveProvider: { false }
        )

        _ = await externalCoordinator.translateSmart(applySmartRouting: false)
        #expect(externalCoordinator.canReplaceSelection == true)

        _ = await externalCoordinator.translateSelection()
        #expect(externalCoordinator.canReplaceSelection == true)
    }
}
