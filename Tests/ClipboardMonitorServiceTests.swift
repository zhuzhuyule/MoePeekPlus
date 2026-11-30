import Foundation
import Testing
@testable import MoePeekPlus

@MainActor
private final class InMemoryMockPasteboard: ClipboardPasteboardProviding {
    var changeCount: Int
    var text: String?

    init(changeCount: Int = 0, text: String? = nil) {
        self.changeCount = changeCount
        self.text = text
    }

    func readString() -> String? {
        text
    }

    func simulateCopy(_ newText: String?) {
        changeCount += 1
        text = newText
    }
}

@MainActor
@Suite struct ClipboardMonitorServiceTests {
    @Test func defaultsToDisabledAndIgnoresPollingUntilStarted() {
        let pasteboard = InMemoryMockPasteboard(changeCount: 5, text: "pre-existing")
        var captured: [String] = []
        let service = ClipboardMonitorService(
            pasteboard: pasteboard,
            configuration: ClipboardMonitorConfiguration(debounceInterval: 0),
            autoStartPollingLoop: false,
            onTextCaptured: { captured.append($0) }
        )

        #expect(service.isMonitoring == false)
        #expect(service.pollOnce() == .inactive)
        pasteboard.simulateCopy("should not trigger while stopped")
        #expect(service.pollOnce() == .inactive)
        #expect(captured.isEmpty)
    }

    @Test func startCapturesBaselineWithoutEmittingHistoricalContentAndIsIdempotent() {
        let pasteboard = InMemoryMockPasteboard(changeCount: 10, text: "historical clipboard text")
        var captured: [String] = []
        let service = ClipboardMonitorService(
            pasteboard: pasteboard,
            configuration: ClipboardMonitorConfiguration(debounceInterval: 0),
            autoStartPollingLoop: false,
            onTextCaptured: { captured.append($0) }
        )

        service.start()
        service.start() // Idempotent second call
        #expect(service.isMonitoring == true)
        #expect(service.pollOnce() == .unchanged)
        #expect(captured.isEmpty)

        pasteboard.simulateCopy("fresh selection")
        #expect(service.pollOnce() == .emitted("fresh selection"))
        #expect(captured == ["fresh selection"])

        service.setEnabled(false)
        service.stop() // Idempotent second stop
        #expect(service.isMonitoring == false)
        pasteboard.simulateCopy("copied while off")
        #expect(service.pollOnce() == .inactive)

        // Re-enabling captures new baseline and ignores what was copied while off.
        service.setEnabled(true)
        #expect(service.pollOnce() == .unchanged)
        #expect(captured == ["fresh selection"])
    }

    @Test func debouncesRapidChangesDeterministicallyWithInjectedClock() {
        let pasteboard = InMemoryMockPasteboard(changeCount: 1, text: "initial")
        var now: TimeInterval = 100.0
        var captured: [String] = []
        let service = ClipboardMonitorService(
            pasteboard: pasteboard,
            configuration: ClipboardMonitorConfiguration(debounceInterval: 0.25),
            nowProvider: { now },
            autoStartPollingLoop: false,
            onTextCaptured: { captured.append($0) }
        )

        service.start()
        pasteboard.simulateCopy("first rapid copy")
        #expect(service.pollOnce() == .debouncing("first rapid copy"))
        #expect(captured.isEmpty)

        now = 100.10
        pasteboard.simulateCopy("second rapid copy")
        #expect(service.pollOnce() == .debouncing("second rapid copy"))
        #expect(captured.isEmpty)

        now = 100.25
        #expect(service.pollOnce() == .debouncing("second rapid copy"))
        #expect(captured.isEmpty)

        now = 100.35
        #expect(service.pollOnce() == .emitted("second rapid copy"))
        #expect(captured == ["second rapid copy"])
        #expect(service.pollOnce() == .unchanged)
    }

    @Test func stoppingClearsPendingDebouncedCandidate() {
        let pasteboard = InMemoryMockPasteboard(changeCount: 1, text: "initial")
        var now: TimeInterval = 10.0
        var captured: [String] = []
        let service = ClipboardMonitorService(
            pasteboard: pasteboard,
            configuration: ClipboardMonitorConfiguration(debounceInterval: 0.30),
            nowProvider: { now },
            autoStartPollingLoop: false,
            onTextCaptured: { captured.append($0) }
        )

        service.start()
        pasteboard.simulateCopy("pending text")
        #expect(service.pollOnce() == .debouncing("pending text"))

        service.stop()
        now = 11.0
        service.start()
        #expect(service.pollOnce() == .unchanged)
        #expect(captured.isEmpty)
    }

    @Test func suppressesSelfWriteOnceAndAllowsSubsequentIdenticalCopy() {
        let pasteboard = InMemoryMockPasteboard(changeCount: 3, text: "before")
        var captured: [String] = []
        let service = ClipboardMonitorService(
            pasteboard: pasteboard,
            configuration: ClipboardMonitorConfiguration(debounceInterval: 0),
            autoStartPollingLoop: false,
            onTextCaptured: { captured.append($0) }
        )

        service.start()
        service.suppressNextChange(matching: "translated output")
        pasteboard.simulateCopy("translated output")
        #expect(service.pollOnce() == .suppressedSelfWrite)
        #expect(captured.isEmpty)

        // Suppression token is consumed; another copy of the same text should now emit.
        pasteboard.simulateCopy("translated output")
        #expect(service.pollOnce() == .emitted("translated output"))
        #expect(captured == ["translated output"])
    }

    @Test func nonMatchingChangeIsNotSuppressedAndClearsStaleSuppression() {
        let pasteboard = InMemoryMockPasteboard(changeCount: 0, text: nil)
        var captured: [String] = []
        let service = ClipboardMonitorService(
            pasteboard: pasteboard,
            configuration: ClipboardMonitorConfiguration(debounceInterval: 0),
            autoStartPollingLoop: false,
            onTextCaptured: { captured.append($0) }
        )

        service.start()
        service.suppressNextChange(matching: "internal write")
        pasteboard.simulateCopy("user copied something else")
        #expect(service.pollOnce() == .emitted("user copied something else"))

        // Stale suppression token was cleared, so copying "internal write" later still works.
        pasteboard.simulateCopy("internal write")
        #expect(service.pollOnce() == .emitted("internal write"))
        #expect(captured == ["user copied something else", "internal write"])
    }

    @Test func enforcesBlankAndLengthBounds() {
        let pasteboard = InMemoryMockPasteboard(changeCount: 0, text: nil)
        var captured: [String] = []
        let service = ClipboardMonitorService(
            pasteboard: pasteboard,
            configuration: ClipboardMonitorConfiguration(debounceInterval: 0, minLength: 3, maxLength: 10),
            autoStartPollingLoop: false,
            onTextCaptured: { captured.append($0) }
        )

        service.start()

        pasteboard.simulateCopy(nil)
        #expect(service.pollOnce() == .ignoredEmpty)

        pasteboard.simulateCopy("   \n\t  ")
        #expect(service.pollOnce() == .ignoredEmpty)

        pasteboard.simulateCopy("hi")
        #expect(service.pollOnce() == .ignoredLengthOutOfBounds(length: 2))

        pasteboard.simulateCopy("12345678901")
        #expect(service.pollOnce() == .ignoredLengthOutOfBounds(length: 11))

        pasteboard.simulateCopy("  hello  ")
        #expect(service.pollOnce() == .emitted("hello"))
        #expect(captured == ["hello"])
    }

    @Test(arguments: [
        "sk-1234567890abcdefghij123456",
        "sk-proj-abcDEF1234567890xyz",
        "sk-ant-api03-abcdef1234567890",
        "AIzaSyDummyGoogleApiKey1234567890abcdef",
        "ghp_1234567890abcdefghijklmnopQRST",
        "github_pat_11ABCDEF0123456789_abcdefghijklmnop",
        "xoxb-1234567890-abcdef123456",
        "AKIAIOSFODNN7EXAMPLE",
        "Authorization: Bearer eyJhbGciOiJIUzI1NiJ9_secretTokenValue",
        "-----BEGIN RSA PRIVATE KEY-----\nMIIEowIBAAKCAQEA...",
        "-----BEGIN PRIVATE KEY-----\nMIIEvQIBADANBgkqhkiG9w0...",
        "eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJzdWIiOiIxMjM0NTY3ODkwIn0.dozjgNryP4J3jVmNHl0w5N_XgL0n3I9PlFUP0THsR8U",
    ])
    func defaultSensitiveFilterSkipsSecretsSilently(secretText: String) {
        let pasteboard = InMemoryMockPasteboard(changeCount: 0, text: nil)
        var captured: [String] = []
        let service = ClipboardMonitorService(
            pasteboard: pasteboard,
            configuration: ClipboardMonitorConfiguration(debounceInterval: 0),
            autoStartPollingLoop: false,
            onTextCaptured: { captured.append($0) }
        )

        service.start()
        pasteboard.simulateCopy(secretText)
        #expect(service.pollOnce() == .ignoredSensitive)
        #expect(captured.isEmpty)
    }

    @Test(arguments: [
        "Hello world",
        "翻译这段中文技术文档",
        "Bearer of good news today",
        "Task ID sk-12 completed",
        "https://example.com/docs/v1.2.3",
    ])
    func defaultSensitiveFilterAllowsNormalText(normalText: String) {
        #expect(ClipboardSensitiveTextDetector.isSensitive(normalText) == false)
    }

    @Test func supportsCustomInjectableSensitiveFilter() {
        let pasteboard = InMemoryMockPasteboard(changeCount: 0, text: nil)
        var captured: [String] = []
        let service = ClipboardMonitorService(
            pasteboard: pasteboard,
            configuration: ClipboardMonitorConfiguration(debounceInterval: 0),
            sensitiveFilter: { $0.contains("CONFIDENTIAL") },
            autoStartPollingLoop: false,
            onTextCaptured: { captured.append($0) }
        )

        service.start()
        pasteboard.simulateCopy("Project CONFIDENTIAL roadmap")
        #expect(service.pollOnce() == .ignoredSensitive)

        pasteboard.simulateCopy("Public release notes")
        #expect(service.pollOnce() == .emitted("Public release notes"))
        #expect(captured == ["Public release notes"])
    }
}
