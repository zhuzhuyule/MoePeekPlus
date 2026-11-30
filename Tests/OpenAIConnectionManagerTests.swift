import Defaults
import Foundation
import Testing
@testable import MoePeekPlus

@MainActor
@Suite(.serialized)
struct OpenAIConnectionManagerTests {
    @Test func requestyValidConfigurationSucceeds() async {
        let session = makeRequestySession()
        defer { session.invalidateAndCancel() }
        let manager = OpenAIConnectionManager(session: session)

        await manager.testConnection(
            baseURL: "https://router.requesty.ai/v1",
            apiKey: "test-key",
            model: "openai/gpt-4o-mini"
        )

        guard case .success = manager.testResult else {
            Issue.record("A valid Requesty configuration failed: \(String(describing: manager.testResult))")
            return
        }
        #expect(!manager.isTestingConnection)
    }

    @Test func requestyAuthenticationFailureRemainsVisible() async {
        let session = makeRequestySession()
        defer { session.invalidateAndCancel() }
        let manager = OpenAIConnectionManager(session: session)

        await manager.testConnection(
            baseURL: "https://router.requesty.ai/v1",
            apiKey: "invalid-test-key",
            model: "openai/gpt-4o-mini"
        )

        #expect(manager.testResult == .failure(message: "HTTP 401: Invalid API key"))
        #expect(!manager.isTestingConnection)
    }

    @Test(arguments: [
        ("http://127.0.0.1:3425/v1", "http://127.0.0.1:3425/v1"),
        ("http://192.168.1.50:8080/v1", "http://192.168.1.50:8080/v1"),
        ("http://100.64.0.17:3001/v1", "http://100.64.0.17:3001/v1"),
        ("  127.0.0.1:3425/v1/  \n", "http://127.0.0.1:3425/v1"),
        ("100.64.0.17:3001/v1/", "http://100.64.0.17:3001/v1"),
        ("HTTP://192.168.1.50:8080/v1/", "http://192.168.1.50:8080/v1"),
        ("HTTPS://api.openai.com/v1/", "https://api.openai.com/v1"),
    ])
    func endpointURLNormalizesHTTPAndOmittedSchemes(raw: String, expected: String) {
        #expect(ProviderEndpointURL.normalizeBaseURL(raw) == expected)
        #expect(ProviderEndpointURL.endpointURL(base: raw, path: "/chat/completions")?.absoluteString == "\(expected)/chat/completions")
    }

    @Test(arguments: ["", "   ", "///", "http://", "ftp://example.com/v1"])
    func endpointURLRejectsInvalidBases(raw: String) {
        #expect(ProviderEndpointURL.normalizeBaseURL(raw) == nil)
    }

    @Test(arguments: [
        ("http://127.0.0.1:3425/v1", "http://127.0.0.1:3425/v1/chat/completions"),
        ("http://192.168.1.50:8080/v1", "http://192.168.1.50:8080/v1/chat/completions"),
        ("http://100.64.0.17:3001/v1", "http://100.64.0.17:3001/v1/chat/completions"),
        ("  127.0.0.1:3425/v1/  ", "http://127.0.0.1:3425/v1/chat/completions"),
    ])
    func openAIConnectionSupportsHTTPEndpointsAndEmptyAPIKey(baseURL: String, expectedURL: String) async throws {
        let capture = RequestCapture()
        FlexibleEndpointURLProtocol.handler = { request in
            capture.record(request)
            let url = try #require(request.url)
            let response = try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
            return (response, Data(#"{"choices":[{"message":{"content":"Hi!"}}]}"#.utf8))
        }
        defer { FlexibleEndpointURLProtocol.handler = nil }

        let session = makeFlexibleSession()
        defer { session.invalidateAndCancel() }
        let manager = OpenAIConnectionManager(session: session)

        await manager.testConnection(baseURL: baseURL, apiKey: "   ", model: "group/smart-split")

        guard case .success = manager.testResult else {
            Issue.record("Expected success for \(baseURL), got: \(String(describing: manager.testResult))")
            return
        }
        let recorded = try #require(capture.lastRequest)
        #expect(recorded.url?.absoluteString == expectedURL)
        #expect(recorded.value(forHTTPHeaderField: "Authorization") == nil)
    }

    @Test func openAIFetchModelsSupportsOmittedSchemeAndEmptyAPIKey() async throws {
        let capture = RequestCapture()
        FlexibleEndpointURLProtocol.handler = { request in
            capture.record(request)
            let url = try #require(request.url)
            let response = try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
            return (response, Data(#"{"data":[{"id":"local-model-b"},{"id":"local-model-a"}]}"#.utf8))
        }
        defer { FlexibleEndpointURLProtocol.handler = nil }

        let session = makeFlexibleSession()
        defer { session.invalidateAndCancel() }
        let manager = OpenAIConnectionManager(session: session)

        await manager.fetchModels(baseURL: "  127.0.0.1:3425/v1/  ", apiKey: "")

        #expect(manager.modelFetchError == nil)
        #expect(manager.fetchedModels == ["local-model-a", "local-model-b"])
        let recorded = try #require(capture.lastRequest)
        #expect(recorded.url?.absoluteString == "http://127.0.0.1:3425/v1/models")
        #expect(recorded.value(forHTTPHeaderField: "Authorization") == nil)
    }

    @Test func openAIConnectionFailureIncludesTargetHostAndPort() async {
        FlexibleEndpointURLProtocol.handler = { _ in
            throw URLError(.cannotConnectToHost)
        }
        defer { FlexibleEndpointURLProtocol.handler = nil }

        let session = makeFlexibleSession()
        defer { session.invalidateAndCancel() }
        let manager = OpenAIConnectionManager(session: session)

        await manager.testConnection(
            baseURL: "http://127.0.0.1:3425/v1",
            apiKey: "",
            model: "group/smart-split"
        )

        guard case .failure(let message) = manager.testResult else {
            Issue.record("Expected failure for cannotConnectToHost")
            return
        }
        #expect(message.contains("127.0.0.1:3425"))
    }

    @Test func openAICompatibleProviderAllowsEmptyAPIKeyForCustomOrOverriddenEndpoint() throws {
        let provider = OpenAICompatibleProvider(
            id: "test-http-endpoint",
            displayName: "TestOpenAI",
            defaultBaseURL: "https://api.openai.com/v1",
            defaultModel: "gpt-4o-mini"
        )
        defer { OpenAICompatibleProvider.cleanupDefaults(for: provider.id) }

        // Default official URL without key remains unconfigured and rejects request.
        Defaults[provider.apiKeyKey] = ""
        #expect(!provider.isConfigured)
        #expect(throws: TranslationError.self) {
            _ = try provider.buildRequest(text: "hello", sourceLang: nil, targetLang: "zh-Hans", model: "gpt-4o-mini")
        }

        // Overriding Base URL to local/self-hosted HTTP allows empty key and omits Authorization header.
        Defaults[provider.baseURLKey] = "  127.0.0.1:3425/v1/  "
        #expect(provider.isConfigured)
        let request = try provider.buildRequest(text: "hello", sourceLang: nil, targetLang: "zh-Hans", model: "group/smart-split")
        #expect(request.url?.absoluteString == "http://127.0.0.1:3425/v1/chat/completions")
        #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
    }

    @Test func anthropicConnectionSupportsHTTPWithoutAPIKeyAndFormatsErrorsWithHostPort() async throws {
        let capture = RequestCapture()
        FlexibleEndpointURLProtocol.handler = { request in
            capture.record(request)
            let url = try #require(request.url)
            let response = try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
            return (response, Data(#"{"id":"msg_1"}"#.utf8))
        }
        defer { FlexibleEndpointURLProtocol.handler = nil }

        let session = makeFlexibleSession()
        defer { session.invalidateAndCancel() }
        let manager = AnthropicConnectionManager(session: session)

        await manager.testConnection(baseURL: "  100.64.0.17:3001/  ", apiKey: "", model: "claude-sonnet-4-5-20250929")
        guard case .success = manager.testResult else {
            Issue.record("Expected Anthropic HTTP connection success, got: \(String(describing: manager.testResult))")
            return
        }
        let recorded = try #require(capture.lastRequest)
        #expect(recorded.url?.absoluteString == "http://100.64.0.17:3001/v1/messages")
        #expect(recorded.value(forHTTPHeaderField: "x-api-key") == nil)

        FlexibleEndpointURLProtocol.handler = { _ in
            throw URLError(.cannotConnectToHost)
        }
        await manager.testConnection(baseURL: "http://100.64.0.17:3001", apiKey: "", model: "claude-sonnet-4-5-20250929")
        guard case .failure(let errorMessage) = manager.testResult else {
            Issue.record("Expected failure for Anthropic cannotConnectToHost")
            return
        }
        #expect(errorMessage.contains("100.64.0.17:3001"))
    }

    private func makeRequestySession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [RequestyTestURLProtocol.self]
        return URLSession(configuration: configuration)
    }

    private func makeFlexibleSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [FlexibleEndpointURLProtocol.self]
        return URLSession(configuration: configuration)
    }
}

private final class RequestCapture: @unchecked Sendable {
    private let lock = NSLock()
    private var storedRequest: URLRequest?

    func record(_ request: URLRequest) {
        lock.lock()
        storedRequest = request
        lock.unlock()
    }

    var lastRequest: URLRequest? {
        lock.lock()
        defer { lock.unlock() }
        return storedRequest
    }
}

private final class FlexibleEndpointURLProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var handler: (@Sendable (URLRequest) throws -> (HTTPURLResponse, Data))?

    override class func canInit(with _: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let handler = Self.handler else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        do {
            let (response, data) = try handler(request)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}

private final class RequestyTestURLProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with _: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        do {
            let url = try #require(request.url)
            #expect(url.absoluteString == "https://router.requesty.ai/v1/chat/completions")
            #expect(request.httpMethod == "POST")
            let bodyData: Data
            if let data = request.httpBody {
                bodyData = data
            } else {
                let stream = try #require(request.httpBodyStream)
                stream.open()
                defer { stream.close() }
                var data = Data()
                var buffer = [UInt8](repeating: 0, count: 1024)
                while stream.hasBytesAvailable {
                    let count = stream.read(&buffer, maxLength: buffer.count)
                    guard count > 0 else { break }
                    data.append(contentsOf: buffer.prefix(count))
                }
                bodyData = data
            }
            let body = try #require(JSONSerialization.jsonObject(with: bodyData) as? [String: Any])
            #expect(body["model"] as? String == "openai/gpt-4o-mini")
            #expect(body["stream"] as? Bool == false)
            let maxTokens = try #require(body["max_tokens"] as? Int)

            let status: Int
            let responseBody: String
            if request.value(forHTTPHeaderField: "Authorization") != "Bearer test-key" {
                status = 401
                responseBody = #"{"error":{"message":"Invalid API key"}}"#
            } else if maxTokens < 16 {
                status = 400
                responseBody = #"{"error":{"message":"max_tokens must be at least 16"}}"#
            } else {
                status = 200
                responseBody = #"{"choices":[{"message":{"content":"Hi!"}}]}"#
            }
            let response = try #require(HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil))
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data(responseBody.utf8))
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}
