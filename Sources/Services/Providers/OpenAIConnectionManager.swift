import Foundation

/// Shared manager for fetching models and testing connections against an OpenAI-compatible API.
/// Pure value-in, value-out — no dependency on Defaults or Keychain.
/// Uses single-flight in-flight task cancellation, monotonic generation tokens, and hard timeouts
/// so cancelled or stalled requests can never leave loading states stuck.
@MainActor @Observable
final class OpenAIConnectionManager {
    private let session: URLSession
    private let fetchTimeout: Duration
    private let testTimeout: Duration

    private var fetchTask: Task<Void, Never>?
    private var testTask: Task<Void, Never>?
    private var fetchToken: UInt64 = 0
    private var testToken: UInt64 = 0

    init(
        session: URLSession = connectionCheckURLSession,
        fetchTimeout: Duration = .seconds(20),
        testTimeout: Duration = .seconds(30)
    ) {
        self.session = session
        self.fetchTimeout = fetchTimeout
        self.testTimeout = testTimeout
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
        fetchTask?.cancel()
        fetchTask = nil
        fetchToken &+= 1
        let token = fetchToken

        guard let url = ProviderEndpointURL.endpointURL(base: baseURL, path: "/models") else {
            isFetchingModels = false
            if !silent {
                modelFetchError = String(localized: "Please enter a valid Base URL")
            }
            return
        }

        isFetchingModels = true
        modelFetchError = nil

        var request = URLRequest(url: url)
        request.timeoutInterval = 15
        if let normalizedKey = ProviderEndpointURL.normalizedAPIKey(apiKey) {
            request.setValue("Bearer \(normalizedKey)", forHTTPHeaderField: "Authorization")
        }
        for (name, value) in HTTPHeaderSanitizer.sanitizeHeaders(extraHeaders) {
            request.setValue(value, forHTTPHeaderField: name)
        }

        let session = self.session
        let timeout = self.fetchTimeout
        let finalRequest = request

        let task = Task { @MainActor [weak self] in
            defer {
                if let self, self.fetchToken == token {
                    self.isFetchingModels = false
                    self.fetchTask = nil
                }
            }

            do {
                let (data, response) = try await runWithHardTimeout(timeout) {
                    try await session.data(for: finalRequest)
                }
                try Task.checkCancellation()
                guard let self, self.fetchToken == token else { return }

                guard let httpResponse = response as? HTTPURLResponse else {
                    if !silent { self.modelFetchError = String(localized: "Invalid response") }
                    return
                }
                guard httpResponse.statusCode == 200 else {
                    if !silent { self.modelFetchError = String(localized: "Request failed (\(httpResponse.statusCode))") }
                    return
                }
                let decoded = try JSONDecoder().decode(ModelsResponse.self, from: data)
                guard self.fetchToken == token else { return }
                self.fetchedModels = decoded.data.map(\.id).sorted()
            } catch is CancellationError {
                return
            } catch let urlError as URLError where urlError.code == .cancelled {
                return
            } catch is DecodingError {
                guard let self, self.fetchToken == token else { return }
                if !silent { self.modelFetchError = String(localized: "Invalid response format") }
            } catch {
                guard let self, self.fetchToken == token else { return }
                if !silent {
                    self.modelFetchError = ProviderEndpointURL.formatConnectionError(error, targetURL: url)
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

    func testConnection(baseURL: String, apiKey: String, model: String, extraHeaders: [String: String]? = nil) async {
        testTask?.cancel()
        testTask = nil
        testToken &+= 1
        let token = testToken

        let trimmedModel = model.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedModel.isEmpty,
              let url = ProviderEndpointURL.endpointURL(base: baseURL, path: "/chat/completions")
        else {
            isTestingConnection = false
            testResult = .failure(message: String(localized: "Please enter a valid Base URL and model"))
            return
        }

        isTestingConnection = true
        testResult = nil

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
        for (name, value) in HTTPHeaderSanitizer.sanitizeHeaders(extraHeaders) {
            request.setValue(value, forHTTPHeaderField: name)
        }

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
                    if let decoded = try? JSONDecoder().decode(OpenAIErrorResponse.self, from: data) {
                        self.testResult = .failure(message: "HTTP \(httpResponse.statusCode): \(decoded.error.message)")
                    } else {
                        let bodyText = String(data: data, encoding: .utf8) ?? ""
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
