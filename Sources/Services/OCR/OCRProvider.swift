import AppKit
import CoreGraphics
import CryptoKit
import Foundation
import ImageIO
import UniformTypeIdentifiers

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

/// Structured output from an `OCRProvider`. Empty text (`text == ""`) is a valid result
/// (e.g. pure chart/diagram screenshot) and MUST NOT be treated as a fatal error.
struct OCRResult: Sendable, Equatable {
    let text: String
    let engine: OCREngineKind
    let durationMs: Int
    let fallbackNotice: String?
    let endpointURL: String?
    let modelLabel: String?

    init(
        text: String,
        engine: OCREngineKind,
        durationMs: Int,
        fallbackNotice: String? = nil,
        endpointURL: String? = nil,
        modelLabel: String? = nil
    ) {
        self.text = text
        self.engine = engine
        self.durationMs = durationMs
        self.fallbackNotice = fallbackNotice
        self.endpointURL = endpointURL
        self.modelLabel = modelLabel
    }

    var trimmedText: String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var isEmpty: Bool {
        trimmedText.isEmpty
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
