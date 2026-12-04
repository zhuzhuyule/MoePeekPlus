import AppKit
import Foundation
@testable import MoePeekPlus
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
}
