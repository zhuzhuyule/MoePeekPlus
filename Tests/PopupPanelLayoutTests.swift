import AppKit
import SwiftUI
import Testing
@testable import MoePeekPlus

@Suite(.serialized)
@MainActor
struct PopupPanelLayoutTests {
    @Test(arguments: [200, 350, 500], [12, 13, 16, 20])
    func longTextLayoutSettles(baselineHeight: Int, fontSize: Int) async throws {
        let preferences = LayoutTestPreferences(height: baselineHeight, fontSize: fontSize)
        defer { preferences.restore() }

        let coordinator = makeCoordinator()
        let outcome = await coordinator.ocrAndTranslate()
        #expect(outcome.shouldPresent)
        coordinator.isPinned = true
        let controller = PopupPanelController(coordinator: coordinator, suppressWindowOrdering: true)
        defer { controller.dismiss() }
        let probe = ResizeProbe()
        let observer = NotificationCenter.default.addObserver(
            forName: NSWindow.didResizeNotification, object: nil, queue: .main
        ) { notification in
            guard let panel = notification.object as? PopupPanel else { return }
            MainActor.assumeIsolated {
                probe.heights.append(panel.frame.height)
                if Thread.callStackSymbols.contains(where: { $0.contains("dispatchActions") || $0.contains("sendAction") }) {
                    probe.resizedDuringViewUpdate = true
                }
                if probe.heights.count > 30 { panel.orderOut(nil) }
            }
        }
        defer { NotificationCenter.default.removeObserver(observer) }

        controller.showAtCursor()
        for _ in 0..<100 where !coordinator.allFinished {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(coordinator.allFinished)

        let panel = try #require(controller.testingPanel)
        #expect(!panel.isVisible, "Layout tests must never order a visible window onto the desktop")

        let chromeHeight: CGFloat = 140
        let contentHeight = CGFloat(fontSize) * 26
        let initialContainer = CGFloat(baselineHeight)
        let initialViewport = max(initialContainer - chromeHeight, 60)
        controller.applyResultLayoutForTesting(
            PopupResultLayout(
                contentHeight: contentHeight,
                viewportHeight: initialViewport,
                containerHeight: initialContainer
            )
        )
        try await Task.sleep(for: .milliseconds(50))

        // Report the post-resize geometry once more to ensure resizing converges without oscillation.
        let resizedContainer = panel.frame.height
        controller.applyResultLayoutForTesting(
            PopupResultLayout(
                contentHeight: contentHeight,
                viewportHeight: max(resizedContainer - chromeHeight, 60),
                containerHeight: resizedContainer
            )
        )
        try await Task.sleep(for: .milliseconds(180))
        let settledCount = probe.heights.count
        try await Task.sleep(for: .milliseconds(60))

        #expect(controller.isVisible)
        #expect(!panel.isVisible)
        #expect(probe.heights.count <= 30, "Resize history: \(probe.heights)")
        #expect(probe.heights.count == settledCount)
        #expect(!probe.resizedDuringViewUpdate, "Automatic resizing reentered AppKit from a SwiftUI update action")
        if baselineHeight == 350 {
            #expect(!probe.heights.isEmpty, "Long results must still grow the popup")
        }
    }

    @Test func streamingResultsRespectManualResize() async throws {
        let preferences = LayoutTestPreferences(height: 350, fontSize: 12)
        defer { preferences.restore() }
        let (stream, continuation) = AsyncThrowingStream<String, Error>.makeStream()
        defer { continuation.finish() }
        let coordinator = makeCoordinator(provider: LayoutTestProvider(stream: stream))
        coordinator.translate("Short source")
        coordinator.isPinned = true
        let controller = PopupPanelController(coordinator: coordinator, suppressWindowOrdering: true)
        defer { controller.dismiss() }
        controller.showAtCursor()
        try await Task.sleep(for: .milliseconds(50))
        let panel = try #require(controller.testingPanel)
        #expect(!panel.isVisible)

        panel.isUserResizing = true
        let manualFrame = NSRect(x: panel.frame.minX, y: panel.frame.maxY - 220, width: 450, height: 220)
        panel.setFrame(manualFrame, display: false)
        continuation.yield(longText)
        controller.applyResultLayoutForTesting(
            PopupResultLayout(contentHeight: 420, viewportHeight: 80, containerHeight: 220)
        )
        try await Task.sleep(for: .milliseconds(50))
        #expect(panel.frame == manualFrame)

        panel.manualResizeGeneration = coordinator.translationGeneration
        panel.isUserResizing = false
        continuation.yield(longText + "\n" + longText)
        continuation.finish()
        controller.applyResultLayoutForTesting(
            PopupResultLayout(contentHeight: 520, viewportHeight: 80, containerHeight: 220)
        )
        try await Task.sleep(for: .milliseconds(50))
        #expect(coordinator.allFinished)
        #expect(panel.frame == manualFrame)
        #expect(!panel.isVisible)
    }

    @Test func dismissAndReopenDiscardsPendingResize() async throws {
        let preferences = LayoutTestPreferences(height: 350, fontSize: 12)
        defer { preferences.restore() }
        let coordinator = makeCoordinator()
        let controller = PopupPanelController(coordinator: coordinator, suppressWindowOrdering: true)
        defer { controller.dismiss() }
        coordinator.translate(longText)
        coordinator.isPinned = true
        controller.showAtCursor()
        controller.applyResultLayoutForTesting(
            PopupResultLayout(contentHeight: 520, viewportHeight: 210, containerHeight: 350)
        )
        controller.dismiss()

        coordinator.translate("Short result")
        coordinator.isPinned = true
        controller.showAtCursor()
        for _ in 0..<100 where !coordinator.allFinished {
            try await Task.sleep(for: .milliseconds(10))
        }
        try await Task.sleep(for: .milliseconds(50))
        let panel = try #require(controller.testingPanel)
        #expect(coordinator.allFinished)
        #expect(panel.frame.height == 350)
        #expect(!panel.isVisible)
        controller.dismiss()
        try await Task.sleep(for: .milliseconds(20))
        #expect(!controller.isVisible)
    }

    private var longText: String {
        Array(repeating: "A network setting can change the routing of application traffic. Some system services use separate connections to maintain expected device functionality.", count: 3).joined(separator: "\n")
    }

    private func makeCoordinator(provider: LayoutTestProvider = LayoutTestProvider()) -> TranslationCoordinator {
        let registry = TranslationProviderRegistry(
            providers: [provider],
            enabledProviderIDs: { [provider.id] },
            providerOrder: { [provider.id] },
            onDemandProviderIDs: { [] }
        )
        let text = longText
        return TranslationCoordinator(
            permissionManager: LayoutTestPermissions(),
            registry: registry,
            captureOCR: { text }
        )
    }
}

@MainActor
private struct LayoutTestPreferences {
    private let previous = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)

    init(height: Int, fontSize: Int) {
        // Override only this process; never persist test dimensions to the user's app settings.
        UserDefaults.standard.setVolatileDomain(previous.merging([
            "popupDefaultWidth": 450,
            "popupDefaultHeight": height,
            "popupInputHeight": 48,
            "popupFontSize": fontSize,
            "popupFontName": "",
            "popupRememberPosition": false,
            "ttsAutoPlaySource": false,
            "ttsAutoPlayTarget": false,
        ]) { _, new in new }, forName: UserDefaults.argumentDomain)
    }

    func restore() {
        UserDefaults.standard.setVolatileDomain(previous, forName: UserDefaults.argumentDomain)
    }
}

@MainActor
private final class LayoutTestPermissions: PermissionChecking {
    let isAccessibilityGranted = true
    let isScreenRecordingGranted = true
}

@MainActor
private final class ResizeProbe {
    var heights: [CGFloat] = []
    var resizedDuringViewUpdate = false
}

private struct LayoutTestProvider: TranslationProvider {
    var stream: AsyncThrowingStream<String, Error>?
    let id = "layout-test"
    let displayName = "Layout Test"
    let iconSystemName = "character.bubble"
    let supportsStreaming = true
    let isAvailable = true
    @MainActor var isConfigured: Bool { true }

    func translateStream(_ text: String, from sourceLang: String?, to targetLang: String) -> AsyncThrowingStream<String, Error> {
        if let stream { return stream }
        return AsyncThrowingStream { continuation in
            continuation.yield(text)
            continuation.finish()
        }
    }

    @MainActor func makeSettingsView() -> AnyView { AnyView(EmptyView()) }
}
