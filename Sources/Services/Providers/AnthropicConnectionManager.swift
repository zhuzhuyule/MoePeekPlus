import Foundation

/// Manager for fetching models and testing connections against the Anthropic Messages API.
/// Pure value-in, value-out — no dependency on Defaults or Keychain.
/// Uses single-flight task cancellation, monotonic generation tokens, pagination loop protection,
/// and hard total timeouts so cancelled or stalled requests can never leave loading states stuck.
@MainActor @Observable
final class AnthropicConnectionManager {
    private let session: URLSession
    private let fetchTimeout: Duration
    private let testTimeout: Duration

    private var fetchTask: Task<Void, Never>?
    private var testTask: Task<Void, Never>?
    private var fetchToken: UInt64 = 0
    private var testToken: UInt64 = 0

    init(
        session: URLSession = connectionCheckURLSession,
        fetchTimeout: Duration = .seconds(25),
        testTimeout: Duration = .seconds(30)
    ) {
        self.session = session
        self.fetchTimeout = fetchTimeout
        self.testTimeout = testTimeout
    }

    // MARK: - Connection Test State

    var isTestingConnection = false
    var testResult: TestResult?

    // MARK: - Model Fetching State

    var fetchedModels: [String] = []
    var isFetchingModels = false
    var modelFetchError: String?

    enum TestResult: Equatable {
        case success(latencyMs: Int)
        case failure(message: String)
    }

    // MARK: - Actions

    func fetchModels(baseURL: String, apiKey: String, silent: Bool = false) async {
        fetchTask?.cancel()
        fetchTask = nil
        fetchToken &+= 1
        let token = fetchToken

        guard let baseValidated = ProviderEndpointURL.endpointURL(base: baseURL, path: "/v1/models") else {
            isFetchingModels = false
            if !silent {
                modelFetchError = String(localized: "Please enter a valid Base URL")
            }
            return
        }

        isFetchingModels = true
        modelFetchError = nil

        let session = self.session
        let timeout = self.fetchTimeout
        let normalizedKey = ProviderEndpointURL.normalizedAPIKey(apiKey)

        let task = Task { @MainActor [weak self] in
            defer {
                if let self, self.fetchToken == token {
                    self.isFetchingModels = false
                    self.fetchTask = nil
                }
            }

            do {
                let models: [String] = try await runWithHardTimeout(timeout) {
                    var allModels: [String] = []
                    var afterID: String?
                    var seenCursors = Set<String>()
                    let maxPages = 50

                    for _ in 0..<maxPages {
                        try Task.checkCancellation()

                        guard var components = URLComponents(url: baseValidated, resolvingAgainstBaseURL: false) else {
                            throw AnthropicFetchInternalError.invalidURL
                        }
                        var queryItems = components.queryItems ?? []
                        if let afterID {
                            queryItems.append(URLQueryItem(name: "after_id", value: afterID))
                        }
                        components.queryItems = queryItems.isEmpty ? nil : queryItems

                        guard let requestURL = components.url else {
                            throw AnthropicFetchInternalError.invalidURL
                        }

                        var request = URLRequest(url: requestURL)
                        request.timeoutInterval = 15
                        if let normalizedKey {
                            request.setValue(normalizedKey, forHTTPHeaderField: "x-api-key")
                        }
                        request.setValue(AnthropicProvider.apiVersion, forHTTPHeaderField: "anthropic-version")

                        let (data, response) = try await session.data(for: request)
                        try Task.checkCancellation()

                        guard let httpResponse = response as? HTTPURLResponse else {
                            throw AnthropicFetchInternalError.invalidResponse
                        }
                        guard httpResponse.statusCode == 200 else {
                            throw AnthropicFetchInternalError.httpStatus(httpResponse.statusCode)
                        }

                        let decoded = try JSONDecoder().decode(AnthropicModelsResponse.self, from: data)
                        allModels.append(contentsOf: decoded.data.map(\.id))

                        if decoded.hasMore, let lastID = decoded.lastId, !lastID.isEmpty {
                            guard seenCursors.insert(lastID).inserted else {
                                break
                            }
                            afterID = lastID
                        } else {
                            break
                        }
                    }

                    return Array(Set(allModels)).sorted()
                }

                try Task.checkCancellation()
                guard let self, self.fetchToken == token else { return }
                self.fetchedModels = models
            } catch is CancellationError {
                return
            } catch let urlError as URLError where urlError.code == .cancelled {
                return
            } catch let internalError as AnthropicFetchInternalError {
                guard let self, self.fetchToken == token else { return }
                if !silent {
                    switch internalError {
                    case .invalidURL:
                        self.modelFetchError = String(localized: "Invalid URL")
                    case .invalidResponse:
                        self.modelFetchError = String(localized: "Invalid response")
                    case let .httpStatus(code):
                        self.modelFetchError = String(localized: "Request failed (\(code))")
                    }
                }
            } catch is DecodingError {
                guard let self, self.fetchToken == token else { return }
                if !silent { self.modelFetchError = String(localized: "Invalid response format") }
            } catch {
                guard let self, self.fetchToken == token else { return }
                if !silent {
                    self.modelFetchError = ProviderEndpointURL.formatConnectionError(error, targetURL: baseValidated)
                }
            }
        }

        fetchTask = task
        await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
    }

    func testConnection(baseURL: String, apiKey: String, model: String) async {
        testTask?.cancel()
        testTask = nil
        testToken &+= 1
        let token = testToken

        let trimmedModel = model.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedModel.isEmpty,
              let url = ProviderEndpointURL.endpointURL(base: baseURL, path: "/v1/messages")
        else {
            isTestingConnection = false
            testResult = .failure(message: String(localized: "Please enter a valid Base URL and model"))
            return
        }

        isTestingConnection = true
        testResult = nil

        let body: [String: Any] = [
            "model": trimmedModel,
            "max_tokens": 1,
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
            request.setValue(normalizedKey, forHTTPHeaderField: "x-api-key")
        }
        request.setValue(AnthropicProvider.apiVersion, forHTTPHeaderField: "anthropic-version")

        do {
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
        } catch {
            isTestingConnection = false
            testResult = .failure(message: String(localized: "Request build failed"))
            return
        }

        let session = self.session
        let timeout = self.testTimeout
        let finalRequest = request
        let start = ContinuousClock.now

        let task = Task { @MainActor [weak self] in
            defer {
                if let self, self.testToken == token {
                    self.isTestingConnection = false
                    self.testTask = nil
                }
            }

            do {
                let (data, response) = try await runWithHardTimeout(timeout) {
                    try await session.data(for: finalRequest)
                }
                try Task.checkCancellation()
                guard let self, self.testToken == token else { return }

                let ms = Int((ContinuousClock.now - start) / .milliseconds(1))

                guard let httpResponse = response as? HTTPURLResponse else {
                    self.testResult = .failure(message: String(localized: "Invalid response"))
                    return
                }
                guard httpResponse.statusCode == 200 else {
                    let bodyText = String(data: data, encoding: .utf8) ?? ""
                    if let errorData = bodyText.data(using: .utf8),
                       let decoded = try? JSONDecoder().decode(AnthropicErrorResponse.self, from: errorData)
                    {
                        self.testResult = .failure(message: "HTTP \(httpResponse.statusCode): \(decoded.error.message)")
                    } else {
                        let preview = String(bodyText.prefix(200))
                        self.testResult = .failure(message: "HTTP \(httpResponse.statusCode): \(preview)")
                    }
                    return
                }
                self.testResult = .success(latencyMs: ms)
            } catch is CancellationError {
                return
            } catch let urlError as URLError where urlError.code == .cancelled {
                return
            } catch {
                guard let self, self.testToken == token else { return }
                self.testResult = .failure(message: ProviderEndpointURL.formatConnectionError(error, targetURL: url))
            }
        }

        testTask = task
        await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
    }

    /// Cancels all in-flight model fetch & connection test tasks and immediately resets loading flags.
    func cancelInFlight() {
        fetchTask?.cancel()
        fetchTask = nil
        fetchToken &+= 1
        isFetchingModels = false

        testTask?.cancel()
        testTask = nil
        testToken &+= 1
        isTestingConnection = false
    }

    func clearModels() {
        cancelInFlight()
        fetchedModels = []
        modelFetchError = nil
        testResult = nil
    }
}

private enum AnthropicFetchInternalError: Error {
    case invalidURL
    case invalidResponse
    case httpStatus(Int)
}

// MARK: - Anthropic Error Response (shared with AnthropicProvider)

struct AnthropicErrorResponse: Decodable, Sendable {
    let error: ErrorContent

    struct ErrorContent: Decodable, Sendable {
        let type: String
        let message: String
    }
}

// MARK: - Anthropic Models Response

private struct AnthropicModelsResponse: Decodable, Sendable {
    let data: [ModelEntry]
    let hasMore: Bool
    let lastId: String?

    enum CodingKeys: String, CodingKey {
        case data
        case hasMore = "has_more"
        case lastId = "last_id"
    }

    struct ModelEntry: Decodable, Sendable {
        let id: String
    }
}
