import Defaults
import Foundation
import SwiftUI

/// A parameterized provider for any OpenAI-compatible API (OpenAI, DeepSeek, etc.).
struct OpenAICompatibleProvider: ParallelModelProvider {
    let id: String
    let displayName: String
    let iconSystemName: String
    let iconAssetName: String?
    let isCustom: Bool
    let supportsStreaming = true
    let isAvailable = true

    /// Extra HTTP headers to add to all requests (e.g. OpenRouter's X-Title for app attribution).
    let extraHeaders: [String: String]?

    var category: ProviderCategory { isCustom ? .custom : .llm }
    var isDeletable: Bool { isCustom }

    // Namespaced Defaults keys
    let baseURLKey: Defaults.Key<String>
    let modelKey: Defaults.Key<String>
    let enabledModelsKey: Defaults.Key<Set<String>>
    let parallelEntriesKey: Defaults.Key<[ParallelModelEntry]>
    let systemPromptKey: Defaults.Key<String>
    let supportsVisionKey: Defaults.Key<Bool>
    let apiKeyKey: Defaults.Key<String>
    let guideURL: String?

    /// All UserDefaults suffixes used by this provider type.
    private static let defaultsSuffixes = ["baseURL", "apiKey", "model", "enabledModels", "parallelEntries", "systemPrompt", "supportsVision"]

    /// Remove all UserDefaults keys associated with the given provider id.
    /// Uses `UserDefaults.standard` directly because the Defaults library
    /// does not expose an API for removing keys by name.
    static func cleanupDefaults(for id: String) {
        let entriesKey = Defaults.Key<[ParallelModelEntry]>("provider_\(id)_parallelEntries", default: [])
        for entry in Defaults[entriesKey] {
            entry.deleteOverrideAPIKey(providerID: id)
        }
        KeychainSecretStore.shared.deleteSecret(
            forKey: "provider_\(id)_apiKey",
            legacyDefaultsKey: "provider_\(id)_apiKey"
        )
        for suffix in defaultsSuffixes {
            UserDefaults.standard.removeObject(forKey: "provider_\(id)_\(suffix)")
        }
    }

    init(
        id: String,
        displayName: String,
        iconSystemName: String = "globe",
        iconAssetName: String? = nil,
        defaultBaseURL: String,
        defaultModel: String,
        defaultSupportsVision: Bool = false,
        guideURL: String? = nil,
        isCustom: Bool = false,
        extraHeaders: [String: String]? = nil
    ) {
        self.id = id
        self.displayName = displayName
        self.iconSystemName = iconSystemName
        self.iconAssetName = iconAssetName
        self.isCustom = isCustom
        self.extraHeaders = extraHeaders
        self.baseURLKey = .init("provider_\(id)_baseURL", default: defaultBaseURL)
        self.modelKey = .init("provider_\(id)_model", default: defaultModel)
        self.enabledModelsKey = .init("provider_\(id)_enabledModels", default: [])
        self.parallelEntriesKey = .init("provider_\(id)_parallelEntries", default: [])
        self.systemPromptKey = .init(
            "provider_\(id)_systemPrompt",
            default: ActionPromptTemplates.defaultTranslationSystemPrompt
        )
        self.supportsVisionKey = .init("provider_\(id)_supportsVision", default: defaultSupportsVision)
        self.apiKeyKey = .init("provider_\(id)_apiKey", default: "")
        self.guideURL = guideURL
    }

    init(definition: CustomProviderDefinition) {
        self.init(
            id: definition.id,
            displayName: definition.name,
            iconSystemName: "server.rack",
            iconAssetName: nil,
            defaultBaseURL: definition.defaultBaseURL,
            defaultModel: definition.defaultModel,
            defaultSupportsVision: definition.supportsVision,
            isCustom: true,
            extraHeaders: nil
        )
    }

    private var usesCustomEndpoint: Bool {
        if isCustom { return true }
        guard let current = ProviderEndpointURL.normalizeBaseURL(Defaults[baseURLKey]) else {
            return false
        }
        guard let defaultNormalized = ProviderEndpointURL.normalizeBaseURL(baseURLKey.defaultValue) else {
            return true
        }
        return current.caseInsensitiveCompare(defaultNormalized) != .orderedSame
    }

    var rawAPIKey: String {
        KeychainSecretStore.shared.secret(forKey: apiKeyKey.name, legacyDefaultsKey: apiKeyKey.name)
    }

    func setAPIKey(_ value: String) {
        KeychainSecretStore.shared.setSecret(value, forKey: apiKeyKey.name, legacyDefaultsKey: apiKeyKey.name)
    }

    @MainActor
    var isConfigured: Bool {
        guard ProviderEndpointURL.normalizeBaseURL(Defaults[baseURLKey]) != nil else {
            return false
        }
        if ProviderEndpointURL.normalizedAPIKey(rawAPIKey) != nil {
            return true
        }
        return usesCustomEndpoint
    }

    func translateStream(
        _ text: String,
        from sourceLang: String?,
        to targetLang: String
    ) -> AsyncThrowingStream<String, Error> {
        translateStream(text, from: sourceLang, to: targetLang, model: Defaults[modelKey])
    }

    func translateStream(
        _ text: String,
        from sourceLang: String?,
        to targetLang: String,
        model: String
    ) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let request = try buildRequest(text: text, sourceLang: sourceLang, targetLang: targetLang, model: model)
                    let (bytes, response) = try await translationURLSession.bytes(for: request)
                    try await streamOpenAISSE(bytes, response: response, to: continuation)
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    @MainActor
    func makeSettingsView() -> AnyView {
        AnyView(OpenAICompatibleSettingsView(provider: self))
    }

    // MARK: - Private

    func buildRequest(text: String, sourceLang: String?, targetLang: String, model: String) throws -> URLRequest {
        guard let url = ProviderEndpointURL.endpointURL(base: Defaults[baseURLKey], path: "/chat/completions") else {
            throw TranslationError.invalidURL
        }
        let apiKey = ProviderEndpointURL.normalizedAPIKey(rawAPIKey)
        if apiKey == nil, !usesCustomEndpoint {
            throw TranslationError.missingAPIKey
        }

        let systemPrompt = resolveSystemPrompt(template: Defaults[systemPromptKey], targetLang: targetLang)
        let userText = resolveUserText(text)

        let userContent: Any
        if let imageData = TranslationRequestContext.imagePayload {
            let mediaType = TranslationRequestContext.imageMediaType
            let dataURL = "data:\(mediaType);base64,\(imageData.base64EncodedString())"
            userContent = [
                ["type": "text", "text": userText],
                ["type": "image_url", "image_url": ["url": dataURL]],
            ]
        } else {
            userContent = userText
        }

        let body: [String: Any] = [
            "model": model,
            "stream": true,
            "messages": [
                ["role": "system", "content": systemPrompt],
                ["role": "user", "content": userContent],
            ],
        ]

        var request = URLRequest(url: url)
        request.timeoutInterval = TranslationRequestContext.timeoutIntervalOverride
            ?? (TranslationRequestContext.imagePayload != nil ? 45 : 30)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let apiKey {
            request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        }
        for (name, value) in extraHeaders ?? [:] {
            request.setValue(value, forHTTPHeaderField: name)
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        return request
    }
}
