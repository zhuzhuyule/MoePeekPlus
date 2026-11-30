import Defaults
import Foundation

/// Routes screenshot OCR between local Apple Vision (default, zero network) and optional
/// self-hosted OCR gateways (Indra / RapidOCR / Custom) with automatic fallback to Apple Vision.
struct OCRServiceRouter: OCRProvider {
    private let localProvider: any OCRProvider
    private let strategyProvider: @Sendable () -> OCRRoutingStrategy
    private let presetProvider: @Sendable () -> OCRGatewayPreset
    private let customURLProvider: @Sendable () -> String
    private let tokenProvider: @Sendable () -> String
    private let gatewayTimeoutInterval: TimeInterval
    private let session: URLSession

    init(
        localProvider: any OCRProvider = AppleVisionOCRProvider(),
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
        }
    }

    func recognize(screenshot: CapturedScreenshot) async throws -> OCRResult {
        let strategy = strategyProvider()
        guard strategy == .gatewayFirst else {
            return try await localProvider.recognize(screenshot: screenshot)
        }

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
            let reason = error.localizedDescription
            let notice = String(localized: "\(preset.engineKind.displayName)不可用（\(reason)），已自动回退至本地 Apple Vision")
            return OCRResult(
                text: localResult.text,
                engine: localResult.engine,
                durationMs: localResult.durationMs,
                fallbackNotice: notice
            )
        }
    }
}
