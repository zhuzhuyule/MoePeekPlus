import CoreGraphics
import Foundation
import ImageIO
import Vision
import os

/// On-device Apple Vision OCR implementation (zero network, privacy-preserving).
/// Returns `OCRResult(text: "", ...)` when no text is detected instead of throwing an error.
struct AppleVisionOCRProvider: OCRProvider {
    let engineKind: OCREngineKind = .appleVision

    private static func claimOnce(_ lock: OSAllocatedUnfairLock<Bool>) -> Bool {
        lock.withLock { val in
            if val { return false }
            val = true
            return true
        }
    }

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

        let text = try await recognizeText(in: cgImage)
        let elapsed = ContinuousClock.now - start
        let durationMs = max(
            1,
            Int(elapsed.components.seconds * 1_000 + elapsed.components.attoseconds / 1_000_000_000_000_000)
        )
        return OCRResult(text: text, engine: .appleVision, durationMs: durationMs)
    }

    func recognizeText(in image: CGImage) async throws -> String {
        try await Task.detached(priority: .userInitiated) {
            try await withCheckedThrowingContinuation { continuation in
                let resumed = OSAllocatedUnfairLock(initialState: false)

                let request = VNRecognizeTextRequest { request, error in
                    guard Self.claimOnce(resumed) else { return }

                    if let error {
                        continuation.resume(throwing: error)
                        return
                    }

                    let observations = request.results as? [VNRecognizedTextObservation] ?? []
                    let text = observations
                        .compactMap { $0.topCandidates(1).first?.string }
                        .joined(separator: "\n")
                    continuation.resume(returning: text)
                }

                request.recognitionLevel = .accurate
                request.automaticallyDetectsLanguage = true
                request.recognitionLanguages = ["zh-Hans", "zh-Hant", "en-US", "ja-JP", "ko-KR"]
                request.usesLanguageCorrection = true

                let handler = VNImageRequestHandler(cgImage: image, options: [:])
                do {
                    try handler.perform([request])
                } catch {
                    guard Self.claimOnce(resumed) else { return }
                    continuation.resume(throwing: error)
                }
            }
        }.value
    }
}
