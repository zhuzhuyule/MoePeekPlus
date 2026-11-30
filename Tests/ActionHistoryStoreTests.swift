import AppKit
import Foundation
@testable import MoePeekPlus
import XCTest

@MainActor
final class ActionHistoryStoreTests: XCTestCase {
    private var tempDir: URL!

    override func setUp() async throws {
        try await super.setUp()
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("MoePeekPlus-HistoryTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
        try await super.tearDown()
    }

    private func makeStore(limit: Int = 50, paused: Bool = false) -> (ActionHistoryStore, Box<Int>, Box<Bool>) {
        let limitBox = Box(limit)
        let pausedBox = Box(paused)
        let fileURL = tempDir.appendingPathComponent("history.json")
        let store = ActionHistoryStore(
            fileURL: fileURL,
            maxCountProvider: { limitBox.value },
            isPausedProvider: { pausedBox.value },
            setPausedHandler: { pausedBox.value = $0 }
        )
        return (store, limitBox, pausedBox)
    }

    func testFIFOEvictionAtDefault50LimitAndReloadPersistence() {
        let (store, _, _) = makeStore(limit: 50)
        for idx in 1...55 {
            let added = store.append(ActionHistoryRecord(
                sourceKind: idx % 2 == 0 ? .screenshot : .selection,
                action: .translate,
                sourceText: "source-\(idx)",
                resultText: "result-\(idx)",
                sourceLang: "en",
                targetLang: "zh-Hans",
                modelLabel: "TestModel"
            ))
            XCTAssertTrue(added)
        }

        XCTAssertEqual(store.records.count, 50)
        XCTAssertEqual(store.records.first?.sourceText, "source-55")
        XCTAssertEqual(store.records.last?.sourceText, "source-6")

        // Reload from disk in a fresh store instance
        let reloaded = ActionHistoryStore(
            fileURL: store.fileURL,
            maxCountProvider: { 50 },
            isPausedProvider: { false },
            setPausedHandler: { _ in }
        )
        XCTAssertEqual(reloaded.records.count, 50)
        XCTAssertEqual(reloaded.records.first?.sourceText, "source-55")
        XCTAssertEqual(reloaded.records.last?.sourceText, "source-6")
    }

    func testSensitiveContentGuardSkipsSecrets() {
        let (store, _, _) = makeStore()
        let sensitiveSamples = [
            "export OPENAI_API_KEY=sk-proj-1234567890abcdef1234567890",
            "token: ghp_1234567890abcdef1234567890",
            "AWS key AKIAIOSFODNN7EXAMPLE",
            "Authorization: Bearer eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9",
            "-----BEGIN RSA PRIVATE KEY-----\nMIIEpA...",
            "eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiIxMjM0NTY3ODkwIn0.dozjgNryP4J3jVmNHl0w5N_XgL0n3I9PlFUP0THsR8U",
        ]

        for sample in sensitiveSamples {
            XCTAssertTrue(SensitiveContentGuard.containsSensitiveSecret(sample), "Should detect secret in: \(sample)")
            let appended = store.append(ActionHistoryRecord(
                sourceKind: .selection,
                action: .explain,
                sourceText: sample,
                resultText: "explanation"
            ))
            XCTAssertFalse(appended, "Should skip persisting sensitive content")
        }

        XCTAssertTrue(store.records.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.fileURL.path))
    }

    func testPauseToggleSkipsRecordingAndResumeRestores() {
        let (store, _, pausedBox) = makeStore(paused: true)
        XCTAssertFalse(store.append(ActionHistoryRecord(
            sourceKind: .selection,
            action: .translate,
            sourceText: "hello",
            resultText: "你好"
        )))
        XCTAssertTrue(store.records.isEmpty)

        pausedBox.value = false
        XCTAssertTrue(store.append(ActionHistoryRecord(
            sourceKind: .selection,
            action: .translate,
            sourceText: "hello",
            resultText: "你好"
        )))
        XCTAssertEqual(store.records.count, 1)
    }

    func testApplyMaxCountTrimsImmediatelyAndPersists() {
        let (store, limitBox, _) = makeStore(limit: 50)
        for idx in 1...25 {
            store.append(ActionHistoryRecord(
                sourceKind: .selection,
                action: .explain,
                sourceText: "item-\(idx)",
                resultText: "res-\(idx)"
            ))
        }
        XCTAssertEqual(store.records.count, 25)

        limitBox.value = 10
        store.applyMaxCount(10)
        XCTAssertEqual(store.records.count, 10)
        XCTAssertEqual(store.records.first?.sourceText, "item-25")
        XCTAssertEqual(store.records.last?.sourceText, "item-16")
    }

    func testFilterDeleteAndClearAll() {
        let (store, _, _) = makeStore()
        let r1 = ActionHistoryRecord(sourceKind: .selection, action: .translate, sourceText: "Swift concurrency", resultText: "Swift 并发", modelLabel: "GPT")
        let r2 = ActionHistoryRecord(sourceKind: .screenshot, action: .pureOCR, sourceText: "Invoice 2026", resultText: "Invoice 2026", ocrEngine: "Apple Vision")
        let r3 = ActionHistoryRecord(sourceKind: .selection, action: .ask, sourceText: "Explain actor isolation", resultText: "Actor ensures thread safety")
        store.append(r1)
        store.append(r2)
        store.append(r3)

        XCTAssertEqual(store.filteredRecords(query: "Swift", actionFilter: nil).count, 1)
        XCTAssertEqual(store.filteredRecords(query: "", actionFilter: .pureOCR).count, 1)
        XCTAssertEqual(store.filteredRecords(query: "actor", actionFilter: .ask).count, 1)
        XCTAssertEqual(store.filteredRecords(query: "actor", actionFilter: .translate).count, 0)

        store.delete(id: r2.id)
        XCTAssertEqual(store.records.count, 2)

        store.clearAll()
        XCTAssertTrue(store.records.isEmpty)
    }

    func testRestoreFromHistoryPopulatesPopupWithoutCallingProviders() {
        let registry = TranslationProviderRegistry(providers: [])
        let (store, _, _) = makeStore()
        let coordinator = TranslationCoordinator(
            permissionManager: AlwaysGrantedPermissionChecker(),
            registry: registry,
            historyStore: store
        )

        let record = ActionHistoryRecord(
            sourceKind: .selection,
            action: .explain,
            sourceText: "async let",
            resultText: "Structured concurrency binding.",
            modelLabel: "FastModel"
        )
        coordinator.restoreFromHistory(record)

        XCTAssertEqual(coordinator.phase, .active)
        XCTAssertEqual(coordinator.activeAction, .explain)
        XCTAssertEqual(coordinator.sourceText, "async let")
        XCTAssertEqual(coordinator.explainState, .completed(text: "Structured concurrency binding."))
    }

    func testHistoryWindowControllerUsesLightAppearanceHeadless() {
        let (store, _, _) = makeStore()
        let controller = HistoryWindowController(
            store: store,
            onReopenRecord: { _ in },
            onShowToast: { _ in },
            suppressWindowOrdering: true
        )
        controller.showWindow()
        XCTAssertNotNil(controller.testingWindow)
        XCTAssertEqual(controller.testingWindow?.appearance?.name, .aqua)
        XCTAssertFalse(controller.testingWindow?.isVisible ?? true)
        controller.close()
    }

    func testPersistLocksDirectoryTo0700AndFileTo0600() throws {
        let nestedDir = tempDir.appendingPathComponent("isolated-history", isDirectory: true)
        let fileURL = nestedDir.appendingPathComponent("history.json")
        let store = ActionHistoryStore(
            fileURL: fileURL,
            maxCountProvider: { 50 },
            isPausedProvider: { false },
            setPausedHandler: { _ in }
        )

        XCTAssertTrue(store.append(ActionHistoryRecord(
            sourceKind: .selection,
            action: .translate,
            sourceText: "hello",
            resultText: "你好"
        )))

        let dirAttrs = try FileManager.default.attributesOfItem(atPath: nestedDir.path)
        let dirMode = (dirAttrs[.posixPermissions] as? NSNumber)?.intValue ?? -1
        XCTAssertEqual(dirMode & 0o777, 0o700, "History directory must be 0o700")

        let fileAttrs = try FileManager.default.attributesOfItem(atPath: fileURL.path)
        let fileMode = (fileAttrs[.posixPermissions] as? NSNumber)?.intValue ?? -1
        XCTAssertEqual(fileMode & 0o777, 0o600, "history.json must be 0o600")
    }

    func testAppendTruncatesOversizedSourceAndResultTextTo16384Characters() {
        let (store, _, _) = makeStore()
        let hugeSource = String(repeating: "S", count: 20_000)
        let hugeResult = String(repeating: "R", count: 25_000)

        XCTAssertTrue(store.append(ActionHistoryRecord(
            sourceKind: .selection,
            action: .explain,
            sourceText: hugeSource,
            resultText: hugeResult
        )))

        XCTAssertEqual(store.records.count, 1)
        XCTAssertEqual(store.records.first?.sourceText.count, ActionHistoryStore.maxTextLength)
        XCTAssertEqual(store.records.first?.resultText.count, ActionHistoryStore.maxTextLength)

        // Reload from disk to confirm persisted record is also bounded
        let reloaded = ActionHistoryStore(
            fileURL: store.fileURL,
            maxCountProvider: { 50 },
            isPausedProvider: { false },
            setPausedHandler: { _ in }
        )
        XCTAssertEqual(reloaded.records.first?.sourceText.count, 16_384)
        XCTAssertEqual(reloaded.records.first?.resultText.count, 16_384)

        // Secret hidden past the 16,384 truncation boundary must still be rejected before truncation
        let trailingSecret = String(repeating: "A", count: 17_000) + " postgres://user:pass@db.internal:5432/app"
        XCTAssertFalse(store.append(ActionHistoryRecord(
            sourceKind: .selection,
            action: .explain,
            sourceText: trailingSecret,
            resultText: "ignored"
        )))
        XCTAssertEqual(store.records.count, 1)
    }
}

private final class Box<T>: @unchecked Sendable {
    var value: T
    init(_ value: T) { self.value = value }
}

@MainActor
private final class AlwaysGrantedPermissionChecker: PermissionChecking {
    var isAccessibilityGranted: Bool { true }
    var isScreenRecordingGranted: Bool { true }
    func refresh() {}
}
