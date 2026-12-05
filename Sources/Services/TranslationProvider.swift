import Defaults
import Foundation
import SwiftUI

// MARK: - Provider Category

enum ProviderCategory: String, CaseIterable {
    case freeTranslation, traditional, llm, localCLI, custom, system

    var displayName: String {
        switch self {
        case .freeTranslation: String(localized: "Free Translation")
        case .llm: String(localized: "LLM Services")
        case .localCLI: String(localized: "本地 AI CLI (ACP)")
        case .traditional: String(localized: "Translation APIs")
        case .custom: String(localized: "Custom")
        case .system: String(localized: "System")
        }
    }
}

/// Plugin protocol for translation backends. Each provider is self-contained:
/// owns its translation logic, settings UI, and configuration storage.
protocol TranslationProvider: Sendable {
    /// Unique identifier used for Defaults/Keychain namespacing, e.g. "openai", "apple".
    var id: String { get }
    /// Provider-level identifier used for shared settings across model slots.
    var configurationID: String { get }
    /// Display name shown in UI.
    var displayName: String { get }
    /// SF Symbol icon name (fallback when iconAssetName is nil).
    var iconSystemName: String { get }
    /// Optional asset catalog image name for provider logo (e.g. "OpenRouter").
    /// When non-nil, UI should prefer this over iconSystemName.
    var iconAssetName: String? { get }
    /// Provider category for UI grouping.
    var category: ProviderCategory { get }
    /// Whether this provider supports streaming output.
    var supportsStreaming: Bool { get }
    /// Whether this provider accepts Markdown-formatted LLM instructions (LLM-style chat endpoints).
    var acceptsMarkdownInput: Bool { get }
    /// Whether this provider accepts binary screenshot image inputs in VLM Direct mode.
    var supportsVisionImageInput: Bool { get }
    /// Whether this provider is available on the current system.
    var isAvailable: Bool { get }
    /// Whether the provider has been configured (e.g. API key set).
    @MainActor var isConfigured: Bool { get }
    /// Whether the provider can be deleted by the user (e.g. custom providers).
    var isDeletable: Bool { get }

    /// Models explicitly enabled for parallel translation. Empty means single-model (use default).
    var activeModels: [String] { get }

    /// Stream translation results. Non-streaming providers yield the full result at once.
    func translateStream(
        _ text: String,
        from sourceLang: String?,
        to targetLang: String
    ) -> AsyncThrowingStream<String, Error>

    /// Stream translation using a specific model override.
    func translateStream(
        _ text: String,
        from sourceLang: String?,
        to targetLang: String,
        model: String
    ) -> AsyncThrowingStream<String, Error>

    /// Return a settings view for this provider.
    @MainActor func makeSettingsView() -> AnyView
}

// MARK: - Parallel Model Support

/// Maximum number of models that can be enabled for parallel translation per provider.
let maxParallelModels = 20

/// Providers that support parallel multi-model translation.
/// Conforming types get lossless migration from legacy `enabledModelsKey` into
/// structured `ParallelModelEntry` items supporting per-entry API overrides.
protocol ParallelModelProvider: TranslationProvider {
    var modelKey: Defaults.Key<String> { get }
    var enabledModelsKey: Defaults.Key<Set<String>> { get }
    var parallelEntriesKey: Defaults.Key<[ParallelModelEntry]> { get }
    var defaultParallelProviderKind: ParallelModelProviderKind { get }
}

extension ParallelModelProvider {
    var parallelEntriesKey: Defaults.Key<[ParallelModelEntry]> {
        Defaults.Key<[ParallelModelEntry]>("provider_\(id)_parallelEntries", default: [])
    }

    var supportsVisionKey: Defaults.Key<Bool> {
        Defaults.Key<Bool>("provider_\(id)_supportsVision", default: false)
    }

    var defaultParallelProviderKind: ParallelModelProviderKind {
        .openAICompatible
    }

    /// Resolves structured parallel model entries, seamlessly migrating legacy `enabledModelsKey`
    /// entries as `inheritPrimaryAPI = true` without losing user configuration.
    func resolvedParallelEntries() -> [ParallelModelEntry] {
        let structured = Defaults[parallelEntriesKey]
        if !structured.isEmpty {
            return structured
        }
        let legacyEnabled = Defaults[enabledModelsKey]
        guard !legacyEnabled.isEmpty else { return [] }
        return legacyEnabled.sorted().map { modelID in
            ParallelModelEntry(
                modelID: modelID,
                inheritPrimaryAPI: true,
                providerKind: defaultParallelProviderKind
            )
        }
    }

    /// Migrates legacy `enabledModelsKey` data into `parallelEntriesKey` in place when needed,
    /// returning the current structured entry list.
    @discardableResult
    func migrateLegacyParallelModelsIfNeeded() -> [ParallelModelEntry] {
        let existing = Defaults[parallelEntriesKey]
        let legacy = Defaults[enabledModelsKey]
        guard existing.isEmpty, !legacy.isEmpty else {
            return existing
        }
        let defaultModel = Defaults[modelKey].trimmingCharacters(in: .whitespacesAndNewlines)
        let migrated = legacy
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && $0 != defaultModel }
            .sorted()
            .map { modelID in
                ParallelModelEntry(
                    modelID: modelID,
                    inheritPrimaryAPI: true,
                    providerKind: defaultParallelProviderKind
                )
            }
        Defaults[parallelEntriesKey] = migrated
        Defaults[enabledModelsKey] = []
        return migrated
    }

    var activeModels: [String] {
        let entries = resolvedParallelEntries()
            .map(\.trimmedModelID)
            .filter { !$0.isEmpty }
        guard !entries.isEmpty else { return [] }
        var all = Set(entries)
        let defaultModel = Defaults[modelKey].trimmingCharacters(in: .whitespacesAndNewlines)
        if !defaultModel.isEmpty {
            all.insert(defaultModel)
        }
        return all.sorted()
    }
}

// MARK: - Default Implementation

extension TranslationProvider {
    var configurationID: String { id }
    var category: ProviderCategory { .llm }
    var isDeletable: Bool { false }
    var activeModels: [String] { [] }
    var iconAssetName: String? { nil }

    func translateStream(
        _ text: String,
        from sourceLang: String?,
        to targetLang: String,
        model: String
    ) -> AsyncThrowingStream<String, Error> {
        translateStream(text, from: sourceLang, to: targetLang)
    }
}

// MARK: - ModelSlotProvider

/// Wraps a provider to run a specific model, optionally with an independent API endpoint
/// and Keychain-isolated API key (`endpointOverride`).
struct ModelSlotProvider: TranslationProvider {
    let inner: any TranslationProvider
    let modelOverride: String
    let endpointOverride: ParallelEndpointOverride?
    let explicitVisionEnabled: Bool
    let overrideSession: URLSession
    let overrideSecretStore: KeychainSecretStore

    init(
        inner: any TranslationProvider,
        modelOverride: String,
        endpointOverride: ParallelEndpointOverride? = nil,
        explicitVisionEnabled: Bool = false,
        overrideSession: URLSession = translationURLSession,
        overrideSecretStore: KeychainSecretStore = .shared
    ) {
        self.inner = inner
        self.modelOverride = modelOverride
        self.endpointOverride = endpointOverride
        self.explicitVisionEnabled = explicitVisionEnabled
        self.overrideSession = overrideSession
        self.overrideSecretStore = overrideSecretStore
    }

    var id: String {
        if let override = endpointOverride {
            return "\(inner.id):\(modelOverride):\(override.entryID.uuidString.lowercased())"
        }
        return "\(inner.id):\(modelOverride)"
    }

    var configurationID: String { inner.configurationID }

    var displayName: String {
        if let customName = endpointOverride?.displayName?.trimmingCharacters(in: .whitespacesAndNewlines),
           !customName.isEmpty
        {
            return customName
        }
        return "\(inner.displayName) · \(modelOverride)"
    }

    var iconSystemName: String { inner.iconSystemName }
    var iconAssetName: String? { inner.iconAssetName }
    var category: ProviderCategory { inner.category }
    var supportsStreaming: Bool { inner.supportsStreaming }
    var acceptsMarkdownInput: Bool {
        endpointOverride != nil || inner.acceptsMarkdownInput
    }
    var supportsVisionImageInput: Bool {
        guard inner.category != .localCLI else { return false }
        return endpointOverride != nil || inner.supportsVisionImageInput
    }
    var isAvailable: Bool { inner.isAvailable }

    /// Effective endpoint base URL actually targeted at runtime.
    /// Returns the parallel entry's override Base URL when `endpointOverride` is active;
    /// otherwise falls back to the wrapped provider's configured Base URL.
    var effectiveBaseURL: String? {
        if let override = endpointOverride {
            let trimmed = override.baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty { return nil }
            return ProviderEndpointURL.normalizeBaseURL(trimmed) ?? trimmed
        }
        if let openAI = inner as? OpenAICompatibleProvider {
            return Defaults[openAI.baseURLKey]
        }
        if let anthropic = inner as? AnthropicProvider {
            return Defaults[anthropic.baseURLKey]
        }
        if let ollama = inner as? OllamaProvider {
            return Defaults[ollama.baseURLKey]
        }
        if let lmStudio = inner as? LMStudioProvider {
            return Defaults[lmStudio.baseURLKey]
        }
        if let deeplx = inner as? DeepLXProvider {
            return Defaults[deeplx.baseURLKey]
        }
        return nil
    }

    @MainActor var isConfigured: Bool {
        if let override = endpointOverride {
            return ProviderEndpointURL.normalizeBaseURL(override.baseURL) != nil
                && !modelOverride.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        return inner.isConfigured
    }

    // activeModels is intentionally `[]` via the protocol default —
    // a ModelSlotProvider is already a single-model leaf; nesting is not supported.

    func translateStream(
        _ text: String,
        from sourceLang: String?,
        to targetLang: String
    ) -> AsyncThrowingStream<String, Error> {
        guard let override = endpointOverride else {
            return inner.translateStream(text, from: sourceLang, to: targetLang, model: modelOverride)
        }

        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let request = try buildOverrideRequest(
                        text: text,
                        sourceLang: sourceLang,
                        targetLang: targetLang
                    )
                    let (bytes, response) = try await overrideSession.bytes(for: request)
                    switch override.providerKind {
                    case .openAICompatible:
                        try await streamOpenAISSE(bytes, response: response, to: continuation)
                    case .anthropic:
                        try await streamAnthropicSSE(bytes, response: response, to: continuation)
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// Builds the HTTP request for a parallel model with `endpointOverride != nil`.
    /// Exposed `internal` for unit testing request URL, auth headers, and payload construction.
    func buildOverrideRequest(
        text: String,
        sourceLang _: String?,
        targetLang: String
    ) throws -> URLRequest {
        guard let override = endpointOverride else {
            throw TranslationError.invalidURL
        }
        let trimmedModel = modelOverride.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedModel.isEmpty else {
            throw TranslationError.apiError(
                statusCode: 0,
                message: String(localized: "No model selected. Please select a model in Settings.")
            )
        }

        let rawKey = overrideSecretStore.secret(forKey: override.apiKeyAccount)
        let normalizedKey = ProviderEndpointURL.normalizedAPIKey(rawKey)
        let systemPromptTemplate = inheritedSystemPromptTemplate()
        let systemPrompt = resolveSystemPrompt(template: systemPromptTemplate, targetLang: targetLang)
        let userText = resolveUserText(text)

        switch override.providerKind {
        case .openAICompatible:
            guard let url = ProviderEndpointURL.endpointURL(base: override.baseURL, path: "/chat/completions") else {
                throw TranslationError.invalidURL
            }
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
                "model": trimmedModel,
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
            if let normalizedKey {
                request.setValue("Bearer \(normalizedKey)", forHTTPHeaderField: "Authorization")
            }
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
            return request

        case .anthropic:
            guard let url = ProviderEndpointURL.endpointURL(base: override.baseURL, path: "/v1/messages") else {
                throw TranslationError.invalidURL
            }
            let maxTokens: Int
            if let anthropic = inner as? AnthropicProvider {
                maxTokens = Defaults[anthropic.maxTokensKey]
            } else {
                maxTokens = 4096
            }

            let userContent: Any
            if let imageData = TranslationRequestContext.imagePayload {
                let mediaType = TranslationRequestContext.imageMediaType
                userContent = [
                    [
                        "type": "image",
                        "source": [
                            "type": "base64",
                            "media_type": mediaType,
                            "data": imageData.base64EncodedString(),
                        ],
                    ],
                    ["type": "text", "text": userText],
                ]
            } else {
                userContent = userText
            }

            let body: [String: Any] = [
                "model": trimmedModel,
                "max_tokens": maxTokens,
                "stream": true,
                "system": systemPrompt,
                "messages": [
                    ["role": "user", "content": userContent],
                ],
            ]

            var request = URLRequest(url: url)
            request.timeoutInterval = TranslationRequestContext.timeoutIntervalOverride
                ?? (TranslationRequestContext.imagePayload != nil ? 45 : 30)
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            if let normalizedKey {
                request.setValue(normalizedKey, forHTTPHeaderField: "x-api-key")
            }
            request.setValue(AnthropicProvider.apiVersion, forHTTPHeaderField: "anthropic-version")
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
            return request
        }
    }

    private func inheritedSystemPromptTemplate() -> String {
        if let openAI = inner as? OpenAICompatibleProvider {
            return Defaults[openAI.systemPromptKey]
        }
        if let anthropic = inner as? AnthropicProvider {
            return Defaults[anthropic.systemPromptKey]
        }
        if let ollama = inner as? OllamaProvider {
            return Defaults[ollama.systemPromptKey]
        }
        if let lmStudio = inner as? LMStudioProvider {
            return Defaults[lmStudio.systemPromptKey]
        }
        if let acp = inner as? ACPLocalAgentProvider {
            return Defaults[acp.systemPromptKey]
        }
        return ActionPromptTemplates.defaultTranslationSystemPrompt
    }

    @MainActor func makeSettingsView() -> AnyView { inner.makeSettingsView() }
}

// MARK: - Shared URLSessions (zero-cache & bounded timeouts)

/// A shared URLSession with caching disabled and bounded timeouts so slow/stalled
/// connections never hang indefinitely.
let translationURLSession: URLSession = {
    let config = URLSessionConfiguration.default
    config.urlCache = nil
    config.requestCachePolicy = .reloadIgnoringLocalCacheData
    config.timeoutIntervalForRequest = 30
    config.timeoutIntervalForResource = 120
    return URLSession(configuration: config)
}()

/// Dedicated short-timeout URLSession for settings model listing, connection tests,
/// and metadata checks so unreachable endpoints fail fast and never wedge loading spinners.
let connectionCheckURLSession: URLSession = {
    let config = URLSessionConfiguration.default
    config.urlCache = nil
    config.requestCachePolicy = .reloadIgnoringLocalCacheData
    config.timeoutIntervalForRequest = 15
    config.timeoutIntervalForResource = 30
    config.waitsForConnectivity = false
    return URLSession(configuration: config)
}()

/// Executes `operation` with a strict structured-concurrency hard deadline.
/// Cancels the operation immediately and throws `URLError(.timedOut)` if the deadline expires.
func runWithHardTimeout<T: Sendable>(
    _ timeout: Duration,
    operation: @escaping @Sendable () async throws -> T
) async throws -> T {
    try await withThrowingTaskGroup(of: T.self) { group in
        group.addTask {
            try await operation()
        }
        group.addTask {
            try await Task.sleep(for: timeout)
            throw URLError(.timedOut)
        }
        defer { group.cancelAll() }
        guard let first = try await group.next() else {
            throw CancellationError()
        }
        return first
    }
}

// MARK: - Non-Streaming Helper

extension TranslationProvider {
    /// Wrap a single-result async translation as a one-shot `AsyncThrowingStream`.
    /// Used by non-streaming providers to avoid duplicating the stream boilerplate.
    func singleResultStream(
        _ operation: @escaping @Sendable () async throws -> String
    ) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let result = try await operation()
                    continuation.yield(result)
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}

// MARK: - OpenAI & Anthropic SSE Streaming Helpers

extension TranslationProvider {
    /// Maximum bytes read from a non-200 streaming error body to prevent OOM on oversized error responses.
    static var maxStreamingErrorBodyBytes: Int { 8_192 }

    /// Reads at most `maxBytes` from a non-200 streaming response body.
    static func readBoundedErrorBody(
        from bytes: URLSession.AsyncBytes,
        maxBytes: Int = maxStreamingErrorBodyBytes
    ) async throws -> String {
        let limit = max(1, maxBytes)
        var buffer = Data()
        buffer.reserveCapacity(min(limit, 4_096))
        for try await byte in bytes {
            buffer.append(byte)
            if buffer.count >= limit {
                break
            }
        }
        return String(decoding: buffer, as: UTF8.self)
    }

    func streamOpenAISSE(
        _ bytes: URLSession.AsyncBytes,
        response: URLResponse,
        to continuation: AsyncThrowingStream<String, Error>.Continuation
    ) async throws {
        guard let httpResponse = response as? HTTPURLResponse else {
            throw TranslationError.invalidResponse
        }
        guard httpResponse.statusCode == 200 else {
            let rawErrorBody = try await Self.readBoundedErrorBody(from: bytes)
            let sanitized = TranslationError.sanitizedErrorMessage(rawErrorBody)
            throw TranslationError.apiError(statusCode: httpResponse.statusCode, message: sanitized)
        }

        for try await line in bytes.lines {
            guard !Task.isCancelled else { break }

            guard line.hasPrefix("data: ") else { continue }
            let payload = String(line.dropFirst(6))

            if payload == "[DONE]" { break }

            guard let data = payload.data(using: .utf8),
                  let json = try? JSONDecoder().decode(OpenAISSEChunk.self, from: data),
                  let content = json.choices.first?.delta.content
            else { continue }

            continuation.yield(content)
        }
    }

    /// Parse Anthropic SSE stream format and yield text deltas.
    func streamAnthropicSSE(
        _ bytes: URLSession.AsyncBytes,
        response: URLResponse,
        to continuation: AsyncThrowingStream<String, Error>.Continuation
    ) async throws {
        guard let httpResponse = response as? HTTPURLResponse else {
            throw TranslationError.invalidResponse
        }
        guard httpResponse.statusCode == 200 else {
            let errorBody = try await Self.readBoundedErrorBody(from: bytes)
            if let data = errorBody.data(using: .utf8),
               let errorResponse = try? JSONDecoder().decode(AnthropicErrorResponse.self, from: data)
            {
                throw TranslationError.apiError(
                    statusCode: httpResponse.statusCode,
                    message: TranslationError.sanitizedErrorMessage(errorResponse.error.message)
                )
            }
            throw TranslationError.apiError(
                statusCode: httpResponse.statusCode,
                message: TranslationError.sanitizedErrorMessage(errorBody)
            )
        }

        for try await line in bytes.lines {
            guard !Task.isCancelled else { break }

            guard line.hasPrefix("data: ") else { continue }
            let payload = String(line.dropFirst(6))

            guard let data = payload.data(using: .utf8),
                  let event = try? JSONDecoder().decode(SharedAnthropicSSEEvent.self, from: data)
            else { continue }

            switch event.type {
            case "content_block_delta":
                if let delta = event.delta, delta.type == "text_delta", let text = delta.text {
                    continuation.yield(text)
                }
            case "message_stop":
                return
            case "error":
                if let error = event.error {
                    throw TranslationError.apiError(statusCode: 0, message: error.message)
                }
            default:
                continue
            }
        }
    }
}

// MARK: - Shared SSE Models

/// OpenAI-compatible SSE chunk format used by streaming providers (OpenAI, Ollama, etc.).
struct OpenAISSEChunk: Decodable, Sendable {
    let choices: [Choice]

    struct Choice: Decodable, Sendable {
        let delta: Delta
    }

    struct Delta: Decodable, Sendable {
        let content: String?
    }
}

private struct SharedAnthropicSSEEvent: Decodable, Sendable {
    let type: String
    let delta: Delta?
    let error: ErrorDetail?

    struct Delta: Decodable, Sendable {
        let type: String?
        let text: String?
    }

    struct ErrorDetail: Decodable, Sendable {
        let type: String
        let message: String
    }
}

// MARK: - Translation Errors

enum TranslationError: LocalizedError {
    case invalidURL
    case invalidResponse
    case missingAPIKey
    case apiError(statusCode: Int, message: String)
    case emptyResult
    case languageNotInstalled(source: String?, target: String)
    case languageUnsupported(source: String?, target: String)
    case translationSessionFailed

    var errorDescription: String? {
        switch self {
        case .invalidURL: return String(localized: "Invalid API URL")
        case .invalidResponse: return String(localized: "Invalid response from server")
        case .missingAPIKey: return String(localized: "API key not configured. Go to Settings to set it up.")
        case let .apiError(code, msg):
            let sanitized = Self.sanitizedErrorMessage(msg)
            return String(localized: "API error (\(code)): \(sanitized)")
        case .emptyResult: return String(localized: "Translation returned empty result")
        case let .languageNotInstalled(src, tgt):
            let source = src ?? String(localized: "auto")
            return String(localized: "Language pack not downloaded (\(source) → \(tgt)). Download it in Settings or try another provider.")
        case let .languageUnsupported(src, tgt):
            let source = src ?? String(localized: "auto")
            return String(localized: "Language pair not supported (\(source) → \(tgt)). Try another provider.")
        case .translationSessionFailed:
            return String(localized: "Translation session ended unexpectedly. Please try again.")
        }
    }

    /// Maximum character length preserved in user-facing API error messages.
    static let maxErrorMessageLength: Int = 512

    /// Collapses whitespace/control characters, redacts sensitive secrets/tokens,
    /// and truncates API error bodies to `maxLength` characters.
    static func sanitizedErrorMessage(
        _ raw: String,
        maxLength: Int = maxErrorMessageLength
    ) -> String {
        let limit = max(1, maxLength)
        guard !raw.isEmpty else { return "" }

        var cleanedScalars = String.UnicodeScalarView()
        cleanedScalars.reserveCapacity(min(raw.unicodeScalars.count, limit * 2))
        var previousWasSpace = true

        for scalar in raw.unicodeScalars {
            let v = scalar.value
            if v == 0x09 || v == 0x0A || v == 0x0D || CharacterSet.whitespacesAndNewlines.contains(scalar) {
                if !previousWasSpace {
                    cleanedScalars.append(" ")
                    previousWasSpace = true
                }
            } else if v <= 0x1F || v == 0x7F || (0x80...0x9F).contains(v) {
                continue
            } else {
                cleanedScalars.append(scalar)
                previousWasSpace = false
            }
        }

        let normalized = String(cleanedScalars).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty else { return "" }

        let redacted = SensitiveContentGuard.redactSensitiveSecrets(in: normalized)
        guard redacted.count > limit else { return redacted }
        if limit == 1 {
            return String(redacted.prefix(1))
        }
        return String(redacted.prefix(limit - 1)) + "…"
    }
}
