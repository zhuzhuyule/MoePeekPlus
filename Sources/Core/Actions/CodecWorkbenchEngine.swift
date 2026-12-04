import CryptoKit
import Foundation
import zlib

/// Offline encoding/decoding/hashing/compression modes supported by the lightweight Codec Workbench.
enum CodecWorkbenchMode: String, CaseIterable, Identifiable, Hashable, Sendable {
    // Encoding / Decoding
    case urlDecode
    case urlEncode
    case base64Decode
    case base64Encode
    case base64URLEncode
    case unicodeDecode
    case unicodeEncode
    case hexEscapeDecode
    case hexEscapeEncode
    case hexDecode
    case hexEncode
    case htmlEntityDecode
    case htmlEntityEncode
    case stringUnescape
    case stringEscape

    // Structured Formats
    case jsonPretty
    case jsonMinify
    case jwtDecode
    case cookieFormat

    // Digest / HMAC
    case md5
    case sha1
    case sha256
    case hmacSHA256
    case hmacSHA1
    case hmacMD5

    // Compression (RFC 1952 GZIP <-> Base64)
    case gzipDecompressBase64
    case gzipCompressBase64

    var id: String { rawValue }

    enum Group: String, CaseIterable, Sendable {
        case encoding
        case structured
        case digest
        case compression

        var displayTitle: String {
            switch self {
            case .encoding: String(localized: "编码转换")
            case .structured: String(localized: "结构化解析")
            case .digest: String(localized: "摘要与 HMAC")
            case .compression: String(localized: "GZIP 压缩")
            }
        }
    }

    var group: Group {
        switch self {
        case .urlDecode, .urlEncode, .base64Decode, .base64Encode, .base64URLEncode,
             .unicodeDecode, .unicodeEncode, .hexEscapeDecode, .hexEscapeEncode,
             .hexDecode, .hexEncode, .htmlEntityDecode, .htmlEntityEncode,
             .stringUnescape, .stringEscape:
            .encoding
        case .jsonPretty, .jsonMinify, .jwtDecode, .cookieFormat:
            .structured
        case .md5, .sha1, .sha256, .hmacSHA256, .hmacSHA1, .hmacMD5:
            .digest
        case .gzipDecompressBase64, .gzipCompressBase64:
            .compression
        }
    }

    var displayTitle: String {
        switch self {
        case .urlDecode: String(localized: "URL 解码 & 参数拆解")
        case .urlEncode: String(localized: "URL 编码")
        case .base64Decode: String(localized: "Base64 / Base64URL 解码")
        case .base64Encode: String(localized: "Base64 编码")
        case .base64URLEncode: String(localized: "Base64URL 编码")
        case .unicodeDecode: String(localized: "Unicode 解码 (\\u)")
        case .unicodeEncode: String(localized: "Unicode 编码 (\\u)")
        case .hexEscapeDecode: String(localized: "Hex 转义解码 (\\x)")
        case .hexEscapeEncode: String(localized: "Hex 转义编码 (\\x)")
        case .hexDecode: String(localized: "Hex → 文本")
        case .hexEncode: String(localized: "文本 → Hex")
        case .htmlEntityDecode: String(localized: "HTML 实体解码")
        case .htmlEntityEncode: String(localized: "HTML 实体编码")
        case .stringUnescape: String(localized: "字符串去转义")
        case .stringEscape: String(localized: "字符串转义")
        case .jsonPretty: String(localized: "JSON 美化")
        case .jsonMinify: String(localized: "JSON 压缩")
        case .jwtDecode: String(localized: "JWT 离线解码")
        case .cookieFormat: String(localized: "Cookie 格式化")
        case .md5: String(localized: "MD5 摘要")
        case .sha1: String(localized: "SHA-1 摘要")
        case .sha256: String(localized: "SHA-256 摘要")
        case .hmacSHA256: String(localized: "HMAC-SHA256")
        case .hmacSHA1: String(localized: "HMAC-SHA1")
        case .hmacMD5: String(localized: "HMAC-MD5")
        case .gzipDecompressBase64: String(localized: "GZIP 解压 (Base64)")
        case .gzipCompressBase64: String(localized: "GZIP 压缩 (Base64)")
        }
    }

    /// True only for HMAC modes that require an on-demand secret key field.
    var requiresSecretKey: Bool {
        switch self {
        case .hmacSHA256, .hmacSHA1, .hmacMD5:
            true
        default:
            false
        }
    }

    /// Inverse mode used by the "互换输入输出" button.
    var swappedMode: CodecWorkbenchMode {
        switch self {
        case .urlDecode: .urlEncode
        case .urlEncode: .urlDecode
        case .base64Decode: .base64Encode
        case .base64Encode, .base64URLEncode: .base64Decode
        case .unicodeDecode: .unicodeEncode
        case .unicodeEncode: .unicodeDecode
        case .hexEscapeDecode: .hexEscapeEncode
        case .hexEscapeEncode: .hexEscapeDecode
        case .hexDecode: .hexEncode
        case .hexEncode: .hexDecode
        case .htmlEntityDecode: .htmlEntityEncode
        case .htmlEntityEncode: .htmlEntityDecode
        case .stringUnescape: .stringEscape
        case .stringEscape: .stringUnescape
        case .jsonPretty: .jsonMinify
        case .jsonMinify: .jsonPretty
        case .jwtDecode: .jsonMinify
        case .cookieFormat: .urlEncode
        case .md5, .sha1, .sha256, .hmacSHA256, .hmacSHA1, .hmacMD5: self
        case .gzipDecompressBase64: .gzipCompressBase64
        case .gzipCompressBase64: .gzipDecompressBase64
        }
    }

    static func modes(in group: Group) -> [CodecWorkbenchMode] {
        allCases.filter { $0.group == group }
    }
}

/// Auto-detection result returned when pre-selecting a mode for selected text.
struct CodecDetectionResult: Equatable, Sendable {
    let mode: CodecWorkbenchMode
    let isAutoDetected: Bool
    let featureHint: String?
}

/// Deterministic offline transformation output.
struct CodecTransformOutcome: Equatable, Sendable {
    let mode: CodecWorkbenchMode
    let output: String
    let previewOutput: String
    let isTruncated: Bool
    let errorMessage: String?
    let outputFormatLabel: String?
    let isSensitive: Bool
    let isEmptyInput: Bool

    var hasValidOutput: Bool {
        errorMessage == nil && !isEmptyInput && !output.isEmpty
    }
}

/// Result of preparing a redacted payload from the Codec Workbench for cloud AI handoff.
struct CodecRedactedAIPayload: Equatable, Sendable {
    let payload: String
    let usedOfflineDecodedOutput: Bool
}

/// Pure Swift 6 offline (< 1ms) encoding, decoding, formatting, hashing, and RFC 1952 GZIP engine.
/// Zero JavaScript runtime dependencies and zero network access.
enum CodecWorkbenchEngine: Sendable {
    static let maxPreviewCharacterCount = 50_000
    static let maxQRCodeUTF8Bytes = 1_800
    static let maxGzipDecompressedBytes = 10 * 1024 * 1024
    static let maxRealtimeInputUTF8Bytes = 1 * 1024 * 1024

    static func exceedsRealtimeThreshold(_ input: String) -> Bool {
        input.utf8.count > maxRealtimeInputUTF8Bytes
    }

    // MARK: - Auto-Detection (Strict Priority Order)

    /// Detects the most likely codec mode for `rawText` following the strict priority order:
    /// 1. JWT -> 2. JSON -> 3. Unicode `\u` -> 4. Hex `\x` -> 5. URL/QueryString ->
    /// 6. GZIP Base64 (`0x1f 0x8b`) -> 7. Base64/Base64URL -> 8. Hex bytes -> 9. Default `.urlEncode`.
    static func detectMode(for rawText: String) -> CodecDetectionResult {
        let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return CodecDetectionResult(mode: .urlEncode, isAutoDetected: false, featureHint: nil)
        }

        // 1. JWT
        if looksLikeJWT(trimmed) {
            return CodecDetectionResult(mode: .jwtDecode, isAutoDetected: true, featureHint: String(localized: "识别为 JWT"))
        }

        // 2. JSON
        if looksLikeValidJSON(trimmed) {
            return CodecDetectionResult(mode: .jsonPretty, isAutoDetected: true, featureHint: String(localized: "识别为 JSON"))
        }

        // 3. Unicode escape (\uXXXX / \u{XXXXX})
        if containsUnicodeEscape(trimmed) {
            return CodecDetectionResult(mode: .unicodeDecode, isAutoDetected: true, featureHint: String(localized: "识别为 Unicode 转义"))
        }

        // 4. Hex escape (\xXX)
        if containsHexEscape(trimmed) {
            return CodecDetectionResult(mode: .hexEscapeDecode, isAutoDetected: true, featureHint: String(localized: "识别为 \\x 转义"))
        }

        // 5. URL / QueryString
        if looksLikeURLEncodedOrQueryString(trimmed) {
            return CodecDetectionResult(mode: .urlDecode, isAutoDetected: true, featureHint: String(localized: "识别为 URL / QueryString"))
        }

        // 6. GZIP Base64 (decoded first two bytes 0x1f 0x8b)
        if let decoded = decodeBase64Flexible(trimmed),
           decoded.count >= 2,
           decoded[decoded.startIndex] == 0x1F,
           decoded[decoded.index(after: decoded.startIndex)] == 0x8B
        {
            return CodecDetectionResult(mode: .gzipDecompressBase64, isAutoDetected: true, featureHint: String(localized: "识别为 GZIP Base64"))
        }

        // 7. Base64 / Base64URL (>= 8 chars and decodes to readable UTF-8)
        if trimmed.count >= 8,
           !trimmed.contains(where: \.isWhitespace),
           let decoded = decodeBase64Flexible(trimmed),
           let text = String(data: decoded, encoding: .utf8),
           isReadableDecodedText(text)
        {
            return CodecDetectionResult(mode: .base64Decode, isAutoDetected: true, featureHint: String(localized: "识别为 Base64"))
        }

        // 8. Hex byte stream (even-length hex decoding to readable UTF-8)
        if let hexData = parseHexBytes(trimmed),
           hexData.count >= 2,
           let text = String(data: hexData, encoding: .utf8),
           isReadableDecodedText(text)
        {
            return CodecDetectionResult(mode: .hexDecode, isAutoDetected: true, featureHint: String(localized: "识别为 Hex 字节流"))
        }

        // 9. Fallback
        return CodecDetectionResult(mode: .urlEncode, isAutoDetected: false, featureHint: nil)
    }

    // MARK: - Unified Transform Entry Point

    static func transform(
        _ input: String,
        mode: CodecWorkbenchMode,
        secretKey: String = ""
    ) -> CodecTransformOutcome {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            return CodecTransformOutcome(
                mode: mode,
                output: "",
                previewOutput: "",
                isTruncated: false,
                errorMessage: nil,
                outputFormatLabel: nil,
                isSensitive: mode.requiresSecretKey || mode == .jwtDecode,
                isEmptyInput: true
            )
        }

        do {
            let (result, label) = try performTransform(input, trimmed: trimmed, mode: mode, secretKey: secretKey)
            let isTruncated = result.count > maxPreviewCharacterCount
            let preview = isTruncated ? String(result.prefix(maxPreviewCharacterCount)) : result
            let sensitive = mode == .jwtDecode
                || mode.requiresSecretKey
                || looksLikeJWT(trimmed)
                || looksLikeJWT(result.trimmingCharacters(in: .whitespacesAndNewlines))
                || SensitiveContentGuard.containsSensitiveSecret(input)
                || SensitiveContentGuard.containsSensitiveSecret(result)
            return CodecTransformOutcome(
                mode: mode,
                output: result,
                previewOutput: preview,
                isTruncated: isTruncated,
                errorMessage: nil,
                outputFormatLabel: label,
                isSensitive: sensitive,
                isEmptyInput: false
            )
        } catch let err as CodecError {
            let sensitive = mode == .jwtDecode
                || mode.requiresSecretKey
                || looksLikeJWT(trimmed)
                || SensitiveContentGuard.containsSensitiveSecret(input)
            return CodecTransformOutcome(
                mode: mode,
                output: "",
                previewOutput: "",
                isTruncated: false,
                errorMessage: err.localizedMessage,
                outputFormatLabel: nil,
                isSensitive: sensitive,
                isEmptyInput: false
            )
        } catch {
            return CodecTransformOutcome(
                mode: mode,
                output: "",
                previewOutput: "",
                isTruncated: false,
                errorMessage: String(localized: "转换异常：\(error.localizedDescription)"),
                outputFormatLabel: nil,
                isSensitive: mode == .jwtDecode || mode.requiresSecretKey,
                isEmptyInput: false
            )
        }
    }

    // MARK: - Redacted AI Handoff Payload Builder

    /// Prepares a privacy-safe payload for AI handoff when the user chooses "脱敏后发送".
    /// Never accepts or reads any HMAC secret key.
    /// - For JWT inputs (or `.jwtDecode` mode), strips the `Signature:` value to `[REDACTED]` and redacts
    ///   sensitive claims in Header/Payload; undecodable JWTs have their 3rd segment stripped or are replaced with `[REDACTED]`.
    /// - For encoded-wrapped credentials (Base64 / Base64URL / Hex / GZIP / `\u` / `\x` / URL, etc.),
    ///   never forwards the raw encoded ciphertext when the decoded output contains secrets or a JWT:
    ///   instead redacts the locally decoded output and marks `usedOfflineDecodedOutput = true`.
    /// - Fallback defense: never lets raw sensitive/encoded ciphertext pass through unchanged when plaintext regex has 0 hits.
    static func prepareRedactedAIPayload(
        input: String,
        mode: CodecWorkbenchMode,
        outcome: CodecTransformOutcome? = nil
    ) -> CodecRedactedAIPayload {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return CodecRedactedAIPayload(payload: "", usedOfflineDecodedOutput: false)
        }

        let effectiveOutcome = outcome ?? transform(trimmed, mode: mode, secretKey: "")

        // 1. Direct JWT mode or raw JWT input
        if mode == .jwtDecode || looksLikeJWT(trimmed) {
            let jwtOutcome: CodecTransformOutcome = (mode == .jwtDecode)
                ? effectiveOutcome
                : transform(trimmed, mode: .jwtDecode, secretKey: "")
            if jwtOutcome.hasValidOutput {
                let stripped = redactDecodedJWTOutput(jwtOutcome.output)
                return CodecRedactedAIPayload(payload: stripped, usedOfflineDecodedOutput: true)
            }
            return CodecRedactedAIPayload(
                payload: redactUndecodableJWT(trimmed),
                usedOfflineDecodedOutput: false
            )
        }

        // 2. Decoded output contains a JWT or sensitive secret (e.g. Base64 / Hex / GZIP / \u / \x / URL wrapped credential)
        if effectiveOutcome.hasValidOutput,
           let redactedDecoded = redactDecodedCandidateIfSensitive(effectiveOutcome.output)
        {
            return CodecRedactedAIPayload(payload: redactedDecoded, usedOfflineDecodedOutput: true)
        }

        // 3. Even if the user switched to a non-decoding mode (e.g. urlEncode/sha256) while holding an encoded secret,
        //    check auto-detected decode output so encoded-wrapped secrets cannot slip through unchanged.
        let detected = detectMode(for: trimmed)
        if detected.isAutoDetected, detected.mode != mode {
            let detectedOutcome = transform(trimmed, mode: detected.mode, secretKey: "")
            if detectedOutcome.hasValidOutput,
               let redactedDecoded = redactDecodedCandidateIfSensitive(detectedOutcome.output)
            {
                return CodecRedactedAIPayload(payload: redactedDecoded, usedOfflineDecodedOutput: true)
            }
        }

        // 4. Plaintext secret directly in input
        if SensitiveContentGuard.containsSensitiveSecret(trimmed) {
            let redacted = SensitiveContentGuard.redactSensitiveSecrets(in: trimmed)
            let safePayload = (redacted != trimmed) ? redacted : "[REDACTED]"
            return CodecRedactedAIPayload(payload: safePayload, usedOfflineDecodedOutput: false)
        }

        // 5. Fallback defense: if outcome was flagged sensitive (excluding HMAC with non-sensitive message body),
        //    never pass raw unredacted ciphertext through.
        if effectiveOutcome.isSensitive && !mode.requiresSecretKey {
            return CodecRedactedAIPayload(payload: "[REDACTED]", usedOfflineDecodedOutput: false)
        }

        return CodecRedactedAIPayload(payload: trimmed, usedOfflineDecodedOutput: false)
    }

    private static func redactDecodedCandidateIfSensitive(_ decoded: String) -> String? {
        let trimmedDecoded = decoded.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedDecoded.isEmpty else { return nil }

        if looksLikeJWT(trimmedDecoded) {
            let jwtOutcome = transform(trimmedDecoded, mode: .jwtDecode, secretKey: "")
            if jwtOutcome.hasValidOutput {
                return redactDecodedJWTOutput(jwtOutcome.output)
            }
            return redactUndecodableJWT(trimmedDecoded)
        }

        if SensitiveContentGuard.containsSensitiveSecret(decoded) {
            let redacted = SensitiveContentGuard.redactSensitiveSecrets(in: decoded)
            return (redacted != decoded) ? redacted : "[REDACTED]"
        }

        return nil
    }

    private static func redactDecodedJWTOutput(_ decodedOutput: String) -> String {
        var result = decodedOutput
        if let sigRange = result.range(of: "Signature:\n") {
            let valueStart = sigRange.upperBound
            let valueEnd = result[valueStart...].firstIndex(of: "\n") ?? result.endIndex
            let sigValue = String(result[valueStart..<valueEnd]).trimmingCharacters(in: .whitespaces)
            if sigValue != "(空签名)" {
                result.replaceSubrange(valueStart..<valueEnd, with: "[REDACTED]")
            }
        }
        return SensitiveContentGuard.redactSensitiveSecrets(in: result)
    }

    private static func redactUndecodableJWT(_ raw: String) -> String {
        let redactedByGuard = SensitiveContentGuard.redactSensitiveSecrets(in: raw)
        if redactedByGuard != raw {
            return redactedByGuard
        }
        let hasBearer = raw.lowercased().hasPrefix("bearer ")
        let token = hasBearer ? String(raw.dropFirst(7)).trimmingCharacters(in: .whitespacesAndNewlines) : raw
        let parts = token.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        if parts.count == 3, !parts[0].isEmpty, !parts[1].isEmpty {
            let prefix = hasBearer ? "Bearer " : ""
            return "\(prefix)\(parts[0]).\(parts[1]).[REDACTED]"
        }
        return "[REDACTED]"
    }

    // MARK: - Private Error Type

    private struct CodecError: Error {
        let localizedMessage: String
    }

    // MARK: - Mode Dispatch

    private static func performTransform(
        _ rawInput: String,
        trimmed: String,
        mode: CodecWorkbenchMode,
        secretKey: String
    ) throws -> (String, String) {
        switch mode {
        case .urlDecode:
            return try urlDecodeAndSplitQuery(trimmed)
        case .urlEncode:
            let encoded = urlEncode(rawInput)
            return (encoded, "Percent-Encoded · \(encoded.utf8.count) B")
        case .base64Decode:
            let decoded = try decodeBase64ToText(trimmed)
            return (decoded, "UTF-8 · \(decoded.utf8.count) B")
        case .base64Encode:
            let encoded = Data(rawInput.utf8).base64EncodedString()
            return (encoded, "Base64 · \(encoded.count) chars")
        case .base64URLEncode:
            let encoded = Data(rawInput.utf8)
                .base64EncodedString()
                .replacingOccurrences(of: "+", with: "-")
                .replacingOccurrences(of: "/", with: "_")
                .replacingOccurrences(of: "=", with: "")
            return (encoded, "Base64URL · \(encoded.count) chars")
        case .unicodeDecode:
            let decoded = try decodeUnicodeEscapes(rawInput)
            return (decoded, "UTF-8 · \(decoded.count) 字")
        case .unicodeEncode:
            let encoded = encodeUnicodeEscapes(rawInput)
            return (encoded, "Unicode · \(encoded.count) chars")
        case .hexEscapeDecode:
            let decoded = try decodeHexEscapes(rawInput)
            return (decoded, "UTF-8 · \(decoded.utf8.count) B")
        case .hexEscapeEncode:
            let encoded = encodeHexEscapes(rawInput)
            return (encoded, "Hex Escape · \(encoded.count) chars")
        case .hexDecode:
            let decoded = try decodeHexBytesToText(trimmed)
            return (decoded, "UTF-8 · \(decoded.utf8.count) B")
        case .hexEncode:
            let encoded = Data(rawInput.utf8).map { String(format: "%02x", $0) }.joined(separator: " ")
            return (encoded, "Hex · \(rawInput.utf8.count) B")
        case .htmlEntityDecode:
            let decoded = decodeHTMLEntities(rawInput)
            return (decoded, "Text · \(decoded.count) 字")
        case .htmlEntityEncode:
            let encoded = encodeHTMLEntities(rawInput)
            return (encoded, "HTML Entities · \(encoded.count) chars")
        case .stringUnescape:
            let unescaped = try unescapeString(rawInput)
            return (unescaped, "Text · \(unescaped.count) 字")
        case .stringEscape:
            let escaped = escapeString(rawInput)
            return (escaped, "Escaped · \(escaped.count) chars")
        case .jsonPretty:
            let pretty = try formatJSON(trimmed, pretty: true)
            return (pretty, "JSON · 2 空格")
        case .jsonMinify:
            let minified = try formatJSON(trimmed, pretty: false)
            return (minified, "JSON · 压缩 \(minified.utf8.count) B")
        case .jwtDecode:
            let decoded = try decodeJWT(trimmed)
            return (decoded, String(localized: "JWT · 未验签"))
        case .cookieFormat:
            let formatted = try formatCookie(trimmed)
            return (formatted, "Cookie")
        case .md5:
            let digest = Insecure.MD5.hash(data: Data(rawInput.utf8))
            let hex = hexString(digest)
            return (hex, "MD5 · 32 chars")
        case .sha1:
            let digest = Insecure.SHA1.hash(data: Data(rawInput.utf8))
            let hex = hexString(digest)
            return (hex, "SHA-1 · 40 chars")
        case .sha256:
            let digest = SHA256.hash(data: Data(rawInput.utf8))
            let hex = hexString(digest)
            return (hex, "SHA-256 · 64 chars")
        case .hmacSHA256:
            guard !secretKey.isEmpty else {
                throw CodecError(localizedMessage: String(localized: "请输入 HMAC 密钥后再计算 HMAC-SHA256"))
            }
            let key = SymmetricKey(data: Data(secretKey.utf8))
            let code = HMAC<SHA256>.authenticationCode(for: Data(rawInput.utf8), using: key)
            return (hexString(code), "HMAC-SHA256 · 64 chars")
        case .hmacSHA1:
            guard !secretKey.isEmpty else {
                throw CodecError(localizedMessage: String(localized: "请输入 HMAC 密钥后再计算 HMAC-SHA1"))
            }
            let key = SymmetricKey(data: Data(secretKey.utf8))
            let code = HMAC<Insecure.SHA1>.authenticationCode(for: Data(rawInput.utf8), using: key)
            return (hexString(code), "HMAC-SHA1 · 40 chars")
        case .hmacMD5:
            guard !secretKey.isEmpty else {
                throw CodecError(localizedMessage: String(localized: "请输入 HMAC 密钥后再计算 HMAC-MD5"))
            }
            let key = SymmetricKey(data: Data(secretKey.utf8))
            let code = HMAC<Insecure.MD5>.authenticationCode(for: Data(rawInput.utf8), using: key)
            return (hexString(code), "HMAC-MD5 · 32 chars")
        case .gzipCompressBase64:
            let compressed = try gzipCompressRFC1952(Data(rawInput.utf8))
            let b64 = compressed.base64EncodedString()
            return (b64, "GZIP Base64 · \(compressed.count) B")
        case .gzipDecompressBase64:
            guard let rawBytes = decodeBase64Flexible(trimmed) else {
                throw CodecError(localizedMessage: String(localized: "输入不是有效的 Base64 / Base64URL 编码，无法解析 GZIP 字节流"))
            }
            let decompressed = try gzipDecompressRFC1952(rawBytes)
            guard let text = String(data: decompressed, encoding: .utf8) else {
                throw CodecError(localizedMessage: String(localized: "GZIP 解压成功（\(decompressed.count) 字节），但内容不是有效的 UTF-8 文本"))
            }
            return (text, "GZIP 解压 · \(decompressed.count) B")
        }
    }

    // MARK: - 1. URL & QueryString

    private static func urlEncode(_ input: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return input.addingPercentEncoding(withAllowedCharacters: allowed) ?? input
    }

    private static func urlDecodeAndSplitQuery(_ trimmed: String) throws -> (String, String) {
        // Validate percent sequences before decoding
        let chars = Array(trimmed)
        var i = 0
        while i < chars.count {
            if chars[i] == "%" {
                guard i + 2 < chars.count,
                      isHexDigit(chars[i + 1]),
                      isHexDigit(chars[i + 2])
                else {
                    throw CodecError(localizedMessage: String(localized: "包含无效的 URL 百分号转义序列（% 后需紧跟两位十六进制字符）"))
                }
                i += 3
            } else {
                i += 1
            }
        }

        let hasPercentEscape = chars.contains("%")
        let decodedFull: String
        if let decoded = trimmed.removingPercentEncoding {
            decodedFull = decoded
        } else if hasPercentEscape {
            throw CodecError(localizedMessage: String(localized: "URL 百分号解码结果不是有效的 UTF-8 文本"))
        } else {
            decodedFull = trimmed
        }

        // Parse query parameters if full URL with query or standalone query string
        var queryItems: [URLQueryItem] = []
        var basePart: String?
        if let components = URLComponents(string: trimmed),
           let items = components.queryItems,
           !items.isEmpty
        {
            queryItems = items
            var baseComponents = components
            baseComponents.query = nil
            basePart = baseComponents.string?.removingPercentEncoding ?? baseComponents.string
        } else if trimmed.contains("="), !trimmed.contains("://") {
            let rawQuery = trimmed.hasPrefix("?") ? String(trimmed.dropFirst()) : trimmed
            if let components = URLComponents(string: "https://example.invalid?\(rawQuery)"),
               let items = components.queryItems,
               !items.isEmpty,
               items.allSatisfy({ !$0.name.isEmpty })
            {
                queryItems = items
            }
        }

        if queryItems.isEmpty {
            return (decodedFull, "URL 解码 · \(decodedFull.utf8.count) B")
        }

        var lines: [String] = []
        if let basePart, !basePart.isEmpty {
            lines.append(decodedFull)
            lines.append("")
            lines.append("Query 参数（\(queryItems.count) 项）：")
        } else {
            lines.append("Query 参数（\(queryItems.count) 项）：")
        }
        for item in queryItems {
            let rawVal = item.value ?? ""
            let decodedVal = rawVal.replacingOccurrences(of: "+", with: " ").removingPercentEncoding ?? rawVal
            lines.append("\(item.name) = \(decodedVal)")
        }
        return (lines.joined(separator: "\n"), "URL · \(queryItems.count) 参数")
    }

    // MARK: - 2. Base64 / Base64URL

    static func decodeBase64Flexible(_ input: String) -> Data? {
        let stripped = input.components(separatedBy: .whitespacesAndNewlines).joined()
        guard !stripped.isEmpty else { return nil }
        // Validate allowed Base64 / Base64URL characters
        let validSet = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/=-_")
        guard stripped.unicodeScalars.allSatisfy({ validSet.contains($0) }) else {
            return nil
        }
        var normalized = stripped
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let remainder = normalized.count % 4
        if remainder == 1 {
            return nil
        }
        if remainder > 0 {
            normalized.append(String(repeating: "=", count: 4 - remainder))
        }
        return Data(base64Encoded: normalized)
    }

    private static func decodeBase64ToText(_ trimmed: String) throws -> String {
        guard let data = decodeBase64Flexible(trimmed) else {
            throw CodecError(localizedMessage: String(localized: "输入不是有效的 Base64 或 Base64URL 编码（包含非法字符或长度不合法）"))
        }
        guard let text = String(data: data, encoding: .utf8) else {
            let hexPreview = data.prefix(64).map { String(format: "%02x", $0) }.joined(separator: " ")
            throw CodecError(localizedMessage: String(localized: "Base64 解码得到 \(data.count) 字节非 UTF-8 二进制数据（前段 Hex：\(hexPreview)）"))
        }
        return text
    }

    // MARK: - 3. Unicode Escapes (\uXXXX / \u{XXXXX})

    private static func decodeUnicodeEscapes(_ input: String) throws -> String {
        let chars = Array(input)
        var output = ""
        output.reserveCapacity(chars.count)
        var i = 0
        var decodedCount = 0

        while i < chars.count {
            if chars[i] == "\\", i + 1 < chars.count, chars[i + 1] == "u" {
                if i + 2 < chars.count, chars[i + 2] == "{" {
                    // \u{XXXXX}
                    var end = i + 3
                    while end < chars.count, chars[end] != "}" {
                        end += 1
                    }
                    guard end < chars.count else {
                        throw CodecError(localizedMessage: String(localized: "Unicode 转义 \\u{...} 缺少闭合花括号"))
                    }
                    let hexStr = String(chars[(i + 3)..<end])
                    guard !hexStr.isEmpty, hexStr.count <= 8,
                          let codePoint = UInt32(hexStr, radix: 16),
                          let scalar = UnicodeScalar(codePoint)
                    else {
                        throw CodecError(localizedMessage: String(localized: "无效的 Unicode 码点：\\u{\(hexStr)}"))
                    }
                    output.unicodeScalars.append(scalar)
                    decodedCount += 1
                    i = end + 1
                    continue
                } else if i + 5 < chars.count {
                    let hexStr = String(chars[(i + 2)..<(i + 6)])
                    guard let codeUnit = UInt16(hexStr, radix: 16) else {
                        throw CodecError(localizedMessage: String(localized: "无效的 Unicode 转义序列：\\u\(hexStr)"))
                    }
                    // Handle UTF-16 surrogate pair (\uD800-\uDBFF followed by \uDC00-\uDFFF)
                    if (0xD800...0xDBFF).contains(codeUnit),
                       i + 11 < chars.count,
                       chars[i + 6] == "\\",
                       chars[i + 7] == "u"
                    {
                        let lowHex = String(chars[(i + 8)..<(i + 12)])
                        if let lowUnit = UInt16(lowHex, radix: 16),
                           (0xDC00...0xDFFF).contains(lowUnit)
                        {
                            let combined = 0x10000 + ((UInt32(codeUnit) - 0xD800) << 10) + (UInt32(lowUnit) - 0xDC00)
                            if let scalar = UnicodeScalar(combined) {
                                output.unicodeScalars.append(scalar)
                                decodedCount += 1
                                i += 12
                                continue
                            }
                        }
                    }
                    guard let scalar = UnicodeScalar(codeUnit) else {
                        throw CodecError(localizedMessage: String(localized: "存在孤立的 UTF-16 代理项：\\u\(hexStr)"))
                    }
                    output.unicodeScalars.append(scalar)
                    decodedCount += 1
                    i += 6
                    continue
                } else {
                    throw CodecError(localizedMessage: String(localized: "不完整的 Unicode 转义序列（\\u 后不足 4 位十六进制）"))
                }
            }
            output.append(chars[i])
            i += 1
        }

        guard decodedCount > 0 else {
            throw CodecError(localizedMessage: String(localized: "未检测到 \\uXXXX 或 \\u{XXXXX} 格式的 Unicode 转义序列"))
        }
        return output
    }

    private static func encodeUnicodeEscapes(_ input: String) -> String {
        var result = ""
        result.reserveCapacity(input.count * 2)
        for scalar in input.unicodeScalars {
            if scalar.isASCII && scalar.value >= 0x20 && scalar.value <= 0x7E {
                result.unicodeScalars.append(scalar)
            } else if scalar.value <= 0xFFFF {
                result += String(format: "\\u%04x", scalar.value)
            } else {
                // Emit UTF-16 surrogate pair for maximum compatibility with JSON/JS/Java
                let v = scalar.value - 0x10000
                let high = 0xD800 + (v >> 10)
                let low = 0xDC00 + (v & 0x3FF)
                result += String(format: "\\u%04x\\u%04x", high, low)
            }
        }
        return result
    }

    // MARK: - 4. UTF-16 / Hex Escapes (\xXX)

    private static func decodeHexEscapes(_ input: String) throws -> String {
        let chars = Array(input)
        var bytes: [UInt8] = []
        bytes.reserveCapacity(chars.count)
        var i = 0
        var decodedCount = 0

        while i < chars.count {
            if chars[i] == "\\", i + 1 < chars.count, chars[i + 1] == "x" {
                guard i + 3 < chars.count else {
                    throw CodecError(localizedMessage: String(localized: "不完整的 \\x 转义序列（\\x 后不足 2 位十六进制）"))
                }
                let hexStr = String(chars[(i + 2)..<(i + 4)])
                guard let byte = UInt8(hexStr, radix: 16) else {
                    throw CodecError(localizedMessage: String(localized: "无效的十六进制转义序列：\\x\(hexStr)"))
                }
                bytes.append(byte)
                decodedCount += 1
                i += 4
            } else {
                bytes.append(contentsOf: String(chars[i]).utf8)
                i += 1
            }
        }

        guard decodedCount > 0 else {
            throw CodecError(localizedMessage: String(localized: "未检测到 \\xXX 格式的十六进制转义序列"))
        }
        guard let decoded = String(bytes: bytes, encoding: .utf8) else {
            throw CodecError(localizedMessage: String(localized: "\\x 转义解码得到的字节序列不是有效的 UTF-8 文本"))
        }
        return decoded
    }

    private static func encodeHexEscapes(_ input: String) -> String {
        Data(input.utf8).map { String(format: "\\x%02x", $0) }.joined()
    }

    // MARK: - 5. Hex / ASCII

    static func parseHexBytes(_ input: String) -> Data? {
        var cleaned = input
            .replacingOccurrences(of: "0x", with: "")
            .replacingOccurrences(of: "0X", with: "")
        cleaned.removeAll(where: { $0.isWhitespace || $0 == ":" || $0 == "-" })
        guard !cleaned.isEmpty, cleaned.count.isMultiple(of: 2) else { return nil }
        var data = Data()
        data.reserveCapacity(cleaned.count / 2)
        var index = cleaned.startIndex
        while index < cleaned.endIndex {
            let next = cleaned.index(index, offsetBy: 2)
            guard let byte = UInt8(cleaned[index..<next], radix: 16) else {
                return nil
            }
            data.append(byte)
            index = next
        }
        return data
    }

    private static func decodeHexBytesToText(_ trimmed: String) throws -> String {
        guard let data = parseHexBytes(trimmed) else {
            throw CodecError(localizedMessage: String(localized: "输入不是有效的偶数长度十六进制字节串（仅允许 0-9、a-f、空格或冒号分隔）"))
        }
        guard let text = String(data: data, encoding: .utf8) else {
            throw CodecError(localizedMessage: String(localized: "Hex 解析得到 \(data.count) 字节，但无法解码为有效 UTF-8 文本"))
        }
        return text
    }

    // MARK: - 6. HTML Entities

    private static let namedHTMLEntities: [String: String] = [
        "amp": "&",
        "lt": "<",
        "gt": ">",
        "quot": "\"",
        "apos": "'",
        "nbsp": "\u{00A0}",
        "copy": "©",
        "reg": "®",
        "trade": "™",
        "mdash": "—",
        "ndash": "–",
        "hellip": "…",
    ]

    private static func decodeHTMLEntities(_ input: String) -> String {
        let chars = Array(input)
        var result = ""
        result.reserveCapacity(chars.count)
        var i = 0
        while i < chars.count {
            if chars[i] == "&" {
                var semi = i + 1
                while semi < chars.count && semi - i <= 12 && chars[semi] != ";" && chars[semi] != "&" {
                    semi += 1
                }
                if semi < chars.count && chars[semi] == ";" && semi > i + 1 {
                    let entity = String(chars[(i + 1)..<semi])
                    if entity.hasPrefix("#x") || entity.hasPrefix("#X") {
                        let hex = String(entity.dropFirst(2))
                        if let val = UInt32(hex, radix: 16), let scalar = UnicodeScalar(val) {
                            result.unicodeScalars.append(scalar)
                            i = semi + 1
                            continue
                        }
                    } else if entity.hasPrefix("#") {
                        let dec = String(entity.dropFirst(1))
                        if let val = UInt32(dec, radix: 10), let scalar = UnicodeScalar(val) {
                            result.unicodeScalars.append(scalar)
                            i = semi + 1
                            continue
                        }
                    } else if let mapped = namedHTMLEntities[entity.lowercased()] {
                        result += mapped
                        i = semi + 1
                        continue
                    }
                }
            }
            result.append(chars[i])
            i += 1
        }
        return result
    }

    private static func encodeHTMLEntities(_ input: String) -> String {
        var result = ""
        result.reserveCapacity(input.count + 16)
        for ch in input {
            switch ch {
            case "&": result += "&amp;"
            case "<": result += "&lt;"
            case ">": result += "&gt;"
            case "\"": result += "&quot;"
            case "'": result += "&#39;"
            case "\u{00A0}": result += "&nbsp;"
            default: result.append(ch)
            }
        }
        return result
    }

    // MARK: - 7. String Escape / Unescape

    private static func escapeString(_ input: String) -> String {
        var result = ""
        result.reserveCapacity(input.count + 8)
        for ch in input {
            switch ch {
            case "\\": result += "\\\\"
            case "\"": result += "\\\""
            case "\n": result += "\\n"
            case "\r": result += "\\r"
            case "\t": result += "\\t"
            default: result.append(ch)
            }
        }
        return result
    }

    private static func unescapeString(_ input: String) throws -> String {
        let chars = Array(input)
        var result = ""
        result.reserveCapacity(chars.count)
        var i = 0
        while i < chars.count {
            if chars[i] == "\\" {
                guard i + 1 < chars.count else {
                    throw CodecError(localizedMessage: String(localized: "字符串末尾存在未闭合的反斜杠转义符"))
                }
                let next = chars[i + 1]
                switch next {
                case "n": result.append("\n")
                case "r": result.append("\r")
                case "t": result.append("\t")
                case "\"": result.append("\"")
                case "'": result.append("'")
                case "\\": result.append("\\")
                case "/": result.append("/")
                default:
                    result.append("\\")
                    result.append(next)
                }
                i += 2
            } else {
                result.append(chars[i])
                i += 1
            }
        }
        return result
    }

    // MARK: - 8. JSON Pretty / Minify

    private static func formatJSON(_ trimmed: String, pretty: Bool) throws -> String {
        guard let data = trimmed.data(using: .utf8) else {
            throw CodecError(localizedMessage: String(localized: "输入无法按 UTF-8 编码解析为 JSON"))
        }
        let object: Any
        do {
            object = try JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
        } catch {
            throw CodecError(localizedMessage: String(localized: "无效的 JSON 格式：\(error.localizedDescription)"))
        }
        guard JSONSerialization.isValidJSONObject(object) else {
            throw CodecError(localizedMessage: String(localized: "输入不是完整的 JSON 对象或数组（需以 { } 或 [ ] 包裹）"))
        }
        var options: JSONSerialization.WritingOptions = [.sortedKeys, .withoutEscapingSlashes]
        if pretty {
            options.insert(.prettyPrinted)
        }
        let formattedData = try JSONSerialization.data(withJSONObject: object, options: options)
        guard var formatted = String(data: formattedData, encoding: .utf8) else {
            throw CodecError(localizedMessage: String(localized: "JSON 序列化输出失败"))
        }
        if pretty {
            // Normalize Foundation's 2-space pretty indentation consistently
            formatted = formatted.replacingOccurrences(of: " : ", with: ": ")
        }
        return formatted
    }

    // MARK: - 9. JWT Offline Decode

    private static func decodeJWT(_ trimmed: String) throws -> String {
        let token = trimmed.hasPrefix("Bearer ") || trimmed.hasPrefix("bearer ")
            ? String(trimmed.dropFirst(7)).trimmingCharacters(in: .whitespacesAndNewlines)
            : trimmed
        let parts = token.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 3, !parts[0].isEmpty, !parts[1].isEmpty else {
            throw CodecError(localizedMessage: String(localized: "不是有效的三段式 JWT（需为 header.payload.signature 结构）"))
        }
        guard let headerData = decodeBase64Flexible(parts[0]),
              let headerObj = try? JSONSerialization.jsonObject(with: headerData) as? [String: Any]
        else {
            throw CodecError(localizedMessage: String(localized: "JWT Header 段不是合法的 Base64URL JSON"))
        }
        guard let payloadData = decodeBase64Flexible(parts[1]),
              let payloadObj = try? JSONSerialization.jsonObject(with: payloadData) as? [String: Any]
        else {
            throw CodecError(localizedMessage: String(localized: "JWT Payload 段不是合法的 Base64URL JSON"))
        }

        let headerJSON = prettyJSONString(headerObj)
        let payloadJSON = prettyJSONString(payloadObj)

        var sections: [String] = []
        sections.append("// 离线解码（未验签，不校验签名合法性）")

        // Human-readable timestamps for exp / iat / nbf
        let formatter = ISO8601DateFormatter()
        formatter.timeZone = .current
        formatter.formatOptions = [.withFullDate, .withTime, .withSpaceBetweenDateAndTime, .withTimeZone]
        var timeNotes: [String] = []
        for claim in [("iat", "签发时间"), ("nbf", "生效时间"), ("exp", "过期时间")] {
            if let numeric = numericTimestamp(payloadObj[claim.0]) {
                let date = Date(timeIntervalSince1970: numeric)
                let expiredTag = (claim.0 == "exp" && date < Date()) ? "（已过期）" : ""
                timeNotes.append("  \(claim.0) (\(claim.1)): \(formatter.string(from: date))\(expiredTag)")
            }
        }
        if !timeNotes.isEmpty {
            sections.append("时间声明：\n" + timeNotes.joined(separator: "\n"))
        }

        sections.append("Header:\n\(headerJSON)")
        sections.append("Payload:\n\(payloadJSON)")
        sections.append("Signature:\n\(parts[2].isEmpty ? "(空签名)" : parts[2])")
        return sections.joined(separator: "\n\n")
    }

    private static func numericTimestamp(_ value: Any?) -> TimeInterval? {
        if let n = value as? NSNumber { return n.doubleValue }
        if let d = value as? Double { return d }
        if let i = value as? Int { return TimeInterval(i) }
        return nil
    }

    private static func prettyJSONString(_ dict: [String: Any]) -> String {
        guard let data = try? JSONSerialization.data(
            withJSONObject: dict,
            options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        ),
              let str = String(data: data, encoding: .utf8)
        else {
            return "{}"
        }
        return str.replacingOccurrences(of: " : ", with: ": ")
    }

    // MARK: - 10. Cookie Formatting

    private static func formatCookie(_ trimmed: String) throws -> String {
        var raw = trimmed
        if raw.lowercased().hasPrefix("cookie:") {
            raw = String(raw.dropFirst("cookie:".count)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let pairs = raw.split(separator: ";").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        guard !pairs.isEmpty, pairs.contains(where: { $0.contains("=") }) else {
            throw CodecError(localizedMessage: String(localized: "未检测到有效的 Cookie 键值对（需包含 key=value 格式）"))
        }
        var lines: [String] = []
        for pair in pairs {
            if let eqIdx = pair.firstIndex(of: "=") {
                let key = String(pair[..<eqIdx]).trimmingCharacters(in: .whitespaces)
                let val = String(pair[pair.index(after: eqIdx)...]).trimmingCharacters(in: .whitespaces)
                if let decoded = val.removingPercentEncoding, decoded != val {
                    lines.append("\(key) = \(val)\n  ↳ URL 解码: \(decoded)")
                } else {
                    lines.append("\(key) = \(val)")
                }
            } else {
                lines.append(pair)
            }
        }
        return lines.joined(separator: "\n")
    }

    // MARK: - 11 & 12. Hex Helper for CryptoKit

    private static func hexString<S: Sequence>(_ bytes: S) -> String where S.Element == UInt8 {
        bytes.map { String(format: "%02x", $0) }.joined()
    }

    // MARK: - 13. RFC 1952 GZIP Compress & Decompress (zlib)

    static func gzipCompressRFC1952(_ data: Data) throws -> Data {
        guard data.count <= Int(uInt.max) else {
            throw CodecError(localizedMessage: String(localized: "输入数据超过 zlib 单次压缩长度上限"))
        }
        var stream = z_stream()
        let initStatus = deflateInit2_(
            &stream,
            Z_DEFAULT_COMPRESSION,
            Z_DEFLATED,
            MAX_WBITS + 16,
            8,
            Z_DEFAULT_STRATEGY,
            ZLIB_VERSION,
            Int32(MemoryLayout<z_stream>.size)
        )
        guard initStatus == Z_OK else {
            throw CodecError(localizedMessage: String(localized: "GZIP 压缩器初始化失败（zlib 错误码 \(initStatus)）"))
        }
        defer { deflateEnd(&stream) }

        var output = Data()
        let chunkSize = 16_384
        var buffer = [UInt8](repeating: 0, count: chunkSize)

        let status: Int32 = data.withUnsafeBytes { rawBuf in
            stream.next_in = UnsafeMutablePointer<Bytef>(
                mutating: rawBuf.bindMemory(to: Bytef.self).baseAddress
            )
            stream.avail_in = uInt(data.count)

            var deflateStatus: Int32 = Z_OK
            repeat {
                buffer.withUnsafeMutableBytes { outBuf in
                    stream.next_out = outBuf.bindMemory(to: Bytef.self).baseAddress
                    stream.avail_out = uInt(chunkSize)
                    deflateStatus = deflate(&stream, Z_FINISH)
                }
                let produced = chunkSize - Int(stream.avail_out)
                if produced > 0 {
                    output.append(contentsOf: buffer[0..<produced])
                }
            } while deflateStatus == Z_OK
            return deflateStatus
        }

        guard status == Z_STREAM_END else {
            throw CodecError(localizedMessage: String(localized: "GZIP 压缩未正常结束（zlib 错误码 \(status)）"))
        }
        return output
    }

    static func gzipDecompressRFC1952(_ data: Data, maxOutputBytes: Int = maxGzipDecompressedBytes) throws -> Data {
        guard data.count <= Int(uInt.max) else {
            throw CodecError(localizedMessage: String(localized: "输入数据超过 zlib 单次解压长度上限"))
        }
        guard data.count >= 2,
              data[data.startIndex] == 0x1F,
              data[data.index(after: data.startIndex)] == 0x8B
        else {
            throw CodecError(localizedMessage: String(localized: "输入字节流缺少有效的 RFC 1952 GZIP 魔数头（0x1F 0x8B）"))
        }

        var stream = z_stream()
        let initStatus = inflateInit2_(
            &stream,
            MAX_WBITS + 16,
            ZLIB_VERSION,
            Int32(MemoryLayout<z_stream>.size)
        )
        guard initStatus == Z_OK else {
            throw CodecError(localizedMessage: String(localized: "GZIP 解压器初始化失败（zlib 错误码 \(initStatus)）"))
        }
        defer { inflateEnd(&stream) }

        var output = Data()
        let chunkSize = 16_384
        var buffer = [UInt8](repeating: 0, count: chunkSize)
        var exceededLimit = false

        let status: Int32 = data.withUnsafeBytes { rawBuf in
            stream.next_in = UnsafeMutablePointer<Bytef>(
                mutating: rawBuf.bindMemory(to: Bytef.self).baseAddress
            )
            stream.avail_in = uInt(data.count)

            var inflateStatus: Int32 = Z_OK
            repeat {
                buffer.withUnsafeMutableBytes { outBuf in
                    stream.next_out = outBuf.bindMemory(to: Bytef.self).baseAddress
                    stream.avail_out = uInt(chunkSize)
                    inflateStatus = inflate(&stream, Z_NO_FLUSH)
                }
                let produced = chunkSize - Int(stream.avail_out)
                if produced > 0 {
                    if output.count + produced > maxOutputBytes {
                        exceededLimit = true
                        return Z_MEM_ERROR
                    }
                    output.append(contentsOf: buffer[0..<produced])
                }
            } while inflateStatus == Z_OK
            return inflateStatus
        }

        if exceededLimit {
            throw CodecError(localizedMessage: String(localized: "GZIP 解压体积超过安全上限（10 MB），已中止以防解压炸弹"))
        }
        guard status == Z_STREAM_END else {
            throw CodecError(localizedMessage: String(localized: "GZIP 数据已损坏或被截断，无法完成解压（zlib 错误码 \(status)）"))
        }
        return output
    }

    // MARK: - Detection Helpers

    private static func looksLikeJWT(_ trimmed: String) -> Bool {
        let token = trimmed.hasPrefix("Bearer ") || trimmed.hasPrefix("bearer ")
            ? String(trimmed.dropFirst(7)).trimmingCharacters(in: .whitespacesAndNewlines)
            : trimmed
        let parts = token.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 3, !parts[0].isEmpty, !parts[1].isEmpty else { return false }
        let b64URLSet = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_")
        guard parts.allSatisfy({ $0.unicodeScalars.allSatisfy { b64URLSet.contains($0) } }) else {
            return false
        }
        guard let headerData = decodeBase64Flexible(parts[0]),
              let header = try? JSONSerialization.jsonObject(with: headerData) as? [String: Any],
              header["alg"] != nil
        else {
            return false
        }
        return true
    }

    private static func looksLikeValidJSON(_ trimmed: String) -> Bool {
        guard (trimmed.hasPrefix("{") && trimmed.hasSuffix("}"))
            || (trimmed.hasPrefix("[") && trimmed.hasSuffix("]")),
              let data = trimmed.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data)
        else {
            return false
        }
        return JSONSerialization.isValidJSONObject(obj)
    }

    private static func containsUnicodeEscape(_ text: String) -> Bool {
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        return unicodeEscapeRegex?.firstMatch(in: text, options: [], range: range) != nil
    }

    private static func containsHexEscape(_ text: String) -> Bool {
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        return hexEscapeRegex?.firstMatch(in: text, options: [], range: range) != nil
    }

    private static func looksLikeURLEncodedOrQueryString(_ trimmed: String) -> Bool {
        let range = NSRange(trimmed.startIndex..<trimmed.endIndex, in: trimmed)
        if percentEscapeRegex?.firstMatch(in: trimmed, options: [], range: range) != nil,
           let decoded = trimmed.removingPercentEncoding,
           decoded != trimmed
        {
            return true
        }
        if trimmed.contains("="), trimmed.contains("&"), !trimmed.contains("\n") {
            let rawQuery = trimmed.hasPrefix("?") ? String(trimmed.dropFirst()) : trimmed
            let pairs = rawQuery.split(separator: "&")
            if pairs.count >= 2 && pairs.allSatisfy({ $0.contains("=") }) {
                return true
            }
        }
        return false
    }

    private static func isReadableDecodedText(_ text: String) -> Bool {
        guard !text.isEmpty else { return false }
        var printable = 0
        var total = 0
        for scalar in text.unicodeScalars {
            total += 1
            if scalar.value == 0 || scalar.value == 0xFFFD {
                return false
            }
            if scalar == "\n" || scalar == "\r" || scalar == "\t"
                || (!CharacterSet.controlCharacters.contains(scalar))
            {
                printable += 1
            }
        }
        guard total > 0 else { return false }
        return Double(printable) / Double(total) >= 0.90
    }

    private static func isHexDigit(_ ch: Character) -> Bool {
        guard let ascii = ch.asciiValue else { return false }
        return (ascii >= 48 && ascii <= 57)
            || (ascii >= 65 && ascii <= 70)
            || (ascii >= 97 && ascii <= 102)
    }

    private static let unicodeEscapeRegex = try? NSRegularExpression(
        pattern: #"\\u(?:[0-9a-fA-F]{4}|\{[0-9a-fA-F]{1,6}\})"#
    )
    private static let hexEscapeRegex = try? NSRegularExpression(
        pattern: #"\\x[0-9a-fA-F]{2}"#
    )
    private static let percentEscapeRegex = try? NSRegularExpression(
        pattern: #"%[0-9a-fA-F]{2}"#
    )
}
