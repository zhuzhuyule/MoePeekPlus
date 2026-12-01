import Defaults
import Foundation
import SwiftUI

/// NiuTrans (小牛翻译) translation API provider.
struct NiuTransProvider: TranslationProvider {
    let id = "niutrans"
    let displayName = "NiuTrans"
    let iconSystemName = "n.circle.fill"
    let category: ProviderCategory = .traditional
    let supportsStreaming = false
    let isAvailable = true

    let apiKeyKey = Defaults.Key<String>("provider_niutrans_apiKey", default: "")

    var rawAPIKey: String {
        KeychainSecretStore.shared.secret(forKey: apiKeyKey.name, legacyDefaultsKey: apiKeyKey.name)
    }
    func setAPIKey(_ value: String) {
        KeychainSecretStore.shared.setSecret(value, forKey: apiKeyKey.name, legacyDefaultsKey: apiKeyKey.name)
    }
    @MainActor
    var isConfigured: Bool { !rawAPIKey.isEmpty }

    func translateStream(
        _ text: String,
        from sourceLang: String?,
        to targetLang: String
    ) -> AsyncThrowingStream<String, Error> {
        singleResultStream { [self] in try await translate(text, from: sourceLang, to: targetLang) }
    }

    @MainActor
    func makeSettingsView() -> AnyView {
        AnyView(NiuTransSettingsView(provider: self))
    }

    // MARK: - Private

    private func translate(_ text: String, from sourceLang: String?, to targetLang: String) async throws -> String {
        let apiKey = rawAPIKey
        guard !apiKey.isEmpty else { throw TranslationError.missingAPIKey }

        guard let url = URL(string: "https://api.niutrans.com/NiuTransServer/translation") else {
            throw TranslationError.invalidURL
        }

        let fromCode = LanguageCodeMapping.resolve(sourceLang, using: LanguageCodeMapping.niuTrans) ?? "auto"
        let toCode = LanguageCodeMapping.resolveTarget(targetLang, using: LanguageCodeMapping.niuTrans)

        let formParts = [
            "from=\(URLFormEncoding.encode(fromCode))",
            "to=\(URLFormEncoding.encode(toCode))",
            "apikey=\(URLFormEncoding.encode(apiKey))",
            "src_text=\(URLFormEncoding.encode(text))",
        ]

        var request = URLRequest(url: url)
        request.timeoutInterval = 15
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = formParts.joined(separator: "&").data(using: .utf8)

        let (data, response) = try await translationURLSession.data(for: request)

        guard let httpResponse = response as? HTTPURLResponse else {
            throw TranslationError.invalidResponse
        }
        guard httpResponse.statusCode == 200 else {
            throw TranslationError.apiError(
                statusCode: httpResponse.statusCode,
                message: String(data: data, encoding: .utf8) ?? ""
            )
        }

        // NiuTrans returns Content-Type: text/html but body is JSON
        let decoded = try JSONDecoder().decode(NiuTransResponse.self, from: data)

        if let errorCode = decoded.error_code {
            throw TranslationError.apiError(
                statusCode: 0,
                message: "NiuTrans error \(errorCode): \(decoded.error_msg ?? String(localized: "Unknown error"))"
            )
        }

        guard let translated = decoded.tgt_text, !translated.isEmpty else {
            throw TranslationError.emptyResult
        }
        return translated
    }
}

// MARK: - Response Model

private struct NiuTransResponse: Decodable {
    let tgt_text: String?
    let error_code: String?
    let error_msg: String?
}

// MARK: - Settings View

private struct NiuTransSettingsView: View {
    let provider: NiuTransProvider
    @State private var apiKeyText: String

    init(provider: NiuTransProvider) {
        self.provider = provider
        self._apiKeyText = State(initialValue: provider.rawAPIKey)
    }

    var body: some View {
        SettingsLightCanvas {
            SettingsLightSection("API 配置") {
                VStack(alignment: .leading, spacing: 4) {
                    Text("API Key")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(LightThemeTokens.textPrimary)
                    SecureField("Enter NiuTrans API Key", text: $apiKeyText)
                        .textFieldStyle(.roundedBorder)
                        .onChange(of: apiKeyText) { _, newValue in
                            provider.setAPIKey(newValue)
                        }
                }
            }

            if let url = URL(string: "https://niutrans.com/cloud") {
                SettingsLightCard(padding: 12) {
                    Link(destination: url) {
                        Label("Get an API key at niutrans.com", systemImage: "arrow.up.right.square")
                            .font(.system(size: 12, weight: .medium))
                    }
                    .foregroundStyle(LightThemeTokens.activePillText)
                }
            }
        }
    }
}
