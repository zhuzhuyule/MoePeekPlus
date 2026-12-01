import Defaults
import Foundation

/// OCR routing strategy: local Apple Vision only (default) or self-hosted gateway first with local fallback.
enum OCRRoutingStrategy: String, CaseIterable, Codable, Sendable, Defaults.Serializable {
    case appleVisionOnly
    case gatewayFirst
    case vlmFirst

    var displayName: String {
        switch self {
        case .appleVisionOnly: String(localized: "仅本地 Apple Vision（默认零外发）")
        case .gatewayFirst: String(localized: "自有网关优先（失败自动回退本地 Vision）")
        case .vlmFirst: String(localized: "自定义 VLM 模型 OCR（公式/表格/复杂排版，失败回退本地 Vision）")
        }
    }
}

/// Built-in presets for self-hosted OCR gateways (HQ-89) plus custom HTTP/HTTPS endpoint support.
enum OCRGatewayPreset: String, CaseIterable, Codable, Sendable, Defaults.Serializable {
    case indra
    case rapidOCR
    case custom

    static let indraDefaultURL = "https://gw.ause.cc/ocr/v1/ocr"
    static let rapidOCRDefaultURL = "https://gw.ause.cc/ocr-photo/v1/ocr/photo"

    var displayName: String {
        switch self {
        case .indra: String(localized: "Indra 文档 OCR (gw.ause.cc)")
        case .rapidOCR: String(localized: "RapidOCR 拍照 OCR (gw.ause.cc)")
        case .custom: String(localized: "自定义 OCR 网关 URL")
        }
    }

    var defaultEndpointURLString: String? {
        switch self {
        case .indra: Self.indraDefaultURL
        case .rapidOCR: Self.rapidOCRDefaultURL
        case .custom: nil
        }
    }

    var engineKind: OCREngineKind {
        switch self {
        case .indra: .gatewayIndra
        case .rapidOCR: .gatewayRapidOCR
        case .custom: .gatewayCustom
        }
    }
}

enum GatewayOCRError: LocalizedError, Sendable, Equatable {
    case invalidEndpointURL(String)
    case invalidResponse
    case httpError(statusCode: Int, message: String)
    case unreadablePayload

    var errorDescription: String? {
        switch self {
        case let .invalidEndpointURL(raw):
            return String(localized: "OCR 网关地址无效：\(raw)")
        case .invalidResponse:
            return String(localized: "OCR 网关响应异常")
        case let .httpError(statusCode, message):
            let suffix = message.isEmpty ? "" : " (\(message.prefix(120)))"
            return String(localized: "HTTP \(statusCode)\(suffix)")
        case .unreadablePayload:
            return String(localized: "无法解析 OCR 网关返回结果")
        }
    }
}

/// Self-hosted OCR gateway provider (HQ-89):
/// Uploads compressed JPEG screenshots via `multipart/form-data` with optional `X-Gw-Token` auth header
/// and resiliently parses JSON (`text`/`result`/`markdown`/`content`/`data`/`lines`/`results`/`blocks`)
/// or plain-text responses.
struct GatewayOCRProvider: OCRProvider {
    /// Maximum accepted gateway response payload size (4 MiB) before triggering fallback.
    static let maxResponseBytes: Int = 4 * 1024 * 1024

    let endpointURLString: String
    let engineKind: OCREngineKind
    let gatewayToken: String?
    let timeoutInterval: TimeInterval
    private let session: URLSession

    init(
        endpointURLString: String,
        engineKind: OCREngineKind,
        gatewayToken: String?,
        timeoutInterval: TimeInterval = 8,
        session: URLSession = translationURLSession
    ) {
        self.endpointURLString = endpointURLString
        self.engineKind = engineKind
        self.gatewayToken = gatewayToken
        self.timeoutInterval = timeoutInterval
        self.session = session
    }

    /// Validates `http://` or `https://` endpoint URL with non-empty host.
    static func validatedEndpointURL(from raw: String) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let components = URLComponents(string: trimmed),
              let scheme = components.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = components.host,
              !host.isEmpty
        else {
            return nil
        }
        return components.url
    }

    /// Builds a `multipart/form-data` POST request containing the screenshot JPEG bytes and `X-Gw-Token`.
    func buildRequest(for screenshot: CapturedScreenshot, boundary: String = "MoePeekPlus-\(UUID().uuidString)") throws -> URLRequest {
        guard let url = Self.validatedEndpointURL(from: endpointURLString) else {
            throw GatewayOCRError.invalidEndpointURL(endpointURLString)
        }

        var body = Data()
        body.append("--\(boundary)\r\n".data(using: .utf8)!)
        body.append("Content-Disposition: form-data; name=\"file\"; filename=\"screenshot.jpg\"\r\n".data(using: .utf8)!)
        body.append("Content-Type: image/jpeg\r\n\r\n".data(using: .utf8)!)
        body.append(screenshot.jpegData)
        body.append("\r\n--\(boundary)--\r\n".data(using: .utf8)!)

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = timeoutInterval
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json, text/plain;q=0.9, */*;q=0.8", forHTTPHeaderField: "Accept")
        if let token = gatewayToken?.trimmingCharacters(in: .whitespacesAndNewlines), !token.isEmpty {
            request.setValue(token, forHTTPHeaderField: "X-Gw-Token")
        }
        request.httpBody = body
        return request
    }

    func recognize(screenshot: CapturedScreenshot) async throws -> OCRResult {
        let start = CFAbsoluteTimeGetCurrent()
        let request = try buildRequest(for: screenshot)
        let (data, response) = try await session.data(for: request)

        guard let httpResponse = response as? HTTPURLResponse else {
            throw GatewayOCRError.invalidResponse
        }
        guard (200...299).contains(httpResponse.statusCode) else {
            let boundedErrorData = data.prefix(2_048)
            let rawBody = String(decoding: boundedErrorData, as: UTF8.self)
            let bodyText = TranslationError.sanitizedErrorMessage(rawBody, maxLength: 120)
            throw GatewayOCRError.httpError(statusCode: httpResponse.statusCode, message: bodyText)
        }

        guard data.count <= Self.maxResponseBytes else {
            throw GatewayOCRError.unreadablePayload
        }

        let contentType = httpResponse.value(forHTTPHeaderField: "Content-Type")
        let extracted = try Self.extractText(from: data, contentType: contentType)
        let elapsedMs = max(1, Int(((CFAbsoluteTimeGetCurrent() - start) * 1000).rounded()))
        return OCRResult(text: extracted, engine: engineKind, durationMs: elapsedMs)
    }

    /// Resiliently parses Indra / RapidOCR / custom gateway JSON or plain-text responses,
    /// rejecting oversized payloads (> `maxResponseBytes`), `text/html` responses, and HTML error pages
    /// so `OCRServiceRouter` falls back cleanly to on-device Apple Vision.
    static func extractText(from data: Data, contentType: String? = nil) throws -> String {
        guard data.count <= Self.maxResponseBytes else {
            throw GatewayOCRError.unreadablePayload
        }
        if let contentType, contentType.lowercased().contains("text/html") {
            throw GatewayOCRError.unreadablePayload
        }
        guard !data.isEmpty else { return "" }

        if let jsonObject = try? JSONSerialization.jsonObject(with: data) {
            if let extracted = extractText(fromJSON: jsonObject) {
                return extracted
            }
            throw GatewayOCRError.unreadablePayload
        }

        if let plain = String(data: data, encoding: .utf8) {
            let trimmed = plain.trimmingCharacters(in: .whitespacesAndNewlines)
            if Self.looksLikeHTMLDocument(trimmed) {
                throw GatewayOCRError.unreadablePayload
            }
            return trimmed
        }
        throw GatewayOCRError.unreadablePayload
    }

    private static func looksLikeHTMLDocument(_ text: String) -> Bool {
        let withoutBOM = text.hasPrefix("\u{FEFF}") ? String(text.dropFirst()) : text
        let leading = withoutBOM.trimmingCharacters(in: .whitespacesAndNewlines).prefix(32).lowercased()
        return leading.hasPrefix("<!doctype html") || leading.hasPrefix("<html")
    }

    private static func extractText(fromJSON object: Any) -> String? {
        if let string = object as? String {
            return string
        }

        if let dict = object as? [String: Any] {
            // Direct string fields (priority order)
            for key in ["text", "markdown", "content", "result", "ocr_text"] {
                if let value = dict[key] as? String {
                    return value
                }
            }

            // Nested data / result dictionary or array
            for containerKey in ["data", "result", "output"] {
                if let nested = dict[containerKey], let extracted = extractText(fromJSON: nested) {
                    return extracted
                }
            }

            // Array of lines / items / results / blocks
            for arrayKey in ["lines", "results", "blocks", "items", "paragraphs"] {
                if let array = dict[arrayKey] as? [Any] {
                    let parts = array.compactMap { extractText(fromJSON: $0) }
                        .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                        .filter { !$0.isEmpty }
                    return parts.joined(separator: "\n")
                }
            }
            return nil
        }

        if let array = object as? [Any] {
            let parts = array.compactMap { extractText(fromJSON: $0) }
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            return parts.joined(separator: "\n")
        }

        return nil
    }
}
