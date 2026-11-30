import AppKit
import Foundation
import os

/// Abstraction over macOS pasteboard so `ClipboardMonitorService` can be unit-tested
/// with an in-memory mock without touching the host's real clipboard.
@MainActor
protocol ClipboardPasteboardProviding: AnyObject {
    var changeCount: Int { get }
    func readString() -> String?
}

/// Production pasteboard adapter backed by `NSPasteboard.general`.
@MainActor
final class SystemClipboardPasteboard: ClipboardPasteboardProviding {
    private let pasteboard: NSPasteboard

    init(pasteboard: NSPasteboard = .general) {
        self.pasteboard = pasteboard
    }

    var changeCount: Int {
        pasteboard.changeCount
    }

    func readString() -> String? {
        pasteboard.string(forType: .string)
    }
}

/// Built-in detector for common secrets, tokens, and private keys so clipboard
/// monitoring silently skips sensitive content without logging or emitting it.
enum ClipboardSensitiveTextDetector {
    private static let patterns: [NSRegularExpression] = [
        // OpenAI / Anthropic / Stripe-style secret keys
        #"(?<![A-Za-z0-9_-])sk-(?:proj|ant|live|test)-[A-Za-z0-9_-]{12,}"#,
        #"(?<![A-Za-z0-9_-])sk-[A-Za-z0-9_-]{20,}"#,
        // Google API keys
        #"(?<![A-Za-z0-9_-])AIza[0-9A-Za-z_-]{20,}"#,
        // GitHub personal access tokens (classic & fine-grained)
        #"(?<![A-Za-z0-9_-])(?:gh[pousr]_[A-Za-z0-9]{20,}|github_pat_[A-Za-z0-9_]{20,})"#,
        // Slack tokens
        #"(?<![A-Za-z0-9_-])xox[baprs]-[A-Za-z0-9-]{10,}"#,
        // AWS Access Key IDs
        #"(?<![A-Za-z0-9])(?:AKIA|ASIA)[0-9A-Z]{16}(?![A-Za-z0-9])"#,
        // HTTP Bearer authorization tokens
        #"(?i)(?<![A-Za-z0-9])Bearer[ \t]+[A-Za-z0-9._~+/=-]{12,}"#,
        // PEM private key headers
        #"-----BEGIN (?:[A-Z0-9]+ )*PRIVATE KEY-----"#,
        // JSON Web Tokens (three base64url segments with JSON header & payload)
        #"(?<![A-Za-z0-9_-])eyJ[A-Za-z0-9_-]{6,}\.eyJ[A-Za-z0-9_-]{6,}\.[A-Za-z0-9_-]{6,}(?![A-Za-z0-9_-])"#,
    ].compactMap { try? NSRegularExpression(pattern: $0, options: []) }

    static func isSensitive(_ text: String) -> Bool {
        guard !text.isEmpty else { return false }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        for regex in patterns {
            if regex.firstMatch(in: text, options: [], range: range) != nil {
                return true
            }
        }
        return false
    }
}

/// Configuration for `ClipboardMonitorService`.
struct ClipboardMonitorConfiguration: Equatable, Sendable {
    static let `default` = ClipboardMonitorConfiguration()

    let pollInterval: TimeInterval
    let debounceInterval: TimeInterval
    let minLength: Int
    let maxLength: Int

    init(
        pollInterval: TimeInterval = 0.35,
        debounceInterval: TimeInterval = 0.25,
        minLength: Int = 1,
        maxLength: Int = 4_000
    ) {
        self.pollInterval = max(0.05, pollInterval)
        self.debounceInterval = max(0, debounceInterval)
        let normalizedMin = max(1, minLength)
        self.minLength = normalizedMin
        self.maxLength = max(normalizedMin, maxLength)
    }
}

/// Deterministic result of a single `pollOnce()` pass.
enum ClipboardPollOutcome: Equatable, Sendable {
    case inactive
    case unchanged
    case suppressedSelfWrite
    case ignoredEmpty
    case ignoredLengthOutOfBounds(length: Int)
    case ignoredSensitive
    case debouncing(String)
    case emitted(String)
}

/// Pure, testable clipboard change monitor with default-off opt-in, baseline capture,
/// polling debounce, self-write loop suppression, length bounds, and sensitive text filtering.
@MainActor
final class ClipboardMonitorService {
    private struct PendingCandidate: Equatable {
        let text: String
        let observedAt: TimeInterval
    }

    private let pasteboard: any ClipboardPasteboardProviding
    private let nowProvider: @MainActor () -> TimeInterval
    private let sensitiveFilter: @Sendable (String) -> Bool
    private let autoStartPollingLoop: Bool
    private let pollingTaskLock = OSAllocatedUnfairLock<Task<Void, Never>?>(initialState: nil)

    private var lastObservedChangeCount: Int?
    private var suppressedText: String?
    private var pendingCandidate: PendingCandidate?

    private(set) var isMonitoring: Bool = false
    var configuration: ClipboardMonitorConfiguration
    var onTextCaptured: (@MainActor (String) -> Void)?

    init(
        pasteboard: any ClipboardPasteboardProviding = SystemClipboardPasteboard(),
        configuration: ClipboardMonitorConfiguration = .default,
        nowProvider: @escaping @MainActor () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
        sensitiveFilter: @escaping @Sendable (String) -> Bool = { ClipboardSensitiveTextDetector.isSensitive($0) },
        autoStartPollingLoop: Bool = true,
        onTextCaptured: (@MainActor (String) -> Void)? = nil
    ) {
        self.pasteboard = pasteboard
        self.configuration = configuration
        self.nowProvider = nowProvider
        self.sensitiveFilter = sensitiveFilter
        self.autoStartPollingLoop = autoStartPollingLoop
        self.onTextCaptured = onTextCaptured
    }

    deinit {
        pollingTaskLock.withLock { task in
            task?.cancel()
            task = nil
        }
    }

    /// Idempotently start monitoring. Captures the current pasteboard `changeCount` as baseline
    /// so pre-existing clipboard contents are never emitted.
    func start() {
        guard !isMonitoring else { return }
        isMonitoring = true
        lastObservedChangeCount = pasteboard.changeCount
        pendingCandidate = nil

        if autoStartPollingLoop {
            startPollingLoop()
        }
    }

    /// Idempotently stop monitoring and clear transient debounce/suppression state.
    func stop() {
        guard isMonitoring else { return }
        isMonitoring = false
        pendingCandidate = nil
        suppressedText = nil
        cancelPollingLoop()
    }

    /// Convenience toggle that delegates idempotently to `start()` / `stop()`.
    func setEnabled(_ enabled: Bool) {
        if enabled {
            start()
        } else {
            stop()
        }
    }

    /// Suppress the very next clipboard change if its content matches `text`, preventing
    /// self-write feedback loops when the app itself copies text to the pasteboard.
    func suppressNextChange(matching text: String) {
        suppressedText = text
    }

    /// Perform one deterministic poll cycle. Useful both for the internal polling loop
    /// and for flake-free synchronous unit tests with an injected clock.
    @discardableResult
    func pollOnce() -> ClipboardPollOutcome {
        guard isMonitoring else { return .inactive }

        let now = nowProvider()
        let currentCount = pasteboard.changeCount

        if lastObservedChangeCount != currentCount {
            lastObservedChangeCount = currentCount
            return handleNewChange(rawText: pasteboard.readString(), observedAt: now)
        }

        if let candidate = pendingCandidate {
            if now - candidate.observedAt >= configuration.debounceInterval {
                pendingCandidate = nil
                onTextCaptured?(candidate.text)
                return .emitted(candidate.text)
            }
            return .debouncing(candidate.text)
        }

        return .unchanged
    }

    private func handleNewChange(rawText: String?, observedAt now: TimeInterval) -> ClipboardPollOutcome {
        if let expectedSuppressed = suppressedText {
            suppressedText = nil
            if let rawText, matchesSuppressedText(rawText, expected: expectedSuppressed) {
                pendingCandidate = nil
                return .suppressedSelfWrite
            }
        }

        guard let rawText else {
            pendingCandidate = nil
            return .ignoredEmpty
        }

        let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            pendingCandidate = nil
            return .ignoredEmpty
        }

        let length = trimmed.count
        guard length >= configuration.minLength && length <= configuration.maxLength else {
            pendingCandidate = nil
            return .ignoredLengthOutOfBounds(length: length)
        }

        if sensitiveFilter(trimmed) {
            pendingCandidate = nil
            return .ignoredSensitive
        }

        if configuration.debounceInterval <= 0 {
            pendingCandidate = nil
            onTextCaptured?(trimmed)
            return .emitted(trimmed)
        }

        pendingCandidate = PendingCandidate(text: trimmed, observedAt: now)
        return .debouncing(trimmed)
    }

    private func matchesSuppressedText(_ actual: String, expected: String) -> Bool {
        if actual == expected {
            return true
        }
        let actualTrimmed = actual.trimmingCharacters(in: .whitespacesAndNewlines)
        let expectedTrimmed = expected.trimmingCharacters(in: .whitespacesAndNewlines)
        return !expectedTrimmed.isEmpty && actualTrimmed == expectedTrimmed
    }

    private func startPollingLoop() {
        cancelPollingLoop()
        let task = Task { [weak self] in
            while !Task.isCancelled {
                guard let self, self.isMonitoring else { break }
                let intervalNs = UInt64((self.configuration.pollInterval * 1_000_000_000).rounded())
                do {
                    try await Task.sleep(nanoseconds: max(50_000_000, intervalNs))
                } catch {
                    break
                }
                guard !Task.isCancelled, self.isMonitoring else { break }
                _ = self.pollOnce()
            }
        }
        pollingTaskLock.withLock { $0 = task }
    }

    private func cancelPollingLoop() {
        pollingTaskLock.withLock { task in
            task?.cancel()
            task = nil
        }
    }
}
