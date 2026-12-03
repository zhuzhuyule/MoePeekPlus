import AppKit
import CoreGraphics
import Defaults
import Foundation
import SwiftUI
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

@Suite("Radial Wheel Theme (转盘模式)", .serialized)
struct TriggerRadialWheelThemeTests {
    @Test func visualThemeDefaultsToCapsuleAndRoundTripsCodableAndDefaults() throws {
        #expect(Defaults.Keys.triggerVisualTheme.defaultValue == .capsule)
        #expect(TriggerVisualTheme.allCases == [.capsule, .radialWheel])
        #expect(TriggerVisualTheme.capsule.title == "胶囊模式")
        #expect(TriggerVisualTheme.radialWheel.title == "转盘模式")
        #expect(!TriggerVisualTheme.capsule.iconSystemName.isEmpty)
        #expect(!TriggerVisualTheme.radialWheel.iconSystemName.isEmpty)

        // Codable round-trip
        let encoded = try JSONEncoder().encode(TriggerVisualTheme.radialWheel)
        let decoded = try JSONDecoder().decode(TriggerVisualTheme.self, from: encoded)
        #expect(decoded == .radialWheel)

        // Defaults persistence round-trip (restoring original value after test)
        let original = Defaults[.triggerVisualTheme]
        defer { Defaults[.triggerVisualTheme] = original }
        Defaults[.triggerVisualTheme] = .radialWheel
        #expect(Defaults[.triggerVisualTheme] == .radialWheel)
        Defaults[.triggerVisualTheme] = .capsule
        #expect(Defaults[.triggerVisualTheme] == .capsule)
    }

    @Test func radialWheelMetricsAdaptAcrossItemCounts() {
        #expect(TriggerRadialWheelMetrics.centerHubRadius == 22)
        #expect(TriggerRadialWheelMetrics.innerRadius == 26)

        // <= 6 items -> outerRadius 86, visual 184x184, window 196x196, labeled sectors at midpoint radius 56
        for count in [1, 4, 6] {
            #expect(TriggerRadialWheelMetrics.outerRadius(forItemCount: count) == 86)
            #expect(TriggerRadialWheelMetrics.visualSize(forItemCount: count) == CGSize(width: 184, height: 184))
            #expect(TriggerRadialWheelMetrics.windowSize(forItemCount: count) == CGSize(width: 196, height: 196))
            #expect(TriggerRadialWheelMetrics.showsSectorTextLabel(forItemCount: count))
            #expect(abs(TriggerRadialWheelMetrics.labelRadius(forItemCount: count) - 56.0) < 0.001)
        }

        // 7...8 items -> outerRadius 86, visual 184x184, window 196x196, crisp icon-only sectors
        for count in [7, 8] {
            #expect(TriggerRadialWheelMetrics.outerRadius(forItemCount: count) == 86)
            #expect(TriggerRadialWheelMetrics.visualSize(forItemCount: count) == CGSize(width: 184, height: 184))
            #expect(TriggerRadialWheelMetrics.windowSize(forItemCount: count) == CGSize(width: 196, height: 196))
            #expect(!TriggerRadialWheelMetrics.showsSectorTextLabel(forItemCount: count))
        }

        // >= 9 items -> outerRadius 94, visual 200x200, window 212x212, crisp icon-only sectors
        for count in [9, 10] {
            #expect(TriggerRadialWheelMetrics.outerRadius(forItemCount: count) == 94)
            #expect(TriggerRadialWheelMetrics.visualSize(forItemCount: count) == CGSize(width: 200, height: 200))
            #expect(TriggerRadialWheelMetrics.windowSize(forItemCount: count) == CGSize(width: 212, height: 212))
            #expect(!TriggerRadialWheelMetrics.showsSectorTextLabel(forItemCount: count))
        }
    }

    @Test func radialSectorContentBoxRetainsGeometricClearanceForOneThroughSixItems() {
        let center = CGPoint(x: 100, y: 100)
        let innerRadius = TriggerRadialWheelMetrics.innerRadius
        let gapWidth: CGFloat = 2.0
        let boxHalfWidth: CGFloat = 20.0  // 40pt wide content box
        let boxHalfHeight: CGFloat = 15.0 // 30pt tall content box

        for count in 1...6 {
            let outerRadius = TriggerRadialWheelMetrics.outerRadius(forItemCount: count)
            let labelRadius = TriggerRadialWheelMetrics.labelRadius(forItemCount: count)
            let sectors = RadialSectorGeometry.sectors(count: count)
            let sweep = 360.0 / Double(count)

            for sector in sectors {
                let pt = RadialSectorGeometry.labelPoint(
                    center: center,
                    midDegrees: sector.midDegrees,
                    radius: labelRadius
                )
                let corners = [
                    CGPoint(x: pt.x - boxHalfWidth, y: pt.y - boxHalfHeight),
                    CGPoint(x: pt.x + boxHalfWidth, y: pt.y - boxHalfHeight),
                    CGPoint(x: pt.x - boxHalfWidth, y: pt.y + boxHalfHeight),
                    CGPoint(x: pt.x + boxHalfWidth, y: pt.y + boxHalfHeight),
                ]

                for corner in corners {
                    let dx = corner.x - center.x
                    let dy = corner.y - center.y
                    let r = hypot(dx, dy)
                    #expect(r >= innerRadius + 1.5)
                    #expect(r <= outerRadius - 2.0)

                    if count > 1 {
                        let angleDeg = atan2(Double(dy), Double(dx)) * 180.0 / .pi
                        var diff = (angleDeg - sector.midDegrees).truncatingRemainder(dividingBy: 360.0)
                        if diff > 180.0 { diff -= 360.0 }
                        if diff < -180.0 { diff += 360.0 }
                        let halfGapDeg = asin(Double((gapWidth / 2.0) / r)) * 180.0 / .pi
                        let allowedHalfSweep = sweep / 2.0 - halfGapDeg
                        #expect(abs(diff) < allowedHalfSweep)
                    }
                }
            }
        }
    }

    @Test func annularSectorShapeProducesClosedFiniteNonEmptyPathsForCount2_3_10() {
        let innerRadius = TriggerRadialWheelMetrics.innerRadius
        for count in [1, 2, 3, 4, 6, 8, 10] {
            let outerRadius = TriggerRadialWheelMetrics.outerRadius(forItemCount: count)
            let visualSize = TriggerRadialWheelMetrics.visualSize(forItemCount: count)
            let bounds = CGRect(origin: .zero, size: visualSize)
            let sectors = RadialSectorGeometry.sectors(count: count)
            #expect(sectors.count == count)

            for sector in sectors {
                let shape = AnnularSectorShape(
                    startDegrees: sector.startDegrees,
                    endDegrees: sector.endDegrees,
                    innerRadius: innerRadius,
                    outerRadius: outerRadius,
                    gapWidth: count > 1 ? 2.0 : 0
                )
                let path = shape.path(in: bounds)
                #expect(!path.isEmpty)

                let rect = path.boundingRect
                #expect(rect.origin.x.isFinite && rect.origin.y.isFinite)
                #expect(rect.width.isFinite && rect.height.isFinite)
                #expect(rect.width > 0 && rect.height > 0)
                #expect(rect.minX >= bounds.minX - 0.5 && rect.maxX <= bounds.maxX + 0.5)
                #expect(rect.minY >= bounds.minY - 0.5 && rect.maxY <= bounds.maxY + 0.5)

                var closeCount = 0
                path.cgPath.applyWithBlock { elementPointer in
                    if elementPointer.pointee.type == .closeSubpath {
                        closeCount += 1
                    }
                }
                #expect(closeCount >= 1)
            }
        }
    }

    @Test @MainActor func primaryCircleClickFromExpandedAndLeavingGraceCancelsTimersAndTriggersPrimaryCallback() {
        // 1. State machine: .primaryCircleClicked from .expanded and .leavingGrace cancels all timers & triggers translate
        var expandedSM = TriggerCapsuleStateMachine(mode: .clickTranslateHoverExpand)
        _ = expandedSM.send(.show)
        _ = expandedSM.send(.mouseEntered)
        _ = expandedSM.send(.hoverDelayFired)
        #expect(expandedSM.state == .expanded)
        let expandedEffects = expandedSM.send(.primaryCircleClicked)
        #expect(expandedSM.state == .hidden)
        #expect(expandedEffects.contains(.cancelHoverExpandTimer))
        #expect(expandedEffects.contains(.cancelLeaveGraceTimer))
        #expect(expandedEffects.contains(.cancelAutoDismissTimer))
        #expect(expandedEffects.contains(.triggerAction(.translate)))

        var graceSM = TriggerCapsuleStateMachine(mode: .clickTranslateHoverExpand)
        _ = graceSM.send(.show)
        _ = graceSM.send(.mouseEntered)
        _ = graceSM.send(.hoverDelayFired)
        _ = graceSM.send(.mouseExited)
        #expect(graceSM.state == .leavingGrace)
        let graceEffects = graceSM.send(.primaryCircleClicked)
        #expect(graceSM.state == .hidden)
        #expect(graceEffects.contains(.cancelHoverExpandTimer))
        #expect(graceEffects.contains(.cancelLeaveGraceTimer))
        #expect(graceEffects.contains(.cancelAutoDismissTimer))
        #expect(graceEffects.contains(.triggerAction(.translate)))

        // 2. Across all TriggerActivationMode cases: active states dismiss & cancel all timers; hidden ignores clicks
        for mode in TriggerActivationMode.allCases {
            var hiddenSM = TriggerCapsuleStateMachine(mode: mode)
            #expect(hiddenSM.send(.primaryCircleClicked).isEmpty)

            var collapsedSM = TriggerCapsuleStateMachine(mode: mode)
            _ = collapsedSM.send(.show)
            let collapsedEffects = collapsedSM.send(.primaryCircleClicked)
            #expect(collapsedSM.state == .hidden)
            #expect(collapsedEffects.contains(.cancelHoverExpandTimer))
            #expect(collapsedEffects.contains(.cancelLeaveGraceTimer))
            #expect(collapsedEffects.contains(.cancelAutoDismissTimer))
            #expect(collapsedEffects.contains(.triggerAction(.translate)))

            var hoveringSM = TriggerCapsuleStateMachine(mode: mode)
            _ = hoveringSM.send(.show)
            _ = hoveringSM.send(.mouseEntered)
            let hoveringEffects = hoveringSM.send(.primaryCircleClicked)
            #expect(hoveringSM.state == .hidden)
            #expect(hoveringEffects.contains(.triggerAction(.translate)))
        }

        // 3. Controller in radialWheel mode: clicking expanded center hub fires onPrimaryClickRequested and dismisses
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }

        var primaryTexts: [String] = []
        let controller = TriggerIconController(
            pasteboard: pasteboard,
            suppressWindowOrdering: true,
            capsuleConfigProvider: { .default },
            smartCapsuleConfigProvider: { .default },
            visualThemeProvider: { .radialWheel },
            onPasteboardWrite: { _ in }
        )
        defer { controller.dismissSilently() }
        controller.onPrimaryClickRequested = { text in primaryTexts.append(text) }

        controller.show(text: "Center hub click", near: NSPoint(x: 420, y: 420), context: .selection)
        controller.triggerExpandForTesting()
        #expect(controller.viewModel.isExpanded)

        controller.triggerPrimaryClickForTesting()
        #expect(primaryTexts == ["Center hub click"])
        #expect(!controller.isVisible)
        #expect(!controller.viewModel.isExpanded)
    }

    @Test func radialSectorGeometrySymmetryAndPolarHitTestingAccuracy() {
        let center = CGPoint(x: 100, y: 100)

        for count in [1, 4, 6, 8] {
            let sectors = RadialSectorGeometry.sectors(count: count)
            #expect(sectors.count == count)
            // Item 0 always centered strictly at -90° (12 o'clock)
            #expect(abs(sectors[0].midDegrees - (-90.0)) < 0.0001)

            // Total sweep equals 360° and adjacent sectors meet seamlessly without overlap or gap
            let totalSweep = sectors.reduce(0.0) { $0 + ($1.endDegrees - $1.startDegrees) }
            #expect(abs(totalSweep - 360.0) < 0.0001)
            for i in 1..<sectors.count {
                #expect(abs(sectors[i].startDegrees - sectors[i - 1].endDegrees) < 0.0001)
            }

            let outerRadius = TriggerRadialWheelMetrics.outerRadius(forItemCount: count)
            let innerRadius = TriggerRadialWheelMetrics.innerRadius
            let hubRadius = TriggerRadialWheelMetrics.centerHubRadius

            // Center hub + seamless 4pt inner ring transition (0...26pt) -> .centerHub
            for r in [CGFloat(0), CGFloat(10), hubRadius, CGFloat(24), innerRadius] {
                let hit = RadialSectorGeometry.hitTest(
                    point: CGPoint(x: center.x + r, y: center.y),
                    center: center,
                    itemCount: count,
                    innerRadius: innerRadius,
                    outerRadius: outerRadius,
                    centerHubRadius: hubRadius
                )
                #expect(hit == .centerHub)
            }

            // Every sector center and edge interior hits its exact sector index
            let midRadius = (innerRadius + outerRadius) / 2
            for sector in sectors {
                let pt = RadialSectorGeometry.labelPoint(
                    center: center,
                    midDegrees: sector.midDegrees,
                    radius: midRadius
                )
                let hit = RadialSectorGeometry.hitTest(
                    point: pt,
                    center: center,
                    itemCount: count,
                    innerRadius: innerRadius,
                    outerRadius: outerRadius,
                    centerHubRadius: hubRadius
                )
                #expect(hit == .sector(sector.index))

                // Near outer edge (+5pt inside +6pt hit tolerance) still hits the exact sector
                let outerEdgePt = RadialSectorGeometry.labelPoint(
                    center: center,
                    midDegrees: sector.midDegrees,
                    radius: outerRadius + 5
                )
                let outerEdgeHit = RadialSectorGeometry.hitTest(
                    point: outerEdgePt,
                    center: center,
                    itemCount: count,
                    innerRadius: innerRadius,
                    outerRadius: outerRadius,
                    centerHubRadius: hubRadius
                )
                #expect(outerEdgeHit == .sector(sector.index))

                // AnnularSectorShape produces a non-empty vector path within wheel bounds
                let shape = AnnularSectorShape(
                    startDegrees: sector.startDegrees,
                    endDegrees: sector.endDegrees,
                    innerRadius: innerRadius,
                    outerRadius: outerRadius,
                    gapWidth: count > 1 ? 2.0 : 0
                )
                let path = shape.path(in: CGRect(x: 0, y: 0, width: 200, height: 200))
                #expect(!path.isEmpty)
            }

            // Strictly outside outerRadius + 6pt returns .outside
            let outsidePt = CGPoint(x: center.x, y: center.y - (outerRadius + 7))
            let outsideHit = RadialSectorGeometry.hitTest(
                point: outsidePt,
                center: center,
                itemCount: count,
                innerRadius: innerRadius,
                outerRadius: outerRadius,
                centerHubRadius: hubRadius
            )
            #expect(outsideHit == .outside)
        }
    }

    @Test func radialExpandedFrameCentersOnCollapsedBallAndClampsAllFourCorners() {
        let visibleFrame = CGRect(x: -1440, y: 80, width: 1440, height: 900)
        let pad = TriggerCapsuleMetrics.shadowPadding
        let margin = TriggerCapsuleMetrics.screenEdgeMargin
        let visualSize = TriggerRadialWheelMetrics.visualSize(forItemCount: 6)

        // Centered cursor: radial visual frame centers exactly on collapsed visual center
        let centerCollapsed = TriggerCapsuleGeometry.collapsedFrame(
            near: CGPoint(x: -720, y: 520),
            visibleFrame: visibleFrame
        )
        let centerCircleVisual = centerCollapsed.insetBy(dx: pad, dy: pad)
        let centerExpanded = TriggerCapsuleGeometry.expandedFrame(
            from: centerCollapsed,
            visibleFrame: visibleFrame,
            expandedVisual: visualSize,
            theme: .radialWheel
        )
        let centerExpandedVisual = centerExpanded.frame.insetBy(dx: pad, dy: pad)
        #expect(!centerExpanded.flippedLeft)
        #expect(centerExpandedVisual.size == visualSize)
        #expect(abs(centerExpandedVisual.midX - centerCircleVisual.midX) < 0.01)
        #expect(abs(centerExpandedVisual.midY - centerCircleVisual.midY) < 0.01)

        // All 4 screen corners clamp strictly inside visibleFrame with 8pt edge margin
        let cornerCursors = [
            CGPoint(x: visibleFrame.minX + 5, y: visibleFrame.maxY - 5), // top-left
            CGPoint(x: visibleFrame.maxX - 5, y: visibleFrame.maxY - 5), // top-right
            CGPoint(x: visibleFrame.minX + 5, y: visibleFrame.minY + 5), // bottom-left
            CGPoint(x: visibleFrame.maxX - 5, y: visibleFrame.minY + 5), // bottom-right
        ]

        for cursor in cornerCursors {
            let collapsed = TriggerCapsuleGeometry.collapsedFrame(near: cursor, visibleFrame: visibleFrame)
            let expanded = TriggerCapsuleGeometry.expandedFrame(
                from: collapsed,
                visibleFrame: visibleFrame,
                actionCount: 10,
                theme: .radialWheel
            )
            let expandedVisual = expanded.frame.insetBy(dx: pad, dy: pad)
            #expect(expandedVisual.minX >= visibleFrame.minX + margin - 0.01)
            #expect(expandedVisual.maxX <= visibleFrame.maxX - margin + 0.01)
            #expect(expandedVisual.minY >= visibleFrame.minY + margin - 0.01)
            #expect(expandedVisual.maxY <= visibleFrame.maxY - margin + 0.01)
        }
    }

    @Test @MainActor func controllerHeadlessRadialWheelCallbacksAndNonOverlappingMoreMenuPlacement() {
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }

        var actionConfig = CapsuleActionConfig.default
        actionConfig.setEnabled(true, for: .explainKISS, in: .selection)

        var translatedSlots: [(PopupActionSlot, String)] = []
        var styledExplains: [(SmartPromptStyle, String)] = []
        var copiedTexts: [String] = []
        var openedURLs: [URL] = []

        let controller = TriggerIconController(
            pasteboard: pasteboard,
            suppressWindowOrdering: true,
            capsuleConfigProvider: { actionConfig },
            smartCapsuleConfigProvider: { .default },
            visualThemeProvider: { .radialWheel },
            urlOpener: { url in
                openedURLs.append(url)
                return true
            },
            onPasteboardWrite: { _ in }
        )
        defer { controller.dismissSilently() }

        controller.onActionRequested = { slot, text in translatedSlots.append((slot, text)) }
        controller.onStyledExplainRequested = { style, text in styledExplains.append((style, text)) }
        controller.onCopyAndDismissed = { text in copiedTexts.append(text) }

        let urlText = "https://github.com/zhuzhuyule/MoePeekPlus"
        controller.show(text: urlText, near: NSPoint(x: 420, y: 420), context: .selection)
        #expect(controller.isVisible)
        #expect(controller.viewModel.visualTheme == .radialWheel)
        // 5 fixed actions + 1 smart primary (打开链接) + 1 smartMore = 7 radial items -> 196x196 window
        #expect(controller.viewModel.radialItems.count == 7)
        #expect(controller.viewModel.expandedWindowSize == TriggerRadialWheelMetrics.windowSize(forItemCount: 7))

        // Expand & collapse transitions
        controller.triggerExpandForTesting()
        #expect(controller.viewModel.isExpanded)
        #expect(controller.testingPanelFrame?.size == TriggerRadialWheelMetrics.windowSize(forItemCount: 7))

        // Open "More" menu in radialWheel mode -> must sit cleanly beside the wheel without overlapping sectors
        controller.triggerOpenMoreMenuForTesting()
        #expect(controller.testingMoreMenuVisible)
        if let wheelFrame = controller.testingPanelFrame, let menuFrame = controller.testingMoreMenuFrame {
            let wheelVisual = wheelFrame.insetBy(
                dx: TriggerCapsuleMetrics.shadowPadding,
                dy: TriggerCapsuleMetrics.shadowPadding
            )
            let menuVisual = menuFrame.insetBy(dx: 4, dy: 4)
            #expect(!wheelVisual.intersects(menuVisual))
        } else {
            Issue.record("Expected both wheel frame and More menu frame to be computed in headless radial mode")
        }

        // Collapse returns cleanly to 42x42 collapsed ball
        controller.triggerCollapseForTesting()
        #expect(!controller.viewModel.isExpanded)
        #expect(!controller.testingMoreMenuVisible)
        #expect(controller.testingPanelFrame?.size == TriggerCapsuleMetrics.collapsedWindowSize)

        // Action callbacks: translate, explainKISS, copy, smartAction
        controller.triggerExpandForTesting()
        controller.triggerActionForTesting(.translate)
        #expect(translatedSlots.count == 1)
        #expect(translatedSlots.first?.0 == .translate)
        #expect(translatedSlots.first?.1 == urlText)

        controller.show(text: "Explain Raft consensus", near: NSPoint(x: 420, y: 420), context: .selection)
        controller.triggerExpandForTesting()
        controller.triggerStyledExplainForTesting(.kiss)
        #expect(styledExplains.count == 1)
        #expect(styledExplains.first?.0 == .kiss)

        controller.show(text: "Copy me in radial", near: NSPoint(x: 420, y: 420), context: .selection)
        controller.triggerCopyAndDismissForTesting()
        #expect(copiedTexts == ["Copy me in radial"])
        #expect(pasteboard.string(forType: .string) == "Copy me in radial")

        controller.show(text: urlText, near: NSPoint(x: 420, y: 420), context: .selection)
        if let primary = controller.viewModel.smartResolution.primary {
            controller.triggerSmartActionForTesting(primary)
        }
        #expect(openedURLs.count == 1)

        // Pure geometry test for More menu side placement in radialWheel mode:
        // prefers LEFT first (immediately beside top-left `.smartMore` wedge), falling back to RIGHT near left edge.
        let screen = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let menuSize = CGSize(width: 264, height: 240)
        let wheelSize = TriggerRadialWheelMetrics.windowSize(forItemCount: 6)

        // Centered wheel -> menu sits cleanly on the LEFT side with 6pt gap
        let centeredWheel = CGRect(x: 600, y: 350, width: wheelSize.width, height: wheelSize.height)
        let leftPreferredMenu = TriggerCapsuleGeometry.moreMenuFrame(
            anchorPanelFrame: centeredWheel,
            menuPanelSize: menuSize,
            visibleFrame: screen,
            theme: .radialWheel
        )
        let centeredWheelVisual = centeredWheel.insetBy(dx: TriggerCapsuleMetrics.shadowPadding, dy: TriggerCapsuleMetrics.shadowPadding)
        let leftPreferredVisual = leftPreferredMenu.insetBy(dx: 4, dy: 4)
        #expect(leftPreferredVisual.maxX <= centeredWheelVisual.minX - 6 + 0.01)
        #expect(!centeredWheelVisual.intersects(leftPreferredVisual))

        // Left-edge wheel -> left does not fit, so menu flips cleanly to the RIGHT side with 6pt gap
        let leftEdgeWheel = CGRect(x: 12, y: 350, width: wheelSize.width, height: wheelSize.height)
        let rightFallbackMenu = TriggerCapsuleGeometry.moreMenuFrame(
            anchorPanelFrame: leftEdgeWheel,
            menuPanelSize: menuSize,
            visibleFrame: screen,
            theme: .radialWheel
        )
        let leftEdgeVisual = leftEdgeWheel.insetBy(dx: TriggerCapsuleMetrics.shadowPadding, dy: TriggerCapsuleMetrics.shadowPadding)
        let rightFallbackVisual = rightFallbackMenu.insetBy(dx: 4, dy: 4)
        #expect(rightFallbackVisual.minX >= leftEdgeVisual.maxX + 6 - 0.01)
        #expect(!leftEdgeVisual.intersects(rightFallbackVisual))
    }

    @Test @MainActor func renderedHostingViewRadialWheelFittingSizesAcross1To10Items() {
        let allKinds = CapsuleActionKind.allCases
        let smartURLResolution = SmartTrailingResolver.resolve(
            for: "https://github.com/zhuzhuyule/MoePeekPlus",
            config: .default
        )

        // (fixedActionCount, includeSmartPrimaryAndMore, expectedRadialItemCount)
        let scenarios: [(Int, Bool, Int)] = [
            (1, false, 1),
            (4, false, 4),
            (4, true, 6),
            (6, true, 8),
            (8, true, 10),
        ]

        for (fixedCount, useSmart, expectedTotal) in scenarios {
            let items = allKinds.enumerated().map { idx, kind in
                CapsuleActionItem(kind: kind, isEnabled: idx < fixedCount)
            }
            let config = CapsuleActionConfig(selectionActions: items)
            let resolution = useSmart ? smartURLResolution : .empty

            let view = TriggerCapsuleView(
                isPreview: true,
                mode: .selection,
                config: config,
                smartResolution: resolution,
                visualTheme: .radialWheel
            )
            let expectedSize = TriggerRadialWheelMetrics.windowSize(forItemCount: expectedTotal)
            let hosting = NSHostingView(rootView: view)
            hosting.frame = NSRect(origin: .zero, size: expectedSize)
            hosting.layoutSubtreeIfNeeded()

            let fitting = hosting.fittingSize
            #expect(abs(fitting.width - expectedSize.width) < 1.0)
            #expect(abs(fitting.height - expectedSize.height) < 1.0)
        }
    }

    @Test @MainActor func settingsCustomizationViewRendersRadialWheelPreviewAtMinSizeWithoutMutatingFrame() {
        let originalTheme = Defaults[.triggerVisualTheme]
        defer { Defaults[.triggerVisualTheme] = originalTheme }

        Defaults[.triggerVisualTheme] = .radialWheel
        let hosting = NSHostingView(rootView: CapsuleCustomizationView())
        hosting.sizingOptions = []
        let expectedFrame = NSRect(origin: .zero, size: SettingsWindowSizing.minContentSize)
        hosting.frame = expectedFrame
        hosting.layoutSubtreeIfNeeded()
        #expect(hosting.frame.size == SettingsWindowSizing.minContentSize)
    }
}
