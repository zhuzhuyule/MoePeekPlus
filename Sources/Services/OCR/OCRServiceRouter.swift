import Defaults
import Foundation

/// Routes screenshot OCR between local Apple Vision (default, zero network), optional
/// self-hosted OCR gateways (Indra / RapidOCR / Custom), and optional custom VLM Model OCR,
/// with automatic graceful fallback to Apple Vision.
struct OCRServiceRouter: OCRProvider {
    private let localProvider: any OCRProvider
    private let vlmProvider: (any OCRProvider)?
    private let strategyProvider: @Sendable () -> OCRRoutingStrategy
    private let presetProvider: @Sendable () -> OCRGatewayPreset
    private let customURLProvider: @Sendable () -> String
    private let tokenProvider: @Sendable () -> String
    private let gatewayTimeoutInterval: TimeInterval
    private let session: URLSession

    init(
        localProvider: any OCRProvider = AppleVisionOCRProvider(),
        vlmProvider: (any OCRProvider)? = nil,
        strategyProvider: @escaping @Sendable () -> OCRRoutingStrategy = { Defaults[.ocrRoutingStrategy] },
        presetProvider: @escaping @Sendable () -> OCRGatewayPreset = { Defaults[.ocrGatewayPreset] },
        customURLProvider: @escaping @Sendable () -> String = { Defaults[.ocrGatewayCustomURL] },
        tokenProvider: @escaping @Sendable () -> String = {
            KeychainSecretStore.shared.secret(
                forKey: KeychainSecretStore.ocrGatewayTokenAccount,
                legacyDefaultsKey: KeychainSecretStore.ocrGatewayTokenAccount
            )
        },
        gatewayTimeoutInterval: TimeInterval = 8,
        session: URLSession = translationURLSession
    ) {
        self.localProvider = localProvider
        self.vlmProvider = vlmProvider
        self.strategyProvider = strategyProvider
        self.presetProvider = presetProvider
        self.customURLProvider = customURLProvider
        self.tokenProvider = tokenProvider
        self.gatewayTimeoutInterval = gatewayTimeoutInterval
        self.session = session
    }

    var engineKind: OCREngineKind {
        switch strategyProvider() {
        case .appleVisionOnly:
            return .appleVision
        case .gatewayFirst:
            return presetProvider().engineKind
        case .vlmFirst:
            return .vlmModel
        }
    }

    func recognize(screenshot: CapturedScreenshot) async throws -> OCRResult {
        let strategy = strategyProvider()
        let rawResult = try await recognizeTextOnly(screenshot: screenshot, strategy: strategy)
        try Task.checkCancellation()

        // Avoid redundant JPEG decode + Vision scan when AppleVisionOCRProvider already scanned synchronously
        let alreadyScannedByAppleVision = rawResult.engine == .appleVision && (localProvider is AppleVisionOCRProvider)
        let barcodes: [DetectedBarcodeItem]
        if !rawResult.barcodes.isEmpty || alreadyScannedByAppleVision {
            barcodes = rawResult.barcodes
        } else {
            barcodes = await LocalBarcodeScanner.scan(jpegData: screenshot.jpegData)
            try Task.checkCancellation()
        }

        let finalText: String
        if rawResult.trimmedText.isEmpty, !barcodes.isEmpty {
            finalText = barcodes.map(\.safeFallbackOCRText).joined(separator: "\n")
        } else {
            finalText = rawResult.text
        }

        return OCRResult(
            text: finalText,
            engine: rawResult.engine,
            durationMs: rawResult.durationMs,
            fallbackNotice: rawResult.fallbackNotice,
            endpointURL: rawResult.endpointURL,
            modelLabel: rawResult.modelLabel,
            barcodes: barcodes
        )
    }

    private func recognizeTextOnly(screenshot: CapturedScreenshot, strategy: OCRRoutingStrategy) async throws -> OCRResult {
        switch strategy {
        case .appleVisionOnly:
            return try await localProvider.recognize(screenshot: screenshot)

        case .gatewayFirst:
            try Task.checkCancellation()
            let preset = presetProvider()
            let endpoint = preset.defaultEndpointURLString ?? customURLProvider()
            let token = tokenProvider()
            let gateway = GatewayOCRProvider(
                endpointURLString: endpoint,
                engineKind: preset.engineKind,
                gatewayToken: token,
                timeoutInterval: gatewayTimeoutInterval,
                session: session
            )

            do {
                return try await gateway.recognize(screenshot: screenshot)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                if Task.isCancelled || (error as? URLError)?.code == .cancelled {
                    throw CancellationError()
                }
                let localResult = try await localProvider.recognize(screenshot: screenshot)
                let reason = Self.sanitizedFallbackReason(error.localizedDescription)
                let notice = String(localized: "\(preset.engineKind.displayName)不可用（\(reason)），已自动回退至本地 Apple Vision")
                return OCRResult(
                    text: localResult.text,
                    engine: localResult.engine,
                    durationMs: localResult.durationMs,
                    fallbackNotice: notice,
                    barcodes: localResult.barcodes
                )
            }

        case .vlmFirst:
            try Task.checkCancellation()
            guard let vlmProvider else {
                let localResult = try await localProvider.recognize(screenshot: screenshot)
                let reason = VLMOCRError.noVisionModelConfigured.localizedDescription
                let notice = String(localized: "VLM 模型 OCR 不可用（\(reason)），已自动回退至本地 Apple Vision")
                return OCRResult(
                    text: localResult.text,
                    engine: localResult.engine,
                    durationMs: localResult.durationMs,
                    fallbackNotice: notice,
                    barcodes: localResult.barcodes
                )
            }

            do {
                return try await vlmProvider.recognize(screenshot: screenshot)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                if Task.isCancelled || (error as? URLError)?.code == .cancelled {
                    throw CancellationError()
                }
                let localResult = try await localProvider.recognize(screenshot: screenshot)
                let reason = Self.sanitizedFallbackReason(error.localizedDescription)
                let notice = String(localized: "VLM 模型 OCR 不可用（\(reason)），已自动回退至本地 Apple Vision")
                return OCRResult(
                    text: localResult.text,
                    engine: localResult.engine,
                    durationMs: localResult.durationMs,
                    fallbackNotice: notice,
                    barcodes: localResult.barcodes
                )
            }
        }
    }

    private static let rawURLRegex: NSRegularExpression? = try? NSRegularExpression(
        pattern: ##"(?i)\b(?:https?|wss?)://[^\s"'<>\)\]]{1,2048}"##,
        options: []
    )

    /// Strips raw URLs (which may contain userinfo, query secrets, or internal LAN IPs/ports)
    /// before delegating to `TranslationError.sanitizedErrorMessage` so UI fallback banners
    /// never leak credentials or private network topology.
    static func sanitizedFallbackReason(_ raw: String) -> String {
        var stripped = raw
        if let regex = rawURLRegex, !stripped.isEmpty {
            let range = NSRange(stripped.startIndex..<stripped.endIndex, in: stripped)
            stripped = regex.stringByReplacingMatches(
                in: stripped,
                options: [],
                range: range,
                withTemplate: "[REDACTED_URL]"
            )
        }
        return TranslationError.sanitizedErrorMessage(stripped, maxLength: 160)
    }
}
