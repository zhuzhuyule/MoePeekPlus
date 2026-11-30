import Foundation

/// Shared manager for fetching models and testing connections against an OpenAI-compatible API.
/// Pure value-in, value-out — no dependency on Defaults or Keychain.
@MainActor @Observable
final class OpenAIConnectionManager {
    private let session: URLSession

    init(session: URLSession = translationURLSession) {
        self.session = session
    }

    // MARK: - Model Fetching State

    var fetchedModels: [String] = []
    var isFetchingModels = false
    var modelFetchError: String?

    // MARK: - Connection Test State

    var isTestingConnection = false
    var testResult: TestResult?

    enum TestResult: Equatable {
        case success(latencyMs: Int)
        case failure(message: String)
    }

    // MARK: - Actions

    func fetchModels(baseURL: String, apiKey: String, extraHeaders: [String: String]? = nil, silent: Bool = false) async {
        guard !isFetchingModels else { return }
        guard let url = ProviderEndpointURL.endpointURL(base: baseURL, path: "/models") else {
            if !silent {
                modelFetchError = String(localized: "Please enter a valid Base URL")
            }
            return
        }

        isFetchingModels = true
        modelFetchError = nil
        defer { isFetchingModels = false }

        var request = URLRequest(url: url)
        request.timeoutInterval = 15
        if let normalizedKey = ProviderEndpointURL.normalizedAPIKey(apiKey) {
            request.setValue("Bearer \(normalizedKey)", forHTTPHeaderField: "Authorization")
        }
        for (name, value) in extraHeaders ?? [:] {
            request.setValue(value, forHTTPHeaderField: name)
        }

        do {
            let (data, response) = try await session.data(for: request)
            guard let httpResponse = response as? HTTPURLResponse else {
                if !silent { modelFetchError = String(localized: "Invalid response") }
                return
            }
            guard httpResponse.statusCode == 200 else {
                if !silent { modelFetchError = String(localized: "Request failed (\(httpResponse.statusCode))") }
                return
            }
            let decoded = try JSONDecoder().decode(ModelsResponse.self, from: data)
            fetchedModels = decoded.data.map(\.id).sorted()
        } catch is DecodingError {
            if !silent { modelFetchError = String(localized: "Invalid response format") }
        } catch {
            if !silent {
                modelFetchError = ProviderEndpointURL.formatConnectionError(error, targetURL: url)
            }
        }
    }

    func testConnection(baseURL: String, apiKey: String, model: String, extraHeaders: [String: String]? = nil) async {
        guard !isTestingConnection else { return }
        let trimmedModel = model.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedModel.isEmpty,
              let url = ProviderEndpointURL.endpointURL(base: baseURL, path: "/chat/completions") else {
            testResult = .failure(message: String(localized: "Please enter a valid Base URL and model"))
            return
        }

        isTestingConnection = true
        testResult = nil
        defer { isTestingConnection = false }

        let body: [String: Any] = [
            "model": trimmedModel,
            // Requesty requires at least 16 tokens for some OpenAI models.
            "max_tokens": 16,
            "stream": false,
            "messages": [
                ["role": "user", "content": "Hi"],
            ],
        ]

        var request = URLRequest(url: url)
        request.timeoutInterval = 30
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let normalizedKey = ProviderEndpointURL.normalizedAPIKey(apiKey) {
            request.setValue("Bearer \(normalizedKey)", forHTTPHeaderField: "Authorization")
        }
        for (name, value) in extraHeaders ?? [:] {
            request.setValue(value, forHTTPHeaderField: name)
        }

        do {
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
        } catch {
            testResult = .failure(message: String(localized: "Request build failed"))
            return
        }

        let start = ContinuousClock.now
        do {
            let (data, response) = try await session.data(for: request)
            let ms = Int((ContinuousClock.now - start) / .milliseconds(1))

            guard let httpResponse = response as? HTTPURLResponse else {
                testResult = .failure(message: String(localized: "Invalid response"))
                return
            }
            guard httpResponse.statusCode == 200 else {
                if let decoded = try? JSONDecoder().decode(OpenAIErrorResponse.self, from: data) {
                    testResult = .failure(message: "HTTP \(httpResponse.statusCode): \(decoded.error.message)")
                } else {
                    let bodyText = String(data: data, encoding: .utf8) ?? ""
                    let preview = String(bodyText.prefix(200))
                    testResult = .failure(message: "HTTP \(httpResponse.statusCode): \(preview)")
                }
                return
            }
            testResult = .success(latencyMs: ms)
        } catch {
            testResult = .failure(message: ProviderEndpointURL.formatConnectionError(error, targetURL: url))
        }
    }

    func clearModels() {
        fetchedModels = []
        modelFetchError = nil
        testResult = nil
    }
}

// MARK: - Error Response

private struct OpenAIErrorResponse: Decodable {
    let error: ErrorBody
    struct ErrorBody: Decodable {
        let message: String
    }
}

// MARK: - Models Response

private struct ModelsResponse: Decodable {
    let data: [ModelEntry]
    struct ModelEntry: Decodable {
        let id: String
    }
}
