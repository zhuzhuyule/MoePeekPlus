import AppKit
import Foundation
import Testing
@testable import MoePeekPlus

@MainActor
@Suite("Phase 1.5 Module B — Trigger Capsule Copy & Dismiss")
struct TriggerCapsuleCopyModeTests {
    @Test func selectionContextReplacesPureOCRWithCopyAndScreenshotKeepsPureOCR() {
        let selectionActions = TriggerCapsuleAction.actions(for: .selection)
        #expect(selectionActions == [
            .slot(.translate),
            .slot(.explain),
            .slot(.ask),
            .copyAndDismiss,
        ])
        #expect(selectionActions.last?.title == "复制")
        #expect(selectionActions.last?.iconSystemName == "doc.on.doc")

        let screenshotActions = TriggerCapsuleAction.actions(for: .screenshot)
        #expect(screenshotActions == [
            .slot(.translate),
            .slot(.explain),
            .slot(.ask),
            .slot(.pureOCR),
        ])
        #expect(screenshotActions.last?.title == "纯OCR")
    }

    @Test func stateMachineCopyAndDismissTransitionsToHiddenAndCancelsTimers() {
        var sm = TriggerCapsuleStateMachine(mode: .clickTranslateHoverExpand)
        _ = sm.send(.show)
        _ = sm.send(.mouseEntered)
        _ = sm.send(.hoverDelayFired)
        #expect(sm.state == .expanded)

        let effects = sm.send(.copyAndDismissClicked)
        #expect(sm.state == .hidden)
        #expect(effects.contains(.cancelHoverExpandTimer))
        #expect(effects.contains(.cancelLeaveGraceTimer))
        #expect(effects.contains(.cancelAutoDismissTimer))
        #expect(effects.contains(.copyAndDismiss))
    }

    @Test func selectionCapsuleCopyWritesPasteboardAndDismissesWithoutOpeningPopup() {
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }

        let controller = TriggerIconController(
            pasteboard: pasteboard,
            suppressWindowOrdering: true,
            capsuleConfigProvider: { .default },
            visualThemeProvider: { .capsule }
        )

        var copiedText: String?
        var actionCalled = false
        var translateCalled = false
        var dismissed = false

        controller.onCopyAndDismissed = { text in copiedText = text }
        controller.onActionRequested = { _, _ in actionCalled = true }
        controller.onTranslateRequested = { _ in translateCalled = true }
        controller.onDismissed = { dismissed = true }

        controller.show(text: "Selected snippet to copy", near: NSPoint(x: 400, y: 400), context: .selection)
        #expect(controller.isVisible)
        #expect(controller.viewModel.context == .selection)
        #expect(controller.viewModel.actions.last == .copyAndDismiss)

        controller.triggerCopyAndDismissForTesting()

        #expect(!controller.isVisible)
        #expect(pasteboard.string(forType: .string) == "Selected snippet to copy")
        #expect(copiedText == "Selected snippet to copy")
        #expect(dismissed)
        #expect(!actionCalled)
        #expect(!translateCalled)
    }

    @Test func screenshotCapsuleRetainsPureOCRInViewModel() {
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }

        let controller = TriggerIconController(
            pasteboard: pasteboard,
            suppressWindowOrdering: true,
            capsuleConfigProvider: { .default },
            visualThemeProvider: { .capsule }
        )
        defer { controller.dismissSilently() }

        controller.show(text: "OCR text", near: NSPoint(x: 300, y: 300), context: .screenshot)
        #expect(controller.viewModel.context == .screenshot)
        #expect(controller.viewModel.actions.last == .slot(.pureOCR))
    }
}
