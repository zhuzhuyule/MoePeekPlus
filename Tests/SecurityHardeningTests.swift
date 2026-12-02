import Defaults
import Foundation
import Security
import SwiftUI
import XCTest
@testable import MoePeekPlus

@MainActor
final class SecurityHardeningTests: XCTestCase {
    private var isolatedDefaultsSuiteName: String!
    private var isolatedDefaults: UserDefaults!
    private var tempDirectory: URL!

    override func setUp() async throws {
        try await super.setUp()
        isolatedDefaultsSuiteName = "com.zac.MoePeekPlus.tests.sec.\(UUID().uuidString)"
        isolatedDefaults = UserDefaults(suiteName: isolatedDefaultsSuiteName)!
        isolatedDefaults.removePersistentDomain(forName: isolatedDefaultsSuiteName)
        tempDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("MoePeekPlus-SecTests-\(UUID().uuidString)", isDirectory: true)
        MockStreamingErrorURLProtocol.reset()
    }

    override func tearDown() async throws {
        MockStreamingErrorURLProtocol.reset()
        if let isolatedDefaults, let isolatedDefaultsSuiteName {
            isolatedDefaults.removePersistentDomain(forName: isolatedDefaultsSuiteName)
        }
        isolatedDefaults = nil
        isolatedDefaultsSuiteName = nil
        if let tempDirectory {
            try? FileManager.default.removeItem(at: tempDirectory)
        }
        tempDirectory = nil
        try await super.tearDown()
    }

    // MARK: - DEF-P0-01: Keychain Migration Must Not Drop Legacy Plaintext on Save Failure

    func testKeychainSecretRetainsLegacyPlaintextWhenBackendSaveFails() {
        let failingBackend = FailingSecretBackend()
        let store = KeychainSecretStore(
            service: "com.zac.MoePeekPlus.test.sec",
            backend: failingBackend,
            defaults: isolatedDefaults,
            defaultsSuiteName: isolatedDefaultsSuiteName
        )

        let legacyKey = "provider_openai_apiKey"
        let legacySecret = "sk-proj-preserve-me-1234567890"
        isolatedDefaults.set(legacySecret, forKey: legacyKey)

        // First read attempts migration, backend.save returns false -> must still return secret AND keep legacy key
        let firstRead = store.secret(forKey: legacyKey, legacyDefaultsKey: legacyKey)
        XCTAssertEqual(firstRead, legacySecret)

        let persistentAfterFirst = isolatedDefaults.persistentDomain(forName: isolatedDefaultsSuiteName) ?? [:]
        XCTAssertEqual(persistentAfterFirst[legacyKey] as? String, legacySecret)

        // Second read must still succeed because legacy plaintext was preserved
        let secondRead = store.secret(forKey: legacyKey, legacyDefaultsKey: legacyKey)
        XCTAssertEqual(secondRead, legacySecret)
    }

    func testKeychainMigrateLegacySecretRetainsPlaintextWhenBackendSaveFails() {
        let failingBackend = FailingSecretBackend()
        let store = KeychainSecretStore(
            service: "com.zac.MoePeekPlus.test.sec",
            backend: failingBackend,
            defaults: isolatedDefaults,
            defaultsSuiteName: isolatedDefaultsSuiteName
        )

        let legacyKey = KeychainSecretStore.ocrGatewayTokenAccount
        let legacyToken = "gw-token-must-not-be-lost"
        isolatedDefaults.set(legacyToken, forKey: legacyKey)

        let migrated = store.migrateLegacySecret(account: legacyKey, legacyDefaultsKey: legacyKey)
        XCTAssertFalse(migrated)

        let persistent = isolatedDefaults.persistentDomain(forName: isolatedDefaultsSuiteName) ?? [:]
        XCTAssertEqual(persistent[legacyKey] as? String, legacyToken)

        // Blank legacy value should still be cleaned up without failing loudly
        let blankKey = "provider_blank_apiKey"
        isolatedDefaults.set("   \n  ", forKey: blankKey)
        XCTAssertFalse(store.migrateLegacySecret(account: blankKey, legacyDefaultsKey: blankKey))
        let persistentAfterBlank = isolatedDefaults.persistentDomain(forName: isolatedDefaultsSuiteName) ?? [:]
        XCTAssertNil(persistentAfterBlank[blankKey])
    }

    // MARK: - DEF-P1-01: Keychain ThisDeviceOnly & Non-Synchronizable Attributes

    func testSystemKeychainBackendEnforcesThisDeviceOnlyAndNonSynchronizable() {
        let service = "com.zac.MoePeekPlus.test"
        let account = "provider_openai_apiKey"
        let payload = Data("secret".utf8)

        let base = SystemKeychainBackend.baseQuery(service: service, account: account)
        let load = SystemKeychainBackend.loadQuery(service: service, account: account)
        let update = SystemKeychainBackend.updateAttributes(data: payload)
        let add = SystemKeychainBackend.addQuery(service: service, account: account, data: payload)
        let delete = SystemKeychainBackend.deleteQuery(service: service, account: account)

        for query in [base, load, add, delete] {
            let syncFlag = query[kSecAttrSynchronizable as String] as? Bool
            XCTAssertEqual(syncFlag, false, "Every Keychain query must explicitly disable iCloud sync")
        }

        let addAccessible = add[kSecAttrAccessible as String] as? String
        XCTAssertEqual(addAccessible, kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly as String)

        let updateAccessible = update[kSecAttrAccessible as String] as? String
        XCTAssertEqual(updateAccessible, kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly as String)
    }

    // MARK: - DEF-P0-02: Unified SensitiveContentGuard (9 Classes + ReDoS < 20ms + Clipboard & History)

    func testSensitiveContentGuardCoversAllNineCredentialClassesAndAllowsNormalText() {
        let sensitiveSamples: [(label: String, sample: String)] = [
            ("OpenAI sk-proj", "export OPENAI_API_KEY=sk-proj-1234567890abcdef1234567890"),
            ("Google AIza", "GOOGLE_API_KEY=AIzaSyDummyGoogleApiKey1234567890abcdef"),
            ("GitHub Token", "ghp_1234567890abcdefghijklmnopQRST"),
            ("Slack Token", "xoxb-1234567890-1234567890-abcdef123456"),
            ("AWS AKIA", "AWS_ACCESS_KEY_ID=AKIAIOSFODNN7EXAMPLE"),
            ("AWS ASIA", "AWS_ACCESS_KEY_ID=ASIAIOSFODNN7EXAMPLE"),
            ("HTTP Bearer", "Authorization: Bearer eyJhbGciOiJIUzI1NiJ9_secretTokenValue"),
            ("PEM Private Key", "-----BEGIN RSA PRIVATE KEY-----\nMIIEpAIBAAKCAQEA..."),
            ("JWT", "eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJzdWIiOiIxMjM0NTY3ODkwIn0.dozjgNryP4J3jVmNHl0w5N_XgL0n3I9PlFUP0THsR8U"),
            ("Postgres URI", "postgres://user:pass@db.internal:5432/app"),
            ("PostgreSQL URI", "postgresql://admin:s3cr3tPass@10.0.0.5:5432/prod"),
            ("MySQL URI", "mysql://root:rootpass@localhost:3306/app"),
            ("MongoDB SRV URI", "mongodb+srv://app:secret123@cluster0.example.net/db"),
            ("Redis URI", "redis://:mypassword@redis.internal:6379/0"),
            ("AMQP URI", "amqp://guest:secret@broker.internal:5672/"),
        ]

        for entry in sensitiveSamples {
            XCTAssertTrue(
                SensitiveContentGuard.containsSensitiveSecret(entry.sample),
                "Expected SensitiveContentGuard to detect \(entry.label)"
            )
            XCTAssertTrue(
                ClipboardSensitiveTextDetector.isSensitive(entry.sample),
                "Expected ClipboardSensitiveTextDetector to detect \(entry.label)"
            )
        }

        let normalSamples = [
            "Hello world",
            "翻译这段中文技术文档",
            "Bearer of good news today",
            "Task ID sk-12 completed",
            "https://example.com/docs/v1.2.3",
            "postgres://db.internal:5432/app",
            "redis://localhost:6379/0",
            "ASIA is the largest continent on Earth",
            "Slack channel #general announcement",
        ]

        for normal in normalSamples {
            XCTAssertFalse(
                SensitiveContentGuard.containsSensitiveSecret(normal),
                "Normal text must not trigger false positive: \(normal)"
            )
        }
    }

    func testSensitiveContentGuardResistsReDoSOn10KBAdversarialInputs() {
        let adversarialInputs = [
            "-----BEGIN " + String(repeating: "A ", count: 5_000) + "END",
            "postgres://" + String(repeating: "a", count: 5_000) + ":" + String(repeating: "b", count: 5_000),
            "Bearer" + String(repeating: " ", count: 10_000) + "short",
            "eyJ" + String(repeating: "a", count: 10_000) + ".eyJ" + String(repeating: "b", count: 2_000),
            String(repeating: "xoxb-123 ", count: 1_200),
        ]

        for input in adversarialInputs {
            XCTAssertGreaterThanOrEqual(input.count, 10_000)
            let start = CFAbsoluteTimeGetCurrent()
            let detected = SensitiveContentGuard.containsSensitiveSecret(input)
            let elapsedMs = (CFAbsoluteTimeGetCurrent() - start) * 1000.0
            XCTAssertFalse(detected)
            XCTAssertLessThan(elapsedMs, 20.0, "ReDoS guard exceeded 20ms (\(elapsedMs)ms)")
        }
    }

    func testSensitiveContentGuardBlocksBothClipboardMonitorAndActionHistoryStore() {
        let pasteboard = SecMockPasteboard()
        var captured: [String] = []
        let monitor = ClipboardMonitorService(
            pasteboard: pasteboard,
            configuration: ClipboardMonitorConfiguration(debounceInterval: 0),
            autoStartPollingLoop: false,
            onTextCaptured: { captured.append($0) }
        )
        monitor.start()

        let historyURL = tempDirectory.appendingPathComponent("history.json")
        let store = ActionHistoryStore(
            fileURL: historyURL,
            maxCountProvider: { 50 },
            isPausedProvider: { false },
            setPausedHandler: { _ in }
        )

        let crossLayerSamples = [
            "postgres://user:pass@db.internal:5432/app",
            "AIzaSyDummyGoogleApiKey1234567890abcdef",
            "xoxp-1234567890-abcdef123456",
            "ASIAIOSFODNN7EXAMPLE",
        ]

        for sample in crossLayerSamples {
            pasteboard.simulateCopy(sample)
            XCTAssertEqual(monitor.pollOnce(), .ignoredSensitive, "Clipboard monitor must skip: \(sample)")
            let appended = store.append(ActionHistoryRecord(
                sourceKind: .selection,
                action: .translate,
                sourceText: sample,
                resultText: "ignored"
            ))
            XCTAssertFalse(appended, "History store must skip: \(sample)")
        }

        XCTAssertTrue(captured.isEmpty)
        XCTAssertTrue(store.records.isEmpty)
    }

    // MARK: - DEF-P0-03: Strict Loopback Classification & Privacy Badge VLM Matrix

    func testProviderEndpointURLStrictLoopbackAndSelfHostedClassification() {
        let loopbackURLs = [
            "http://localhost:11434",
            "http://127.0.0.1:1234/v1",
            "http://[::1]:11434",
            "[::1]:11434",
            "LOCALHOST:8080",
        ]
        for url in loopbackURLs {
            XCTAssertTrue(ProviderEndpointURL.isLoopbackHost(url), "Expected loopback: \(url)")
            XCTAssertFalse(ProviderEndpointURL.isSelfHostedOrPrivateEndpoint(url), "Loopback is not remote private: \(url)")
        }

        let nonLoopbackPrivateURLs = [
            "http://0.0.0.0:11434",
            "http://192.168.1.50:11434",
            "http://10.0.0.8:11434",
            "http://100.64.0.1:11434",
            "http://macstudio.local:11434",
            "http://172.16.0.10:8000/v1",
        ]
        for url in nonLoopbackPrivateURLs {
            XCTAssertFalse(ProviderEndpointURL.isLoopbackHost(url), "Must NOT classify as loopback: \(url)")
            XCTAssertTrue(ProviderEndpointURL.isSelfHostedOrPrivateEndpoint(url), "Expected self-hosted/private: \(url)")
        }

        let publicURLs = [
            "https://api.openai.com/v1",
            "https://api.anthropic.com",
        ]
        for url in publicURLs {
            XCTAssertFalse(ProviderEndpointURL.isLoopbackHost(url))
            XCTAssertFalse(ProviderEndpointURL.isSelfHostedOrPrivateEndpoint(url))
        }
    }

    func testPrivacyBadgeMatrixAcrossProvidersAndVLMDirect() {
        let ollama = OllamaProvider()
        let lmStudio = LMStudioProvider()
        let customOpenAI = OpenAICompatibleProvider(
            id: "sec_test_openai_\(UUID().uuidString.prefix(8))",
            displayName: "SecTestOpenAI",
            defaultBaseURL: "https://api.openai.com/v1",
            defaultModel: "gpt-4o-mini"
        )

        let originalOllama = Defaults[ollama.baseURLKey]
        let originalLMStudio = Defaults[lmStudio.baseURLKey]
        defer {
            Defaults[ollama.baseURLKey] = originalOllama
            Defaults[lmStudio.baseURLKey] = originalLMStudio
            UserDefaults.standard.removeObject(forKey: customOpenAI.baseURLKey.name)
        }

        let matrix: [(url: String, nonVLM: PrivacyBadgeKind, vlm: PrivacyBadgeKind)] = [
            ("http://localhost:11434", .localModel, .localModel),
            ("http://127.0.0.1:11434", .localModel, .localModel),
            ("http://[::1]:11434", .localModel, .localModel),
            ("http://192.168.1.50:11434", .selfHostedGateway(label: nil), .vlmImageOutbound),
            ("http://100.64.0.1:11434", .selfHostedGateway(label: nil), .vlmImageOutbound),
            ("http://macstudio.local:11434", .selfHostedGateway(label: nil), .vlmImageOutbound),
            ("https://api.openai.com/v1", .cloudLLM, .vlmImageOutbound),
        ]

        for row in matrix {
            Defaults[ollama.baseURLKey] = row.url
            XCTAssertEqual(
                PrivacyBadgeKind.forProvider(ollama, isVLMDirect: false),
                row.nonVLM,
                "Ollama non-VLM mismatch for \(row.url)"
            )
            XCTAssertEqual(
                PrivacyBadgeKind.forProvider(ollama, isVLMDirect: true),
                row.vlm,
                "Ollama VLM mismatch for \(row.url)"
            )

            Defaults[lmStudio.baseURLKey] = row.url
            XCTAssertEqual(
                PrivacyBadgeKind.forProvider(lmStudio, isVLMDirect: false),
                row.nonVLM,
                "LMStudio non-VLM mismatch for \(row.url)"
            )
            XCTAssertEqual(
                PrivacyBadgeKind.forProvider(lmStudio, isVLMDirect: true),
                row.vlm,
                "LMStudio VLM mismatch for \(row.url)"
            )

            Defaults[customOpenAI.baseURLKey] = row.url
            XCTAssertEqual(
                PrivacyBadgeKind.forProvider(customOpenAI, isVLMDirect: false),
                row.nonVLM,
                "OpenAICompatible non-VLM mismatch for \(row.url)"
            )
            XCTAssertEqual(
                PrivacyBadgeKind.forProvider(customOpenAI, isVLMDirect: true),
                row.vlm,
                "OpenAICompatible VLM mismatch for \(row.url)"
            )
        }
    }

    // MARK: - DEF-P1-04 & DEF-P2-04: TranslationError Truncation, Secret Redaction & Bounded Streaming Error Read

    func testTranslationErrorSanitizesWhitespaceSecretsAndTruncatesAt512() {
        let longBody = String(repeating: "error-detail-", count: 80) // > 1000 chars
        let sanitizedLong = TranslationError.sanitizedErrorMessage(longBody)
        XCTAssertLessThanOrEqual(sanitizedLong.count, TranslationError.maxErrorMessageLength)
        XCTAssertTrue(sanitizedLong.hasSuffix("…"))

        let apiErr = TranslationError.apiError(statusCode: 500, message: longBody)
        let desc = apiErr.errorDescription ?? ""
        XCTAssertTrue(desc.contains("500"))
        XCTAssertLessThanOrEqual(desc.count, TranslationError.maxErrorMessageLength + 32)

        let leakyMessage = """
        upstream failed\t\r\n  with key sk-proj-1234567890abcdef1234567890 \u{0000}
        and header Bearer eyJhbGciOiJIUzI1NiJ9_secretTokenValue
        and db postgres://admin:topsecret@db.internal:5432/prod
        """
        let sanitizedLeaky = TranslationError.sanitizedErrorMessage(leakyMessage)
        XCTAssertFalse(sanitizedLeaky.contains("sk-proj-1234567890abcdef1234567890"))
        XCTAssertFalse(sanitizedLeaky.contains("eyJhbGciOiJIUzI1NiJ9_secretTokenValue"))
        XCTAssertFalse(sanitizedLeaky.contains("topsecret"))
        XCTAssertFalse(sanitizedLeaky.contains("\n"))
        XCTAssertFalse(sanitizedLeaky.contains("\0"))
        XCTAssertTrue(sanitizedLeaky.contains("[REDACTED]"))

        let leakyErrDesc = TranslationError.apiError(statusCode: 401, message: leakyMessage).errorDescription ?? ""
        XCTAssertFalse(leakyErrDesc.contains("sk-proj-1234567890abcdef1234567890"))
        XCTAssertFalse(leakyErrDesc.contains("topsecret"))
    }

    func testStreamingOpenAISSEBoundsOversizedNon200ErrorBodyAndRedactsSecret() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockStreamingErrorURLProtocol.self]
        let session = URLSession(configuration: config)

        let hugePayload = "Auth failed for sk-proj-1234567890abcdef1234567890 " + String(repeating: "X", count: 65_536)
        MockStreamingErrorURLProtocol.setResponse(statusCode: 502, body: Data(hugePayload.utf8))

        let request = URLRequest(url: URL(string: "https://mock.streaming.test/v1/chat/completions")!)
        let (bytes, response) = try await session.bytes(for: request)

        let dummyProvider = SecDummyStreamingProvider()
        do {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
                let stream = AsyncThrowingStream<String, Error> { continuation in
                    Task {
                        do {
                            try await dummyProvider.streamOpenAISSE(bytes, response: response, to: continuation)
                            continuation.finish()
                            cont.resume()
                        } catch {
                            continuation.finish(throwing: error)
                            cont.resume(throwing: error)
                        }
                    }
                }
                _ = stream
            }
            XCTFail("Expected TranslationError.apiError to be thrown")
        } catch let TranslationError.apiError(statusCode, message) {
            XCTAssertEqual(statusCode, 502)
            XCTAssertLessThanOrEqual(message.count, TranslationError.maxErrorMessageLength)
            XCTAssertFalse(message.contains("sk-proj-1234567890abcdef1234567890"))
            XCTAssertTrue(message.contains("[REDACTED]"))
        }
    }
}

// MARK: - Test Doubles

private final class FailingSecretBackend: SecretStorageBackend, @unchecked Sendable {
    func load(service: String, account: String) -> String? { nil }
    func save(service: String, account: String, value: String) -> Bool { false }
    func delete(service: String, account: String) -> Bool { false }
}

@MainActor
private final class SecMockPasteboard: ClipboardPasteboardProviding {
    private(set) var changeCount: Int = 0
    private var text: String?

    func readString() -> String? { text }

    func simulateCopy(_ newText: String) {
        text = newText
        changeCount += 1
    }
}

private struct SecDummyStreamingProvider: TranslationProvider {
    let id = "sec-dummy-streaming"
    let displayName = "Sec Dummy"
    let iconSystemName = "bolt"
    let supportsStreaming = true
    let isAvailable = true
    @MainActor var isConfigured: Bool { true }

    func translateStream(_ text: String, from sourceLang: String?, to targetLang: String) -> AsyncThrowingStream<String, Error> {
        singleResultStream { text }
    }

    @MainActor func makeSettingsView() -> AnyView { AnyView(EmptyView()) }
}

private final class MockStreamingErrorURLProtocol: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var statusCode: Int = 500
    nonisolated(unsafe) private static var body: Data = Data()

    static func setResponse(statusCode: Int, body: Data) {
        lock.lock()
        defer { lock.unlock() }
        self.statusCode = statusCode
        self.body = body
    }

    static func reset() {
        lock.lock()
        defer { lock.unlock() }
        statusCode = 500
        body = Data()
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.lock.lock()
        let code = Self.statusCode
        let data = Self.body
        Self.lock.unlock()

        guard let url = request.url,
              let response = HTTPURLResponse(url: url, statusCode: code, httpVersion: nil, headerFields: ["Content-Type": "text/plain"])
        else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
