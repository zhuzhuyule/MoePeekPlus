import AppKit
import CoreGraphics
import CryptoKit
import Foundation
import ImageIO
import UniformTypeIdentifiers
import Vision

/// OCR engine identifier.
/// Phase 1 ships with `.appleVision` (on-device, zero network).
/// `.remoteGateway` is reserved as the Phase 2 extension seam (no remote OCR calls in Phase 1).
enum OCREngineKind: String, Sendable, Equatable, Codable {
    case appleVision
    case gatewayIndra
    case gatewayRapidOCR
    case gatewayCustom
    case remoteGateway
    case vlmModel

    var displayName: String {
        switch self {
        case .appleVision: String(localized: "Apple Vision")
        case .gatewayIndra: String(localized: "Indra 网关")
        case .gatewayRapidOCR: String(localized: "RapidOCR 网关")
        case .gatewayCustom, .remoteGateway: String(localized: "自有网关 OCR")
        case .vlmModel: String(localized: "VLM 模型 OCR")
        }
    }

    var isSelfHostedGateway: Bool {
        switch self {
        case .gatewayIndra, .gatewayRapidOCR, .gatewayCustom, .remoteGateway:
            return true
        case .appleVision, .vlmModel:
            return false
        }
    }
}

/// In-memory compressed screenshot retained solely for the active popup session.
/// Temp PNG files from `screencapture` are deleted immediately; this struct holds
/// only a bounded JPEG payload (long edge <= 2048px) and metadata.
struct CapturedScreenshot: Sendable, Equatable {
    static let defaultMaxLongEdge: CGFloat = 2048
    static let defaultJPEGQuality: CGFloat = 0.85

    let jpegData: Data
    let pixelWidth: Int
    let pixelHeight: Int
    let imageHash: String
    let capturedAt: Date

    var dimensionsLabel: String {
        "\(pixelWidth) × \(pixelHeight)"
    }

    var byteCount: Int {
        jpegData.count
    }

    /// On-demand `NSImage` decoding for UI thumbnails or原图 popover.
    func makeNSImage() -> NSImage? {
        NSImage(data: jpegData)
    }

    /// Compresses a `CGImage` to JPEG (downscaling if either side exceeds `maxLongEdge`)
    /// and computes a deterministic SHA-256 hash of the JPEG bytes.
    static func from(
        cgImage: CGImage,
        maxLongEdge: CGFloat = defaultMaxLongEdge,
        jpegQuality: CGFloat = defaultJPEGQuality,
        capturedAt: Date = Date()
    ) throws -> CapturedScreenshot {
        let resized = resizeIfNeeded(cgImage, maxLongEdge: maxLongEdge)
        guard let jpegData = encodeJPEG(resized, quality: jpegQuality) else {
            throw OCRError.captureReadFailed
        }
        let digest = SHA256.hash(data: jpegData)
        let hash = digest.map { String(format: "%02x", $0) }.joined()
        return CapturedScreenshot(
            jpegData: jpegData,
            pixelWidth: resized.width,
            pixelHeight: resized.height,
            imageHash: hash,
            capturedAt: capturedAt
        )
    }

    /// Creates a `CapturedScreenshot` directly from already-encoded JPEG bytes (useful for tests).
    static func fromJPEGData(
        _ jpegData: Data,
        pixelWidth: Int,
        pixelHeight: Int,
        capturedAt: Date = Date()
    ) -> CapturedScreenshot {
        let digest = SHA256.hash(data: jpegData)
        let hash = digest.map { String(format: "%02x", $0) }.joined()
        return CapturedScreenshot(
            jpegData: jpegData,
            pixelWidth: pixelWidth,
            pixelHeight: pixelHeight,
            imageHash: hash,
            capturedAt: capturedAt
        )
    }

    private static func resizeIfNeeded(_ image: CGImage, maxLongEdge: CGFloat) -> CGImage {
        let width = CGFloat(image.width)
        let height = CGFloat(image.height)
        let longEdge = max(width, height)
        guard longEdge > maxLongEdge, longEdge > 0 else { return image }

        let scale = maxLongEdge / longEdge
        let targetWidth = max(1, Int((width * scale).rounded()))
        let targetHeight = max(1, Int((height * scale).rounded()))

        let colorSpace = image.colorSpace ?? CGColorSpaceCreateDeviceRGB()
        guard let context = CGContext(
            data: nil,
            width: targetWidth,
            height: targetHeight,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return image
        }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: targetWidth, height: targetHeight))
        return context.makeImage() ?? image
    }

    private static func encodeJPEG(_ image: CGImage, quality: CGFloat) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            data as CFMutableData,
            UTType.jpeg.identifier as CFString,
            1,
            nil
        ) else { return nil }
        let options: [CFString: Any] = [
            kCGImageDestinationLossyCompressionQuality: quality,
        ]
        CGImageDestinationAddImage(destination, image, options as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return data as Data
    }
}

/// Structured barcode / QR code detected locally on-device from a screenshot (zero network).
enum DetectedBarcodeItem: Identifiable, Equatable, Hashable, Sendable {
    case url(url: URL, decodedDisplay: String)
    case wifi(ssid: String, password: String?, security: String?)
    case totp(issuer: String?, account: String?, rawURI: String)
    case text(String)

    var id: String {
        switch self {
        case let .url(url, _): "qr-url:\(url.absoluteString)"
        case let .wifi(ssid, _, _): "qr-wifi:\(ssid)"
        case let .totp(issuer, account, _): "qr-totp:\(issuer ?? ""):\(account ?? "")"
        case let .text(payload): "qr-text:\(payload)"
        }
    }

    var badgeLabel: String {
        switch self {
        case .url: String(localized: "二维码链接")
        case .wifi: String(localized: "Wi-Fi 二维码")
        case .totp: String(localized: "TOTP 密钥")
        case .text: String(localized: "二维码")
        }
    }

    var iconSystemName: String {
        switch self {
        case .url: "qrcode"
        case .wifi: "wifi"
        case .totp: "key.fill"
        case .text: "qrcode"
        }
    }

    /// Safe human-readable summary shown in UI (never exposes raw Wi-Fi passwords or TOTP secrets).
    var safeDisplayText: String {
        switch self {
        case let .url(_, decodedDisplay):
            return decodedDisplay
        case let .wifi(ssid, password, security):
            if let password, !password.isEmpty {
                return "\(ssid) · \(security ?? "WPA")（含密码）"
            } else {
                return "\(ssid)（无密码）"
            }
        case let .totp(issuer, account, _):
            let label = [issuer, account].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
            return label.isEmpty ? String(localized: "已保护遮罩") : "\(label)（已保护遮罩）"
        case let .text(payload):
            return payload
        }
    }

    /// Safe plain-text fallback when a screenshot contains ONLY a barcode/QR code and no printed text.
    /// Protects secrets (Wi-Fi passwords & TOTP seeds) from spilling into plain OCR text or cloud LLMs.
    var safeFallbackOCRText: String {
        switch self {
        case let .url(url, _):
            return url.absoluteString
        case let .wifi(ssid, _, _):
            return "Wi-Fi: \(ssid)"
        case let .totp(issuer, account, _):
            let label = [issuer, account].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " ")
            return label.isEmpty ? "[TOTP QR Code]" : "[TOTP: \(label)]"
        case let .text(payload):
            return payload
        }
    }
}

/// On-device Vision barcode/QR scanner shared uniformly across ALL OCR engines (Apple Vision, Gateway, VLM).
enum LocalBarcodeScanner {
    static func scan(jpegData: Data) async -> [DetectedBarcodeItem] {
        guard !Task.isCancelled else { return [] }
        return await Task.detached(priority: .userInitiated) {
            guard !Task.isCancelled else { return [] }
            let cgImage: CGImage? = autoreleasepool {
                guard let source = CGImageSourceCreateWithData(jpegData as CFData, nil) else { return nil }
                return CGImageSourceCreateImageAtIndex(source, 0, nil)
            }
            guard !Task.isCancelled, let cgImage else { return [] }
            return scanSync(cgImage: cgImage)
        }.value
    }

    static func scanSync(cgImage: CGImage) -> [DetectedBarcodeItem] {
        let request = VNDetectBarcodesRequest()
        request.symbologies = [.qr, .aztec, .dataMatrix, .ean13, .code128]
        let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
        guard (try? handler.perform([request])) != nil else { return [] }
        let payloads = (request.results ?? [])
            .compactMap { $0.payloadStringValue?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        return classify(payloads: payloads)
    }

    static func classify(payloads: [String]) -> [DetectedBarcodeItem] {
        var items: [DetectedBarcodeItem] = []
        var seen = Set<String>()
        for raw in payloads {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let item = classifySingle(trimmed)
            if seen.insert(item.id).inserted {
                items.append(item)
            }
        }
        return items
    }

    static func classifySingle(_ payload: String) -> DetectedBarcodeItem {
        let lower = payload.lowercased()

        // 1. Wi-Fi QR (`WIFI:T:WPA;S:MyNet;P:pass;;`) — NEVER fall through to `.text` to avoid exposing `P:` password
        if lower.hasPrefix("wifi:") {
            return parseWiFiPayload(payload)
        }

        // 2. TOTP / HOTP / Migration (`otpauth://...` or `otpauth-migration://...`) — NEVER fall through to `.text`
        if lower.hasPrefix("otpauth://") || lower.hasPrefix("otpauth-migration://") {
            let comps = URLComponents(string: payload)
            let pathLabel = comps?.path.trimmingCharacters(in: CharacterSet(charactersIn: "/")).removingPercentEncoding
            let queryIssuer = comps?.queryItems?.first(where: { $0.name.lowercased() == "issuer" })?.value
            var issuer = queryIssuer
            var account = pathLabel
            if let pathLabel, pathLabel.contains(":") {
                let parts = pathLabel.split(separator: ":", maxSplits: 1).map { String($0).trimmingCharacters(in: .whitespaces) }
                if issuer == nil || issuer?.isEmpty == true {
                    issuer = parts.first
                }
                account = parts.count > 1 ? parts[1] : pathLabel
            }
            return .totp(issuer: issuer, account: account, rawURI: payload)
        }

        // 3. Safe HTTP/HTTPS URL
        if let url = URL(string: payload), LocalMicroDataDetector.isSafeWebURL(url) {
            let decoded = LocalMicroDataDetector.decodeChineseURL(url.absoluteString) ?? url.absoluteString
            return .url(url: url, decodedDisplay: decoded)
        }
        if let encoded = LocalMicroDataDetector.encodeURLText(payload),
           let url = URL(string: encoded),
           LocalMicroDataDetector.isSafeWebURL(url)
        {
            return .url(url: url, decodedDisplay: payload)
        }

        // 4. Plain text / barcode payload
        return .text(payload)
    }

    /// Parses standard ZXing `WIFI:` QR syntax handling escaped `\;`, `\:`, `\\`.
    /// Always returns `.wifi` so malformed payloads missing `S:` still mask `P:` credentials.
    private static func parseWiFiPayload(_ payload: String) -> DetectedBarcodeItem {
        let body = String(payload.dropFirst(5)) // drop "WIFI:"
        var fields: [String: String] = [:]
        var current = ""
        var escaped = false

        func commitField(_ field: String) {
            guard let colon = field.firstIndex(of: ":") else { return }
            let key = String(field[..<colon]).uppercased()
            let val = String(field[field.index(after: colon)...])
            if !key.isEmpty {
                fields[key] = val
            }
        }

        for ch in body {
            if escaped {
                current.append(ch)
                escaped = false
            } else if ch == "\\" {
                escaped = true
            } else if ch == ";" {
                commitField(current)
                current = ""
            } else {
                current.append(ch)
            }
        }
        if !current.isEmpty {
            commitField(current)
        }

        let rawSSID = fields["S"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let ssid = rawSSID.isEmpty ? String(localized: "未知网络") : rawSSID
        let password = fields["P"].flatMap { $0.isEmpty ? nil : $0 }
        let security = fields["T"].flatMap { $0.isEmpty || $0.lowercased() == "nopass" ? nil : $0 }
        return .wifi(ssid: ssid, password: password, security: security)
    }
}

/// Structured output from an `OCRProvider`. Empty text (`text == ""`) is a valid result
/// (e.g. pure chart/diagram screenshot) and MUST NOT be treated as a fatal error.
struct OCRResult: Sendable, Equatable {
    let text: String
    let engine: OCREngineKind
    let durationMs: Int
    let fallbackNotice: String?
    let endpointURL: String?
    let modelLabel: String?
    let barcodes: [DetectedBarcodeItem]

    init(
        text: String,
        engine: OCREngineKind,
        durationMs: Int,
        fallbackNotice: String? = nil,
        endpointURL: String? = nil,
        modelLabel: String? = nil,
        barcodes: [DetectedBarcodeItem] = []
    ) {
        self.text = text
        self.engine = engine
        self.durationMs = durationMs
        self.fallbackNotice = fallbackNotice
        self.endpointURL = endpointURL
        self.modelLabel = modelLabel
        self.barcodes = barcodes
    }

    var trimmedText: String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var isEmpty: Bool {
        trimmedText.isEmpty && barcodes.isEmpty
    }

    var characterCount: Int {
        trimmedText.count
    }
}

/// Extensible OCR engine protocol (Phase 1: `AppleVisionOCRProvider`; Phase 2: remote OCR seam).
protocol OCRProvider: Sendable {
    var engineKind: OCREngineKind { get }
    func recognize(screenshot: CapturedScreenshot) async throws -> OCRResult
}
