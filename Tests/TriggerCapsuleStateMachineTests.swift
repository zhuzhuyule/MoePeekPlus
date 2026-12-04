import AppKit
import ApplicationServices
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
    @Test func visualThemeAndShowLabelsDefaultsRoundTripCodableAndDefaults() throws {
        #expect(Defaults.Keys.triggerVisualTheme.defaultValue == .capsule)
        #expect(Defaults.Keys.radialWheelShowLabels.defaultValue == true)
        #expect(TriggerVisualTheme.allCases == [.capsule, .radialWheel])
        #expect(TriggerVisualTheme.capsule.title == "胶囊模式")
        #expect(TriggerVisualTheme.radialWheel.title == "转盘模式")
        #expect(!TriggerVisualTheme.capsule.iconSystemName.isEmpty)
        #expect(!TriggerVisualTheme.radialWheel.iconSystemName.isEmpty)

        // Codable round-trip
        let encoded = try JSONEncoder().encode(TriggerVisualTheme.radialWheel)
        let decoded = try JSONDecoder().decode(TriggerVisualTheme.self, from: encoded)
        #expect(decoded == .radialWheel)

        // Defaults persistence round-trip (restoring original values after test)
        let originalTheme = Defaults[.triggerVisualTheme]
        let originalShowLabels = Defaults[.radialWheelShowLabels]
        defer {
            Defaults[.triggerVisualTheme] = originalTheme
            Defaults[.radialWheelShowLabels] = originalShowLabels
        }
        Defaults[.triggerVisualTheme] = .radialWheel
        #expect(Defaults[.triggerVisualTheme] == .radialWheel)
        Defaults[.triggerVisualTheme] = .capsule
        #expect(Defaults[.triggerVisualTheme] == .capsule)

        Defaults[.radialWheelShowLabels] = false
        #expect(Defaults[.radialWheelShowLabels] == false)
        Defaults[.radialWheelShowLabels] = true
        #expect(Defaults[.radialWheelShowLabels] == true)
    }

    @Test func radialWheelMetricsAdaptAcrossItemCountsAndLabelToggle() {
        #expect(TriggerRadialWheelMetrics.centerHubRadius == 24)
        #expect(TriggerRadialWheelMetrics.innerRadius == 28)
        #expect(TriggerRadialWheelMetrics.visualPadding == 12)

        // showLabels == true: <= 8 items -> outer 92, visual 208x208, window 220x220, compact 90° pairing (50 / 67)
        for count in [1, 4, 5, 6, 7, 8] {
            #expect(TriggerRadialWheelMetrics.outerRadius(forItemCount: count, showLabels: true) == 92)
            #expect(abs(TriggerRadialWheelMetrics.iconRadius(forItemCount: count, showLabels: true) - 50.0) < 0.01)
            #expect(abs(TriggerRadialWheelMetrics.textRadius(forItemCount: count) - 67.0) < 0.01)
            #expect(TriggerRadialWheelMetrics.maxLabelWidth(forItemCount: count) == 34)
            #expect(TriggerRadialWheelMetrics.visualSize(forItemCount: count, showLabels: true) == CGSize(width: 208, height: 208))
            #expect(TriggerRadialWheelMetrics.windowSize(forItemCount: count, showLabels: true) == CGSize(width: 220, height: 220))
        }

        // Angle-aware pairing tightens top/bottom (Δr = 17pt) while cleanly expanding diagonals & horizontals
        let topIconR = TriggerRadialWheelMetrics.iconRadius(forItemCount: 8, showLabels: true, midDegrees: 90)
        let topTextR = TriggerRadialWheelMetrics.textRadius(forItemCount: 8, midDegrees: 90)
        let diagIconR = TriggerRadialWheelMetrics.iconRadius(forItemCount: 8, showLabels: true, midDegrees: 45)
        let diagTextR = TriggerRadialWheelMetrics.textRadius(forItemCount: 8, midDegrees: 45)
        let sideIconR = TriggerRadialWheelMetrics.iconRadius(forItemCount: 8, showLabels: true, midDegrees: 0)
        let sideTextR = TriggerRadialWheelMetrics.textRadius(forItemCount: 8, midDegrees: 0)
        #expect(abs((topTextR - topIconR) - 17.0) < 0.01)
        #expect(diagTextR - diagIconR > topTextR - topIconR)
        #expect(sideTextR - sideIconR > diagTextR - diagIconR)

        // showLabels == true: >= 9 items -> outer 100, visual 224x224, window 236x236
        for count in [9, 10] {
            #expect(TriggerRadialWheelMetrics.outerRadius(forItemCount: count, showLabels: true) == 100)
            #expect(abs(TriggerRadialWheelMetrics.iconRadius(forItemCount: count, showLabels: true) - 54.5) < 0.01)
            #expect(abs(TriggerRadialWheelMetrics.textRadius(forItemCount: count) - 71.5) < 0.01)
            #expect(TriggerRadialWheelMetrics.maxLabelWidth(forItemCount: count) == 32)
            #expect(TriggerRadialWheelMetrics.visualSize(forItemCount: count, showLabels: true) == CGSize(width: 224, height: 224))
            #expect(TriggerRadialWheelMetrics.windowSize(forItemCount: count, showLabels: true) == CGSize(width: 236, height: 236))
        }

        // showLabels == false (compact icon-only wheel unchanged)
        for count in [1, 4, 6, 8] {
            #expect(TriggerRadialWheelMetrics.outerRadius(forItemCount: count, showLabels: false) == 74)
            #expect(TriggerRadialWheelMetrics.iconRadius(forItemCount: count, showLabels: false) == 51)
            #expect(TriggerRadialWheelMetrics.iconRadius(forItemCount: count, showLabels: false, midDegrees: 0) == 51)
            #expect(TriggerRadialWheelMetrics.visualSize(forItemCount: count, showLabels: false) == CGSize(width: 172, height: 172))
            #expect(TriggerRadialWheelMetrics.windowSize(forItemCount: count, showLabels: false) == CGSize(width: 184, height: 184))
        }
        for count in [9, 10] {
            #expect(TriggerRadialWheelMetrics.outerRadius(forItemCount: count, showLabels: false) == 82)
            #expect(TriggerRadialWheelMetrics.iconRadius(forItemCount: count, showLabels: false) == 55)
            #expect(TriggerRadialWheelMetrics.iconRadius(forItemCount: count, showLabels: false, midDegrees: 0) == 55)
            #expect(TriggerRadialWheelMetrics.visualSize(forItemCount: count, showLabels: false) == CGSize(width: 188, height: 188))
            #expect(TriggerRadialWheelMetrics.windowSize(forItemCount: count, showLabels: false) == CGSize(width: 200, height: 200))
        }

        // Zero clipping invariant: outerRadius * 1.028 hover pop + floating shadow (radius 10, y 4) fits inside window half-width
        for showLabels in [true, false] {
            for count in 1...10 {
                let outer = TriggerRadialWheelMetrics.outerRadius(forItemCount: count, showLabels: showLabels)
                let windowHalf = TriggerRadialWheelMetrics.windowSize(forItemCount: count, showLabels: showLabels).width / 2
                let poppedRadius = outer * 1.028
                #expect(poppedRadius + 5.0 <= windowHalf)   // hover halo shadow fits
                #expect(outer + 10.0 + 4.0 <= windowHalf)   // ambient ring shadow (radius 10, y 4) fits
            }
        }
    }

    @Test func radialDualRingGeometricClearanceHoldsForAllAnglesAcross1Through10Items() {
        let center = CGPoint(x: 120, y: 120)
        let innerRadius = TriggerRadialWheelMetrics.innerRadius
        let gapWidth: CGFloat = 2.0
        let iconHalfW: CGFloat = 7.0   // 14x14pt icon box
        let iconHalfH: CGFloat = 7.0
        let labelHalfH: CGFloat = 6.0  // 12pt label height

        for count in 1...10 {
            let sweep = 360.0 / Double(count)
            let sectors = RadialSectorGeometry.sectors(count: count)
            let labelHalfW = TriggerRadialWheelMetrics.maxLabelWidth(forItemCount: count) / 2.0

            // 1. Labeled dual-ring mode (`showLabels == true`) with angle-aware compact pairing
            let outerLabeled = TriggerRadialWheelMetrics.outerRadius(forItemCount: count, showLabels: true)

            for sector in sectors {
                let iconR = TriggerRadialWheelMetrics.iconRadius(
                    forItemCount: count,
                    showLabels: true,
                    midDegrees: sector.midDegrees
                )
                let textR = TriggerRadialWheelMetrics.textRadius(
                    forItemCount: count,
                    midDegrees: sector.midDegrees
                )
                let iconPt = RadialSectorGeometry.labelPoint(center: center, midDegrees: sector.midDegrees, radius: iconR)
                let textPt = RadialSectorGeometry.labelPoint(center: center, midDegrees: sector.midDegrees, radius: textR)

                // Exact Euclidean separation between 14x14 icon box and maxLabelWidth x 12 label box is a tight ~4.0pt
                let dxSep = max(0, abs(textPt.x - iconPt.x) - (iconHalfW + labelHalfW))
                let dySep = max(0, abs(textPt.y - iconPt.y) - (iconHalfH + labelHalfH))
                #expect(dxSep > 0 || dySep > 0)
                let boxSeparation = hypot(dxSep, dySep)
                #expect(boxSeparation >= 3.9 && boxSeparation <= 4.1)

                // Even with a conservative 16x16 icon bounding box, separation stays >= 2.0pt with zero overlap
                let dxSepConservative = max(0, abs(textPt.x - iconPt.x) - (8.0 + labelHalfW))
                let dySepConservative = max(0, abs(textPt.y - iconPt.y) - (8.0 + labelHalfH))
                #expect(hypot(dxSepConservative, dySepConservative) >= 2.0)

                let boxes: [(CGPoint, CGFloat, CGFloat)] = [
                    (iconPt, iconHalfW, iconHalfH),
                    (textPt, labelHalfW, labelHalfH),
                ]
                for (pt, hw, hh) in boxes {
                    let corners = [
                        CGPoint(x: pt.x - hw, y: pt.y - hh),
                        CGPoint(x: pt.x + hw, y: pt.y - hh),
                        CGPoint(x: pt.x - hw, y: pt.y + hh),
                        CGPoint(x: pt.x + hw, y: pt.y + hh),
                    ]
                    for corner in corners {
                        let dx = corner.x - center.x
                        let dy = corner.y - center.y
                        let r = hypot(dx, dy)
                        #expect(r >= innerRadius + 1.5)
                        #expect(r <= outerLabeled - 1.5)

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

            // 2. Compact icon-only mode (`showLabels == false`)
            let outerCompact = TriggerRadialWheelMetrics.outerRadius(forItemCount: count, showLabels: false)
            let compactIconR = TriggerRadialWheelMetrics.iconRadius(forItemCount: count, showLabels: false)

            for sector in sectors {
                let iconPt = RadialSectorGeometry.labelPoint(center: center, midDegrees: sector.midDegrees, radius: compactIconR)
                let corners = [
                    CGPoint(x: iconPt.x - 8.0, y: iconPt.y - 8.0),
                    CGPoint(x: iconPt.x + 8.0, y: iconPt.y - 8.0),
                    CGPoint(x: iconPt.x - 8.0, y: iconPt.y + 8.0),
                    CGPoint(x: iconPt.x + 8.0, y: iconPt.y + 8.0),
                ]
                for corner in corners {
                    let dx = corner.x - center.x
                    let dy = corner.y - center.y
                    let r = hypot(dx, dy)
                    #expect(r >= innerRadius + 1.5)
                    #expect(r <= outerCompact - 1.5)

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

    @Test @MainActor func capsuleActionConfigBackwardCompatibleDecodingAndIndependentRadialPresets() throws {
        #expect(CapsuleActionConfig.maxRadialUserActions == 7)
        #expect(TriggerRadialWheelMetrics.maxRadialUserActions == 7)

        // Legacy JSON lacking radialSelectionActions / radialScreenshotActions
        let legacyJSON = """
        {
          "selectionActions": [
            { "kind": "translate", "isEnabled": true },
            { "kind": "copy", "isEnabled": true }
          ],
          "screenshotActions": [
            { "kind": "pureOCR", "isEnabled": true }
          ]
        }
        """

        let decoded = try JSONDecoder().decode(CapsuleActionConfig.self, from: Data(legacyJSON.utf8))

        // Capsule theme actions preserved verbatim (100% untouched)
        #expect(decoded.enabledKinds(for: .selection, theme: .capsule) == [.translate, .copy])
        #expect(decoded.enabledKinds(for: .screenshot, theme: .capsule) == [.pureOCR])

        // V5 Radial wheel defaults: max 7 user slots starting with .translate -> .explainKISS
        // (+ 1 fixed trailing adaptive-sweep Smart/More sector = exact 8-direction wheel).
        #expect(
            decoded.enabledKinds(for: .selection, theme: .radialWheel)
                == [.translate, .explainKISS, .ask, .copy, .search, .explainELI5, .pureOCR]
        )
        #expect(
            decoded.enabledKinds(for: .screenshot, theme: .radialWheel)
                == [.translate, .explainKISS, .pureOCR, .ask, .copy, .search, .explainELI5]
        )
        #expect(!decoded.isEnabled(.explain, in: .selection, theme: .radialWheel))
        #expect(!decoded.isEnabled(.explain, in: .screenshot, theme: .radialWheel))

        // Max-7 radial invariant: cannot enable an 8th user slot when 7 are already enabled
        #expect(!decoded.canEnable(.explain, in: .selection, theme: .radialWheel))
        #expect(decoded.canEnable(.translate, in: .selection, theme: .radialWheel)) // already enabled

        var capped = decoded
        let rejected8th = capped.setEnabled(true, for: .explain, in: .selection, theme: .radialWheel)
        let rejectedToggle = capped.toggle(.explain, in: .selection, theme: .radialWheel)
        #expect(!rejected8th)
        #expect(!rejectedToggle)
        #expect(capped.enabledKinds(for: .selection, theme: .radialWheel).count == 7)

        // Disabling 1 radial action allows enabling another (up to 7)
        let disabledOCR = capped.setEnabled(false, for: .pureOCR, in: .selection, theme: .radialWheel)
        #expect(disabledOCR)
        #expect(capped.canEnable(.explain, in: .selection, theme: .radialWheel) == true)
        let enabledExplain = capped.setEnabled(true, for: .explain, in: .selection, theme: .radialWheel)
        #expect(enabledExplain)
        #expect(capped.enabledKinds(for: .selection, theme: .radialWheel).count == 7)
        #expect(capped.canEnable(.pureOCR, in: .selection, theme: .radialWheel) == false)

        // Legacy saved 8-item radial JSON is cleanly capped to 7 enabled on decode
        let legacy8RadialJSON = """
        {
          "selectionActions": [
            { "kind": "translate", "isEnabled": true },
            { "kind": "explain", "isEnabled": true },
            { "kind": "explainELI5", "isEnabled": true },
            { "kind": "explainKISS", "isEnabled": true },
            { "kind": "ask", "isEnabled": true },
            { "kind": "copy", "isEnabled": true },
            { "kind": "search", "isEnabled": true },
            { "kind": "pureOCR", "isEnabled": true }
          ],
          "screenshotActions": [
            { "kind": "translate", "isEnabled": true }
          ],
          "radialSelectionActions": [
            { "kind": "explainKISS", "isEnabled": true },
            { "kind": "ask", "isEnabled": true },
            { "kind": "copy", "isEnabled": true },
            { "kind": "search", "isEnabled": true },
            { "kind": "explainELI5", "isEnabled": true },
            { "kind": "explain", "isEnabled": true },
            { "kind": "pureOCR", "isEnabled": true },
            { "kind": "translate", "isEnabled": true }
          ]
        }
        """
        let decodedLegacy8 = try JSONDecoder().decode(CapsuleActionConfig.self, from: Data(legacy8RadialJSON.utf8))
        // Capsule theme allows all 8 without radial cap
        #expect(decodedLegacy8.enabledKinds(for: .selection, theme: .capsule).count == 8)
        // Radial theme strictly caps to first 7 enabled
        #expect(
            decodedLegacy8.enabledKinds(for: .selection, theme: .radialWheel)
                == [.explainKISS, .ask, .copy, .search, .explainELI5, .explain, .pureOCR]
        )

        // V5 ViewModel: ALWAYS 7 user actions + 1 fixed trailing merged Smart/More sector = 8 sectors total
        let vm = TriggerCapsuleViewModel()
        vm.context = .selection
        vm.visualTheme = .radialWheel
        vm.actionConfig = decoded

        // Plain text (primary == nil): merged trailing sector displays "更多" with "ellipsis" icon
        let plainRes = SmartTrailingResolver.resolve(for: "Hello MoePeekPlus", config: .default)
        vm.smartResolution = plainRes
        #expect(vm.actions.count == 7)
        #expect(vm.radialItems.count == 8)
        #expect(vm.radialItems.first == .action(.slot(.translate)))
        #expect(vm.radialItems.last?.isSmartSlot == true)
        #expect(vm.radialItems.last?.hasContextualSmartPrimary == false)
        #expect(vm.radialItems.last?.shortTitle == "更多")
        #expect(vm.radialItems.last?.iconSystemName == "ellipsis")
        #expect(vm.radialItems.last?.smartPrimaryAction == nil)
        #expect(vm.radialItems.last?.smartMoreCount == plainRes.moreItems.count)
        #expect(vm.radialHubLeftAction.title == "翻译")
        #expect(vm.radialHubLeftAction.iconSystemName == "character.bubble")
        #expect(vm.radialHubRightAction.title == "智能 · 更多")
        #expect(vm.radialHubRightAction.iconSystemName == "sparkles")

        // URL (primary != nil): merged trailing sector maps to primary.title + primary.iconSystemName
        let urlRes = SmartTrailingResolver.resolve(for: "https://github.com/zhuzhuyule/MoePeekPlus", config: .default)
        vm.smartResolution = urlRes
        #expect(urlRes.primary != nil)
        #expect(vm.radialItems.count == 8)
        #expect(vm.radialItems.last?.isSmartSlot == true)
        #expect(vm.radialItems.last?.hasContextualSmartPrimary == true)
        #expect(vm.radialItems.last?.shortTitle == urlRes.primary?.title)
        #expect(vm.radialItems.last?.iconSystemName == urlRes.primary?.iconSystemName)
        #expect(vm.radialItems.last?.smartPrimaryAction == urlRes.primary)
        #expect(vm.radialHubRightAction.isContextualSmart == true)
        #expect(vm.radialHubRightAction.title == urlRes.primary?.title)
        #expect(vm.radialHubRightAction.subtitle == "更多选项")

        // Color (primary != nil with swatch)
        let colorRes = SmartTrailingResolver.resolve(for: "#1D4ED8", config: .default)
        vm.smartResolution = colorRes
        #expect(colorRes.primary?.swatch != nil)
        #expect(vm.radialItems.count == 8)
        #expect(vm.radialItems.last?.swatch == colorRes.primary?.swatch)
        #expect(vm.radialHubRightAction.swatch == colorRes.primary?.swatch)
        #expect(vm.radialHubRightAction.isContextualSmart == true)

        // FX / Price (primary != nil, long title): adaptive sweep widens trailing Smart sector dynamically
        let fxRes = SmartTrailingResolver.resolve(for: "$29.99", config: .default)
        vm.smartResolution = fxRes
        #expect(fxRes.primary != nil)
        #expect(vm.radialItems.count == 8)
        #expect(vm.radialItems.last?.shortTitle == fxRes.primary?.title)
        #expect(vm.radialSectors.last?.sweepDegrees ?? 0 > vm.radialSectors.first?.sweepDegrees ?? 0)

        // Theme-isolated mutations & Codable round-trip
        var mutated = decoded
        let didDisableOCR = mutated.setEnabled(false, for: .pureOCR, in: .selection, theme: .radialWheel)
        #expect(didDisableOCR)
        mutated.move(in: .selection, theme: .radialWheel, fromOffsets: IndexSet(integer: 1), toOffset: 0)
        #expect(mutated.enabledKinds(for: .selection, theme: .radialWheel).first == .explainKISS)
        #expect(mutated.enabledKinds(for: .selection, theme: .capsule) == [.translate, .copy])

        let reencoded = try JSONEncoder().encode(mutated)
        let redecoded = try JSONDecoder().decode(CapsuleActionConfig.self, from: reencoded)
        #expect(redecoded == mutated)

        // Reset only radial selection leaves capsule selection untouched
        mutated.reset(mode: .selection, theme: .radialWheel)
        #expect(mutated.enabledKinds(for: .selection, theme: .radialWheel).first == .translate)
        #expect(mutated.enabledKinds(for: .selection, theme: .capsule) == [.translate, .copy])
    }

    @Test @MainActor func radialCenterOrbHoverAndReturnToCenterSemantics() {
        let vm = TriggerCapsuleViewModel()
        vm.context = .selection
        vm.visualTheme = .radialWheel
        vm.actionConfig = .default
        vm.smartResolution = SmartTrailingResolver.resolve(for: "$29.99", config: .default)

        // 1. Idle outside wheel -> defaults to direct "翻译" (character.bubble, subtitle: nil)
        let defaultTranslate = RadialHubReadout.action(
            title: "翻译",
            subtitle: nil,
            iconSystemName: "character.bubble",
            swatch: nil,
            isSmartAccent: false
        )
        #expect(vm.radialHubReadout(hoveredHit: .outside, pressState: .idle) == defaultTranslate)
        #expect(vm.radialHubReadout(hoveredHit: .sector(99), pressState: .idle) == defaultTranslate)

        // 2. Hover center hub -> always displays "翻译" (character.bubble)
        let centerHover = vm.radialHubReadout(hoveredHit: .centerHub, pressState: .idle)
        #expect(centerHover == defaultTranslate)

        // 3. Move to outer user sector (index 1 = KISS) -> displays sector's icon + title
        let sector1 = vm.radialItems[1]
        let sector1Hover = vm.radialHubReadout(hoveredHit: .sector(1), pressState: .idle)
        #expect(
            sector1Hover == .action(
                title: sector1.hubTitle,
                subtitle: nil,
                iconSystemName: sector1.iconSystemName,
                swatch: nil,
                isSmartAccent: false
            )
        )

        // 4. Move to trailing Smart sector (index 7 = "≈ ¥...") -> displays Smart title with smart accent
        let smartItem = vm.radialItems[7]
        let smartHover = vm.radialHubReadout(hoveredHit: .sector(7), pressState: .idle)
        #expect(
            smartHover == .action(
                title: smartItem.hubTitle,
                subtitle: nil,
                iconSystemName: smartItem.iconSystemName,
                swatch: smartItem.swatch,
                isSmartAccent: true
            )
        )

        // 5. Return from outer sector back to center hub -> restores "翻译" cleanly!
        #expect(vm.radialHubReadout(hoveredHit: .centerHub, pressState: .idle) == centerHover)

        // 6. Holding center / sector / right-smart + drag-away cancel
        #expect(
            vm.radialHubReadout(hoveredHit: .centerHub, pressState: .holdingCenterLeft(inside: true))
                == .action(title: "翻译", subtitle: "立即翻译", iconSystemName: "character.bubble", swatch: nil, isSmartAccent: false)
        )
        #expect(vm.radialHubReadout(hoveredHit: .sector(0), pressState: .holdingCenterLeft(inside: false)) == .cancel)
        #expect(
            vm.radialHubReadout(hoveredHit: .centerHub, pressState: .holdingRightSmart(inside: true))
                == .action(
                    title: smartItem.hubTitle,
                    subtitle: "更多选项",
                    iconSystemName: smartItem.iconSystemName,
                    swatch: smartItem.swatch,
                    isSmartAccent: true
                )
        )
        #expect(vm.radialHubReadout(hoveredHit: .outside, pressState: .holdingRightSmart(inside: false)) == .cancel)
        #expect(
            vm.radialHubReadout(hoveredHit: .sector(1), pressState: .holdingSector(index: 1, inside: true))
                == .action(
                    title: sector1.hubTitle,
                    subtitle: sector1.hubSubtitle,
                    iconSystemName: sector1.iconSystemName,
                    swatch: nil,
                    isSmartAccent: false
                )
        )
        #expect(vm.radialHubReadout(hoveredHit: .sector(2), pressState: .holdingSector(index: 1, inside: false)) == .cancel)
    }

    @Test func adaptiveVariableSweepGeometryAndHitTestingZeroDriftAcross1Through7UserSlots() {
        let center = CGPoint(x: 120, y: 120)
        let innerRadius = TriggerRadialWheelMetrics.innerRadius
        let hubRadius = TriggerRadialWheelMetrics.centerHubRadius

        // 1. Smart sector weight curve monotonicity & exact bounds
        let wShort = TriggerRadialWheelMetrics.smartSectorWeight(forTitle: "更多")
        let wMedium = TriggerRadialWheelMetrics.smartSectorWeight(forTitle: "打开链接")
        let wLongFX = TriggerRadialWheelMetrics.smartSectorWeight(forTitle: "≈ ¥217.43")
        let wLongTS = TriggerRadialWheelMetrics.smartSectorWeight(forTitle: "06-01 12:30")
        let wExtreme = TriggerRadialWheelMetrics.smartSectorWeight(forTitle: "≈ ¥999,999,999.99")
        #expect(abs(wShort - 1.0) < 0.0001)
        #expect(wMedium >= 1.18 && wMedium <= 1.45)
        #expect(wLongFX > wMedium && wLongFX <= 1.85)
        #expect(wLongTS >= wLongFX && wLongTS <= 1.85)
        #expect(abs(wExtreme - 1.85) < 0.0001)

        // 2. Across N = 1...7 user slots (2...8 total sectors) and short/medium/long Smart titles:
        //    exact 360° closure, sector 0 strictly at +90° bottom,
        //    and 0° drift variable-sweep hit testing across every boundary.
        let sampleTitles = ["更多", "= 1088", "打开链接", "#1D4ED8", "≈ 25.4 cm", "≈ ¥217.43", "06-01 12:30"]
        for userCount in 1...CapsuleActionConfig.maxRadialUserActions {
            let totalCount = userCount + 1
            let outerRadius = TriggerRadialWheelMetrics.outerRadius(forItemCount: totalCount, showLabels: true)
            let midRadius = (innerRadius + outerRadius) / 2.0

            var smartSweepByTitle: [String: Double] = [:]

            for title in sampleTitles {
                let smartWeight = TriggerRadialWheelMetrics.smartSectorWeight(forTitle: title)
                let weights = Array(repeating: 1.0, count: userCount) + [smartWeight]
                let sectors = RadialSectorGeometry.sectors(for: weights)
                #expect(sectors.count == totalCount)

                // Sector 0 strictly centered at +90° (6 o'clock straight bottom)
                #expect(abs(sectors[0].midDegrees - 90.0) < 0.0001)

                // Exact 360° full-ring closure and seamless adjacency
                let sumSweeps = sectors.reduce(0.0) { $0 + $1.sweepDegrees }
                #expect(abs(sumSweeps - 360.0) < 0.0001)
                for idx in 1..<sectors.count {
                    #expect(abs(sectors[idx].startDegrees - sectors[idx - 1].endDegrees) < 0.0001)
                }

                // At N = 7 with short "更多" (weight 1.0), forms exact 8-direction 45° orthogonal compass wheel
                if userCount == 7 && title == "更多" {
                    for sector in sectors {
                        #expect(abs(sector.sweepDegrees - 45.0) < 0.0001)
                    }
                }
                smartSweepByTitle[title] = sectors.last?.sweepDegrees

                // Variable-sweep hitTest hits every sector interior (start+0.4°, mid, end-0.4°) with 0° drift
                for sector in sectors {
                    for probeDeg in [sector.startDegrees + 0.4, sector.midDegrees, sector.endDegrees - 0.4] {
                        let pt = RadialSectorGeometry.labelPoint(center: center, midDegrees: probeDeg, radius: midRadius)
                        let hit = RadialSectorGeometry.hitTest(
                            point: pt,
                            center: center,
                            sectors: sectors,
                            innerRadius: innerRadius,
                            outerRadius: outerRadius,
                            centerHubRadius: hubRadius
                        )
                        #expect(hit == .sector(sector.index))
                    }
                }

                // Center hub and exact unified outerRadius + 4.0 boundary
                #expect(
                    RadialSectorGeometry.hitTest(
                        point: center,
                        center: center,
                        sectors: sectors,
                        innerRadius: innerRadius,
                        outerRadius: outerRadius,
                        centerHubRadius: hubRadius
                    ) == .centerHub
                )
                #expect(
                    RadialSectorGeometry.hitTest(
                        point: CGPoint(x: center.x, y: center.y + outerRadius + TriggerRadialWheelMetrics.hitOuterMargin - 0.1),
                        center: center,
                        sectors: sectors,
                        innerRadius: innerRadius,
                        outerRadius: outerRadius,
                        centerHubRadius: hubRadius
                    ) == .sector(0)
                )
                #expect(
                    RadialSectorGeometry.hitTest(
                        point: CGPoint(x: center.x, y: center.y + outerRadius + TriggerRadialWheelMetrics.hitOuterMargin + 0.2),
                        center: center,
                        sectors: sectors,
                        innerRadius: innerRadius,
                        outerRadius: outerRadius,
                        centerHubRadius: hubRadius
                    ) == .outside
                )
            }

            // Smart sector widens dynamically for longer titles
            let shortSweep = smartSweepByTitle["更多"] ?? 0
            let mediumSweep = smartSweepByTitle["打开链接"] ?? 0
            let longSweep = smartSweepByTitle["≈ ¥217.43"] ?? 0
            #expect(mediumSweep > shortSweep)
            #expect(longSweep > mediumSweep)
        }
    }

    @Test func radialDualRingAndWidenedSmartSectorClearanceAcross1Through7UserSlots() {
        let center = CGPoint(x: 120, y: 120)
        let innerRadius = TriggerRadialWheelMetrics.innerRadius
        let gapWidth: CGFloat = 2.0
        let iconHalfW: CGFloat = 7.0
        let iconHalfH: CGFloat = 7.0
        let labelHalfH: CGFloat = 6.0
        let dotRadius = TriggerRadialWheelMetrics.smartIndicatorDotRadius
        let smartTitles = ["更多", "智能", "打开链接", "#1D4ED8", "≈ ¥217.43", "06-01 12:30"]

        func pointToBoxDistance(
            point: CGPoint,
            boxCenter: CGPoint,
            halfW: CGFloat,
            halfH: CGFloat
        ) -> CGFloat {
            let dx = max(0, abs(point.x - boxCenter.x) - halfW)
            let dy = max(0, abs(point.y - boxCenter.y) - halfH)
            return hypot(dx, dy)
        }

        for userCount in 1...CapsuleActionConfig.maxRadialUserActions {
            let totalCount = userCount + 1
            let regularLabelHalfW = TriggerRadialWheelMetrics.maxLabelWidth(forItemCount: totalCount) / 2.0

            for showLabels in [true, false] {
                let outerRadius = TriggerRadialWheelMetrics.outerRadius(forItemCount: totalCount, showLabels: showLabels)

                for title in smartTitles {
                    let smartWeight = TriggerRadialWheelMetrics.smartSectorWeight(forTitle: title)
                    let weights = Array(repeating: 1.0, count: userCount) + [smartWeight]
                    let sectors = RadialSectorGeometry.sectors(for: weights)

                    for (idx, sector) in sectors.enumerated() {
                        let isSmart = (idx == userCount)
                        let boxes: [(CGPoint, CGFloat, CGFloat)]

                        if isSmart {
                            let layout = TriggerRadialWheelMetrics.smartSectorContentLayout(
                                center: center,
                                sector: sector,
                                itemCount: totalCount,
                                showLabels: showLabels,
                                innerRadius: innerRadius,
                                outerRadius: outerRadius
                            )
                            let dotPt = layout.indicatorDotPoint
                            let dotDx = dotPt.x - center.x
                            let dotDy = dotPt.y - center.y
                            let dotR = hypot(dotDx, dotDy)
                            // Indicator dot strictly clears innerRadius, outerRadius, and both angular sector walls
                            #expect(dotR >= innerRadius + dotRadius)
                            #expect(dotR <= outerRadius - dotRadius)
                            let dotAngleDeg = atan2(Double(dotDy), Double(dotDx)) * 180.0 / .pi
                            var dotDiff = (dotAngleDeg - sector.midDegrees).truncatingRemainder(dividingBy: 360.0)
                            if dotDiff > 180.0 { dotDiff -= 360.0 }
                            if dotDiff < -180.0 { dotDiff += 360.0 }
                            let dotWallMarginDeg = asin(min(0.99, Double((gapWidth / 2.0 + dotRadius) / dotR))) * 180.0 / .pi
                            #expect(abs(dotDiff) < sector.sweepDegrees / 2.0 - dotWallMarginDeg)

                            if showLabels {
                                let textPt = layout.textPoint ?? center
                                #expect(layout.maxLabelWidth >= TriggerRadialWheelMetrics.maxLabelWidth(forItemCount: totalCount))
                                #expect(layout.maxLabelWidth <= 84.0)
                                let dxSep = max(0, abs(textPt.x - layout.iconPoint.x) - (iconHalfW + layout.maxLabelWidth / 2.0))
                                let dySep = max(0, abs(textPt.y - layout.iconPoint.y) - (iconHalfH + labelHalfH))
                                #expect(hypot(dxSep, dySep) >= 3.9)

                                // Indicator dot strictly clears iconBox (>= 1pt breathing room) & textBox (>= 2pt breathing room)
                                #expect(
                                    pointToBoxDistance(
                                        point: dotPt,
                                        boxCenter: layout.iconPoint,
                                        halfW: iconHalfW,
                                        halfH: iconHalfH
                                    ) >= dotRadius + 1.0
                                )
                                #expect(
                                    pointToBoxDistance(
                                        point: dotPt,
                                        boxCenter: textPt,
                                        halfW: layout.maxLabelWidth / 2.0,
                                        halfH: labelHalfH
                                    ) >= dotRadius + 2.0
                                )

                                boxes = [
                                    (layout.iconPoint, iconHalfW, iconHalfH),
                                    (textPt, layout.maxLabelWidth / 2.0, labelHalfH),
                                ]
                            } else {
                                #expect(layout.textPoint == nil)
                                #expect(
                                    pointToBoxDistance(
                                        point: dotPt,
                                        boxCenter: layout.iconPoint,
                                        halfW: 8.0,
                                        halfH: 8.0
                                    ) >= dotRadius + 1.0
                                )
                                boxes = [(layout.iconPoint, 8.0, 8.0)]
                            }
                        } else if showLabels {
                            let iconR = TriggerRadialWheelMetrics.iconRadius(
                                forItemCount: totalCount,
                                showLabels: true,
                                midDegrees: sector.midDegrees
                            )
                            let textR = TriggerRadialWheelMetrics.textRadius(
                                forItemCount: totalCount,
                                midDegrees: sector.midDegrees
                            )
                            let iconPt = RadialSectorGeometry.labelPoint(center: center, midDegrees: sector.midDegrees, radius: iconR)
                            let textPt = RadialSectorGeometry.labelPoint(center: center, midDegrees: sector.midDegrees, radius: textR)
                            let dxSep = max(0, abs(textPt.x - iconPt.x) - (iconHalfW + regularLabelHalfW))
                            let dySep = max(0, abs(textPt.y - iconPt.y) - (iconHalfH + labelHalfH))
                            #expect(hypot(dxSep, dySep) >= 3.9)
                            boxes = [
                                (iconPt, iconHalfW, iconHalfH),
                                (textPt, regularLabelHalfW, labelHalfH),
                            ]
                        } else {
                            let iconR = TriggerRadialWheelMetrics.iconRadius(forItemCount: totalCount, showLabels: false)
                            let iconPt = RadialSectorGeometry.labelPoint(center: center, midDegrees: sector.midDegrees, radius: iconR)
                            boxes = [(iconPt, 8.0, 8.0)]
                        }

                        for (pt, hw, hh) in boxes {
                            // Exact concave inner-ring clearance via closest point on rectangle to center
                            let relX = pt.x - center.x
                            let relY = pt.y - center.y
                            let nearestX = max(relX - hw, min(0.0, relX + hw))
                            let nearestY = max(relY - hh, min(0.0, relY + hh))
                            #expect(hypot(nearestX, nearestY) >= innerRadius + 1.5)

                            let corners = [
                                CGPoint(x: pt.x - hw, y: pt.y - hh),
                                CGPoint(x: pt.x + hw, y: pt.y - hh),
                                CGPoint(x: pt.x - hw, y: pt.y + hh),
                                CGPoint(x: pt.x + hw, y: pt.y + hh),
                            ]
                            for corner in corners {
                                let dx = corner.x - center.x
                                let dy = corner.y - center.y
                                let r = hypot(dx, dy)
                                #expect(r >= innerRadius + 1.5)
                                #expect(r <= outerRadius - 1.5)

                                let angleDeg = atan2(Double(dy), Double(dx)) * 180.0 / .pi
                                var diff = (angleDeg - sector.midDegrees).truncatingRemainder(dividingBy: 360.0)
                                if diff > 180.0 { diff -= 360.0 }
                                if diff < -180.0 { diff += 360.0 }
                                let halfGapDeg = asin(Double((gapWidth / 2.0) / r)) * 180.0 / .pi
                                #expect(abs(diff) < sector.sweepDegrees / 2.0 - halfGapDeg)
                            }
                        }
                    }
                }
            }
        }

        // Verify widened Smart sector at N=7 yields noticeably wider label budget for "≈ ¥217.43" vs "更多"
        let shortSectors = RadialSectorGeometry.sectors(
            for: Array(repeating: 1.0, count: 7) + [TriggerRadialWheelMetrics.smartSectorWeight(forTitle: "更多")]
        )
        let longSectors = RadialSectorGeometry.sectors(
            for: Array(repeating: 1.0, count: 7) + [TriggerRadialWheelMetrics.smartSectorWeight(forTitle: "≈ ¥217.43")]
        )
        let shortSmartW = TriggerRadialWheelMetrics.smartSectorLabelWidth(for: shortSectors[7], itemCount: 8)
        let longSmartW = TriggerRadialWheelMetrics.smartSectorLabelWidth(for: longSectors[7], itemCount: 8)
        #expect(longSmartW > shortSmartW + 15.0)
    }

    @Test func annularSectorShapeProducesClosedFiniteNonEmptyPathsForCount2_3_10() {
        let innerRadius = TriggerRadialWheelMetrics.innerRadius
        for count in [1, 2, 3, 4, 5, 6, 8, 10] {
            let outerRadius = TriggerRadialWheelMetrics.outerRadius(forItemCount: count, showLabels: true)
            let visualSize = TriggerRadialWheelMetrics.visualSize(forItemCount: count, showLabels: true)
            let bounds = CGRect(origin: .zero, size: visualSize)
            let sectors = RadialSectorGeometry.sectors(count: count)
            #expect(sectors.count == count)

            let ringPath = AnnularRingShape(innerRadius: innerRadius, outerRadius: outerRadius).path(in: bounds)
            #expect(!ringPath.isEmpty)
            let ringRect = ringPath.boundingRect
            #expect(ringRect.origin.x.isFinite && ringRect.origin.y.isFinite)
            #expect(ringRect.width > 0 && ringRect.height > 0)
            #expect(ringRect.minX >= bounds.minX - 0.5 && ringRect.maxX <= bounds.maxX + 0.5)
            #expect(ringRect.minY >= bounds.minY - 0.5 && ringRect.maxY <= bounds.maxY + 0.5)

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

    @Test @MainActor func dualActionRadialCenterHubLeftClickTranslatesAndRightClickTriggersSmartMode() {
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

        // 3. Controller in radialWheel mode:
        //    - Left-click center hub -> direct Translate via onActionRequested(.translate, text), NOT onPrimaryClickRequested
        //    - Right-click center hub with URL smartPrimary -> directly opens URL via onSmartURLOpened (zero dragging!)
        //    - Right-click center hub with Color smartPrimary -> directly copies color & fires onSmartToast!
        //    - Right-click center hub on plain text (smartPrimary == nil) -> falls back to Smart Mode via onPrimaryClickRequested
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }

        var directActions: [(PopupActionSlot, String)] = []
        var smartPrimaryTexts: [String] = []
        var smartModeTexts: [String] = []
        var openedSmartURLs: [URL] = []
        var smartToasts: [String] = []
        let controller = TriggerIconController(
            pasteboard: pasteboard,
            suppressWindowOrdering: true,
            capsuleConfigProvider: { .default },
            smartCapsuleConfigProvider: { .default },
            visualThemeProvider: { .radialWheel },
            radialShowLabelsProvider: { true },
            urlOpener: { _ in true },
            onPasteboardWrite: { _ in }
        )
        defer { controller.dismissSilently() }
        controller.onActionRequested = { slot, text in directActions.append((slot, text)) }
        controller.onPrimaryClickRequested = { text in smartPrimaryTexts.append(text) }
        controller.onSmartModeRequested = { text in smartModeTexts.append(text) }
        controller.onSmartURLOpened = { url in openedSmartURLs.append(url) }
        controller.onSmartToast = { toast in smartToasts.append(toast) }

        // Left-click hub -> Direct Translate
        controller.show(text: "Direct translate hub", near: NSPoint(x: 420, y: 420), context: .selection)
        controller.triggerExpandForTesting()
        #expect(controller.viewModel.isExpanded)

        controller.triggerRadialHubLeftClickForTesting()
        #expect(directActions.count == 1)
        #expect(directActions.first?.0 == .translate)
        #expect(directActions.first?.1 == "Direct translate hub")
        #expect(smartPrimaryTexts.isEmpty)
        #expect(!controller.isVisible)
        #expect(!controller.viewModel.isExpanded)

        // Right-click on URL -> V5 jumps focus to trailing Smart/More sector and opens click-locked SmartMoreMenuView
        // with `primary` prepended as top highlighted entry (#1, zero duplicates), actionable via Enter / 1!
        let urlText = "https://github.com/zhuzhuyule/MoePeekPlus"
        controller.show(text: urlText, near: NSPoint(x: 420, y: 420), context: .selection)
        let urlPrimary = controller.viewModel.smartResolution.primary
        #expect(urlPrimary != nil)
        controller.triggerExpandForTesting()
        controller.triggerRadialHubRightClickForTesting()
        #expect(controller.isVisible)
        #expect(controller.viewModel.isExpanded)
        #expect(controller.viewModel.isRadialSmartFocused == true)
        #expect(controller.testingMoreMenuVisible == true)
        #expect(controller.testingMoreMenuHighlightedIndex == 0)
        #expect(controller.testingMoreMenuItems.first == urlPrimary)
        #expect(controller.testingMoreMenuItems.count <= SmartTrailingResolver.maxMoreItems)
        #expect(Set(controller.testingMoreMenuItems.map(\.id)).count == controller.testingMoreMenuItems.count)
        #expect(Set(controller.testingMoreMenuItems.map(\.operation)).count == controller.testingMoreMenuItems.count)
        // Pressing Enter executes top highlighted #1 entry (the URL primary action!)
        #expect(controller.triggerMoreMenuKeyForTesting(keyCode: 36))
        #expect(openedSmartURLs.count == 1)
        #expect(openedSmartURLs.first?.absoluteString == urlText)
        #expect(smartPrimaryTexts.isEmpty)
        #expect(!controller.isVisible)
        #expect(!controller.viewModel.isRadialSmartFocused)

        // Right-click on Hex Color -> jumps to Smart/More sector + opens menu with color primary at #1; pressing '1' executes it
        controller.show(text: "#1D4ED8", near: NSPoint(x: 420, y: 420), context: .selection)
        let colorPrimary = controller.viewModel.smartResolution.primary
        #expect(colorPrimary?.swatch != nil)
        controller.triggerExpandForTesting()
        controller.triggerRadialHubRightClickForTesting()
        #expect(controller.viewModel.isRadialSmartFocused == true)
        #expect(controller.testingMoreMenuVisible == true)
        #expect(controller.testingMoreMenuItems.first == colorPrimary)
        #expect(controller.triggerMoreMenuKeyForTesting(keyCode: 18, characters: "1"))
        #expect(!smartToasts.isEmpty)
        #expect(smartPrimaryTexts.isEmpty)
        #expect(!controller.isVisible)

        // Right-click on plain text (smartPrimary == nil) -> prepends SmartIntentAction (#1, .runSmartMode)
        controller.show(text: "Smart mode hub", near: NSPoint(x: 420, y: 420), context: .selection)
        #expect(controller.viewModel.smartResolution.primary == nil)
        #expect(controller.viewModel.smartIntentAction?.operation == .runSmartMode)
        #expect(!controller.viewModel.smartResolution.moreItems.isEmpty)
        controller.triggerExpandForTesting()
        #expect(controller.viewModel.isExpanded)

        controller.triggerRadialHubRightClickForTesting()
        #expect(controller.viewModel.isRadialSmartFocused == true)
        #expect(controller.testingMoreMenuVisible == true)
        #expect(controller.testingMoreMenuHighlightedIndex == 0)
        #expect(controller.testingMoreMenuItems.first == controller.viewModel.smartIntentAction)
        #expect(controller.testingMoreMenuItems.count <= SmartTrailingResolver.maxMoreItems)
        // Escape closes menu cleanly and clears Smart focus
        #expect(controller.triggerMoreMenuKeyForTesting(keyCode: 53))
        #expect(!controller.testingMoreMenuVisible)
        #expect(!controller.viewModel.isRadialSmartFocused)
        // Re-open and press Enter to trigger onSmartModeRequested
        controller.triggerRadialHubRightClickForTesting()
        #expect(controller.triggerMoreMenuKeyForTesting(keyCode: 36))
        #expect(smartModeTexts == ["Smart mode hub"])
        #expect(directActions.count == 1)
    }

    @Test @MainActor func radialWheelInteractiveNSViewUnifiedHoldPreviewDragCancelAndSmartRightClick() async throws {
        let visualSize = TriggerRadialWheelMetrics.visualSize(forItemCount: 8, showLabels: true) // 208x208
        let outerRadius = TriggerRadialWheelMetrics.outerRadius(forItemCount: 8, showLabels: true) // 92
        let innerRadius = TriggerRadialWheelMetrics.innerRadius // 28
        let hubRadius = TriggerRadialWheelMetrics.centerHubRadius // 24
        let smartWeight = TriggerRadialWheelMetrics.smartSectorWeight(forTitle: "≈ ¥217.43")
        let sectors = RadialSectorGeometry.sectors(for: Array(repeating: 1.0, count: 7) + [smartWeight])

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 320, height: 320),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        let origin = NSPoint(x: 40, y: 40)
        let wheelView = RadialWheelInteractiveNSView(frame: NSRect(origin: origin, size: visualSize))
        wheelView.sectors = sectors
        wheelView.innerRadius = innerRadius
        wheelView.outerRadius = outerRadius
        wheelView.centerHubRadius = hubRadius
        wheelView.tooltipProvider = { hit in
            switch hit {
            case .centerHub: "Hub Tip"
            case let .sector(idx): "Sector \(idx)"
            case .outside: nil
            }
        }
        window.contentView?.addSubview(wheelView)

        var centerLeftClicks = 0
        var rightSmartClicks = 0
        var clickedSectors: [Int] = []
        var pressHistory: [RadialWheelPressState] = []
        var hoverHistory: [RadialHitResult] = []

        wheelView.onCenterLeftClick = { centerLeftClicks += 1 }
        wheelView.onRightSmartClick = { rightSmartClicks += 1 }
        wheelView.onSectorClick = { clickedSectors.append($0) }
        wheelView.onPressStateChanged = { pressHistory.append($0) }
        wheelView.onHoverHitChanged = { hoverHistory.append($0) }

        let localCenter = CGPoint(x: visualSize.width / 2, y: visualSize.height / 2)

        // Helper converting a local flipped (Y-down) point on wheelView into window coordinates (Y-up)
        func windowPoint(forLocal local: CGPoint) -> NSPoint {
            wheelView.convert(local, to: nil)
        }

        func sectorWindowPoint(_ index: Int, radius: CGFloat = (innerRadius + outerRadius) / 2) -> NSPoint {
            let local = RadialSectorGeometry.labelPoint(center: localCenter, midDegrees: sectors[index].midDegrees, radius: radius)
            return windowPoint(forLocal: local)
        }

        func makeMouseEvent(
            type: NSEvent.EventType,
            windowPoint: NSPoint,
            modifiers: NSEvent.ModifierFlags = []
        ) throws -> NSEvent {
            try #require(
                NSEvent.mouseEvent(
                    with: type,
                    location: windowPoint,
                    modifierFlags: modifiers,
                    timestamp: 0,
                    windowNumber: window.windowNumber,
                    context: nil,
                    eventNumber: 1,
                    clickCount: 1,
                    pressure: 1
                )
            )
        }

        let hubPt = windowPoint(forLocal: localCenter)
        let sector0Pt = sectorWindowPoint(0) // +90° straight bottom
        let sector2Pt = sectorWindowPoint(2)
        let smartSectorPt = sectorWindowPoint(7) // widened trailing Smart/More sector (index 7 of 8)
        let outsidePt = windowPoint(forLocal: CGPoint(x: localCenter.x, y: localCenter.y + outerRadius + 20))

        // 0. Non-activating & exact outerRadius + 4.0 hover/click boundary parity
        #expect(wheelView.isFlipped == true)
        #expect(wheelView.acceptsFirstMouse(for: nil) == true)
        #expect(wheelView.menu(for: try makeMouseEvent(type: .rightMouseDown, windowPoint: hubPt)) == nil)
        #expect(TriggerRadialWheelMetrics.hitOuterMargin == 4.0)

        // hitTest(_:) takes superview coordinates (window.contentView is non-flipped; frame is (40,40,208,208), center (144,144))
        let insideEdgeR = outerRadius + TriggerRadialWheelMetrics.hitOuterMargin - 0.1
        let outsideEdgeR = outerRadius + TriggerRadialWheelMetrics.hitOuterMargin + 0.2
        #expect(wheelView.hitTest(NSPoint(x: 144, y: 144)) === wheelView) // center
        #expect(wheelView.hitTest(NSPoint(x: 144 + insideEdgeR, y: 144)) === wheelView) // inside outerRadius + 4.0
        #expect(wheelView.hitTest(NSPoint(x: 144 + outsideEdgeR, y: 144)) == nil) // outside outerRadius + 4.0
        #expect(wheelView.hitTest(NSPoint(x: 42, y: 42)) == nil) // transparent bottom-left corner passes through
        #expect(wheelView.hitTest(NSPoint(x: 246, y: 246)) == nil) // transparent top-right corner passes through

        // Exact 1:1 parity between NSView outer circle and RadialSectorGeometry.hitTest
        let localInsideEdge = CGPoint(x: localCenter.x + insideEdgeR, y: localCenter.y)
        let localOutsideEdge = CGPoint(x: localCenter.x + outsideEdgeR, y: localCenter.y)
        #expect(wheelView.isPointInsideOuterWheel(localInsideEdge) == true)
        #expect(wheelView.hitTestRadial(localPoint: localInsideEdge) != .outside)
        #expect(wheelView.isPointInsideOuterWheel(localOutsideEdge) == false)
        #expect(wheelView.hitTestRadial(localPoint: localOutsideEdge) == .outside)

        // 1. Hover tracking & dynamic tooltip
        wheelView.mouseMoved(with: try makeMouseEvent(type: .mouseMoved, windowPoint: hubPt))
        #expect(wheelView.hoveredHit == .centerHub)
        #expect(wheelView.toolTip == "Hub Tip")

        wheelView.mouseMoved(with: try makeMouseEvent(type: .mouseMoved, windowPoint: smartSectorPt))
        #expect(wheelView.hoveredHit == .sector(7))
        #expect(wheelView.toolTip == "Sector 7")

        let exitEvent = try #require(
            NSEvent.enterExitEvent(
                with: .mouseExited,
                location: outsidePt,
                modifierFlags: [],
                timestamp: 0,
                windowNumber: window.windowNumber,
                context: nil,
                eventNumber: 1,
                trackingNumber: 0,
                userData: nil
            )
        )
        wheelView.mouseExited(with: exitEvent)
        #expect(wheelView.hoveredHit == .outside)
        #expect(wheelView.toolTip == nil)
        #expect(hoverHistory.contains(.sector(7)))

        // 2. Center left hold -> drag outside hub (onto sector 0) -> release = cancel (0 calls)
        wheelView.mouseDown(with: try makeMouseEvent(type: .leftMouseDown, windowPoint: hubPt))
        #expect(wheelView.pressState == .holdingCenterLeft(inside: true))
        wheelView.mouseDragged(with: try makeMouseEvent(type: .leftMouseDragged, windowPoint: sector0Pt))
        #expect(wheelView.pressState == .holdingCenterLeft(inside: false))
        wheelView.mouseUp(with: try makeMouseEvent(type: .leftMouseUp, windowPoint: sector0Pt))
        #expect(wheelView.pressState == .idle)
        #expect(centerLeftClicks == 0 && clickedSectors.isEmpty)

        // 3. Center left hold -> release inside hub = direct Translate (1 call)
        wheelView.mouseDown(with: try makeMouseEvent(type: .leftMouseDown, windowPoint: hubPt))
        #expect(wheelView.pressState == .holdingCenterLeft(inside: true))
        wheelView.mouseUp(with: try makeMouseEvent(type: .leftMouseUp, windowPoint: hubPt))
        #expect(wheelView.pressState == .idle)
        #expect(centerLeftClicks == 1)

        // 4. Sector 0 left hold -> drag to sector 2 -> release = cancel (0 calls)
        wheelView.mouseDown(with: try makeMouseEvent(type: .leftMouseDown, windowPoint: sector0Pt))
        #expect(wheelView.pressState == .holdingSector(index: 0, inside: true))
        #expect(clickedSectors.isEmpty)
        wheelView.mouseDragged(with: try makeMouseEvent(type: .leftMouseDragged, windowPoint: sector2Pt))
        #expect(wheelView.pressState == .holdingSector(index: 0, inside: false))
        wheelView.mouseUp(with: try makeMouseEvent(type: .leftMouseUp, windowPoint: sector2Pt))
        #expect(wheelView.pressState == .idle)
        #expect(clickedSectors.isEmpty)

        // 5. Sector 7 (Smart/More sector) left hold -> drag outside -> drag back into sector 7 -> release = fires sector 7 once
        wheelView.mouseDown(with: try makeMouseEvent(type: .leftMouseDown, windowPoint: smartSectorPt))
        #expect(wheelView.pressState == .holdingSector(index: 7, inside: true))
        wheelView.mouseDragged(with: try makeMouseEvent(type: .leftMouseDragged, windowPoint: hubPt))
        #expect(wheelView.pressState == .holdingSector(index: 7, inside: false))
        wheelView.mouseDragged(with: try makeMouseEvent(type: .leftMouseDragged, windowPoint: smartSectorPt))
        #expect(wheelView.pressState == .holdingSector(index: 7, inside: true))
        wheelView.mouseUp(with: try makeMouseEvent(type: .leftMouseUp, windowPoint: smartSectorPt))
        #expect(wheelView.pressState == .idle)
        #expect(clickedSectors == [7])

        // 6. Right-click on outer ordinary sector fires that sector directly (with hold-to-drag cancel/re-enter),
        //    never triggering hub smart shortcut; right-click hold on hub -> drag outside -> release = cancel (0 calls)
        wheelView.rightMouseDown(with: try makeMouseEvent(type: .rightMouseDown, windowPoint: sector2Pt))
        #expect(wheelView.pressState == .holdingSector(index: 2, inside: true))
        wheelView.rightMouseDragged(with: try makeMouseEvent(type: .rightMouseDragged, windowPoint: outsidePt))
        #expect(wheelView.pressState == .holdingSector(index: 2, inside: false))
        wheelView.rightMouseUp(with: try makeMouseEvent(type: .rightMouseUp, windowPoint: outsidePt))
        #expect(wheelView.pressState == .idle)
        #expect(clickedSectors == [7])
        #expect(rightSmartClicks == 0)

        wheelView.rightMouseDown(with: try makeMouseEvent(type: .rightMouseDown, windowPoint: sector2Pt))
        #expect(wheelView.pressState == .holdingSector(index: 2, inside: true))
        wheelView.rightMouseUp(with: try makeMouseEvent(type: .rightMouseUp, windowPoint: sector2Pt))
        #expect(wheelView.pressState == .idle)
        #expect(clickedSectors == [7, 2])
        #expect(rightSmartClicks == 0)

        wheelView.rightMouseDown(with: try makeMouseEvent(type: .rightMouseDown, windowPoint: hubPt))
        #expect(wheelView.pressState == .holdingRightSmart(inside: true))
        #expect(rightSmartClicks == 0)
        wheelView.rightMouseDragged(with: try makeMouseEvent(type: .rightMouseDragged, windowPoint: outsidePt))
        #expect(wheelView.pressState == .holdingRightSmart(inside: false))
        wheelView.rightMouseUp(with: try makeMouseEvent(type: .rightMouseUp, windowPoint: outsidePt))
        #expect(wheelView.pressState == .idle)
        #expect(rightSmartClicks == 0)

        // 7. Right-click hold on hub -> release inside = fires Smart/More shortcut once
        wheelView.rightMouseDown(with: try makeMouseEvent(type: .rightMouseDown, windowPoint: hubPt))
        #expect(wheelView.pressState == .holdingRightSmart(inside: true))
        wheelView.rightMouseUp(with: try makeMouseEvent(type: .rightMouseUp, windowPoint: hubPt))
        #expect(wheelView.pressState == .idle)
        #expect(rightSmartClicks == 1)

        // 8. Control + left-click on hub -> .holdingRightSmart -> drag outside -> return -> release = fires once;
        //    Control + left-click on outer ordinary sector fires that sector directly (never hub smart shortcut)
        wheelView.mouseDown(with: try makeMouseEvent(type: .leftMouseDown, windowPoint: sector0Pt, modifiers: [.control]))
        #expect(wheelView.pressState == .holdingSector(index: 0, inside: true))
        wheelView.mouseUp(with: try makeMouseEvent(type: .leftMouseUp, windowPoint: sector0Pt, modifiers: [.control]))
        #expect(wheelView.pressState == .idle)
        #expect(clickedSectors == [7, 2, 0])
        #expect(rightSmartClicks == 1)

        wheelView.mouseDown(with: try makeMouseEvent(type: .leftMouseDown, windowPoint: hubPt, modifiers: [.control]))
        #expect(wheelView.pressState == .holdingRightSmart(inside: true))
        wheelView.mouseDragged(with: try makeMouseEvent(type: .leftMouseDragged, windowPoint: outsidePt, modifiers: [.control]))
        #expect(wheelView.pressState == .holdingRightSmart(inside: false))
        wheelView.mouseDragged(with: try makeMouseEvent(type: .leftMouseDragged, windowPoint: hubPt, modifiers: [.control]))
        #expect(wheelView.pressState == .holdingRightSmart(inside: true))
        wheelView.mouseUp(with: try makeMouseEvent(type: .leftMouseUp, windowPoint: hubPt, modifiers: [.control]))
        #expect(wheelView.pressState == .idle)
        #expect(rightSmartClicks == 2)

        // 9. Simultaneous button press guard (left held ignores right; right held ignores left)
        wheelView.mouseDown(with: try makeMouseEvent(type: .leftMouseDown, windowPoint: sector2Pt))
        #expect(wheelView.pressState == .holdingSector(index: 2, inside: true))
        wheelView.rightMouseDown(with: try makeMouseEvent(type: .rightMouseDown, windowPoint: sector2Pt))
        #expect(wheelView.pressState == .holdingSector(index: 2, inside: true))
        wheelView.rightMouseUp(with: try makeMouseEvent(type: .rightMouseUp, windowPoint: sector2Pt))
        #expect(wheelView.pressState == .holdingSector(index: 2, inside: true))
        wheelView.mouseUp(with: try makeMouseEvent(type: .leftMouseUp, windowPoint: sector2Pt))
        #expect(wheelView.pressState == .idle)
        #expect(clickedSectors == [7, 2, 0, 2])
        #expect(rightSmartClicks == 2)

        wheelView.rightMouseDown(with: try makeMouseEvent(type: .rightMouseDown, windowPoint: hubPt))
        #expect(wheelView.pressState == .holdingRightSmart(inside: true))
        wheelView.mouseDown(with: try makeMouseEvent(type: .leftMouseDown, windowPoint: hubPt))
        #expect(wheelView.pressState == .holdingRightSmart(inside: true))
        wheelView.mouseUp(with: try makeMouseEvent(type: .leftMouseUp, windowPoint: hubPt))
        #expect(wheelView.pressState == .holdingRightSmart(inside: true))
        wheelView.rightMouseUp(with: try makeMouseEvent(type: .rightMouseUp, windowPoint: hubPt))
        #expect(wheelView.pressState == .idle)
        #expect(rightSmartClicks == 3)

        // 10. cancelOperation(_:) & window detachment reset cleanly with 0 callbacks
        //     (detachment defers SwiftUI state callback asynchronously off viewWillMove(toWindow: nil))
        wheelView.mouseDown(with: try makeMouseEvent(type: .leftMouseDown, windowPoint: sector0Pt))
        #expect(wheelView.pressState == .holdingSector(index: 0, inside: true))
        wheelView.cancelOperation(nil)
        #expect(wheelView.pressState == .idle)

        wheelView.mouseDown(with: try makeMouseEvent(type: .leftMouseDown, windowPoint: hubPt))
        #expect(wheelView.pressState == .holdingCenterLeft(inside: true))
        wheelView.removeFromSuperview()
        #expect(wheelView.pressState == .idle)
        await Task.yield()
        #expect(centerLeftClicks == 1)
        #expect(clickedSectors == [7, 2, 0, 2])
        #expect(rightSmartClicks == 3)
        #expect(pressHistory.last == .idle)
    }

    @Test @MainActor func frostedGlassMaskRendererPixelAlphaAndPassthroughCaching() throws {
        func sampleAlpha(of image: NSImage, at point: CGPoint) throws -> UInt8 {
            let width = Int(image.size.width.rounded())
            let height = Int(image.size.height.rounded())
            let bytesPerRow = width * 4
            var pixels = [UInt8](repeating: 0, count: height * bytesPerRow)
            let colorSpace = CGColorSpaceCreateDeviceRGB()
            let ctx = try #require(
                CGContext(
                    data: &pixels,
                    width: width,
                    height: height,
                    bitsPerComponent: 8,
                    bytesPerRow: bytesPerRow,
                    space: colorSpace,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                )
            )
            var proposedRect = NSRect(origin: .zero, size: image.size)
            let cgImage = try #require(image.cgImage(forProposedRect: &proposedRect, context: nil, hints: nil))
            ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))

            let px = min(max(Int(point.x.rounded()), 0), width - 1)
            let py = min(max(Int(point.y.rounded()), 0), height - 1)
            return pixels[py * bytesPerRow + px * 4 + 3]
        }

        // 1. Annular ring mask (216x216, innerRadius 28, outerRadius 96)
        let visualSize = TriggerRadialWheelMetrics.visualSize(forItemCount: 8, showLabels: true)
        let innerR = TriggerRadialWheelMetrics.innerRadius
        let outerR = TriggerRadialWheelMetrics.outerRadius(forItemCount: 8, showLabels: true)
        let ringMask = FrostedGlassMask.annularRing(size: visualSize, innerRadius: innerR, outerRadius: outerR)
        let ringImage = FrostedGlassMaskRenderer.makeMaskImage(for: ringMask)
        #expect(ringImage.isTemplate == false)
        #expect(ringImage.capInsets.top == 0 && ringImage.capInsets.left == 0 && ringImage.capInsets.bottom == 0 && ringImage.capInsets.right == 0)

        let w = visualSize.width
        let h = visualSize.height
        let cx = w / 2
        let cy = h / 2

        // All 4 outer corners must have alpha == 0 (no square blur box!)
        for corner in [CGPoint(x: 1, y: 1), CGPoint(x: w - 2, y: 1), CGPoint(x: 1, y: h - 2), CGPoint(x: w - 2, y: h - 2)] {
            #expect(try sampleAlpha(of: ringImage, at: corner) == 0)
        }

        // Center and inner aperture hole (r = centerHubRadius + 2 = 26 < innerR 28) must have alpha == 0
        #expect(try sampleAlpha(of: ringImage, at: CGPoint(x: cx, y: cy)) == 0)
        let holeEdgeR = TriggerRadialWheelMetrics.centerHubRadius + 2
        for deg in [0.0, 90.0, 180.0, 270.0] {
            let rad = deg * .pi / 180.0
            let pt = CGPoint(x: cx + CGFloat(cos(rad)) * holeEdgeR, y: cy + CGFloat(sin(rad)) * holeEdgeR)
            #expect(try sampleAlpha(of: ringImage, at: pt) == 0)
        }

        // Ring body at midRadius (0°, 90°, 180°, 270°) must be opaque (alpha >= 250)
        let midR = (innerR + outerR) / 2
        for deg in [0.0, 90.0, 180.0, 270.0] {
            let rad = deg * .pi / 180.0
            let pt = CGPoint(x: cx + CGFloat(cos(rad)) * midR, y: cy + CGFloat(sin(rad)) * midR)
            #expect(try sampleAlpha(of: ringImage, at: pt) >= 250)
        }

        // 2. Circle mask (48pt center hub)
        let diameter = TriggerRadialWheelMetrics.centerHubRadius * 2
        let circleMask = FrostedGlassMask.circle(diameter: diameter)
        let circleImage = FrostedGlassMaskRenderer.makeMaskImage(for: circleMask)
        #expect(circleImage.isTemplate == false)
        for corner in [CGPoint(x: 1, y: 1), CGPoint(x: diameter - 2, y: 1), CGPoint(x: 1, y: diameter - 2), CGPoint(x: diameter - 2, y: diameter - 2)] {
            #expect(try sampleAlpha(of: circleImage, at: corner) == 0)
        }
        #expect(try sampleAlpha(of: circleImage, at: CGPoint(x: diameter / 2, y: diameter / 2)) >= 250)

        // 3. PassthroughVisualEffectView hitTest passthrough & mask caching
        let effectView = PassthroughVisualEffectView(frame: NSRect(origin: .zero, size: visualSize))
        #expect(effectView.hitTest(NSPoint(x: cx, y: cy)) == nil)
        effectView.applyConfiguration(material: .hudWindow, blendingMode: .behindWindow, mask: ringMask)
        let firstMask = try #require(effectView.maskImage)
        #expect(effectView.appearance?.name == .aqua)
        #expect(effectView.state == .active)
        #expect(effectView.isEmphasized == false)

        // Calling applyConfiguration with identical params must reuse cached maskImage (zero redundant allocation)
        effectView.applyConfiguration(material: .hudWindow, blendingMode: .behindWindow, mask: ringMask)
        #expect(effectView.maskImage === firstMask)

        // Changing mask must regenerate maskImage
        effectView.applyConfiguration(material: .hudWindow, blendingMode: .behindWindow, mask: circleMask)
        #expect(effectView.maskImage !== firstMask)
    }

    @Test func radialSectorGeometryBottomFirstAnchorAndPolarHitTestingAccuracy() {
        let center = CGPoint(x: 120, y: 120)

        func normalizedBearing(_ deg: Double) -> Double {
            let mod = deg.truncatingRemainder(dividingBy: 360.0)
            return mod < 0 ? mod + 360.0 : mod
        }

        // Exact compass bearings verification
        let bearings8 = RadialSectorGeometry.sectors(count: 8).map { normalizedBearing($0.midDegrees) }
        #expect(bearings8 == [90, 135, 180, 225, 270, 315, 0, 45])

        let bearings6 = RadialSectorGeometry.sectors(count: 6).map { normalizedBearing($0.midDegrees) }
        #expect(bearings6 == [90, 150, 210, 270, 330, 30])

        let bearings5 = RadialSectorGeometry.sectors(count: 5).map { normalizedBearing($0.midDegrees) }
        let expected5: [Double] = [90, 162, 234, 306, 18]
        for (actual, expected) in zip(bearings5, expected5) {
            #expect(abs(actual - expected) < 0.0001)
        }

        let bearings4 = RadialSectorGeometry.sectors(count: 4).map { normalizedBearing($0.midDegrees) }
        #expect(bearings4 == [90, 180, 270, 0])

        for count in [1, 4, 5, 6, 8] {
            let sectors = RadialSectorGeometry.sectors(count: count)
            #expect(sectors.count == count)
            // Item 0 always centered strictly at +90° (6 o'clock straight bottom)
            #expect(abs(sectors[0].midDegrees - 90.0) < 0.0001)

            // Total sweep equals 360° and adjacent sectors meet seamlessly without overlap or gap
            let totalSweep = sectors.reduce(0.0) { $0 + ($1.endDegrees - $1.startDegrees) }
            #expect(abs(totalSweep - 360.0) < 0.0001)
            for i in 1..<sectors.count {
                #expect(abs(sectors[i].startDegrees - sectors[i - 1].endDegrees) < 0.0001)
            }

            let outerRadius = TriggerRadialWheelMetrics.outerRadius(forItemCount: count, showLabels: true)
            let innerRadius = TriggerRadialWheelMetrics.innerRadius
            let hubRadius = TriggerRadialWheelMetrics.centerHubRadius

            // Center hub + seamless 4pt inner ring transition (0...28pt) -> .centerHub
            for r in [CGFloat(0), CGFloat(10), hubRadius, CGFloat(26), innerRadius] {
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

                // Near outer edge (+3.5pt inside unified +4pt hit tolerance) still hits the exact sector
                let outerEdgePt = RadialSectorGeometry.labelPoint(
                    center: center,
                    midDegrees: sector.midDegrees,
                    radius: outerRadius + 3.5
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
                let path = shape.path(in: CGRect(x: 0, y: 0, width: 240, height: 240))
                #expect(!path.isEmpty)
            }

            // Strictly outside outerRadius + 4pt returns .outside
            let outsidePt = CGPoint(x: center.x, y: center.y + (outerRadius + 5))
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
        let visualSize = TriggerRadialWheelMetrics.visualSize(forItemCount: 8, showLabels: true)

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

    @Test @MainActor func controllerHeadlessRadialWheelCallbacksAndRightFirstMoreMenuPlacement() {
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }

        let actionConfig = CapsuleActionConfig.default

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
            radialShowLabelsProvider: { true },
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
        #expect(controller.viewModel.showRadialLabels == true)
        // Default V5 radial selection has 7 user actions + 1 fixed trailing Smart/More sector = 8 sectors total
        #expect(controller.viewModel.radialItems.count == 8)
        #expect(controller.viewModel.radialItems.last?.isSmartSlot == true)
        #expect(controller.viewModel.radialItems.last?.smartPrimaryAction == controller.viewModel.smartResolution.primary)
        #expect(
            controller.viewModel.expandedWindowSize
                == TriggerRadialWheelMetrics.windowSize(forItemCount: 8, showLabels: true)
        )

        // Expand & collapse transitions
        controller.triggerExpandForTesting()
        #expect(controller.viewModel.isExpanded)
        #expect(
            controller.testingPanelFrame?.size
                == TriggerRadialWheelMetrics.windowSize(forItemCount: 8, showLabels: true)
        )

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
        // prefers RIGHT first (immediately beside bottom-right `.smartMore` wedge), falling back to LEFT near right edge.
        let screen = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let menuSize = CGSize(width: 264, height: 240)
        let wheelSize = TriggerRadialWheelMetrics.windowSize(forItemCount: 8, showLabels: true)

        // Centered wheel -> menu sits cleanly on the RIGHT side with 6pt gap
        let centeredWheel = CGRect(x: 600, y: 350, width: wheelSize.width, height: wheelSize.height)
        let rightPreferredMenu = TriggerCapsuleGeometry.moreMenuFrame(
            anchorPanelFrame: centeredWheel,
            menuPanelSize: menuSize,
            visibleFrame: screen,
            theme: .radialWheel
        )
        let centeredWheelVisual = centeredWheel.insetBy(dx: TriggerCapsuleMetrics.shadowPadding, dy: TriggerCapsuleMetrics.shadowPadding)
        let rightPreferredVisual = rightPreferredMenu.insetBy(dx: 4, dy: 4)
        #expect(rightPreferredVisual.minX >= centeredWheelVisual.maxX + 6 - 0.01)
        #expect(!centeredWheelVisual.intersects(rightPreferredVisual))

        // Right-edge wheel -> right does not fit, so menu flips cleanly to the LEFT side with 6pt gap
        let rightEdgeWheel = CGRect(
            x: screen.maxX - wheelSize.width - 12,
            y: 350,
            width: wheelSize.width,
            height: wheelSize.height
        )
        let leftFallbackMenu = TriggerCapsuleGeometry.moreMenuFrame(
            anchorPanelFrame: rightEdgeWheel,
            menuPanelSize: menuSize,
            visibleFrame: screen,
            theme: .radialWheel
        )
        let rightEdgeVisual = rightEdgeWheel.insetBy(dx: TriggerCapsuleMetrics.shadowPadding, dy: TriggerCapsuleMetrics.shadowPadding)
        let leftFallbackVisual = leftFallbackMenu.insetBy(dx: 4, dy: 4)
        #expect(leftFallbackVisual.maxX <= rightEdgeVisual.minX - 6 + 0.01)
        #expect(!rightEdgeVisual.intersects(leftFallbackVisual))
    }

    @Test @MainActor func renderedHostingViewRadialWheelFittingSizesAcross1To10ItemsInBothLabelModes() {
        let allKinds = CapsuleActionKind.allCases
        let smartURLResolution = SmartTrailingResolver.resolve(
            for: "https://github.com/zhuzhuyule/MoePeekPlus",
            config: .default
        )

        // V5: radialItems = min(fixedCount, 7) + 1 fixed trailing Smart/More sector (2...8 total)
        let scenarios: [(Int, Bool, Int)] = [
            (1, false, 2),
            (3, false, 4),
            (5, true, 6),
            (6, true, 7),
            (7, false, 8),
            (7, true, 8),
            (8, true, 8), // legacy 8-enabled capped cleanly to 7 + 1 = 8
        ]

        for showLabels in [true, false] {
            for (fixedCount, useSmart, expectedTotal) in scenarios {
                let items = allKinds.enumerated().map { idx, kind in
                    CapsuleActionItem(kind: kind, isEnabled: idx < fixedCount)
                }
                let config = CapsuleActionConfig(radialSelectionActions: items)
                let resolution = useSmart ? smartURLResolution : .empty

                let view = TriggerCapsuleView(
                    isPreview: true,
                    mode: .selection,
                    config: config,
                    smartResolution: resolution,
                    visualTheme: .radialWheel,
                    showRadialLabels: showLabels
                )
                let expectedSize = TriggerRadialWheelMetrics.windowSize(
                    forItemCount: expectedTotal,
                    showLabels: showLabels
                )
                let hosting = NSHostingView(rootView: view)
                hosting.frame = NSRect(origin: .zero, size: expectedSize)
                hosting.layoutSubtreeIfNeeded()

                let fitting = hosting.fittingSize
                #expect(abs(fitting.width - expectedSize.width) < 1.0)
                #expect(abs(fitting.height - expectedSize.height) < 1.0)
            }
        }
    }

    @Test @MainActor func settingsCustomizationViewRendersRadialWheelPreviewAtMinSizeWithoutMutatingFrame() {
        let originalTheme = Defaults[.triggerVisualTheme]
        let originalShowLabels = Defaults[.radialWheelShowLabels]
        defer {
            Defaults[.triggerVisualTheme] = originalTheme
            Defaults[.radialWheelShowLabels] = originalShowLabels
        }

        Defaults[.triggerVisualTheme] = .radialWheel
        for showLabels in [true, false] {
            Defaults[.radialWheelShowLabels] = showLabels
            let hosting = NSHostingView(rootView: CapsuleCustomizationView())
            hosting.sizingOptions = []
            let expectedFrame = NSRect(origin: .zero, size: SettingsWindowSizing.minContentSize)
            hosting.frame = expectedFrame
            hosting.layoutSubtreeIfNeeded()
            #expect(hosting.frame.size == SettingsWindowSizing.minContentSize)
        }
    }

    @Test @MainActor func strictActionUniquenessAcrossWheelCapsulePrimaryAndMoreMenu() {
        var allPresetsSmart = SmartCapsuleConfig.default
        allPresetsSmart.enabledBuiltInServices = BuiltInSmartServicePreset.allCases

        // 1. Default V5 Radial Wheel exposes BOTH .explainKISS and .explainELI5 directly on the wheel (7 user slots):
        //    `moreItems` must exclude BOTH preset:explainKISS and preset:explainELI5 BEFORE applying maxMoreItems.
        let radialActions = Set(
            TriggerCapsuleAction.actions(for: .selection, config: .default, theme: .radialWheel)
        )
        #expect(radialActions.count == 7)
        #expect(radialActions.contains(.slot(.translate)))
        #expect(radialActions.contains(.explainWithStyle(.kiss)))
        #expect(radialActions.contains(.explainWithStyle(.eli5)))

        let radialRes = SmartTrailingResolver.resolve(
            for: "TypeError: Cannot read properties of undefined (reading 'token')",
            config: allPresetsSmart,
            visibleTriggerActions: radialActions,
            defaultExplainLensID: BuiltInExplainLens.kiss.id
        )
        #expect(!radialRes.moreItems.contains(where: { $0.operation == .explainWithStyle(.kiss) }))
        #expect(!radialRes.moreItems.contains(where: { $0.operation == .explainWithStyle(.eli5) }))
        #expect(radialRes.moreItems.count <= SmartTrailingResolver.maxMoreItems)
        #expect(Set(radialRes.moreItems.map(\.id)).count == radialRes.moreItems.count)
        #expect(Set(radialRes.moreItems.map(\.operation)).count == radialRes.moreItems.count)

        // 2. Default Capsule exposes `.slot(.explain)` (not explicit KISS/ELI5 buttons):
        //    - When defaultExplainLensID == kiss -> excludes preset:explainKISS, keeps preset:explainELI5.
        //    - When defaultExplainLensID == eli5 -> excludes preset:explainELI5, keeps preset:explainKISS.
        //    - When defaultExplainLensID == standard -> keeps BOTH preset:explainKISS and preset:explainELI5.
        let capsuleActions = Set(
            TriggerCapsuleAction.actions(for: .selection, config: .default, theme: .capsule)
        )
        #expect(capsuleActions.contains(.slot(.explain)))

        var explainPresetsOnly = SmartCapsuleConfig.default
        explainPresetsOnly.enabledBuiltInServices = [.explainKISS, .explainELI5, .fixGrammar, .polishProfessional]

        let capKissDefault = SmartTrailingResolver.resolve(
            for: "Quantum entanglement links particles across distance.",
            config: explainPresetsOnly,
            visibleTriggerActions: capsuleActions,
            defaultExplainLensID: BuiltInExplainLens.kiss.id
        )
        #expect(!capKissDefault.moreItems.contains(where: { $0.operation == .explainWithStyle(.kiss) }))
        #expect(capKissDefault.moreItems.contains(where: { $0.operation == .explainWithStyle(.eli5) }))

        let capEli5Default = SmartTrailingResolver.resolve(
            for: "Quantum entanglement links particles across distance.",
            config: explainPresetsOnly,
            visibleTriggerActions: capsuleActions,
            defaultExplainLensID: BuiltInExplainLens.eli5.id
        )
        #expect(capEli5Default.moreItems.contains(where: { $0.operation == .explainWithStyle(.kiss) }))
        #expect(!capEli5Default.moreItems.contains(where: { $0.operation == .explainWithStyle(.eli5) }))

        let capStandardDefault = SmartTrailingResolver.resolve(
            for: "Quantum entanglement links particles across distance.",
            config: explainPresetsOnly,
            visibleTriggerActions: capsuleActions,
            defaultExplainLensID: BuiltInExplainLens.standard.id
        )
        #expect(capStandardDefault.moreItems.contains(where: { $0.operation == .explainWithStyle(.kiss) }))
        #expect(capStandardDefault.moreItems.contains(where: { $0.operation == .explainWithStyle(.eli5) }))

        // 3. Semantic deduplication against `primary` and duplicate custom actions:
        //    A custom URL action resolving to the exact same URL as `primary` (and a duplicate custom prompt)
        //    must NEVER duplicate `primary.operation` or another `moreItems` entry.
        let urlSample = "https://example.com/?q=hello"
        let dupURLCustom = SmartCapsuleConfig(
            enabledBuiltInServices: BuiltInSmartServicePreset.allCases,
            customActions: [
                CustomCapsuleAction(id: "dup-same-primary", title: "同链接", kind: .openURL, payload: "https://example.com/?q=%s"),
                CustomCapsuleAction(id: "dup-prompt-1", title: "总结", kind: .aiPrompt, payload: "一句话总结"),
                CustomCapsuleAction(id: "dup-prompt-2", title: "总结", kind: .aiPrompt, payload: "一句话总结"),
            ]
        )
        let dupRes = SmartTrailingResolver.resolve(
            for: "hello",
            config: dupURLCustom,
            visibleTriggerActions: radialActions,
            defaultExplainLensID: BuiltInExplainLens.kiss.id
        )
        #expect(Set(dupRes.moreItems.map(\.id)).count == dupRes.moreItems.count)
        #expect(Set(dupRes.moreItems.map(\.operation)).count == dupRes.moreItems.count)
        #expect(dupRes.moreItems.filter { $0.title == "总结" }.count == 1)

        // When a custom openURL matches `primary`'s exact `.openURL(url)` operation, it is excluded from `moreItems`
        var samePrimaryCfg = SmartCapsuleConfig.default
        samePrimaryCfg.customActions = [
            CustomCapsuleAction(id: "same-as-primary", title: "再打开一次", kind: .openURL, payload: "%s"),
        ]
        let urlRes = SmartTrailingResolver.resolve(
            for: urlSample,
            config: samePrimaryCfg,
            visibleTriggerActions: radialActions,
            defaultExplainLensID: BuiltInExplainLens.kiss.id
        )
        if let primary = urlRes.primary {
            #expect(!urlRes.moreItems.contains(where: { $0.id == primary.id || $0.operation == primary.operation }))
        }
        #expect(Set(urlRes.moreItems.map(\.id)).count == urlRes.moreItems.count)
        #expect(Set(urlRes.moreItems.map(\.operation)).count == urlRes.moreItems.count)

        // 4. End-to-end TriggerIconController wires active trigger actions + popupToolbarConfig.effectiveDefaultLensID
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        let controller = TriggerIconController(
            pasteboard: pasteboard,
            suppressWindowOrdering: true,
            capsuleConfigProvider: { .default },
            smartCapsuleConfigProvider: { allPresetsSmart },
            popupToolbarConfigProvider: { PopupToolbarConfig(defaultExplainLensID: BuiltInExplainLens.kiss.id) },
            visualThemeProvider: { .radialWheel },
            radialShowLabelsProvider: { true },
            onPasteboardWrite: { _ in }
        )
        defer { controller.dismissSilently() }

        controller.show(text: "Explain distributed consensus cleanly", near: NSPoint(x: 420, y: 420), context: .selection)
        let excludedInController = SmartTrailingResolver.excludedOperations(
            for: Set(controller.viewModel.actions),
            defaultExplainLensID: BuiltInExplainLens.kiss.id
        )
        let more = controller.viewModel.smartResolution.moreItems
        #expect(!more.isEmpty)
        #expect(Set(more.map(\.id)).count == more.count)
        #expect(Set(more.map(\.operation)).count == more.count)
        for item in more {
            #expect(!excludedInController.contains(item.operation))
            if let primary = controller.viewModel.smartResolution.primary {
                #expect(item.id != primary.id && item.operation != primary.operation)
            }
        }
    }

    @Test func userFacingOCRLabelsOmitLeadingPureWhilePreservingCodableRawValues() {
        #expect(PopupActionSlot.pureOCR.rawValue == "pureOCR")
        #expect(PopupActionSlot.pureOCR.title == "OCR")
        #expect(PopupActionSlot.pureOCR.compactTitle == "OCR")
        #expect(CapsuleActionKind.pureOCR.rawValue == "pureOCR")
        #expect(CapsuleActionKind.pureOCR.displayTitle == "OCR")
        #expect(ScreenshotOCRLandingMode.pureOCR.rawValue == "pureOCR")
        #expect(!ScreenshotOCRLandingMode.pureOCR.displayName.contains("纯 OCR"))
        #expect(!ScreenshotOCRLandingMode.pureOCR.displayName.contains("纯OCR"))
        #expect(ScreenshotOCRLandingMode.pureOCR.displayName.hasPrefix("OCR"))
    }

    @Test @MainActor func revealInFinderAndActivateSelectsTargetAndBringsFinderToForeground() {
        let targetURL = URL(fileURLWithPath: "/tmp/moepeekplus-test-dir")
        let fakeFinderURL = URL(fileURLWithPath: "/System/Library/CoreServices/Finder.app")

        var events: [String] = []
        var selectedURLs: [URL] = []
        var openedAppURL: URL?
        var openedActivatesFlag: Bool?

        LocalMicroDataDetector.revealInFinderAndActivate(
            targetURL,
            selectInViewer: { urls in
                events.append("select")
                selectedURLs = urls
            },
            activateRunningFinder: {
                events.append("activateRunning")
                return true
            },
            finderApplicationURL: {
                events.append("lookupFinder")
                return fakeFinderURL
            },
            openApplication: { appURL, config in
                events.append("openFinder")
                openedAppURL = appURL
                openedActivatesFlag = config.activates
            }
        )

        #expect(events == ["select", "activateRunning", "lookupFinder", "openFinder"])
        #expect(selectedURLs == [targetURL])
        #expect(openedAppURL == fakeFinderURL)
        #expect(openedActivatesFlag == true)
    }
}

@Suite("Interactive Upgrade: Recursive Selection, Default Translate & Right-Hold Smart Mode", .serialized)
@MainActor
struct InteractiveUpgradeTests {
    private static func makeMouseEvent(
        type: NSEvent.EventType,
        windowPoint: NSPoint,
        window: NSWindow,
        clickCount: Int = 1,
        modifiers: NSEvent.ModifierFlags = []
    ) throws -> NSEvent {
        try #require(
            NSEvent.mouseEvent(
                with: type,
                location: windowPoint,
                modifierFlags: modifiers,
                timestamp: 0,
                windowNumber: window.windowNumber,
                context: nil,
                eventNumber: 1,
                clickCount: clickCount,
                pressure: 1
            )
        )
    }

    // MARK: - Capability 1: In-App Recursive Selection ("套娃使用")

    @Test func localSelectionMonitorReadsNSTextViewDirectlyWithZeroClipboardPollutionAndGuards() async throws {
        let savedAutoDetect = Defaults[.isAutoDetectEnabled]
        let savedExcluded = Defaults[.excludedAppBundleIDs]
        let savedOptionOnly = Defaults[.optionOnlyTriggerAppBundleIDs]
        defer {
            Defaults[.isAutoDetectEnabled] = savedAutoDetect
            Defaults[.excludedAppBundleIDs] = savedExcluded
            Defaults[.optionOnlyTriggerAppBundleIDs] = savedOptionOnly
        }
        Defaults[.isAutoDetectEnabled] = true
        Defaults[.excludedAppBundleIDs] = []
        Defaults[.optionOnlyTriggerAppBundleIDs] = []

        let window = NSWindow(
            contentRect: NSRect(x: 120, y: 120, width: 420, height: 260),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        let textView = NSTextView(frame: NSRect(x: 20, y: 20, width: 380, height: 220))
        textView.string = "Hello recursive MoePeekPlus selection"
        window.contentView?.addSubview(textView)
        #expect(window.makeFirstResponder(textView))
        textView.setSelectedRange(NSRange(location: 6, length: 9)) // "recursive"

        let monitor = SelectionMonitor()
        monitor.localSelectionSettleDelay = .milliseconds(5)

        var received: [(String, CGPoint, Bool)] = []
        var mouseDownCount = 0
        monitor.onTextSelectedWithOrigin = { text, point, isLocal in
            received.append((text, point, isLocal))
        }
        monitor.onMouseDown = { _ in
            mouseDownCount += 1
        }

        let pbCountBefore = NSPasteboard.general.changeCount

        // 1. Local drag (> 5pt) reads NSTextView directly without touching pasteboard
        let downEvt = try Self.makeMouseEvent(type: .leftMouseDown, windowPoint: NSPoint(x: 40, y: 80), window: window)
        let upEvt = try Self.makeMouseEvent(type: .leftMouseUp, windowPoint: NSPoint(x: 120, y: 80), window: window)
        monitor.handleLocalMouseDown(downEvt)
        monitor.handleLocalMouseUp(upEvt)
        try await Task.sleep(for: .milliseconds(35))

        #expect(mouseDownCount == 1)
        #expect(received.count == 1)
        #expect(received.first?.0 == "recursive")
        #expect(received.first?.2 == true)
        #expect(NSPasteboard.general.changeCount == pbCountBefore)

        // 2. Local double-click (clickCount >= 2) triggers even without drag distance
        let dblDown = try Self.makeMouseEvent(type: .leftMouseDown, windowPoint: NSPoint(x: 60, y: 80), window: window, clickCount: 2)
        let dblUp = try Self.makeMouseEvent(type: .leftMouseUp, windowPoint: NSPoint(x: 61, y: 80), window: window, clickCount: 2)
        monitor.handleLocalMouseDown(dblDown)
        monitor.handleLocalMouseUp(dblUp)
        try await Task.sleep(for: .milliseconds(35))
        #expect(received.count == 2)
        #expect(received.last?.0 == "recursive")
        #expect(received.last?.2 == true)

        // 3. Plain single click (<= 5pt) does NOT trigger
        let clickDown = try Self.makeMouseEvent(type: .leftMouseDown, windowPoint: NSPoint(x: 60, y: 80), window: window)
        let clickUp = try Self.makeMouseEvent(type: .leftMouseUp, windowPoint: NSPoint(x: 62, y: 81), window: window)
        monitor.handleLocalMouseDown(clickDown)
        monitor.handleLocalMouseUp(clickUp)
        try await Task.sleep(for: .milliseconds(35))
        #expect(received.count == 2)

        // 4. Window move / resize between down and up is ignored (anti-drag false trigger)
        let dragDown = try Self.makeMouseEvent(type: .leftMouseDown, windowPoint: NSPoint(x: 40, y: 80), window: window)
        monitor.handleLocalMouseDown(dragDown)
        window.setFrameOrigin(NSPoint(x: 180, y: 120))
        let dragUp = try Self.makeMouseEvent(type: .leftMouseUp, windowPoint: NSPoint(x: 120, y: 80), window: window)
        monitor.handleLocalMouseUp(dragUp)
        try await Task.sleep(for: .milliseconds(35))
        #expect(received.count == 2)

        // 5. shouldIgnoreLocalEvent returning true suppresses both onMouseDown and text grabbing
        let countBeforeIgnore = mouseDownCount
        monitor.shouldIgnoreLocalEvent = { _ in true }
        monitor.handleLocalMouseDown(try Self.makeMouseEvent(type: .leftMouseDown, windowPoint: NSPoint(x: 40, y: 80), window: window))
        monitor.handleLocalMouseUp(try Self.makeMouseEvent(type: .leftMouseUp, windowPoint: NSPoint(x: 140, y: 80), window: window))
        try await Task.sleep(for: .milliseconds(35))
        #expect(mouseDownCount == countBeforeIgnore)
        #expect(received.count == 2)

        // 6. App policy uses AppIdentity.bundleIdentifier (excluded blocks; optionOnly requires Option)
        monitor.shouldIgnoreLocalEvent = nil
        Defaults[.excludedAppBundleIDs] = [AppIdentity.bundleIdentifier]
        monitor.handleLocalMouseDown(try Self.makeMouseEvent(type: .leftMouseDown, windowPoint: NSPoint(x: 40, y: 80), window: window))
        monitor.handleLocalMouseUp(try Self.makeMouseEvent(type: .leftMouseUp, windowPoint: NSPoint(x: 140, y: 80), window: window))
        try await Task.sleep(for: .milliseconds(35))
        #expect(received.count == 2)

        Defaults[.excludedAppBundleIDs] = []
        Defaults[.optionOnlyTriggerAppBundleIDs] = [AppIdentity.bundleIdentifier]
        monitor.handleLocalMouseDown(try Self.makeMouseEvent(type: .leftMouseDown, windowPoint: NSPoint(x: 40, y: 80), window: window))
        monitor.handleLocalMouseUp(try Self.makeMouseEvent(type: .leftMouseUp, windowPoint: NSPoint(x: 140, y: 80), window: window))
        try await Task.sleep(for: .milliseconds(35))
        #expect(received.count == 2)

        monitor.handleLocalMouseDown(try Self.makeMouseEvent(type: .leftMouseDown, windowPoint: NSPoint(x: 40, y: 80), window: window, modifiers: [.option]))
        monitor.handleLocalMouseUp(try Self.makeMouseEvent(type: .leftMouseUp, windowPoint: NSPoint(x: 140, y: 80), window: window, modifiers: [.option]))
        try await Task.sleep(for: .milliseconds(35))
        #expect(received.count == 3)

        // 7. Injected localTextGrabber fallback is respected
        Defaults[.optionOnlyTriggerAppBundleIDs] = []
        var grabberCalled = false
        monitor.localTextGrabber = { _, _, _ in
            grabberCalled = true
            return "SwiftUI Textual selection"
        }
        monitor.handleLocalMouseDown(try Self.makeMouseEvent(type: .leftMouseDown, windowPoint: NSPoint(x: 40, y: 80), window: window))
        monitor.handleLocalMouseUp(try Self.makeMouseEvent(type: .leftMouseUp, windowPoint: NSPoint(x: 140, y: 80), window: window))
        try await Task.sleep(for: .milliseconds(35))
        #expect(grabberCalled)
        #expect(received.last?.0 == "SwiftUI Textual selection")
        #expect(received.last?.2 == true)
    }

    @Test func appDelegateLocalSelectionExclusionAndPopupDismissAllowlist() throws {
        let triggerPanel = TriggerIconPanel()
        #expect(triggerPanel.level == NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + 1))

        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        let triggerController = TriggerIconController(
            pasteboard: pasteboard,
            suppressWindowOrdering: true,
            urlOpener: { _ in true },
            onPasteboardWrite: { _ in }
        )
        defer { triggerController.dismissSilently() }
        triggerController.show(text: "recursive", near: NSPoint(x: 300, y: 300), context: .selection, isLocalSelection: true)

        let activeTriggerPanel = try #require(triggerController.testingPanel)
        #expect(triggerController.ownsWindow(activeTriggerPanel))
        #expect(triggerController.ownsWindow(triggerPanel))

        // 1. Trigger panel & CopyToastPanel are ignored by local selection monitor
        #expect(AppDelegate.shouldIgnoreLocalSelection(
            in: activeTriggerPanel,
            locationInWindow: NSPoint(x: 10, y: 10)
        ) { triggerController.ownsWindow($0) })

        let toastPanel = CopyToastPanel()
        let toastEvent = try Self.makeMouseEvent(type: .leftMouseDown, windowPoint: NSPoint(x: 10, y: 10), window: toastPanel)
        #expect(AppDelegate.shouldIgnoreLocalSelectionEvent(toastEvent) { triggerController.ownsWindow($0) })

        // 2. PopupPanel: resize edge, isUserResizing, and non-text AppKit controls are ignored; NSTextView interior is allowed
        let popupPanel = PopupPanel(contentRect: NSRect(x: 200, y: 200, width: 420, height: 320))
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 420, height: 320))
        let textView = NSTextView(frame: NSRect(x: 40, y: 120, width: 320, height: 140))
        let button = NSButton(frame: NSRect(x: 40, y: 40, width: 80, height: 28))
        let slider = NSSlider(frame: NSRect(x: 140, y: 40, width: 100, height: 24))
        let scroller = NSScroller(frame: NSRect(x: 370, y: 120, width: 15, height: 140))
        root.addSubview(textView)
        root.addSubview(button)
        root.addSubview(slider)
        root.addSubview(scroller)
        popupPanel.contentView = root

        // Edge hit (resize border) -> ignored
        #expect(AppDelegate.shouldIgnoreLocalSelection(
            in: popupPanel,
            locationInWindow: NSPoint(x: 2, y: 160)
        ) { triggerController.ownsWindow($0) })

        // Button / Slider / Scroller -> ignored
        #expect(AppDelegate.shouldIgnoreLocalSelection(
            in: popupPanel,
            locationInWindow: NSPoint(x: 60, y: 50)
        ) { triggerController.ownsWindow($0) })
        #expect(AppDelegate.shouldIgnoreLocalSelection(
            in: popupPanel,
            locationInWindow: NSPoint(x: 180, y: 50)
        ) { triggerController.ownsWindow($0) })
        #expect(AppDelegate.shouldIgnoreLocalSelection(
            in: popupPanel,
            locationInWindow: NSPoint(x: 376, y: 180)
        ) { triggerController.ownsWindow($0) })

        // NSTextView interior -> allowed
        #expect(!AppDelegate.shouldIgnoreLocalSelection(
            in: popupPanel,
            locationInWindow: NSPoint(x: 120, y: 180)
        ) { triggerController.ownsWindow($0) })

        // Active user resize -> ignored even on interior
        popupPanel.isUserResizing = true
        #expect(AppDelegate.shouldIgnoreLocalSelection(
            in: popupPanel,
            locationInWindow: NSPoint(x: 120, y: 180)
        ) { triggerController.ownsWindow($0) })
        popupPanel.isUserResizing = false

        // Live NSEvent path with non-deferred window confirms event wrapper delegates accurately
        let hostWindow = NSWindow(
            contentRect: NSRect(x: 100, y: 100, width: 300, height: 200),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        let hostTextView = NSTextView(frame: NSRect(x: 20, y: 20, width: 260, height: 160))
        hostWindow.contentView?.addSubview(hostTextView)
        let hostTextEvent = try Self.makeMouseEvent(type: .leftMouseDown, windowPoint: NSPoint(x: 80, y: 80), window: hostWindow)
        #expect(!AppDelegate.shouldIgnoreLocalSelectionEvent(hostTextEvent) { triggerController.ownsWindow($0) })

        // 3. PopupDismissMonitor does NOT dismiss unpinned PopupPanel when clicking auxiliary trigger panel
        var dismissed = false
        let auxWindow = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 80, height: 80),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        let dismissMonitor = PopupDismissMonitor(
            panel: popupPanel,
            isPinned: { false },
            isAllowedWindow: { window in
                PopupDismissMonitor.isWindowOwnedByPanel(window, panel: popupPanel)
                    || triggerController.ownsWindow(window)
                    || window === auxWindow
            },
            onDismiss: { dismissed = true }
        )
        #expect(!dismissMonitor.shouldDismissForClick(in: activeTriggerPanel, locationInWindow: NSPoint(x: 12, y: 12)))
        let auxClickEvent = try Self.makeMouseEvent(type: .leftMouseDown, windowPoint: NSPoint(x: 20, y: 20), window: auxWindow)
        _ = dismissMonitor.handleLocalMouseDown(auxClickEvent)
        #expect(!dismissed)

        // Clicking an unrelated window still dismisses unpinned PopupPanel
        let externalWindow = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 200, height: 200),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        #expect(dismissMonitor.shouldDismissForClick(in: externalWindow, locationInWindow: NSPoint(x: 50, y: 50)))
    }

    @Test func popupPanelPreservesPositionWhenVisibleAndLocalSelectionSkipsRichClipboardCapture() async throws {
        let savedRemember = Defaults[.popupRememberPosition]
        let savedCaptureRich = Defaults[.captureRichText]
        let savedSmartMode = Defaults[.smartModeEnabled]
        defer {
            Defaults[.popupRememberPosition] = savedRemember
            Defaults[.captureRichText] = savedCaptureRich
            Defaults[.smartModeEnabled] = savedSmartMode
        }
        Defaults[.popupRememberPosition] = false
        Defaults[.captureRichText] = true
        Defaults[.smartModeEnabled] = false

        let registry = TranslationProviderRegistry(providers: [])
        let coordinator = TranslationCoordinator(
            permissionManager: PermissionManager(),
            registry: registry
        )
        let panelController = PopupPanelController(
            coordinator: coordinator,
            suppressWindowOrdering: true
        )
        defer { panelController.dismiss() }

        let triggerPanel = TriggerIconPanel()
        panelController.isAuxiliaryWindowAllowed = { $0 === triggerPanel }

        panelController.showAtCursor()
        let panel = try #require(panelController.testingPanel)
        #expect(panelController.isWindowAllowedByDismissMonitor(triggerPanel))

        let customOrigin = NSPoint(x: 333, y: 277)
        panel.setFrameOrigin(customOrigin)

        // Refreshing via recursive selection with preservePositionIfVisible: true must NOT jump position
        let pbCountBefore = NSPasteboard.general.changeCount
        await coordinator.translateTriggeredSelection("recursive test", allowRichClipboardCapture: false)
        panelController.showAtCursor(preservePositionIfVisible: true)

        #expect(NSPasteboard.general.changeCount == pbCountBefore)
        #expect(coordinator.canReplaceSelection == false)
        #expect(coordinator.sourceText == "recursive test")
        #expect(abs(panel.frame.origin.x - customOrigin.x) < 0.5)
        #expect(abs(panel.frame.origin.y - customOrigin.y) < 0.5)

        // Right-click Smart Mode with applySmartRouting: true & allowRichClipboardCapture: false
        // still runs SmartIntentRouter even when Defaults[.smartModeEnabled] == false
        await coordinator.triggerSmartSelection(
            "TypeError: Cannot read properties of undefined (reading 'foo')",
            applySmartRouting: true,
            allowRichClipboardCapture: false
        )
        #expect(NSPasteboard.general.changeCount == pbCountBefore)
        #expect(coordinator.canReplaceSelection == false)
        #expect(coordinator.activeAction == .explain)
        #expect(coordinator.smartDecision?.promptStyle == .explainError)
    }

    // MARK: - Capability 2 & 3: Smart Mode Action Mapping & Right-Click / Long-Press

    @Test func smartTrailingResolverSmartModeActionCoversAllSixIntentScenarios() throws {
        let disabledConfig = SmartIntentConfig(
            isEnabled: false,
            foreignLanguageThreshold: 0.80,
            useFrontmostAppContext: true,
            targetLanguage: "zh-Hans"
        )

        // 1. Error / stack trace -> 智能 · 解释报错 (ladybug)
        let errorAction = try #require(
            SmartTrailingResolver.smartModeAction(
                for: "Traceback (most recent call last):\n  File \"main.py\", line 12, in <module>\nValueError: invalid literal",
                config: disabledConfig
            )
        )
        #expect(errorAction.title == "智能 · 解释报错")
        #expect(errorAction.iconSystemName == "ladybug")
        #expect(errorAction.operation == .runSmartMode)
        #expect(errorAction.section == .context)
        let errorSubtitle = try #require(errorAction.subtitle)
        #expect(!errorSubtitle.isEmpty)

        // 2. Code / JSON / YAML / developer identifier -> 智能 · 解释代码 (chevron.left.forwardslash.chevron.right)
        let codeAction = SmartTrailingResolver.smartModeAction(
            for: "func greet(name: String) -> String { return \"Hi, \\(name)\" }",
            config: disabledConfig
        )
        #expect(codeAction?.title == "智能 · 解释代码")
        #expect(codeAction?.iconSystemName == "chevron.left.forwardslash.chevron.right")
        #expect(codeAction?.operation == .runSmartMode)

        let devIdentifierAction = SmartTrailingResolver.smartModeAction(
            for: "NSWorkspace.shared.frontmostApplication",
            config: disabledConfig,
            frontmostBundleID: "com.apple.dt.Xcode"
        )
        #expect(devIdentifierAction?.title == "智能 · 解释代码")
        #expect(devIdentifierAction?.iconSystemName == "chevron.left.forwardslash.chevron.right")

        // 3. Single English word -> 智能 · 词典释义 (character.book.closed)
        let dictAction = SmartTrailingResolver.smartModeAction(
            for: "serendipity",
            config: disabledConfig
        )
        #expect(dictAction?.title == "智能 · 词典释义")
        #expect(dictAction?.iconSystemName == "character.book.closed")
        #expect(dictAction?.operation == .runSmartMode)

        // 4. Long Chinese text (> 150 effective chars) -> 智能 · 要点总结 (list.bullet.rectangle)
        let longChinese = String(repeating: "结构化并发让异步任务的生命周期和取消传播变得清晰可控，", count: 10)
        let summaryAction = SmartTrailingResolver.smartModeAction(
            for: longChinese,
            config: disabledConfig
        )
        #expect(summaryAction?.title == "智能 · 要点总结")
        #expect(summaryAction?.iconSystemName == "list.bullet.rectangle")
        #expect(summaryAction?.operation == .runSmartMode)

        // 5. Foreign sentence -> 智能 · 智能翻译 (character.bubble)
        let foreignAction = SmartTrailingResolver.smartModeAction(
            for: "Swift structured concurrency provides compile-time isolation checks for safer asynchronous code.",
            config: disabledConfig
        )
        #expect(foreignAction?.title == "智能 · 智能翻译")
        #expect(foreignAction?.iconSystemName == "character.bubble")
        #expect(foreignAction?.operation == .runSmartMode)

        // 6. Short Chinese phrase -> 智能 · 智能解释 (sparkles)
        let explainAction = SmartTrailingResolver.smartModeAction(
            for: "什么是零拷贝架构",
            config: disabledConfig
        )
        #expect(explainAction?.title == "智能 · 智能解释")
        #expect(explainAction?.iconSystemName == "sparkles")
        #expect(explainAction?.operation == .runSmartMode)

        // Empty / whitespace -> nil
        #expect(SmartTrailingResolver.smartModeAction(for: "   \n  ", config: disabledConfig) == nil)
    }

    @Test func radialHubRightActionPrioritizesMicroDataThenSmartIntentThenFallback() {
        let vm = TriggerCapsuleViewModel()
        vm.visualTheme = .radialWheel

        // Fallback when neither primary nor smartIntentAction exists
        vm.smartResolution = .empty
        vm.smartIntentAction = nil
        #expect(vm.radialHubRightAction.title == "智能 · 更多")
        #expect(vm.radialHubRightAction.isContextualSmart == false)

        // SmartIntentAction shown when no micro-data primary exists
        let intent = SmartTrailingResolver.smartModeAction(for: "serendipity")
        vm.smartIntentAction = intent
        #expect(vm.radialHubRightAction.title == "智能 · 词典释义")
        #expect(vm.radialHubRightAction.iconSystemName == "character.book.closed")
        #expect(vm.radialHubRightAction.isContextualSmart == true)

        // Micro-data primary wins over smartIntentAction
        vm.smartResolution = SmartTrailingResolver.resolve(for: "#2563EB", config: .default)
        #expect(vm.radialHubRightAction.title == "#2563EB")
        #expect(vm.radialHubRightAction.isContextualSmart == true)
    }

    @Test func radialWheelRightLongPressTriggersOnceWithoutDuplicateOnMouseUpAndCancelsOnDragOut() async throws {
        #expect(RadialWheelInteractiveNSView.defaultRightLongPressThreshold == 0.28)

        let visualSize = TriggerRadialWheelMetrics.visualSize(forItemCount: 8, showLabels: true)
        let outerRadius = TriggerRadialWheelMetrics.outerRadius(forItemCount: 8, showLabels: true)
        let sectors = RadialSectorGeometry.sectors(count: 8)

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 320, height: 320),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        let wheelView = RadialWheelInteractiveNSView(frame: NSRect(origin: NSPoint(x: 40, y: 40), size: visualSize))
        wheelView.sectors = sectors
        wheelView.outerRadius = outerRadius
        wheelView.rightLongPressThreshold = 0.05
        window.contentView?.addSubview(wheelView)

        var rightSmartTriggers = 0
        wheelView.onRightSmartClick = { rightSmartTriggers += 1 }

        let localCenter = CGPoint(x: visualSize.width / 2, y: visualSize.height / 2)
        let hubPt = wheelView.convert(localCenter, to: nil)
        let outsidePt = wheelView.convert(CGPoint(x: localCenter.x, y: localCenter.y + outerRadius + 24), to: nil)

        // 1. Right-button long-press inside triggers at threshold; subsequent rightMouseUp does NOT double-fire
        wheelView.rightMouseDown(with: try Self.makeMouseEvent(type: .rightMouseDown, windowPoint: hubPt, window: window))
        #expect(wheelView.pressState == .holdingRightSmart(inside: true))
        #expect(rightSmartTriggers == 0)

        try await Task.sleep(for: .milliseconds(90))
        #expect(rightSmartTriggers == 1)
        #expect(wheelView.pressState == .idle)

        // Releasing right mouse button after long-press already fired must NOT trigger again
        wheelView.rightMouseUp(with: try Self.makeMouseEvent(type: .rightMouseUp, windowPoint: hubPt, window: window))
        #expect(rightSmartTriggers == 1)
        #expect(wheelView.pressState == .idle)

        // 2. Drag outside before threshold cancels timer and shows .holdingRightSmart(inside: false); release outside = 0 calls
        wheelView.rightMouseDown(with: try Self.makeMouseEvent(type: .rightMouseDown, windowPoint: hubPt, window: window))
        #expect(wheelView.pressState == .holdingRightSmart(inside: true))
        wheelView.rightMouseDragged(with: try Self.makeMouseEvent(type: .rightMouseDragged, windowPoint: outsidePt, window: window))
        #expect(wheelView.pressState == .holdingRightSmart(inside: false))
        try await Task.sleep(for: .milliseconds(90))
        #expect(rightSmartTriggers == 1) // Timer stayed cancelled while outside
        wheelView.rightMouseUp(with: try Self.makeMouseEvent(type: .rightMouseUp, windowPoint: outsidePt, window: window))
        #expect(rightSmartTriggers == 1)
        #expect(wheelView.pressState == .idle)

        // 3. Drag out then drag back in restarts timer and triggers at threshold without duplicate on mouseUp
        wheelView.rightMouseDown(with: try Self.makeMouseEvent(type: .rightMouseDown, windowPoint: hubPt, window: window))
        wheelView.rightMouseDragged(with: try Self.makeMouseEvent(type: .rightMouseDragged, windowPoint: outsidePt, window: window))
        #expect(wheelView.pressState == .holdingRightSmart(inside: false))
        wheelView.rightMouseDragged(with: try Self.makeMouseEvent(type: .rightMouseDragged, windowPoint: hubPt, window: window))
        #expect(wheelView.pressState == .holdingRightSmart(inside: true))
        try await Task.sleep(for: .milliseconds(90))
        #expect(rightSmartTriggers == 2)
        wheelView.rightMouseUp(with: try Self.makeMouseEvent(type: .rightMouseUp, windowPoint: hubPt, window: window))
        #expect(rightSmartTriggers == 2)

        // 4. Control+left long-press inside triggers once and ignores subsequent left mouseUp
        wheelView.mouseDown(with: try Self.makeMouseEvent(type: .leftMouseDown, windowPoint: hubPt, window: window, modifiers: [.control]))
        #expect(wheelView.pressState == .holdingRightSmart(inside: true))
        try await Task.sleep(for: .milliseconds(90))
        #expect(rightSmartTriggers == 3)
        wheelView.mouseUp(with: try Self.makeMouseEvent(type: .leftMouseUp, windowPoint: hubPt, window: window, modifiers: [.control]))
        #expect(rightSmartTriggers == 3)
    }

    @Test func collapsedBallInteractiveViewAndCrossExpansionRightHoldLifecycle() async throws {
        // 1. State machine .rightSmartHoldExpand expands immediately from .collapsed
        var sm = TriggerCapsuleStateMachine(mode: .clickTranslateHoverExpand)
        _ = sm.send(.show)
        #expect(sm.state == .collapsed)
        let expandEffects = sm.send(.rightSmartHoldExpand)
        #expect(sm.state == .expanded)
        #expect(expandEffects.contains(.expandWindow))
        #expect(expandEffects.contains(.cancelAutoDismissTimer))

        // 2. CollapsedBallInteractiveNSView hitTest, acceptsFirstMouse, menu(for:), left vs right/Control+left
        let ballWindow = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 80, height: 80),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        let ballView = CollapsedBallInteractiveNSView(frame: NSRect(x: 10, y: 10, width: 30, height: 30))
        ballWindow.contentView?.addSubview(ballView)

        var leftClicks = 0
        var rightStarts: [Bool] = []
        ballView.onLeftClick = { leftClicks += 1 }
        ballView.onRightSmartPressStart = { rightStarts.append($0) }

        #expect(ballView.acceptsFirstMouse(for: nil) == true)
        let centerPt = ballView.convert(NSPoint(x: 15, y: 15), to: nil)
        #expect(ballView.menu(for: try Self.makeMouseEvent(type: .rightMouseDown, windowPoint: centerPt, window: ballWindow)) == nil)
        // Superview coordinates: frame is (10,10,30,30), center (25,25), corner (10.5,10.5) is outside circle
        #expect(ballView.hitTest(NSPoint(x: 25, y: 25)) === ballView)
        #expect(ballView.hitTest(NSPoint(x: 10.5, y: 10.5)) == nil)

        ballView.mouseDown(with: try Self.makeMouseEvent(type: .leftMouseDown, windowPoint: centerPt, window: ballWindow))
        ballView.mouseUp(with: try Self.makeMouseEvent(type: .leftMouseUp, windowPoint: centerPt, window: ballWindow))
        #expect(leftClicks == 1)

        ballView.rightMouseDown(with: try Self.makeMouseEvent(type: .rightMouseDown, windowPoint: centerPt, window: ballWindow))
        ballView.mouseDown(with: try Self.makeMouseEvent(type: .leftMouseDown, windowPoint: centerPt, window: ballWindow, modifiers: [.control]))
        #expect(rightStarts == [false, true])

        // 3. TriggerIconController cross-expansion collapsed right-hold (0.28s timer + release guard + drag-out cancel)
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }

        var smartModeTriggered: [String] = []
        var primaryDirectTranslateTriggered: [String] = []
        let controller = TriggerIconController(
            pasteboard: pasteboard,
            suppressWindowOrdering: true,
            capsuleConfigProvider: { .default },
            smartCapsuleConfigProvider: { .default },
            visualThemeProvider: { .radialWheel },
            radialShowLabelsProvider: { true },
            rightLongPressThreshold: 0.05,
            urlOpener: { _ in true },
            onPasteboardWrite: { _ in }
        )
        defer { controller.dismissSilently() }
        controller.onPrimaryClickRequested = { primaryDirectTranslateTriggered.append($0) }
        controller.onSmartModeRequested = { smartModeTriggered.append($0) }

        // 3a. Long-press right button on collapsed ball expands immediately, shows Smart preview, opens menu at threshold,
        //     and releasing afterward does NOT close the menu or double-fire
        controller.show(text: "serendipity", near: NSPoint(x: 420, y: 420), context: .selection)
        #expect(!controller.viewModel.isExpanded)
        controller.triggerCollapsedRightSmartPressStartForTesting(isControlLeft: false)
        #expect(controller.viewModel.isExpanded)
        #expect(controller.testingIsTrackingCollapsedRightHold)
        #expect(controller.viewModel.externalWheelPressState == .holdingRightSmart(inside: true))

        let expandedFrame = try #require(controller.testingPanelFrame)
        let insideScreenPt = NSPoint(x: expandedFrame.midX, y: expandedFrame.midY)
        let outsideScreenPt = NSPoint(x: expandedFrame.maxX + 80, y: expandedFrame.maxY + 80)

        try await Task.sleep(for: .milliseconds(90))
        #expect(controller.testingMoreMenuVisible == true)
        #expect(controller.testingMoreMenuHighlightedIndex == 0)
        #expect(controller.testingMoreMenuItems.first?.title == "智能 · 词典释义")
        #expect(controller.viewModel.externalWheelPressState == nil)

        // Release inside after threshold -> menu stays open, tracking ends cleanly
        controller.triggerCollapsedRightSmartReleaseForTesting(at: insideScreenPt)
        #expect(!controller.testingIsTrackingCollapsedRightHold)
        #expect(controller.testingMoreMenuVisible == true)

        // Pressing Enter executes #1 (.runSmartMode -> onSmartModeRequested)
        #expect(controller.triggerMoreMenuKeyForTesting(keyCode: 36))
        #expect(smartModeTriggered == ["serendipity"])
        #expect(primaryDirectTranslateTriggered.isEmpty)

        // 3b. Drag out during collapsed right-hold -> shows cancel state, cancels timer, release outside = 0 menu / 0 callback
        controller.show(text: "serendipity", near: NSPoint(x: 420, y: 420), context: .selection)
        controller.triggerCollapsedRightSmartPressStartForTesting(isControlLeft: false)
        controller.triggerCollapsedRightSmartDragForTesting(to: outsideScreenPt)
        #expect(controller.viewModel.externalWheelPressState == .holdingRightSmart(inside: false))
        try await Task.sleep(for: .milliseconds(90))
        #expect(!controller.testingMoreMenuVisible)
        controller.triggerCollapsedRightSmartReleaseForTesting(at: outsideScreenPt)
        #expect(!controller.testingIsTrackingCollapsedRightHold)
        #expect(!controller.testingMoreMenuVisible)
        #expect(smartModeTriggered.count == 1)

        // 3c. Short right-click (released inside before threshold) triggers Smart Mode directly without opening MoreMenu
        controller.show(text: "serendipity", near: NSPoint(x: 420, y: 420), context: .selection)
        controller.triggerCollapsedRightSmartPressStartForTesting(isControlLeft: false)
        let shortFrame = try #require(controller.testingPanelFrame)
        controller.triggerCollapsedRightSmartReleaseForTesting(at: NSPoint(x: shortFrame.midX, y: shortFrame.midY))
        #expect(!controller.testingIsTrackingCollapsedRightHold)
        #expect(controller.testingMoreMenuVisible == false)
        #expect(smartModeTriggered == ["serendipity", "serendipity"])

        // 3d. Empty menu fallback calls onSmartModeRequested directly (never onPrimaryClickRequested)
        var disabledSmartCapsule = SmartCapsuleConfig.default
        disabledSmartCapsule.isEnabled = false
        let fallbackController = TriggerIconController(
            pasteboard: pasteboard,
            suppressWindowOrdering: true,
            capsuleConfigProvider: { .default },
            smartCapsuleConfigProvider: { disabledSmartCapsule },
            visualThemeProvider: { .radialWheel },
            radialShowLabelsProvider: { true },
            urlOpener: { _ in true },
            onPasteboardWrite: { _ in }
        )
        defer { fallbackController.dismissSilently() }
        var fallbackSmartTexts: [String] = []
        fallbackController.onSmartModeRequested = { fallbackSmartTexts.append($0) }
        // With empty smartResolution AND nil smartIntentAction (whitespace/empty text fallback test via direct empty menu)
        fallbackController.show(text: "   ", near: NSPoint(x: 420, y: 420), context: .selection)
        fallbackController.triggerExpandForTesting()
        fallbackController.triggerRadialHubRightClickForTesting()
        #expect(fallbackSmartTexts == ["   "])
    }

    @Test func staleFirstResponderNSTextViewSelectionDoesNotShadowDragInOtherWindowRegion() {
        let window = NSWindow(
            contentRect: NSRect(x: 100, y: 100, width: 420, height: 400),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        // Upper region simulating SourceInputView (y: 280...360 in window coordinates)
        let sourceTextView = NSTextView(frame: NSRect(x: 20, y: 280, width: 380, height: 80))
        sourceTextView.string = "stale source text"
        window.contentView?.addSubview(sourceTextView)
        #expect(window.makeFirstResponder(sourceTextView))
        sourceTextView.setSelectedRange(NSRange(location: 0, length: 12)) // "stale source"

        // Dragging in the lower result area (y: 60 in window coordinates, > 190pt away from sourceTextView)
        let lowerDown = window.convertPoint(toScreen: NSPoint(x: 40, y: 60))
        let lowerUp = window.convertPoint(toScreen: NSPoint(x: 160, y: 60))

        #expect(!SelectionMonitor.isPointNearTextView(lowerUp, fallbackPoint: lowerDown, textView: sourceTextView))

        var axFallbackCalls = 0
        let resultFromAX = SelectionMonitor.grabLocalSelectedText(
            in: window,
            at: lowerUp,
            fallbackPoint: lowerDown,
            axFallback: { _, _ in
                axFallbackCalls += 1
                return "result card selection"
            }
        )
        #expect(axFallbackCalls == 1)
        #expect(resultFromAX == "result card selection")

        // When AX fallback has no selection, stale NSTextView selection must NEVER leak through
        let emptyAXResult = SelectionMonitor.grabLocalSelectedText(
            in: window,
            at: lowerUp,
            fallbackPoint: lowerDown,
            axFallback: { _, _ in nil }
        )
        #expect(emptyAXResult == nil)

        // Dragging inside (or within 24pt tolerance of) sourceTextView reads NSTextView directly without hitting AX
        let nearUp = window.convertPoint(toScreen: NSPoint(x: 140, y: 262)) // 18pt below minY (280), within 24pt tolerance
        let nearDown = window.convertPoint(toScreen: NSPoint(x: 60, y: 310))
        var axCalledForNear = false
        let directResult = SelectionMonitor.grabLocalSelectedText(
            in: window,
            at: nearUp,
            fallbackPoint: nearDown,
            axFallback: { _, _ in
                axCalledForNear = true
                return "should not be used"
            }
        )
        #expect(!axCalledForNear)
        #expect(directResult == "stale source")

        // Pure AX focused-element 20pt tolerance check (AppKit bottom-left -> AX top-left)
        let screenHeight: CGFloat = 1000
        // AX frame: x: 120...500, y: 140...220 (AppKit y: 780...860)
        let axFrame = CGRect(x: 120, y: 140, width: 380, height: 80)
        // Inside AX frame
        #expect(AccessibilityGrabber.isPoint(CGPoint(x: 200, y: 820), orFallback: nil, withinAXFrame: axFrame, screenHeight: screenHeight))
        // Within 20pt tolerance via fallbackPoint
        #expect(AccessibilityGrabber.isPoint(CGPoint(x: 200, y: 500), orFallback: CGPoint(x: 200, y: 765), withinAXFrame: axFrame, screenHeight: screenHeight))
        // Both points far below (y = 500 -> axY = 500, outside 120...240)
        #expect(!AccessibilityGrabber.isPoint(CGPoint(x: 200, y: 500), orFallback: CGPoint(x: 140, y: 500), withinAXFrame: axFrame, screenHeight: screenHeight))
    }

    @Test func collapsedRightHoldIgnoresMouseExitedAndDoesNotCollapseMidHold() async throws {
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }

        let controller = TriggerIconController(
            pasteboard: pasteboard,
            suppressWindowOrdering: true,
            capsuleConfigProvider: { .default },
            smartCapsuleConfigProvider: { .default },
            visualThemeProvider: { .radialWheel },
            radialShowLabelsProvider: { true },
            rightLongPressThreshold: 0.06,
            urlOpener: { _ in true },
            onPasteboardWrite: { _ in }
        )
        defer { controller.dismissSilently() }

        controller.show(text: "serendipity", near: NSPoint(x: 420, y: 420), context: .selection)
        controller.triggerCollapsedRightSmartPressStartForTesting(isControlLeft: false)
        #expect(controller.viewModel.isExpanded)
        #expect(controller.testingIsTrackingCollapsedRightHold)

        let expandedFrame = try #require(controller.testingPanelFrame)
        let insidePt = NSPoint(x: expandedFrame.midX, y: expandedFrame.midY)
        let outsidePt = NSPoint(x: expandedFrame.maxX + 90, y: expandedFrame.maxY + 90)

        // Drag out of wheel and fire container mouseExited; hold outside longer than leaveGraceDelay (0.35s)
        controller.triggerCollapsedRightSmartDragForTesting(to: outsidePt)
        controller.triggerContainerMouseExitedForTesting()
        try await Task.sleep(for: .milliseconds(420))

        // Panel MUST remain expanded and tracking must still be active (never collapsed mid-hold!)
        #expect(controller.viewModel.isExpanded == true)
        #expect(controller.testingIsTrackingCollapsedRightHold == true)
        #expect(controller.viewModel.externalWheelPressState == .holdingRightSmart(inside: false))
        #expect(controller.testingMoreMenuVisible == false)

        // Dragging back inside restarts the 0.06s timer and opens the Smart menu cleanly
        controller.triggerCollapsedRightSmartDragForTesting(to: insidePt)
        #expect(controller.viewModel.externalWheelPressState == .holdingRightSmart(inside: true))
        try await Task.sleep(for: .milliseconds(100))
        #expect(controller.testingMoreMenuVisible == true)

        controller.triggerCollapsedRightSmartReleaseForTesting(at: insidePt)
        #expect(!controller.testingIsTrackingCollapsedRightHold)
        #expect(controller.testingMoreMenuVisible == true)
    }

    // MARK: - QA R1 Regression Tests (P0-1, P1-1..P1-3, P2-1..P2-5)

    @Test func p0_1_secureTextControlsBlockLocalSelectionAndShortCircuitAXFallback() async throws {
        let savedAutoDetect = Defaults[.isAutoDetectEnabled]
        defer { Defaults[.isAutoDetectEnabled] = savedAutoDetect }
        Defaults[.isAutoDetectEnabled] = true

        // 1. Real NSSecureTextField & NSSecureTextView inside a Settings-like window
        let window = NSWindow(
            contentRect: NSRect(x: 100, y: 100, width: 420, height: 280),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        let secureField = NSSecureTextField(frame: NSRect(x: 20, y: 200, width: 320, height: 28))
        secureField.stringValue = "sk-proj-super-secret-api-key-9999"
        let innerSecureChild = NSView(frame: NSRect(x: 4, y: 4, width: 100, height: 20))
        secureField.addSubview(innerSecureChild)

        let swiftUISecureBacking = FakeSwiftUISecureFieldHostView(frame: NSRect(x: 20, y: 140, width: 320, height: 28))
        let flagSecureView = FakeIsSecureTextFieldFlagView(frame: NSRect(x: 20, y: 90, width: 320, height: 28))
        let plainTextView = NSTextView(frame: NSRect(x: 20, y: 20, width: 320, height: 50))
        plainTextView.string = "ordinary editable text"

        window.contentView?.addSubview(secureField)
        window.contentView?.addSubview(swiftUISecureBacking)
        window.contentView?.addSubview(flagSecureView)
        window.contentView?.addSubview(plainTextView)

        #expect(secureField.cell?.accessibilitySubrole() == .secureTextField)

        // AppDelegate.shouldIgnoreLocalSelection rejects direct hit, descendant hit, SwiftUI SecureField, and isSecureTextField flag
        let secureFieldCenter = NSPoint(x: secureField.frame.midX, y: secureField.frame.midY)
        let innerChildPoint = NSPoint(x: secureField.frame.minX + 12, y: secureField.frame.minY + 10)
        let swiftUISecureCenter = NSPoint(x: swiftUISecureBacking.frame.midX, y: swiftUISecureBacking.frame.midY)
        let flagSecureCenter = NSPoint(x: flagSecureView.frame.midX, y: flagSecureView.frame.midY)
        let plainCenter = NSPoint(x: plainTextView.frame.midX, y: plainTextView.frame.midY)

        #expect(AppDelegate.shouldIgnoreLocalSelection(in: window, locationInWindow: secureFieldCenter, ownsTriggerWindow: { _ in false }))
        #expect(AppDelegate.shouldIgnoreLocalSelection(in: window, locationInWindow: innerChildPoint, ownsTriggerWindow: { _ in false }))
        #expect(AppDelegate.shouldIgnoreLocalSelection(in: window, locationInWindow: swiftUISecureCenter, ownsTriggerWindow: { _ in false }))
        #expect(AppDelegate.shouldIgnoreLocalSelection(in: window, locationInWindow: flagSecureCenter, ownsTriggerWindow: { _ in false }))
        #expect(!AppDelegate.shouldIgnoreLocalSelection(in: window, locationInWindow: plainCenter, ownsTriggerWindow: { _ in false }))

        // 2. Real AppKit NSSecureTextView (obtained via window.fieldEditor for NSSecureTextField)
        //    & generic field-editor NSTextView with NSSecureTextField delegate
        let secureTextView = try #require(window.fieldEditor(true, for: secureField) as? NSTextView)
        #expect(NSStringFromClass(type(of: secureTextView)).contains("SecureTextView"))
        secureTextView.string = "sk-ant-secret-key-0001"
        secureTextView.setSelectedRange(NSRange(location: 0, length: secureTextView.string.count))
        #expect(SelectionMonitor.selectedText(from: secureTextView) == nil)

        let fieldEditor = NSTextView(frame: NSRect(x: 20, y: 200, width: 320, height: 28))
        fieldEditor.isFieldEditor = true
        fieldEditor.setValue(secureField, forKey: "delegate")
        #expect((fieldEditor as NSText).delegate === secureField)
        fieldEditor.string = "sk-field-editor-secret-0002"
        fieldEditor.setSelectedRange(NSRange(location: 0, length: fieldEditor.string.count))
        #expect(SelectionMonitor.selectedText(from: fieldEditor) == nil)

        // 3. grabLocalSelectedText MUST short-circuit return nil and NEVER call axFallback
        var axFallbackCalls = 0
        let countingFallback: @MainActor (CGPoint, CGPoint?) -> String? = { _, _ in
            axFallbackCalls += 1
            return "leaked-from-ax"
        }

        // 3a. Hit on NSSecureTextField when firstResponder is NOT even set
        let secureScreenPt = window.convertPoint(toScreen: secureFieldCenter)
        let plainScreenPt = window.convertPoint(toScreen: plainCenter)
        #expect(SelectionMonitor.grabLocalSelectedText(in: window, at: secureScreenPt, fallbackPoint: nil, axFallback: countingFallback) == nil)
        #expect(SelectionMonitor.grabLocalSelectedText(in: window, at: plainScreenPt, fallbackPoint: secureScreenPt, axFallback: countingFallback) == nil)
        #expect(axFallbackCalls == 0)

        // 3b. Focus real NSSecureTextField -> AppKit installs NSSecureTextView as window.firstResponder -> short-circuit even if click point is elsewhere
        #expect(window.makeFirstResponder(secureField))
        #expect(SelectionMonitor.isSecureTextResponder(window.firstResponder))
        #expect(AppDelegate.shouldIgnoreLocalSelection(in: window, locationInWindow: plainCenter, ownsTriggerWindow: { _ in false }))
        #expect(SelectionMonitor.grabLocalSelectedText(in: window, at: plainScreenPt, fallbackPoint: nil, axFallback: countingFallback) == nil)
        #expect(axFallbackCalls == 0)

        // 3c. firstResponder is a generic field-editor NSTextView whose delegate is NSSecureTextField -> short-circuit
        window.contentView?.addSubview(fieldEditor)
        #expect(window.makeFirstResponder(fieldEditor))
        #expect(AppDelegate.shouldIgnoreLocalSelection(in: window, locationInWindow: plainCenter, ownsTriggerWindow: { _ in false }))
        #expect(SelectionMonitor.grabLocalSelectedText(in: window, at: plainScreenPt, fallbackPoint: nil, axFallback: countingFallback) == nil)
        #expect(axFallbackCalls == 0)
        fieldEditor.removeFromSuperview()

        // 3d. SelectionMonitor local mouse down/up directly rejects secure field drag without firing callback
        #expect(window.makeFirstResponder(nil))
        let monitor = SelectionMonitor()
        monitor.localSelectionSettleDelay = .zero
        var delivered: [String] = []
        monitor.onTextSelectedWithOrigin = { text, _, _ in delivered.append(text) }
        monitor.localTextGrabber = { _, _, _ in "should-never-run" }
        let downEvent = try Self.makeMouseEvent(
            type: .leftMouseDown,
            windowPoint: NSPoint(x: secureField.frame.minX + 5, y: secureField.frame.midY),
            window: window
        )
        let upEvent = try Self.makeMouseEvent(
            type: .leftMouseUp,
            windowPoint: NSPoint(x: secureField.frame.maxX - 5, y: secureField.frame.midY),
            window: window
        )
        monitor.handleLocalMouseDown(downEvent)
        monitor.handleLocalMouseUp(upEvent)
        try await Task.sleep(for: .milliseconds(30))
        #expect(delivered.isEmpty)

        // 4. AccessibilityGrabber kAXSecureTextFieldSubrole & parent-chain short-circuit
        #expect(AccessibilityGrabber.isSecureAXAttributes(role: "AXTextField", subrole: kAXSecureTextFieldSubrole as String))
        #expect(AccessibilityGrabber.isSecureAXAttributes(role: "AXSecureTextField", subrole: nil))
        #expect(!AccessibilityGrabber.isSecureAXAttributes(role: "AXTextField", subrole: "AXSearchField"))

        let outerParent = MockAXNode(role: "AXGroup", subrole: nil, selectedText: "outer public text", parent: nil)
        let secureNode = MockAXNode(role: "AXTextField", subrole: kAXSecureTextFieldSubrole as String, selectedText: "sk-ax-secret", parent: outerParent)
        let childLeaf = MockAXNode(role: "AXStaticText", subrole: nil, selectedText: "sk-leaf-secret", parent: secureNode)

        var selectedTextReads = 0
        let directSecureResult = AccessibilityGrabber.readSelectedTextInHierarchy(
            startingAt: secureNode,
            maxParentHops: 4,
            roleOf: \.role,
            subroleOf: \.subrole,
            selectedTextOf: { node in
                selectedTextReads += 1
                return node.selectedText
            },
            parentOf: \.parent
        )
        #expect(directSecureResult == .blockedSecure)
        #expect(selectedTextReads == 0)

        let childOfSecureResult = AccessibilityGrabber.readSelectedTextInHierarchy(
            startingAt: childLeaf,
            maxParentHops: 4,
            roleOf: \.role,
            subroleOf: \.subrole,
            selectedTextOf: { node in
                selectedTextReads += 1
                return node.selectedText
            },
            parentOf: \.parent
        )
        #expect(childOfSecureResult == .blockedSecure)
        #expect(selectedTextReads == 0)

        let normalNode = MockAXNode(role: "AXTextField", subrole: nil, selectedText: "safe text", parent: outerParent)
        let normalResult = AccessibilityGrabber.readSelectedTextInHierarchy(
            startingAt: normalNode,
            maxParentHops: 4,
            roleOf: \.role,
            subroleOf: \.subrole,
            selectedTextOf: \.selectedText,
            parentOf: \.parent
        )
        #expect(normalResult == .text("safe text"))
    }

    @Test func p1_1_rightSmartHoldExpandHasLeaveGraceClosureInHoverAndClickModes() {
        for mode in [TriggerActivationMode.hover, TriggerActivationMode.click] {
            var sm = TriggerCapsuleStateMachine(mode: mode)
            _ = sm.send(.show)
            #expect(sm.state == .collapsed)

            let expandEffects = sm.send(.rightSmartHoldExpand)
            #expect(sm.state == .expanded)
            #expect(expandEffects.contains(.expandWindow))

            // Mouse exits while expanded -> must enter .leavingGrace and start leaveGraceTimer
            let exitEffects = sm.send(.mouseExited)
            #expect(sm.state == .leavingGrace)
            #expect(exitEffects == [.startLeaveGraceTimer(TriggerCapsuleMetrics.leaveGraceDelay)])

            // Mouse re-enters during leavingGrace -> must return to .expanded and cancel timer
            let reenterEffects = sm.send(.mouseEntered)
            #expect(sm.state == .expanded)
            #expect(reenterEffects == [.cancelLeaveGraceTimer])

            // Mouse exits again and leaveGraceTimer fires -> collapses cleanly back to .collapsed
            _ = sm.send(.mouseExited)
            #expect(sm.state == .leavingGrace)
            let collapseEffects = sm.send(.leaveGraceFired)
            #expect(sm.state == .collapsed)
            #expect(collapseEffects.contains(.collapseWindow))
            #expect(collapseEffects.contains(.startAutoDismissTimer(TriggerCapsuleMetrics.collapsedAutoDismissDelay)))

            // Auto-dismiss fires -> cleanly returns to .hidden (no absorbing state)
            let dismissEffects = sm.send(.autoDismissFired)
            #expect(sm.state == .hidden)
            #expect(dismissEffects.contains(.dismissWindow))
        }
    }

    @Test func p1_2_expandedRadialWheelHoldPastLeaveGraceDoesNotCollapseAndRecoversOnReleaseOutside() async throws {
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }

        let controller = TriggerIconController(
            pasteboard: pasteboard,
            suppressWindowOrdering: true,
            capsuleConfigProvider: { .default },
            smartCapsuleConfigProvider: { .default },
            visualThemeProvider: { .radialWheel },
            radialShowLabelsProvider: { true },
            urlOpener: { _ in true },
            onPasteboardWrite: { _ in }
        )
        defer { controller.dismissSilently() }

        controller.show(text: "serendipity", near: NSPoint(x: 420, y: 420), context: .selection)
        controller.triggerExpandForTesting()
        #expect(controller.viewModel.isExpanded == true)

        let expandedFrame = try #require(controller.testingPanelFrame)
        let insidePt = NSPoint(x: expandedFrame.midX, y: expandedFrame.midY)
        let outsidePt = NSPoint(x: expandedFrame.maxX + 90, y: expandedFrame.maxY + 90)

        // Start holding on expanded wheel, then drag outside and fire container mouseExited for > 0.35s
        controller.triggerRadialWheelHoldingChangedForTesting(true)
        #expect(controller.testingIsRadialWheelHolding == true)
        controller.triggerContainerMouseExitedForTesting()
        try await Task.sleep(for: .milliseconds(420))

        // Must NOT collapse mid-hold
        #expect(controller.viewModel.isExpanded == true)
        #expect(controller.testingIsRadialWheelHolding == true)

        // Releasing while pointer is inside keeps wheel expanded
        controller.triggerRadialWheelHoldingChangedForTesting(false, pointerLocation: insidePt)
        #expect(controller.testingIsRadialWheelHolding == false)
        try await Task.sleep(for: .milliseconds(420))
        #expect(controller.viewModel.isExpanded == true)

        // Hold again, drag outside, then release outside -> must synthesize .mouseExited and collapse after 0.35s
        controller.triggerRadialWheelHoldingChangedForTesting(true)
        controller.triggerContainerMouseExitedForTesting()
        controller.triggerRadialWheelHoldingChangedForTesting(false, pointerLocation: outsidePt)
        #expect(controller.testingIsRadialWheelHolding == false)
        try await Task.sleep(for: .milliseconds(420))
        #expect(controller.viewModel.isExpanded == false)

        // dismissSilently resets holding state unconditionally
        controller.triggerExpandForTesting()
        controller.triggerRadialWheelHoldingChangedForTesting(true)
        #expect(controller.testingIsRadialWheelHolding == true)
        controller.dismissSilently()
        #expect(controller.testingIsRadialWheelHolding == false)
    }

    @Test func p1_3_recursiveSelectionDisablesCanReplaceSelectionForTargetedStyledAndCustomPrompts() {
        let permissions = GrantedPermissionStub()
        let coordinator = TranslationCoordinator(
            permissionManager: permissions,
            registry: TranslationProviderRegistry(providers: [])
        )

        var dismissCount = 0

        // 1. Recursive targeted translation: canReplaceSelection == false and replaceSelectionInFrontmostApp refuses ⌘V
        coordinator.triggerTargetedTranslation(
            text: "Hello world",
            targetLanguageCode: "ja",
            allowReplaceSelection: false
        )
        #expect(coordinator.canReplaceSelection == false)
        #expect(!coordinator.replaceSelectionInFrontmostApp(with: "こんにちは世界") { dismissCount += 1 })
        #expect(dismissCount == 0)

        // 2. Recursive styled explain (KISS / ELI5): canReplaceSelection == false
        coordinator.triggerStyledExplain(
            text: "Hello world",
            style: .kiss,
            allowReplaceSelection: false
        )
        #expect(coordinator.canReplaceSelection == false)
        #expect(!coordinator.replaceSelectionInFrontmostApp(with: "解释结果") { dismissCount += 1 })
        #expect(dismissCount == 0)

        // 3. Recursive custom prompt action: canReplaceSelection == false
        coordinator.triggerCustomPromptAction(
            title: "润色",
            instruction: "请润色以下文本",
            text: "Hello world",
            allowReplaceSelection: false
        )
        #expect(coordinator.canReplaceSelection == false)
        #expect(!coordinator.replaceSelectionInFrontmostApp(with: "润色结果") { dismissCount += 1 })
        #expect(dismissCount == 0)

        // 4. External selection (default allowReplaceSelection == true) preserves canReplaceSelection == true
        coordinator.triggerTargetedTranslation(text: "Hello world", targetLanguageCode: "ja")
        #expect(coordinator.canReplaceSelection == true)

        coordinator.triggerStyledExplain(text: "Hello world", style: .eli5)
        #expect(coordinator.canReplaceSelection == true)

        coordinator.triggerCustomPromptAction(title: "润色", instruction: "请润色", text: "Hello world")
        #expect(coordinator.canReplaceSelection == true)
    }

    @Test func p2_1_smartSelectionFrontmostBundleIDOverrideAlignsLocalPreviewAndExecution() async {
        let savedTarget = Defaults[.targetLanguage]
        let savedUseAppContext = Defaults[.smartModeUseAppContext]
        let savedThreshold = Defaults[.smartModeForeignThreshold]
        defer {
            Defaults[.targetLanguage] = savedTarget
            Defaults[.smartModeUseAppContext] = savedUseAppContext
            Defaults[.smartModeForeignThreshold] = savedThreshold
        }
        Defaults[.targetLanguage] = "zh-Hans"
        Defaults[.smartModeUseAppContext] = true
        Defaults[.smartModeForeignThreshold] = 0.80

        let technicalIdentifier = "NSWorkspace.shared.frontmostApplication"
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }

        // TriggerIconController preview for recursive local selection while Xcode is frontmost
        let controller = TriggerIconController(
            pasteboard: pasteboard,
            suppressWindowOrdering: true,
            frontmostBundleIDProvider: { "com.apple.dt.Xcode" },
            visualThemeProvider: { .radialWheel },
            urlOpener: { _ in true },
            onPasteboardWrite: { _ in }
        )
        defer { controller.dismissSilently() }
        controller.show(
            text: technicalIdentifier,
            near: NSPoint(x: 420, y: 420),
            context: .selection,
            isLocalSelection: true
        )
        let previewDecision = SmartIntentRouter.route(
            text: technicalIdentifier,
            source: .selection,
            config: SmartIntentConfig(isEnabled: true, foreignLanguageThreshold: 0.80, useFrontmostAppContext: true, targetLanguage: "zh-Hans"),
            frontmostBundleID: AppIdentity.bundleIdentifier
        )
        #expect(previewDecision.appCategory == .neutral)
        #expect(previewDecision.recommendedSlot == .translate)
        #expect(controller.viewModel.smartIntentAction?.title == "智能 · 智能翻译")

        // TranslationCoordinator with Xcode as frontmost app:
        // - Without override (external Xcode selection): routes to .explain (.developer)
        // - With override = AppIdentity.bundleIdentifier (recursive in-app selection): routes to .translate (.neutral), matching preview 1:1
        let coordinator = TranslationCoordinator(
            permissionManager: GrantedPermissionStub(),
            registry: TranslationProviderRegistry(providers: []),
            frontmostBundleIDProvider: { "com.apple.dt.Xcode" }
        )

        await coordinator.triggerSmartSelection(
            technicalIdentifier,
            applySmartRouting: true,
            allowRichClipboardCapture: false,
            frontmostBundleIDOverride: nil
        )
        #expect(coordinator.smartDecision?.appCategory == .developer)
        #expect(coordinator.smartDecision?.recommendedSlot == .explain)
        #expect(coordinator.activeAction == .explain)

        await coordinator.triggerSmartSelection(
            technicalIdentifier,
            applySmartRouting: true,
            allowRichClipboardCapture: false,
            frontmostBundleIDOverride: AppIdentity.bundleIdentifier
        )
        #expect(coordinator.smartDecision?.appCategory == .neutral)
        #expect(coordinator.smartDecision?.recommendedSlot == .translate)
        #expect(coordinator.activeAction == .translate)
        #expect(coordinator.canReplaceSelection == false)
    }

    @Test func p2_2_isPointNearTextViewRejectsHiddenAndZeroVisibleRectTextViews() {
        let window = NSWindow(
            contentRect: NSRect(x: 100, y: 100, width: 420, height: 320),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )

        // 1. Directly hidden textView is rejected even when point is right on its center
        let hiddenTextView = NSTextView(frame: NSRect(x: 20, y: 20, width: 300, height: 80))
        hiddenTextView.isHidden = true
        window.contentView?.addSubview(hiddenTextView)
        let hiddenCenter = window.convertPoint(toScreen: NSPoint(x: 170, y: 60))
        #expect(!SelectionMonitor.isPointNearTextView(hiddenCenter, fallbackPoint: hiddenCenter, textView: hiddenTextView))

        // 2. Visible textView inside a hidden ancestor container is rejected
        let hiddenAncestor = NSView(frame: NSRect(x: 20, y: 120, width: 300, height: 80))
        hiddenAncestor.isHidden = true
        let childTextView = NSTextView(frame: NSRect(x: 0, y: 0, width: 300, height: 80))
        hiddenAncestor.addSubview(childTextView)
        window.contentView?.addSubview(hiddenAncestor)
        let childCenter = window.convertPoint(toScreen: NSPoint(x: 170, y: 160))
        #expect(!SelectionMonitor.isPointNearTextView(childCenter, fallbackPoint: childCenter, textView: childTextView))

        // 3. TextView with empty visibleRect (clipped out inside zero-size clip container) is rejected — never falls back to full bounds
        let zeroClipView = NSClipView(frame: NSRect(x: 20, y: 220, width: 0, height: 0))
        let clippedTextView = NSTextView(frame: NSRect(x: 0, y: 0, width: 300, height: 80))
        zeroClipView.documentView = clippedTextView
        window.contentView?.addSubview(zeroClipView)
        let clippedCenter = window.convertPoint(toScreen: NSPoint(x: 100, y: 260))
        #expect(clippedTextView.visibleRect.intersection(clippedTextView.bounds).isEmpty)
        #expect(!SelectionMonitor.isPointNearTextView(clippedCenter, fallbackPoint: clippedCenter, textView: clippedTextView))
    }

    @Test func p2_4_collapsedRightHoldEscapeAndGlobalMouseUpCleanUpStateAndMonitors() async throws {
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }

        let controller = TriggerIconController(
            pasteboard: pasteboard,
            suppressWindowOrdering: true,
            capsuleConfigProvider: { .default },
            smartCapsuleConfigProvider: { .default },
            visualThemeProvider: { .radialWheel },
            radialShowLabelsProvider: { true },
            rightLongPressThreshold: 0.06,
            urlOpener: { _ in true },
            onPasteboardWrite: { _ in }
        )
        defer { controller.dismissSilently() }

        // 1. Escape key cancels collapsed right-hold immediately, removes monitors, and prevents long-press firing
        controller.show(text: "serendipity", near: NSPoint(x: 420, y: 420), context: .selection)
        controller.triggerCollapsedRightSmartPressStartForTesting(isControlLeft: false)
        #expect(controller.testingIsTrackingCollapsedRightHold == true)
        #expect(controller.testingHasActiveCollapsedRightHoldLocalMonitor == true)

        let expandedFrame = try #require(controller.testingPanelFrame)
        let outsidePt = NSPoint(x: expandedFrame.maxX + 90, y: expandedFrame.maxY + 90)

        // Non-Escape key is ignored
        #expect(!controller.triggerCollapsedRightHoldKeyDownForTesting(keyCode: 49, pointerLocation: outsidePt))
        #expect(controller.testingIsTrackingCollapsedRightHold == true)

        // Escape key (keyCode 53) cancels immediately & removes all monitors
        #expect(controller.triggerCollapsedRightHoldKeyDownForTesting(keyCode: 53, pointerLocation: outsidePt))
        #expect(controller.testingIsTrackingCollapsedRightHold == false)
        #expect(!controller.testingHasAnyCollapsedRightHoldMonitor)
        #expect(controller.viewModel.externalWheelPressState == nil)
        try await Task.sleep(for: .milliseconds(90))
        #expect(!controller.testingMoreMenuVisible)

        // 2. Cross-window global rightMouseUp cleans up tracking and monitors when released outside
        controller.show(text: "serendipity", near: NSPoint(x: 420, y: 420), context: .selection)
        controller.triggerCollapsedRightSmartPressStartForTesting(isControlLeft: false)
        #expect(controller.testingIsTrackingCollapsedRightHold == true)
        #expect(controller.testingHasActiveCollapsedRightHoldLocalMonitor == true)

        let frame2 = try #require(controller.testingPanelFrame)
        let outsidePt2 = NSPoint(x: frame2.maxX + 90, y: frame2.maxY + 90)
        // Wrong button (leftMouseUp) during right-button hold is ignored
        controller.triggerCollapsedRightHoldGlobalMouseUpForTesting(type: .leftMouseUp, at: outsidePt2)
        #expect(controller.testingIsTrackingCollapsedRightHold == true)
        // Matching rightMouseUp cleans up tracking + monitors and triggers exit
        controller.triggerCollapsedRightHoldGlobalMouseUpForTesting(type: .rightMouseUp, at: outsidePt2)
        #expect(controller.testingIsTrackingCollapsedRightHold == false)
        #expect(!controller.testingHasAnyCollapsedRightHoldMonitor)
        #expect(!controller.testingMoreMenuVisible)

        // 3. Control+left hold cleans up on matching global leftMouseUp (and ignores rightMouseUp)
        controller.show(text: "serendipity", near: NSPoint(x: 420, y: 420), context: .selection)
        controller.triggerCollapsedRightSmartPressStartForTesting(isControlLeft: true)
        controller.triggerCollapsedRightHoldGlobalMouseUpForTesting(type: .rightMouseUp, at: outsidePt2)
        #expect(controller.testingIsTrackingCollapsedRightHold == true)
        controller.triggerCollapsedRightHoldGlobalMouseUpForTesting(type: .leftMouseUp, at: outsidePt2)
        #expect(controller.testingIsTrackingCollapsedRightHold == false)
        #expect(!controller.testingHasAnyCollapsedRightHoldMonitor)
    }

    @Test func p2_5_leftClicksAlwaysDirectTranslateEvenWhenSmartModeEnabledWhileTranslateSmartPreservesRouting() async {
        let savedSmartMode = Defaults[.smartModeEnabled]
        let savedTarget = Defaults[.targetLanguage]
        let savedCaptureRich = Defaults[.captureRichText]
        defer {
            Defaults[.smartModeEnabled] = savedSmartMode
            Defaults[.targetLanguage] = savedTarget
            Defaults[.captureRichText] = savedCaptureRich
        }
        Defaults[.smartModeEnabled] = true
        Defaults[.targetLanguage] = "zh-Hans"
        Defaults[.captureRichText] = false

        // Chinese question phrase that SmartIntentRouter routes to .explain (NOT .translate)
        let chinesePhrase = "什么是零拷贝架构"
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }

        let controller = TriggerIconController(
            pasteboard: pasteboard,
            suppressWindowOrdering: true,
            visualThemeProvider: { .radialWheel },
            urlOpener: { _ in true },
            onPasteboardWrite: { _ in }
        )
        defer { controller.dismissSilently() }

        let coordinator = TranslationCoordinator(
            permissionManager: GrantedPermissionStub(),
            registry: TranslationProviderRegistry(providers: []),
            resolveSmart: { .selection(.plain(chinesePhrase)) },
            frontmostBundleIDProvider: { "com.apple.TextEdit" },
            isCurrentAppActiveProvider: { false }
        )

        var primaryClicks: [String] = []
        var actionClicks: [(PopupActionSlot, String)] = []
        var smartClicks: [String] = []
        controller.onPrimaryClickRequested = { primaryClicks.append($0) }
        controller.onActionRequested = { actionClicks.append(($0, $1)) }
        controller.onSmartModeRequested = { smartClicks.append($0) }

        // 1. Left-clicking collapsed ball with Defaults[.smartModeEnabled] == true -> direct translate, never SmartIntentRouter
        controller.show(text: chinesePhrase, near: NSPoint(x: 420, y: 420), context: .selection)
        controller.triggerPrimaryClickForTesting()
        #expect(primaryClicks == [chinesePhrase])
        #expect(smartClicks.isEmpty)

        await coordinator.translateTriggeredSelection(chinesePhrase, allowRichClipboardCapture: false)
        #expect(coordinator.activeAction == .translate)
        #expect(coordinator.smartDecision == nil)

        // 2. Left-clicking expanded radial center hub with Defaults[.smartModeEnabled] == true -> direct translate
        controller.show(text: chinesePhrase, near: NSPoint(x: 420, y: 420), context: .selection)
        controller.triggerExpandForTesting()
        controller.triggerRadialHubLeftClickForTesting()
        #expect(actionClicks.count == 1)
        #expect(actionClicks.first?.0 == .translate)
        #expect(actionClicks.first?.1 == chinesePhrase)
        #expect(smartClicks.isEmpty)

        _ = await coordinator.triggerCapsuleAction(.translate, text: chinesePhrase, allowRichClipboardCapture: false)
        #expect(coordinator.activeAction == .translate)
        #expect(coordinator.smartDecision == nil)

        // 3. Global shortcut `translateSmart()` preserves SmartIntentRouter routing when Defaults[.smartModeEnabled] == true
        let smartResult = await coordinator.translateSmart()
        if case let .selection(doc) = smartResult {
            #expect(doc.markdown == chinesePhrase)
        } else {
            Issue.record("Expected .selection from translateSmart()")
        }
        #expect(coordinator.activeAction == .explain)
        #expect(coordinator.smartDecision?.recommendedSlot == .explain)
        #expect(coordinator.canReplaceSelection == true)
    }

    @Test func rightClickShortVsLongPressAndOuterSectorIsolation() async throws {
        // 1. Expanded radial wheel:
        //    - Center hub short right-click (< 0.28s) -> onRightSmartShortClick (direct Smart Mode)
        //    - Center hub long right-press (>= 0.28s) -> onRightSmartLongPress (SmartMoreMenuView)
        //    - Smart sector (index 7) long right-press -> onRightSmartLongPress; short release does NOT fire short-click
        //    - Outer ordinary sector (index 0) right-click & Control+Left -> strictly ignored
        let sectors = RadialSectorGeometry.sectors(count: 8)
        let innerRadius = TriggerRadialWheelMetrics.innerRadius
        let outerRadius = TriggerRadialWheelMetrics.outerRadius(forItemCount: 8, showLabels: true)
        let visualSize = TriggerRadialWheelMetrics.visualSize(forItemCount: 8, showLabels: true)

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 320, height: 320),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        let wheelView = RadialWheelInteractiveNSView(frame: NSRect(origin: NSPoint(x: 40, y: 40), size: visualSize))
        wheelView.sectors = sectors
        wheelView.smartSectorIndices = [7]
        wheelView.outerRadius = outerRadius
        wheelView.rightLongPressThreshold = 0.05
        window.contentView?.addSubview(wheelView)

        var shortClicks = 0
        var longPresses = 0
        var clickedSectors: [Int] = []
        wheelView.onRightSmartShortClick = { shortClicks += 1 }
        wheelView.onRightSmartLongPress = { longPresses += 1 }
        wheelView.onSectorClick = { clickedSectors.append($0) }

        let localCenter = CGPoint(x: visualSize.width / 2, y: visualSize.height / 2)
        let hubPt = wheelView.convert(localCenter, to: nil)
        let midR = (innerRadius + outerRadius) / 2
        let ordinarySectorPt = wheelView.convert(
            RadialSectorGeometry.labelPoint(center: localCenter, midDegrees: sectors[0].midDegrees, radius: midR),
            to: nil
        )
        let smartSectorPt = wheelView.convert(
            RadialSectorGeometry.labelPoint(center: localCenter, midDegrees: sectors[7].midDegrees, radius: midR),
            to: nil
        )
        let outsidePt = wheelView.convert(CGPoint(x: 2, y: 2), to: nil)

        // Center hub short right-click -> shortClicks == 1, longPresses == 0
        wheelView.rightMouseDown(with: try Self.makeMouseEvent(type: .rightMouseDown, windowPoint: hubPt, window: window))
        #expect(wheelView.pressState == .holdingRightSmart(inside: true))
        wheelView.rightMouseUp(with: try Self.makeMouseEvent(type: .rightMouseUp, windowPoint: hubPt, window: window))
        #expect(shortClicks == 1)
        #expect(longPresses == 0)

        // Center hub long right-press -> longPresses == 1, shortClicks unchanged
        wheelView.rightMouseDown(with: try Self.makeMouseEvent(type: .rightMouseDown, windowPoint: hubPt, window: window))
        try await Task.sleep(for: .milliseconds(90))
        #expect(longPresses == 1)
        wheelView.rightMouseUp(with: try Self.makeMouseEvent(type: .rightMouseUp, windowPoint: hubPt, window: window))
        #expect(shortClicks == 1)
        #expect(longPresses == 1)

        // Outer ordinary sector: left-click, right-click, and Control+Left ALL directly fire sector 0 (with drag-out cancel)
        wheelView.mouseDown(with: try Self.makeMouseEvent(type: .leftMouseDown, windowPoint: ordinarySectorPt, window: window))
        #expect(wheelView.pressState == .holdingSector(index: 0, inside: true))
        wheelView.mouseUp(with: try Self.makeMouseEvent(type: .leftMouseUp, windowPoint: ordinarySectorPt, window: window))
        wheelView.rightMouseDown(with: try Self.makeMouseEvent(type: .rightMouseDown, windowPoint: ordinarySectorPt, window: window))
        #expect(wheelView.pressState == .holdingSector(index: 0, inside: true))
        wheelView.rightMouseDragged(with: try Self.makeMouseEvent(type: .rightMouseDragged, windowPoint: outsidePt, window: window))
        #expect(wheelView.pressState == .holdingSector(index: 0, inside: false))
        wheelView.rightMouseDragged(with: try Self.makeMouseEvent(type: .rightMouseDragged, windowPoint: ordinarySectorPt, window: window))
        #expect(wheelView.pressState == .holdingSector(index: 0, inside: true))
        wheelView.rightMouseUp(with: try Self.makeMouseEvent(type: .rightMouseUp, windowPoint: ordinarySectorPt, window: window))
        wheelView.mouseDown(with: try Self.makeMouseEvent(type: .leftMouseDown, windowPoint: ordinarySectorPt, window: window, modifiers: [.control]))
        #expect(wheelView.pressState == .holdingSector(index: 0, inside: true))
        wheelView.mouseUp(with: try Self.makeMouseEvent(type: .leftMouseUp, windowPoint: ordinarySectorPt, window: window, modifiers: [.control]))
        #expect(clickedSectors == [0, 0, 0])
        #expect(shortClicks == 1)
        #expect(longPresses == 1)

        // Trailing Smart sector (index 7): BOTH left-click and right-click directly fire sector 7 (hover still opens menu)
        wheelView.mouseMoved(with: try Self.makeMouseEvent(type: .mouseMoved, windowPoint: smartSectorPt, window: window))
        #expect(wheelView.hoveredHit == .sector(7))
        wheelView.mouseDown(with: try Self.makeMouseEvent(type: .leftMouseDown, windowPoint: smartSectorPt, window: window))
        #expect(wheelView.pressState == .holdingSector(index: 7, inside: true))
        wheelView.mouseUp(with: try Self.makeMouseEvent(type: .leftMouseUp, windowPoint: smartSectorPt, window: window))
        wheelView.rightMouseDown(with: try Self.makeMouseEvent(type: .rightMouseDown, windowPoint: smartSectorPt, window: window))
        #expect(wheelView.pressState == .holdingSector(index: 7, inside: true))
        wheelView.rightMouseUp(with: try Self.makeMouseEvent(type: .rightMouseUp, windowPoint: smartSectorPt, window: window))
        #expect(clickedSectors == [0, 0, 0, 7, 7])
        #expect(shortClicks == 1)
        #expect(longPresses == 1)

        // 2. Collapsed ball controller: short right-click (< 0.28s) directly fires onSmartModeRequested
        //    even when moreItems is non-empty; long-press (>= 0.28s) opens SmartMoreMenuView instead.
        let uniquePB = NSPasteboard.withUniqueName()
        defer { uniquePB.releaseGlobally() }
        let controller = TriggerIconController(
            pasteboard: uniquePB,
            suppressWindowOrdering: true,
            visualThemeProvider: { .radialWheel },
            onPasteboardWrite: { _ in }
        )
        defer { controller.dismissSilently() }

        var directSmartTexts: [String] = []
        controller.onSmartModeRequested = { directSmartTexts.append($0) }

        controller.show(text: "Hello World", near: NSPoint(x: 400, y: 400), context: .selection)
        #expect(!controller.viewModel.smartResolution.moreItems.isEmpty)
        controller.triggerCollapsedRightSmartPressStartForTesting()
        let panelCenter = NSPoint(
            x: controller.testingPanelFrame?.midX ?? 400,
            y: controller.testingPanelFrame?.midY ?? 400
        )
        controller.triggerCollapsedRightSmartReleaseForTesting(at: panelCenter)
        #expect(directSmartTexts == ["Hello World"])
        #expect(controller.viewModel.isMoreMenuOpen == false)

        // Long-press on collapsed ball opens MoreMenu without firing direct Smart Mode
        controller.show(text: "Hello World", near: NSPoint(x: 400, y: 400), context: .selection)
        controller.triggerCollapsedRightSmartPressStartForTesting()
        controller.triggerCollapsedRightLongPressFireForTesting()
        #expect(controller.viewModel.isMoreMenuOpen == true)
        #expect(directSmartTexts.count == 1)
    }

    @Test func radialHubShortRightClickExecutesSmartBlockPrimaryInsteadOfTranslate() async throws {
        let uniquePB = NSPasteboard.withUniqueName()
        defer { uniquePB.releaseGlobally() }

        var openedURLs: [URL] = []
        var codecCalls: [(String, CodecWorkbenchMode?, Bool)] = []
        var toastMessages: [String] = []
        var directActions: [(PopupActionSlot, String)] = []
        var primaryClickTexts: [String] = []
        var legacyTranslateTexts: [String] = []
        var smartModeTexts: [String] = []

        let controller = TriggerIconController(
            pasteboard: uniquePB,
            suppressWindowOrdering: true,
            capsuleConfigProvider: { .default },
            smartCapsuleConfigProvider: { .default },
            visualThemeProvider: { .radialWheel },
            radialShowLabelsProvider: { true },
            rightLongPressThreshold: 0.05,
            urlOpener: { url in
                openedURLs.append(url)
                return true
            },
            onPasteboardWrite: { _ in }
        )
        defer { controller.dismissSilently() }

        controller.onActionRequested = { slot, text in directActions.append((slot, text)) }
        controller.onPrimaryClickRequested = { primaryClickTexts.append($0) }
        controller.onTranslateRequested = { legacyTranslateTexts.append($0) }
        controller.onSmartModeRequested = { smartModeTexts.append($0) }
        controller.onSmartToast = { toastMessages.append($0) }
        controller.onCodecWorkbenchRequested = { text, mode, isAuto in
            codecCalls.append((text, mode, isAuto))
        }

        // 1. Hub left-click -> direct Translate (.actionClicked(.translate))
        controller.show(text: "https://example.com/docs", near: NSPoint(x: 420, y: 420), context: .selection)
        controller.triggerExpandForTesting()
        controller.triggerRadialHubLeftClickForTesting()
        #expect(directActions.count == 1)
        #expect(directActions.first?.0 == .translate)
        #expect(openedURLs.isEmpty)
        #expect(smartModeTexts.isEmpty)

        // 2. Hub short right-click on URL -> executes Smart Block primary (.openURL) directly, NEVER translate / smartMode
        controller.show(text: "https://example.com/docs", near: NSPoint(x: 420, y: 420), context: .selection)
        controller.triggerExpandForTesting()
        #expect(controller.viewModel.smartResolution.primary?.title == "打开链接")
        controller.triggerRadialHubRightShortClickForTesting()
        #expect(openedURLs.map(\.absoluteString) == ["https://example.com/docs"])
        #expect(directActions.count == 1)
        #expect(primaryClickTexts.isEmpty)
        #expect(legacyTranslateTexts.isEmpty)
        #expect(smartModeTexts.isEmpty)
        #expect(controller.viewModel.isMoreMenuOpen == false)

        // 3. Hub short right-click on JSON -> executes Smart Block primary (.openCodecWorkbench), NEVER translate
        let jsonSample = #"{"status":"ok","code":200}"#
        controller.show(text: jsonSample, near: NSPoint(x: 420, y: 420), context: .selection)
        controller.triggerExpandForTesting()
        controller.triggerRadialHubRightShortClickForTesting()
        #expect(codecCalls.count == 1)
        #expect(codecCalls.first?.0 == jsonSample)
        #expect(codecCalls.first?.1 == .jsonPretty)
        #expect(codecCalls.first?.2 == true)
        #expect(directActions.count == 1)
        #expect(primaryClickTexts.isEmpty)
        #expect(legacyTranslateTexts.isEmpty)
        #expect(smartModeTexts.isEmpty)

        // 4. Hub short right-click on HEX color -> copies color & fires toast directly, NEVER translate
        controller.show(text: "#2563EB", near: NSPoint(x: 420, y: 420), context: .selection)
        controller.triggerExpandForTesting()
        controller.triggerRadialHubRightShortClickForTesting()
        #expect(toastMessages.count == 1)
        #expect(uniquePB.string(forType: .string) == "#2563EB")
        #expect(directActions.count == 1)
        #expect(primaryClickTexts.isEmpty)
        #expect(legacyTranslateTexts.isEmpty)
        #expect(smartModeTexts.isEmpty)

        // 5. Collapsed ball short right-click on URL -> executes Smart Block primary (.openURL) directly
        controller.show(text: "https://example.com/guide", near: NSPoint(x: 420, y: 420), context: .selection)
        controller.triggerCollapsedRightSmartPressStartForTesting(isControlLeft: false)
        let frame = try #require(controller.testingPanelFrame)
        controller.triggerCollapsedRightSmartReleaseForTesting(at: NSPoint(x: frame.midX, y: frame.midY))
        #expect(openedURLs.map(\.absoluteString) == ["https://example.com/docs", "https://example.com/guide"])
        #expect(controller.viewModel.isMoreMenuOpen == false)
        #expect(smartModeTexts.isEmpty)
        #expect(directActions.count == 1)

        // 6. Plain text without micro-data primary -> routes to onSmartModeRequested (never direct translate callbacks)
        controller.show(text: "什么是零拷贝技术？", near: NSPoint(x: 420, y: 420), context: .selection)
        controller.triggerExpandForTesting()
        #expect(controller.viewModel.smartResolution.primary == nil)
        controller.triggerRadialHubRightShortClickForTesting()
        #expect(smartModeTexts == ["什么是零拷贝技术？"])
        #expect(directActions.count == 1)
        #expect(primaryClickTexts.isEmpty)
        #expect(legacyTranslateTexts.isEmpty)
        #expect(controller.viewModel.isMoreMenuOpen == false)

        // 7. Hub long right-press on URL -> still opens click-locked More menu with #1 = 打开链接 (no regression)
        controller.show(text: "https://example.com/menu", near: NSPoint(x: 420, y: 420), context: .selection)
        controller.triggerExpandForTesting()
        controller.triggerRadialHubRightLongPressForTesting()
        #expect(controller.viewModel.isMoreMenuOpen == true)
        #expect(controller.testingMoreMenuVisible == true)
        #expect(controller.testingMoreMenuItems.first?.title == "打开链接")
        #expect(openedURLs.count == 2)
        // Pressing Enter executes #1 (.openURL)
        #expect(controller.triggerMoreMenuKeyForTesting(keyCode: 36))
        #expect(openedURLs.map(\.absoluteString) == [
            "https://example.com/docs",
            "https://example.com/guide",
            "https://example.com/menu",
        ])

        // 8. Trailing Smart sector direct click matches center hub short right-click 1:1 (shared executeLastSmartSectorClick)
        controller.show(text: "https://example.com/smart-sector", near: NSPoint(x: 420, y: 420), context: .selection)
        controller.triggerExpandForTesting()
        #expect(controller.viewModel.radialItems.last?.isSmartSlot == true)
        controller.triggerLastSmartSectorClickForTesting()
        #expect(openedURLs.map(\.absoluteString) == [
            "https://example.com/docs",
            "https://example.com/guide",
            "https://example.com/menu",
            "https://example.com/smart-sector",
        ])
        #expect(directActions.count == 1)
        #expect(primaryClickTexts.isEmpty)
        #expect(legacyTranslateTexts.isEmpty)

        // Plain text on trailing Smart sector direct click also runs Smart Mode directly (never toggles menu or translates directly)
        controller.show(text: "什么是零拷贝技术？", near: NSPoint(x: 420, y: 420), context: .selection)
        controller.triggerExpandForTesting()
        controller.triggerLastSmartSectorClickForTesting()
        #expect(smartModeTexts == ["什么是零拷贝技术？", "什么是零拷贝技术？"])
        #expect(controller.viewModel.isMoreMenuOpen == false)
        #expect(directActions.count == 1)

        // 9. Pure priority contract: radialRightShortClickAction matches radialMoreMenuResolution #1
        let urlResolution = SmartTrailingResolver.resolve(for: "https://example.com/docs")
        let urlIntent = SmartTrailingResolver.smartModeAction(for: "https://example.com/docs")
        #expect(SmartIntentRouter.route(text: "https://example.com/docs", source: .selection).recommendedSlot == .translate)
        #expect(TriggerIconController.radialRightShortClickAction(for: urlResolution, smartIntentAction: urlIntent) == urlResolution.primary)
        #expect(TriggerIconController.radialRightShortClickAction(for: urlResolution, smartIntentAction: urlIntent) == TriggerIconController.radialMoreMenuResolution(for: urlResolution, smartIntentAction: urlIntent).moreItems.first)

        let plainResolution = SmartTrailingResolver.resolve(for: "什么是零拷贝技术？")
        let plainIntent = SmartTrailingResolver.smartModeAction(for: "什么是零拷贝技术？")
        #expect(plainResolution.primary == nil)
        #expect(TriggerIconController.radialRightShortClickAction(for: plainResolution, smartIntentAction: plainIntent) == plainIntent)

        // When both primary and smartIntentAction are nil, falls back to first moreItem (never translate)
        #expect(TriggerIconController.radialRightShortClickAction(for: plainResolution, smartIntentAction: nil) == plainResolution.moreItems.first)
        #expect(TriggerIconController.radialRightShortClickAction(for: .empty, smartIntentAction: nil) == nil)
    }
}

private final class FakeSwiftUISecureFieldHostView: NSView {}

private final class FakeIsSecureTextFieldFlagView: NSView {
    @objc var isSecureTextField: Bool { true }
}

private final class MockAXNode {
    let role: String?
    let subrole: String?
    let selectedText: String?
    let parent: MockAXNode?

    init(role: String?, subrole: String?, selectedText: String?, parent: MockAXNode?) {
        self.role = role
        self.subrole = subrole
        self.selectedText = selectedText
        self.parent = parent
    }
}

@MainActor
private final class GrantedPermissionStub: PermissionChecking {
    let isAccessibilityGranted = true
    let isScreenRecordingGranted = true
    func refresh() {}
}
