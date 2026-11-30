import Defaults
import Foundation
import Observation

/// Origin of a recorded action in `ActionHistoryStore`.
enum HistorySourceKind: String, Codable, Sendable, Equatable {
    case selection
    case screenshot

    var displayLabel: String {
        switch self {
        case .selection: String(localized: "划词")
        case .screenshot: String(localized: "截图")
        }
    }

    var iconSystemName: String {
        switch self {
        case .selection: "text.cursor"
        case .screenshot: "camera.viewfinder"
        }
    }
}

/// Lightweight text-only record persisted in local FIFO history (never stores raw screenshot bytes).
struct ActionHistoryRecord: Codable, Identifiable, Sendable, Equatable {
    let id: UUID
    let createdAt: Date
    let sourceKind: HistorySourceKind
    let action: PopupActionSlot
    let sourceText: String
    let resultText: String
    let sourceLang: String?
    let targetLang: String?
    let modelLabel: String?
    let ocrEngine: String?

    init(
        id: UUID = UUID(),
        createdAt: Date = Date(),
        sourceKind: HistorySourceKind,
        action: PopupActionSlot,
        sourceText: String,
        resultText: String,
        sourceLang: String? = nil,
        targetLang: String? = nil,
        modelLabel: String? = nil,
        ocrEngine: String? = nil
    ) {
        self.id = id
        self.createdAt = createdAt
        self.sourceKind = sourceKind
        self.action = action
        self.sourceText = sourceText
        self.resultText = resultText
        self.sourceLang = sourceLang
        self.targetLang = targetLang
        self.modelLabel = modelLabel
        self.ocrEngine = ocrEngine
    }
}

/// Built-in privacy guardrail skipping history persistence whenever text appears to contain
/// API keys, access tokens, Bearer credentials, PEM private keys, or JWTs.
enum SensitiveContentGuard {
    private static let secretPatterns: [NSRegularExpression] = [
        // OpenAI / Anthropic / Stripe-style sk-* keys
        try! NSRegularExpression(pattern: #"\bsk-(?:ant-|proj-|live-|test-)?[A-Za-z0-9_-]{16,}\b"#),
        // GitHub personal/OAuth/fine-grained tokens
        try! NSRegularExpression(pattern: #"\b(?:ghp|gho|ghu|ghs|ghr)_[A-Za-z0-9]{16,}\b"#),
        try! NSRegularExpression(pattern: #"\bgithub_pat_[A-Za-z0-9_]{20,}\b"#),
        // AWS Access Key ID
        try! NSRegularExpression(pattern: #"\bAKIA[0-9A-Z]{16}\b"#),
        // HTTP Bearer credential
        try! NSRegularExpression(pattern: #"\bBearer\s+[A-Za-z0-9._~+/-]{16,}=*"#, options: [.caseInsensitive]),
        // PEM private / secret key blocks
        try! NSRegularExpression(pattern: #"-----BEGIN [A-Z0-9 ]+KEY-----"#),
        // JWT tokens (header.payload.signature)
        try! NSRegularExpression(pattern: #"\beyJ[A-Za-z0-9_-]{8,}\.eyJ[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,}\b"#),
    ]

    static func containsSensitiveSecret(_ text: String) -> Bool {
        guard !text.isEmpty else { return false }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        return secretPatterns.contains { $0.firstMatch(in: text, range: range) != nil }
    }
}

/// Local FIFO JSON history store (`~/Library/Application Support/MoePeekPlus/history.json`).
/// Supports custom `fileURL` injection so unit tests never touch host storage.
@MainActor @Observable
final class ActionHistoryStore {
    static let allowedLimits: [Int] = [10, 30, 50, 100]

    static let shared = ActionHistoryStore()

    static var defaultFileURL: URL {
        if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
            || NSClassFromString("XCTestCase") != nil
        {
            return FileManager.default.temporaryDirectory
                .appendingPathComponent("MoePeekPlus-Tests", isDirectory: true)
                .appendingPathComponent("history.json")
        }
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support", isDirectory: true)
        return appSupport
            .appendingPathComponent(AppIdentity.displayName, isDirectory: true)
            .appendingPathComponent("history.json")
    }

    private(set) var records: [ActionHistoryRecord] = []

    let fileURL: URL
    private let maxCountProvider: () -> Int
    private let isPausedProvider: () -> Bool
    private let setPausedHandler: (Bool) -> Void

    var maxCount: Int {
        max(1, maxCountProvider())
    }

    var isPaused: Bool {
        get { isPausedProvider() }
        set { setPausedHandler(newValue) }
    }

    init(
        fileURL: URL = ActionHistoryStore.defaultFileURL,
        maxCountProvider: @escaping () -> Int = { Defaults[.historyMaxCount] },
        isPausedProvider: @escaping () -> Bool = { Defaults[.historyPaused] },
        setPausedHandler: @escaping (Bool) -> Void = { Defaults[.historyPaused] = $0 }
    ) {
        self.fileURL = fileURL
        self.maxCountProvider = maxCountProvider
        self.isPausedProvider = isPausedProvider
        self.setPausedHandler = setPausedHandler
        reloadFromDisk()
    }

    /// Appends a new record at the head (newest-first), skipping when paused or sensitive secrets match,
    /// and evicting oldest entries FIFO beyond `maxCount`.
    @discardableResult
    func append(_ record: ActionHistoryRecord) -> Bool {
        guard !isPaused else { return false }

        let trimmedSource = record.sourceText.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedResult = record.resultText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedSource.isEmpty || !trimmedResult.isEmpty else { return false }

        if SensitiveContentGuard.containsSensitiveSecret(record.sourceText)
            || SensitiveContentGuard.containsSensitiveSecret(record.resultText)
        {
            return false
        }

        // Collapse immediate exact duplicate (same action + source + result)
        if let first = records.first,
           first.action == record.action,
           first.sourceText == record.sourceText,
           first.resultText == record.resultText
        {
            records[0] = record
        } else {
            records.insert(record, at: 0)
        }

        trimToLimit(maxCount)
        persistToDisk()
        return true
    }

    /// Synchronously trims stored records when the user lowers the FIFO limit in Settings.
    func applyMaxCount(_ limit: Int) {
        let clamped = max(1, limit)
        if records.count > clamped {
            trimToLimit(clamped)
            persistToDisk()
        }
    }

    func delete(id: UUID) {
        let before = records.count
        records.removeAll { $0.id == id }
        if records.count != before {
            persistToDisk()
        }
    }

    func clearAll() {
        guard !records.isEmpty else { return }
        records.removeAll()
        persistToDisk()
    }

    func filteredRecords(query: String, actionFilter: PopupActionSlot?) -> [ActionHistoryRecord] {
        let trimmedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return records.filter { record in
            if let actionFilter, record.action != actionFilter {
                return false
            }
            guard !trimmedQuery.isEmpty else { return true }
            return record.sourceText.localizedCaseInsensitiveContains(trimmedQuery)
                || record.resultText.localizedCaseInsensitiveContains(trimmedQuery)
                || (record.modelLabel?.localizedCaseInsensitiveContains(trimmedQuery) ?? false)
        }
    }

    func reloadFromDisk() {
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            records = []
            return
        }
        do {
            let data = try Data(contentsOf: fileURL)
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            let decoded = try decoder.decode([ActionHistoryRecord].self, from: data)
            records = Array(decoded.prefix(maxCount))
        } catch {
            records = []
        }
    }

    private func trimToLimit(_ limit: Int) {
        if records.count > limit {
            records = Array(records.prefix(limit))
        }
    }

    private func persistToDisk() {
        do {
            let directory = fileURL.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            encoder.dateEncodingStrategy = .iso8601
            let data = try encoder.encode(records)
            try data.write(to: fileURL, options: [.atomic])
        } catch {
            // Local history is best-effort and never blocks primary actions.
        }
    }
}
