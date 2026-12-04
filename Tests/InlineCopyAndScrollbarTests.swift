import AppKit
import Defaults
@testable import MoePeekPlus
import SwiftUI
import XCTest

@MainActor
final class InlineCopyAndScrollbarTests: XCTestCase {
    // MARK: - Helpers

    private func findView(withIdentifier id: String, in root: NSView) -> NSView? {
        if root.identifier?.rawValue == id {
            return root
        }
        for subview in root.subviews {
            if let found = findView(withIdentifier: id, in: subview) {
                return found
            }
        }
        return nil
    }

    private func collectButtons(in root: NSView) -> [NSButton] {
        var result: [NSButton] = []
        if let button = root as? NSButton {
            result.append(button)
        }
        for subview in root.subviews {
            result.append(contentsOf: collectButtons(in: subview))
        }
        return result
    }

    private func collectScrollViews(in root: NSView) -> [NSScrollView] {
        var result: [NSScrollView] = []
        if let scrollView = root as? NSScrollView {
            result.append(scrollView)
        }
        for subview in root.subviews {
            result.append(contentsOf: collectScrollViews(in: subview))
        }
        return result
    }

    private func waitUntil(
        timeout: Duration = .seconds(2),
        condition: @MainActor () -> Bool
    ) async {
        let deadline = ContinuousClock.now.advanced(by: timeout)
        while !condition(), ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(15))
        }
    }

    private func makeTestCoordinator(provider: InlineCopyStubProvider? = nil) -> TranslationCoordinator {
        let providers: [any TranslationProvider] = provider.map { [$0] } ?? []
        let ids: [String] = provider.map { [$0.id] } ?? []
        let registry = TranslationProviderRegistry(
            providers: providers,
            enabledProviderIDs: { Set(ids) },
            providerOrder: { ids },
            onDemandProviderIDs: { [] }
        )
        return TranslationCoordinator(
            permissionManager: InlineCopyMockPermissionManager(),
            registry: registry,
            ocrPasteboard: NSPasteboard(name: NSPasteboard.Name("InlineCopyTests-\(UUID().uuidString)"))
        )
    }

    // MARK: - 1. Top Bar Quick Copy Removed & Zero-Clip Across 280..440pt

    func testActionSlotBarOmitsQuickCopyAndFitsAcrossBreakpoints() {
        let widths: [CGFloat] = [280, 320, 340, 360, 380, 390, 420, 440]

        for width in widths {
            let view = ActionSlotBarView(
                activeSlot: .translate,
                isPinned: false,
                containerWidth: width,
                onSelectSlot: { _ in },
                onRecaptureOCR: {},
                onOpenHistory: {},
                onTogglePin: {},
                onOpenSettings: {}
            )
            .preferredColorScheme(.light)

            let hosting = NSHostingView(rootView: view)
            hosting.frame = NSRect(x: 0, y: 0, width: width, height: 32)
            hosting.layoutSubtreeIfNeeded()

            XCTAssertLessThanOrEqual(hosting.fittingSize.width, width + 0.5, "Overflow at \(width)pt")
            XCTAssertLessThanOrEqual(hosting.fittingSize.height, 32.5, "Wrapped at \(width)pt")

            // Ensure no top-bar quick copy button remains in translate slot
            let buttons = collectButtons(in: hosting)
            XCTAssertFalse(
                buttons.contains(where: { $0.title == "复制" || $0.title == "Copy" }),
                "Top bar must not render a quick-copy button in translate slot"
            )
        }
    }

    // MARK: - 2. SourceInputView Bottom-Trailing Copy Button & Breakpoints

    func testSourceInputViewRendersCopyButtonZeroClipAndDisablesWhenEmpty() {
        let widths: [CGFloat] = [280, 320, 340, 380, 440]
        for width in widths {
            var copyInvoked = false
            var toastReceived: String?
            let view = SourceInputView(
                text: .constant("Hello MoePeekPlus"),
                sourceLanguage: "en",
                onSubmit: {},
                onCopyAndClose: {},
                onSwapLanguages: {},
                onCopy: { copyInvoked = true },
                onShowCopyToast: { toastReceived = $0 },
                containerWidth: width
            )
            .preferredColorScheme(.light)

            let hosting = NSHostingView(rootView: view)
            hosting.frame = NSRect(x: 0, y: 0, width: width, height: 96)
            hosting.layoutSubtreeIfNeeded()

            XCTAssertNotNil(
                findView(withIdentifier: SourceInputViewIdentifier.copyButton, in: hosting),
                "SourceInputView must render bottom-trailing copy button at \(width)pt"
            )
            XCTAssertLessThanOrEqual(
                hosting.fittingSize.width,
                width + 0.5,
                "SourceInputView overflowed at \(width)pt (fittingWidth=\(hosting.fittingSize.width))"
            )

            // Verify embedded SourceTextEditor uses ThinOverlayScroller
            let scrollViews = collectScrollViews(in: hosting)
            XCTAssertFalse(scrollViews.isEmpty)
            for sv in scrollViews {
                XCTAssertTrue(sv.verticalScroller is ThinOverlayScroller)
                XCTAssertEqual(sv.scrollerStyle, .overlay)
            }

            if let copyButton = collectButtons(in: hosting).first(where: { $0.title == "复制" || $0.title == "Copy" }) {
                XCTAssertTrue(copyButton.isEnabled)
                copyButton.performClick(nil)
                XCTAssertTrue(copyInvoked)
                XCTAssertEqual(toastReceived, String(localized: "已复制原文"))
            }
        }

        // Empty source text disables the copy button
        let emptyView = SourceInputView(
            text: .constant("   \n  "),
            sourceLanguage: "auto",
            onSubmit: {},
            onCopyAndClose: {},
            onSwapLanguages: {},
            containerWidth: 380
        )
        .preferredColorScheme(.light)

        let emptyHost = NSHostingView(rootView: emptyView)
        emptyHost.frame = NSRect(x: 0, y: 0, width: 380, height: 96)
        emptyHost.layoutSubtreeIfNeeded()

        if let disabledButton = collectButtons(in: emptyHost).first(where: { $0.title == "复制" || $0.title == "Copy" }) {
            XCTAssertFalse(disabledButton.isEnabled, "Empty SourceInputView copy button must be disabled")
        }
    }

    // MARK: - 3. PopupCompactSourceStrip Inline Copy Button

    func testCompactSourceStripRendersCopyButtonAndZeroClip() async {
        let provider = InlineCopyStubProvider(id: "inline-copy-strip-stub")
        let coordinator = makeTestCoordinator(provider: provider)
        coordinator.translate("This is a two-line collapsed source preview inside Explain and Ask slots.")
        await waitUntil { !coordinator.sourceText.isEmpty }

        for width in [CGFloat(280), 320, 380, 440] {
            var copied = false
            var toast: String?
            let strip = PopupCompactSourceStrip(
                coordinator: coordinator,
                onShowCopyToast: { toast = $0 },
                onCopy: {
                    copied = true
                    return true
                }
            )
            .preferredColorScheme(.light)

            let hosting = NSHostingView(rootView: strip.frame(width: width))
            hosting.frame = NSRect(x: 0, y: 0, width: width, height: 48)
            hosting.layoutSubtreeIfNeeded()

            XCTAssertNotNil(
                findView(withIdentifier: PopupCompactSourceStripIdentifier.copyButton, in: hosting),
                "PopupCompactSourceStrip must expose compact copy button at \(width)pt"
            )
            XCTAssertLessThanOrEqual(hosting.fittingSize.width, width + 0.5)
            XCTAssertLessThanOrEqual(hosting.fittingSize.height, 56)

            if let marker = findView(withIdentifier: PopupCompactSourceStripIdentifier.copyButton, in: hosting),
               let button = marker.superview?.subviews.compactMap({ $0 as? NSButton }).first
                ?? collectButtons(in: hosting).first
            {
                button.performClick(nil)
                if copied {
                    XCTAssertEqual(toast, String(localized: "已复制原文"))
                }
            }
        }
    }

    // MARK: - 4. ExplainResultView Bottom-Trailing Copy Button (Streaming vs Completed)

    func testExplainResultViewShowsBottomCopyOnlyWhenCompleted() async {
        let provider = InlineCopyStubProvider(id: "inline-copy-explain-stub")
        let coordinator = makeTestCoordinator(provider: provider)
        coordinator.translate("Explain this concept")
        await waitUntil {
            !coordinator.sourceText.isEmpty && {
                if case .completed = coordinator.providerStates[provider.id] { return true }
                return false
            }()
        }

        // Start Explain in held streaming mode and wait until first streamed chunk arrives
        provider.holdNextStream = true
        coordinator.selectAction(.explain)
        await waitUntil { coordinator.explainState.isStreaming && coordinator.explainState.copyableText != nil }
        XCTAssertTrue(coordinator.explainState.isStreaming, "Explain should enter streaming state")
        XCTAssertNotNil(coordinator.explainState.copyableText, "Explain should have partial streamed text")

        let streamingHost = NSHostingView(
            rootView: ExplainResultView(coordinator: coordinator, onCopy: {}, onOpenSettings: {})
                .preferredColorScheme(.light)
        )
        streamingHost.frame = NSRect(x: 0, y: 0, width: 380, height: 240)
        streamingHost.layoutSubtreeIfNeeded()
        XCTAssertNil(
            findView(withIdentifier: ExplainResultViewIdentifier.copyButton, in: streamingHost),
            "ExplainResultView must hide bottom copy button while streaming"
        )

        // Finish streaming -> completed state reveals bottom-trailing copy button
        provider.finishHeldStreams()
        await waitUntil {
            if case .completed = coordinator.explainState { return true }
            return false
        }
        XCTAssertNotNil(coordinator.explainState.copyableText)
        XCTAssertFalse(coordinator.explainState.isStreaming)

        for width in [CGFloat(280), 360, 440] {
            let completedHost = NSHostingView(
                rootView: ExplainResultView(
                    coordinator: coordinator,
                    onCopy: {},
                    onOpenSettings: {}
                )
                .preferredColorScheme(.light)
            )
            completedHost.frame = NSRect(x: 0, y: 0, width: width, height: 240)
            completedHost.layoutSubtreeIfNeeded()

            XCTAssertNotNil(
                findView(withIdentifier: ExplainResultViewIdentifier.copyButton, in: completedHost),
                "ExplainResultView must show bottom-trailing copy button when completed at \(width)pt"
            )
        }
    }

    // MARK: - 5. AskResultView Independent Copy Buttons (SummaryCard & TurnCard)

    func testAskResultViewRendersIndependentSummaryAndTurnCopyButtons() async {
        let provider = InlineCopyStubProvider(id: "inline-copy-ask-stub")
        let coordinator = makeTestCoordinator(provider: provider)
        coordinator.translate("Ask about this text")
        await waitUntil { !coordinator.sourceText.isEmpty }

        coordinator.selectAction(.ask)
        await waitUntil {
            if case .completed = coordinator.askSummaryState { return true }
            return false
        }

        // Completed follow-up turn
        coordinator.submitAskFollowUp("First question?")
        await waitUntil {
            coordinator.askTurns.count == 1 && !coordinator.askTurns[0].answer.isStreaming && coordinator.askTurns[0].answer.copyableText != nil
        }

        // Streaming second follow-up turn (wait until partial chunk arrives so continuation is held)
        provider.holdNextStream = true
        coordinator.submitAskFollowUp("Second question?")
        await waitUntil {
            coordinator.askTurns.count == 2
                && coordinator.askTurns[1].answer.isStreaming
                && coordinator.askTurns[1].answer.copyableText != nil
        }

        let turn1ID = coordinator.askTurns[0].id
        let turn2ID = coordinator.askTurns[1].id

        var copiedTexts: [String] = []
        let askView = AskResultView(
            coordinator: coordinator,
            onCopy: {},
            onOpenSettings: {},
            onCopyText: { text in
                copiedTexts.append(text)
                return true
            }
        )
        .preferredColorScheme(.light)

        let hosting = NSHostingView(rootView: askView)
        hosting.frame = NSRect(x: 0, y: 0, width: 380, height: 460)
        hosting.layoutSubtreeIfNeeded()

        XCTAssertNotNil(
            findView(withIdentifier: AskResultViewIdentifier.summaryCopyButton, in: hosting),
            "AskResultView summaryCard must expose independent bottom-trailing copy button"
        )
        XCTAssertNotNil(
            findView(withIdentifier: AskResultViewIdentifier.turnCopyButton(id: turn1ID), in: hosting),
            "Completed turnCard must expose independent bottom-trailing copy button"
        )
        XCTAssertNil(
            findView(withIdentifier: AskResultViewIdentifier.turnCopyButton(id: turn2ID), in: hosting),
            "Streaming turnCard must hide copy button until completed"
        )

        provider.finishHeldStreams()
        await waitUntil { !coordinator.isAskStreaming }
        XCTAssertTrue(copiedTexts.isEmpty)
    }

    // MARK: - 6. ThinOverlayScroller Contract, Idempotency & ResizeGrip Inset

    func testThinOverlayScrollerInheritanceIdempotencyAndInsets() {
        XCTAssertTrue(ThinOverlayScroller.isCompatibleWithOverlayScrollers)

        let scrollView = NSScrollView(frame: NSRect(x: 0, y: 0, width: 320, height: 240))
        scrollView.hasVerticalScroller = true
        scrollView.scrollerStyle = .legacy
        scrollView.autohidesScrollers = false
        scrollView.drawsBackground = true

        let first = ThinOverlayScroller.configure(
            scrollView,
            bottomInset: PopupPanelMetrics.resizeGripHitSize
        )

        // Preserves AppDelegate.swift:601 `view is NSScroller` contract
        XCTAssertTrue((first as AnyObject) is NSScroller)
        XCTAssertTrue(scrollView.verticalScroller === first)
        XCTAssertEqual(scrollView.scrollerStyle, .overlay)
        XCTAssertTrue(scrollView.autohidesScrollers)
        XCTAssertFalse(scrollView.drawsBackground)
        XCTAssertGreaterThanOrEqual(scrollView.scrollerInsets.bottom, 24)

        // Idempotent second call must NOT recreate or replace the scroller instance
        let second = ThinOverlayScroller.configure(
            scrollView,
            bottomInset: PopupPanelMetrics.resizeGripHitSize
        )
        XCTAssertTrue(first === second)
        XCTAssertTrue(scrollView.verticalScroller === first)
    }

    func testRefinedPopupScrollbarModifierAttachesOnceInsideOffscreenWindow() {
        let hostView = ScrollView {
            VStack(spacing: 8) {
                ForEach(0..<15, id: \.self) { index in
                    Text("Row \(index)")
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding(.bottom, PopupPanelMetrics.resizeGripHitSize)
            .refinedPopupScrollbar(bottomInset: PopupPanelMetrics.resizeGripHitSize)
        }
        .frame(width: 320, height: 180)

        let window = NSWindow(
            contentRect: NSRect(x: -10_000, y: -10_000, width: 320, height: 180),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        let hosting = NSHostingView(rootView: hostView)
        hosting.frame = NSRect(x: 0, y: 0, width: 320, height: 180)
        window.contentView = hosting
        hosting.layoutSubtreeIfNeeded()
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.05))

        let scrollViews = collectScrollViews(in: hosting)
        XCTAssertFalse(scrollViews.isEmpty, "SwiftUI ScrollView should materialize an NSScrollView")
        if let sv = scrollViews.first {
            XCTAssertTrue(sv.verticalScroller is ThinOverlayScroller)
            XCTAssertEqual(sv.scrollerStyle, .overlay)
            XCTAssertGreaterThanOrEqual(sv.scrollerInsets.bottom, PopupPanelMetrics.resizeGripHitSize)
        }
    }
}

@MainActor
private final class InlineCopyMockPermissionManager: PermissionChecking {
    var isAccessibilityGranted: Bool { true }
    var isScreenRecordingGranted: Bool { true }
}

private final class InlineCopyStubProvider: ParallelModelProvider, @unchecked Sendable {
    let id: String
    let displayName: String = "Inline Copy Stub"
    let iconSystemName: String = "sparkles"
    var category: ProviderCategory { .llm }
    let supportsStreaming: Bool = true
    let isAvailable: Bool = true
    let supportsVisionImageInput: Bool = false
    let modelID: String = "stub-model"
    let modelKey: Defaults.Key<String>
    let enabledModelsKey: Defaults.Key<Set<String>>

    private let lock = NSLock()
    private var _holdNextStream = false
    private var heldContinuations: [AsyncThrowingStream<String, Error>.Continuation] = []

    var holdNextStream: Bool {
        get { lock.withLock { _holdNextStream } }
        set { lock.withLock { _holdNextStream = newValue } }
    }

    @MainActor var isConfigured: Bool { true }

    init(id: String) {
        self.id = id
        self.modelKey = Defaults.Key<String>("test_inline_copy_\(id)_model", default: "stub-model")
        self.enabledModelsKey = Defaults.Key<Set<String>>("test_inline_copy_\(id)_enabled", default: [])
        Defaults[self.modelKey] = "stub-model"
    }

    func finishHeldStreams() {
        let continuations = lock.withLock { () -> [AsyncThrowingStream<String, Error>.Continuation] in
            let current = heldContinuations
            heldContinuations.removeAll()
            return current
        }
        for continuation in continuations {
            continuation.yield(" completed.")
            continuation.finish()
        }
    }

    func translateStream(_ text: String, from sourceLang: String?, to targetLang: String) -> AsyncThrowingStream<String, Error> {
        translateStream(text, from: sourceLang, to: targetLang, model: modelID)
    }

    func translateStream(_ text: String, from _: String?, to _: String, model _: String) -> AsyncThrowingStream<String, Error> {
        let shouldHold = lock.withLock { () -> Bool in
            let val = _holdNextStream
            _holdNextStream = false
            return val
        }
        return AsyncThrowingStream { continuation in
            continuation.yield("Stub:\(text.prefix(24))")
            if shouldHold {
                self.lock.withLock {
                    self.heldContinuations.append(continuation)
                }
            } else {
                continuation.finish()
            }
        }
    }

    @MainActor func makeSettingsView() -> AnyView { AnyView(EmptyView()) }
}
