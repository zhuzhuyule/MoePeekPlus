import AppKit
import Foundation
import os

enum ScreenCaptureOCR {
    static let tempFilePrefix = AppIdentity.ocrTempFilePrefix

    /// Atomically claim a one-shot flag. Returns `true` on first call, `false` thereafter.
    private static func claimOnce(_ lock: OSAllocatedUnfairLock<Bool>) -> Bool {
        lock.withLock { val in
            if val { return false }
            val = true
            return true
        }
    }

    /// Launch interactive screen capture, compress into an in-memory `CapturedScreenshot`
    /// (long edge <= 2048px JPEG), and immediately delete the temporary PNG file in `defer`.
    static func captureScreenshot() async throws -> CapturedScreenshot {
        let tmpURL = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("\(tempFilePrefix)\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: tmpURL) }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        process.arguments = ["-i", tmpURL.path]

        let status = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Int32, Error>) in
                let resumed = OSAllocatedUnfairLock(initialState: false)

                process.terminationHandler = { proc in
                    guard claimOnce(resumed) else { return }
                    continuation.resume(returning: proc.terminationStatus)
                }
                do {
                    try process.run()
                } catch {
                    guard claimOnce(resumed) else { return }
                    process.terminationHandler = nil
                    continuation.resume(throwing: error)
                }
            }
        } onCancel: {
            process.terminate()
        }

        guard status == 0 else {
            throw OCRError.captureCancelled
        }

        return try autoreleasepool {
            guard let image = NSImage(contentsOf: tmpURL),
                  let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil)
            else {
                throw OCRError.captureReadFailed
            }
            return try CapturedScreenshot.from(cgImage: cg)
        }
    }

    /// Capture screenshot in memory and run the supplied `OCRProvider`.
    /// Empty text returns `ocr.text == ""` cleanly without throwing.
    static func captureAndRecognizeStructured(
        using provider: any OCRProvider = AppleVisionOCRProvider()
    ) async throws -> (screenshot: CapturedScreenshot, ocr: OCRResult) {
        let screenshot = try await captureScreenshot()
        let ocr = try await provider.recognize(screenshot: screenshot)
        return (screenshot, ocr)
    }

    /// Legacy helper: capture, OCR, and return recognized text (throws `.noTextRecognized` if empty).
    static func captureAndRecognize() async throws -> String {
        let (_, ocr) = try await captureAndRecognizeStructured()
        guard !ocr.isEmpty else {
            throw OCRError.noTextRecognized
        }
        return ocr.text
    }
}

enum OCRError: LocalizedError {
    case captureCancelled
    case captureReadFailed
    case noTextRecognized

    var errorDescription: String? {
        switch self {
        case .captureCancelled:  String(localized: "Screen capture was cancelled")
        case .captureReadFailed: String(localized: "Failed to read the captured image")
        case .noTextRecognized:  String(localized: "No text was recognized in the captured image")
        }
    }
}
