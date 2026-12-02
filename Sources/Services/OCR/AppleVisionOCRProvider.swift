import CoreGraphics
import Foundation
import ImageIO
import Vision

/// On-device Apple Vision OCR implementation (zero network, privacy-preserving).
/// Returns `OCRResult(text: "", ...)` when no text is detected instead of throwing an error.
struct AppleVisionOCRProvider: OCRProvider {
    let engineKind: OCREngineKind = .appleVision

    func recognize(screenshot: CapturedScreenshot) async throws -> OCRResult {
        let start = ContinuousClock.now
        let cgImage = try autoreleasepool { () -> CGImage in
            guard let source = CGImageSourceCreateWithData(screenshot.jpegData as CFData, nil),
                  let cg = CGImageSourceCreateImageAtIndex(source, 0, nil)
            else {
                throw OCRError.captureReadFailed
            }
            return cg
        }

        let (text, barcodes) = try await recognizeTextAndBarcodes(in: cgImage)
        let elapsed = ContinuousClock.now - start
        let durationMs = max(
            1,
            Int(elapsed.components.seconds * 1_000 + elapsed.components.attoseconds / 1_000_000_000_000_000)
        )
        let finalText = text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !barcodes.isEmpty
            ? barcodes.map(\.safeFallbackOCRText).joined(separator: "\n")
            : text
        return OCRResult(text: finalText, engine: .appleVision, durationMs: durationMs, barcodes: barcodes)
    }

    func recognizeText(in image: CGImage) async throws -> String {
        let (text, barcodes) = try await recognizeTextAndBarcodes(in: image)
        let rawPayloads = barcodes.compactMap { item -> String? in
            switch item {
            case let .url(url, _): url.absoluteString
            case let .text(payload): payload
            case .wifi, .totp: nil
            }
        }
        return Self.mergeTextAndQRPayloads(text: text, qrPayloads: rawPayloads)
    }

    private func recognizeTextAndBarcodes(in image: CGImage) async throws -> (String, [DetectedBarcodeItem]) {
        try await Task.detached(priority: .userInitiated) {
            let barcodes = LocalBarcodeScanner.scanSync(cgImage: image)

            let handler = VNImageRequestHandler(cgImage: image, options: [:])
            let textRequest = VNRecognizeTextRequest()
            textRequest.recognitionLevel = .accurate
            textRequest.automaticallyDetectsLanguage = true
            textRequest.recognitionLanguages = ["zh-Hans", "zh-Hant", "en-US", "ja-JP", "ko-KR"]
            textRequest.usesLanguageCorrection = true
            try handler.perform([textRequest])

            let recognizedText = (textRequest.results ?? [])
                .compactMap { $0.topCandidates(1).first?.string }
                .joined(separator: "\n")

            return (recognizedText, barcodes)
        }.value
    }

    static func mergeTextAndQRPayloads(text: String, qrPayloads: [String]) -> String {
        let trimmedText = text.trimmingCharacters(in: .whitespacesAndNewlines)
        var uniqueNew: [String] = []
        var seen = Set<String>()
        for payload in qrPayloads {
            let clean = payload.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !clean.isEmpty, seen.insert(clean).inserted else { continue }
            if !trimmedText.contains(clean) {
                uniqueNew.append(clean)
            }
        }
        guard !uniqueNew.isEmpty else { return text }
        if trimmedText.isEmpty {
            return uniqueNew.joined(separator: "\n")
        }
        return "\(trimmedText)\n\(uniqueNew.joined(separator: "\n"))"
    }
}
