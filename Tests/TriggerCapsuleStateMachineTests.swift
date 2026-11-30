import CoreGraphics
import Defaults
import Testing
@testable import MoePeekPlus

@Suite("P1-1 Trigger Capsule State Machine & Geometry")
struct TriggerCapsuleStateMachineTests {
    @Test func defaultActivationModeIsClickTranslateHoverExpand() {
        #expect(Defaults.Keys.triggerActivationMode.defaultValue == .clickTranslateHoverExpand)
    }

    @Test func clickInCollapsedTriggersImmediateTranslate() {
        var sm = TriggerCapsuleStateMachine(mode: .clickTranslateHoverExpand)
        _ = sm.send(.show)
        #expect(sm.state == .collapsed)

        let effects = sm.send(.primaryCircleClicked)
        #expect(sm.state == .hidden)
        #expect(effects.contains(.triggerAction(.translate)))
        #expect(effects.contains(.cancelAutoDismissTimer))
    }

    @Test func hoverUnder180msCancelsExpandAndRestartsAutoDismiss() {
        var sm = TriggerCapsuleStateMachine(mode: .clickTranslateHoverExpand)
        let showEffects = sm.send(.show)
        #expect(showEffects.contains(.startAutoDismissTimer(3.5)))

        let enterEffects = sm.send(.mouseEntered)
        #expect(sm.state == .hoveringPreExpand)
        #expect(enterEffects.contains(.cancelAutoDismissTimer))
        #expect(enterEffects.contains(.startHoverExpandTimer(0.18)))

        let exitEffects = sm.send(.mouseExited)
        #expect(sm.state == .collapsed)
        #expect(exitEffects.contains(.cancelHoverExpandTimer))
        #expect(exitEffects.contains(.startAutoDismissTimer(3.5)))
        #expect(!exitEffects.contains(.expandWindow))
    }

    @Test func hoverAt180msExpandsAndLeaveGracePreservesOrCollapses() {
        var sm = TriggerCapsuleStateMachine(mode: .clickTranslateHoverExpand)
        _ = sm.send(.show)
        _ = sm.send(.mouseEntered)

        let expandEffects = sm.send(.hoverDelayFired)
        #expect(sm.state == .expanded)
        #expect(sm.isExpanded)
        #expect(expandEffects.contains(.expandWindow))

        // Mouse exits -> enters 350ms leave grace
        let exitEffects = sm.send(.mouseExited)
        #expect(sm.state == .leavingGrace)
        #expect(exitEffects.contains(.startLeaveGraceTimer(0.35)))

        // Re-enter within 350ms -> stays expanded without collapsing
        let reenterEffects = sm.send(.mouseEntered)
        #expect(sm.state == .expanded)
        #expect(reenterEffects.contains(.cancelLeaveGraceTimer))

        // Exit again and let 350ms elapse -> collapses & starts 3.5s auto-dismiss
        _ = sm.send(.mouseExited)
        let graceEffects = sm.send(.leaveGraceFired)
        #expect(sm.state == .collapsed)
        #expect(!sm.isExpanded)
        #expect(graceEffects.contains(.collapseWindow))
        #expect(graceEffects.contains(.startAutoDismissTimer(3.5)))

        // 3.5s auto-dismiss hides capsule
        let dismissEffects = sm.send(.autoDismissFired)
        #expect(sm.state == .hidden)
        #expect(dismissEffects.contains(.dismissWindow))
    }

    @Test func clickingAnyExpandedSlotTriggersMatchingAction() {
        for slot in PopupActionSlot.allCases {
            var sm = TriggerCapsuleStateMachine(mode: .clickTranslateHoverExpand)
            _ = sm.send(.show)
            _ = sm.send(.mouseEntered)
            _ = sm.send(.hoverDelayFired)

            let effects = sm.send(.actionClicked(slot))
            #expect(sm.state == .hidden)
            #expect(effects.contains(.triggerAction(slot)))
        }
    }

    @Test func legacyHoverAndClickModesRemainSupported() {
        var hoverSM = TriggerCapsuleStateMachine(mode: .hover)
        _ = hoverSM.send(.show)
        _ = hoverSM.send(.mouseEntered)
        let hoverEffects = hoverSM.send(.hoverDelayFired)
        #expect(hoverSM.state == .hidden)
        #expect(hoverEffects.contains(.triggerAction(.translate)))

        var clickSM = TriggerCapsuleStateMachine(mode: .click)
        _ = clickSM.send(.show)
        _ = clickSM.send(.mouseEntered)
        #expect(clickSM.state == .collapsed)
        let clickEffects = clickSM.send(.primaryCircleClicked)
        #expect(clickSM.state == .hidden)
        #expect(clickEffects.contains(.triggerAction(.translate)))
    }

    @Test func geometryMetricsAndRightEdgeFlipOnMultiMonitor() {
        #expect(TriggerCapsuleMetrics.collapsedVisualSize == CGSize(width: 30, height: 30))
        #expect(TriggerCapsuleMetrics.collapsedWindowSize == CGSize(width: 42, height: 42))
        #expect(TriggerCapsuleMetrics.expandedVisualSize == CGSize(width: 248, height: 34))
        #expect(TriggerCapsuleMetrics.expandedWindowSize == CGSize(width: 260, height: 46))
        #expect(PopupActionSlot.allCases == [.translate, .explain, .ask, .pureOCR])

        // Secondary monitor offset at x = 1920, y = 100
        let visibleFrame = CGRect(x: 1920, y: 100, width: 1440, height: 900)

        // Near left-center: expands rightward without flipping
        let normalCollapsed = TriggerCapsuleGeometry.collapsedFrame(
            near: CGPoint(x: 2100, y: 500),
            visibleFrame: visibleFrame
        )
        let normalExpanded = TriggerCapsuleGeometry.expandedFrame(
            from: normalCollapsed,
            visibleFrame: visibleFrame
        )
        #expect(!normalExpanded.flippedLeft)
        #expect(normalExpanded.frame.size == TriggerCapsuleMetrics.expandedWindowSize)

        // Near right edge: flips leftward while keeping visual rect inside visibleFrame - 8pt
        let rightEdgeCollapsed = TriggerCapsuleGeometry.collapsedFrame(
            near: CGPoint(x: visibleFrame.maxX - 40, y: 500),
            visibleFrame: visibleFrame
        )
        let rightEdgeExpanded = TriggerCapsuleGeometry.expandedFrame(
            from: rightEdgeCollapsed,
            visibleFrame: visibleFrame
        )
        #expect(rightEdgeExpanded.flippedLeft)
        let expandedVisual = rightEdgeExpanded.frame.insetBy(
            dx: TriggerCapsuleMetrics.shadowPadding,
            dy: TriggerCapsuleMetrics.shadowPadding
        )
        #expect(expandedVisual.maxX <= visibleFrame.maxX - TriggerCapsuleMetrics.screenEdgeMargin + 0.01)
        #expect(expandedVisual.minX >= visibleFrame.minX + TriggerCapsuleMetrics.screenEdgeMargin - 0.01)

        // Near bottom edge: vertical clamping keeps visual rect >= visibleFrame.minY + 8pt
        let bottomCollapsed = TriggerCapsuleGeometry.collapsedFrame(
            near: CGPoint(x: 2200, y: visibleFrame.minY + 2),
            visibleFrame: visibleFrame
        )
        let bottomExpanded = TriggerCapsuleGeometry.expandedFrame(
            from: bottomCollapsed,
            visibleFrame: visibleFrame
        )
        let bottomVisual = bottomExpanded.frame.insetBy(
            dx: TriggerCapsuleMetrics.shadowPadding,
            dy: TriggerCapsuleMetrics.shadowPadding
        )
        #expect(bottomVisual.minY >= visibleFrame.minY + TriggerCapsuleMetrics.screenEdgeMargin - 0.01)
        #expect(bottomVisual.maxY <= visibleFrame.maxY - TriggerCapsuleMetrics.screenEdgeMargin + 0.01)
    }
}
