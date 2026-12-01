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
        switch strategyProvider() {
        case .appleVisionOnly:
            return try await localProvider.recognize(screenshot: screenshot)

        case .gatewayFirst:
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
                let localResult = try await localProvider.recognize(screenshot: screenshot)
                let reason = TranslationError.sanitizedErrorMessage(error.localizedDescription, maxLength: 160)
                let notice = String(localized: "\(preset.engineKind.displayName)不可用（\(reason)），已自动回退至本地 Apple Vision")
                return OCRResult(
                    text: localResult.text,
                    engine: localResult.engine,
                    durationMs: localResult.durationMs,
                    fallbackNotice: notice
                )
            }

        case .vlmFirst:
            guard let vlmProvider else {
                let localResult = try await localProvider.recognize(screenshot: screenshot)
                let reason = VLMOCRError.noVisionModelConfigured.localizedDescription
                let notice = String(localized: "VLM 模型 OCR 不可用（\(reason)），已自动回退至本地 Apple Vision")
                return OCRResult(
                    text: localResult.text,
                    engine: localResult.engine,
                    durationMs: localResult.durationMs,
                    fallbackNotice: notice
                )
            }

            do {
                return try await vlmProvider.recognize(screenshot: screenshot)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                let localResult = try await localProvider.recognize(screenshot: screenshot)
                let reason = TranslationError.sanitizedErrorMessage(error.localizedDescription, maxLength: 160)
                let notice = String(localized: "VLM 模型 OCR 不可用（\(reason)），已自动回退至本地 Apple Vision")
                return OCRResult(
                    text: localResult.text,
                    engine: localResult.engine,
                    durationMs: localResult.durationMs,
                    fallbackNotice: notice
                )
            }
        }
    }
}
