import AppKit
import Defaults
import Testing
@testable import MoePeekPlus

@Suite struct PopupPanelSizingTests {
    private let visibleFrame = NSRect(x: 0, y: 0, width: 1_440, height: 900)

    @Test func shortResultStaysAtBaselineAndKeepsTopEdge() {
        let current = NSRect(x: 120, y: 300, width: 450, height: 350)

        let result = PopupPanelSizing.frameToFit(
            currentFrame: current,
            contentHeight: 100,
            viewportHeight: 250,
            measuredContainerHeight: 350,
            baselineHeight: 350,
            maximumHeight: 800,
            visibleFrame: visibleFrame
        )

        #expect(result.height == 350)
        #expect(result.maxY == current.maxY)
        #expect(result.origin.x == current.origin.x)
    }

    @Test func longResultGrowsToFitContentAndKeepsTopEdge() {
        let current = NSRect(x: 120, y: 300, width: 450, height: 350)

        let result = PopupPanelSizing.frameToFit(
            currentFrame: current,
            contentHeight: 500,
            viewportHeight: 250,
            measuredContainerHeight: 350,
            baselineHeight: 350,
            maximumHeight: 800,
            visibleFrame: visibleFrame
        )

        #expect(result.height == 600) // 100pt chrome + 500pt result content
        #expect(result.maxY == current.maxY)
        #expect(result.origin.x == current.origin.x)
    }

    @Test func growthIsCappedByMaximumAndViewportAndClampedOnScreen() {
        let current = NSRect(x: 120, y: 100, width: 450, height: 350)
        let smallVisibleFrame = NSRect(x: 0, y: 0, width: 800, height: 500)

        let screenCapped = PopupPanelSizing.frameToFit(
            currentFrame: current,
            contentHeight: 2_000,
            viewportHeight: 250,
            measuredContainerHeight: 350,
            baselineHeight: 350,
            maximumHeight: 800,
            visibleFrame: smallVisibleFrame
        )
        #expect(screenCapped.height == 484) // 500pt viewport minus 8pt top/bottom padding
        #expect(screenCapped.minY == 8)
        #expect(screenCapped.maxY <= smallVisibleFrame.maxY - 8)

        let maximumCapped = PopupPanelSizing.frameToFit(
            currentFrame: current,
            contentHeight: 2_000,
            viewportHeight: 250,
            measuredContainerHeight: 350,
            baselineHeight: 350,
            maximumHeight: 420,
            visibleFrame: visibleFrame
        )
        #expect(maximumCapped.height == 420)
        #expect(maximumCapped.maxY == current.maxY)
    }

    @Test func laterShortResultShrinksBackToBaseline() {
        let tallCurrent = NSRect(x: 120, y: 50, width: 450, height: 600)

        let result = PopupPanelSizing.frameToFit(
            currentFrame: tallCurrent,
            contentHeight: 100,
            viewportHeight: 500,
            measuredContainerHeight: 600,
            baselineHeight: 350,
            maximumHeight: 800,
            visibleFrame: visibleFrame
        )

        #expect(result.height == 350)
        #expect(result.maxY == tallCurrent.maxY)
        #expect(result.origin.x == tallCurrent.origin.x)
    }

    @Test func usesMeasuredLayoutWhenPanelFrameHasAlreadyGrown() {
        let current = NSRect(x: 120, y: 50, width: 450, height: 600)

        let result = PopupPanelSizing.frameToFit(
            currentFrame: current,
            contentHeight: 550,
            viewportHeight: 250,
            measuredContainerHeight: 350,
            baselineHeight: 350,
            maximumHeight: 800,
            visibleFrame: visibleFrame
        )

        #expect(result.height == 650)
    }

    // MARK: - 8-Direction PopupPanelResizeGeometry Tests

    @Test func hitTestDetectsAllFourCornersAndFourEdgesWithCornerPriority() {
        let bounds = NSRect(x: 0, y: 0, width: 420, height: 320)

        // Four corners (cornerSize = 14)
        #expect(PopupPanelResizeGeometry.hitTest(pointInWindow: NSPoint(x: 2, y: 318), bounds: bounds) == .topLeft)
        #expect(PopupPanelResizeGeometry.hitTest(pointInWindow: NSPoint(x: 418, y: 318), bounds: bounds) == .topRight)
        #expect(PopupPanelResizeGeometry.hitTest(pointInWindow: NSPoint(x: 2, y: 2), bounds: bounds) == .bottomLeft)
        #expect(PopupPanelResizeGeometry.hitTest(pointInWindow: NSPoint(x: 418, y: 2), bounds: bounds) == .bottomRight)

        // Corner takes priority over edge inside the 14x14 corner square (even outside 7pt edge strip)
        #expect(PopupPanelResizeGeometry.hitTest(pointInWindow: NSPoint(x: 12, y: 308), bounds: bounds) == .topLeft)
        #expect(PopupPanelResizeGeometry.hitTest(pointInWindow: NSPoint(x: 408, y: 12), bounds: bounds) == .bottomRight)

        // Four edges (edgeThickness = 7, outside corner squares)
        #expect(PopupPanelResizeGeometry.hitTest(pointInWindow: NSPoint(x: 210, y: 317), bounds: bounds) == .top)
        #expect(PopupPanelResizeGeometry.hitTest(pointInWindow: NSPoint(x: 210, y: 3), bounds: bounds) == .bottom)
        #expect(PopupPanelResizeGeometry.hitTest(pointInWindow: NSPoint(x: 3, y: 160), bounds: bounds) == .left)
        #expect(PopupPanelResizeGeometry.hitTest(pointInWindow: NSPoint(x: 417, y: 160), bounds: bounds) == .right)

        // Interior and out-of-bounds must NOT trigger resize
        #expect(PopupPanelResizeGeometry.hitTest(pointInWindow: NSPoint(x: 210, y: 160), bounds: bounds) == nil)
        #expect(PopupPanelResizeGeometry.hitTest(pointInWindow: NSPoint(x: 20, y: 20), bounds: bounds) == nil)
        #expect(PopupPanelResizeGeometry.hitTest(pointInWindow: NSPoint(x: -1, y: 160), bounds: bounds) == nil)
        #expect(PopupPanelResizeGeometry.hitTest(pointInWindow: NSPoint(x: 421, y: 160), bounds: bounds) == nil)
    }

    @Test func resizedFramePreservesOppositeAnchorsAcrossAllEightDirections() {
        let initial = NSRect(x: 400, y: 300, width: 420, height: 320)
        let minSize = CGSize(width: 280, height: 200)
        let maxSize = PopupPanelResizeGeometry.defaultMaxSize
        #expect(maxSize == CGSize(width: 1100, height: 960))

        // Left edge: dragging left (-80) expands left while keeping maxX fixed
        let leftGrow = PopupPanelResizeGeometry.resizedFrame(
            initialFrame: initial, region: .left, deltaX: -80, deltaY: 0,
            minSize: minSize, maxSize: maxSize, visibleFrame: visibleFrame
        )
        #expect(leftGrow.width == 500)
        #expect(leftGrow.maxX == initial.maxX)
        #expect(leftGrow.origin.y == initial.origin.y)
        #expect(leftGrow.height == initial.height)

        // Right edge: dragging right (+100) expands right while keeping minX fixed
        let rightGrow = PopupPanelResizeGeometry.resizedFrame(
            initialFrame: initial, region: .right, deltaX: 100, deltaY: 0,
            minSize: minSize, maxSize: maxSize, visibleFrame: visibleFrame
        )
        #expect(rightGrow.width == 520)
        #expect(rightGrow.minX == initial.minX)

        // Top edge: dragging up (+90) grows upward while keeping minY fixed
        let topGrow = PopupPanelResizeGeometry.resizedFrame(
            initialFrame: initial, region: .top, deltaX: 0, deltaY: 90,
            minSize: minSize, maxSize: maxSize, visibleFrame: visibleFrame
        )
        #expect(topGrow.height == 410)
        #expect(topGrow.minY == initial.minY)

        // Bottom edge: dragging down (-70) grows downward while keeping maxY fixed
        let bottomGrow = PopupPanelResizeGeometry.resizedFrame(
            initialFrame: initial, region: .bottom, deltaX: 0, deltaY: -70,
            minSize: minSize, maxSize: maxSize, visibleFrame: visibleFrame
        )
        #expect(bottomGrow.height == 390)
        #expect(bottomGrow.maxY == initial.maxY)

        // Top-left corner: anchors bottom-right (maxX, minY)
        let topLeft = PopupPanelResizeGeometry.resizedFrame(
            initialFrame: initial, region: .topLeft, deltaX: -60, deltaY: 50,
            minSize: minSize, maxSize: maxSize, visibleFrame: visibleFrame
        )
        #expect(topLeft.width == 480)
        #expect(topLeft.height == 370)
        #expect(topLeft.maxX == initial.maxX)
        #expect(topLeft.minY == initial.minY)

        // Bottom-right corner: anchors top-left (minX, maxY)
        let bottomRight = PopupPanelResizeGeometry.resizedFrame(
            initialFrame: initial, region: .bottomRight, deltaX: 60, deltaY: -50,
            minSize: minSize, maxSize: maxSize, visibleFrame: visibleFrame
        )
        #expect(bottomRight.width == 480)
        #expect(bottomRight.height == 370)
        #expect(bottomRight.minX == initial.minX)
        #expect(bottomRight.maxY == initial.maxY)

        // Top-right corner: anchors bottom-left (minX, minY)
        let topRight = PopupPanelResizeGeometry.resizedFrame(
            initialFrame: initial, region: .topRight, deltaX: 40, deltaY: 30,
            minSize: minSize, maxSize: maxSize, visibleFrame: visibleFrame
        )
        #expect(topRight.minX == initial.minX)
        #expect(topRight.minY == initial.minY)
        #expect(topRight.width == 460)
        #expect(topRight.height == 350)

        // Bottom-left corner: anchors top-right (maxX, maxY)
        let bottomLeft = PopupPanelResizeGeometry.resizedFrame(
            initialFrame: initial, region: .bottomLeft, deltaX: -40, deltaY: -30,
            minSize: minSize, maxSize: maxSize, visibleFrame: visibleFrame
        )
        #expect(bottomLeft.maxX == initial.maxX)
        #expect(bottomLeft.maxY == initial.maxY)
        #expect(bottomLeft.width == 460)
        #expect(bottomLeft.height == 350)
    }

    @Test func resizedFrameClampsToMinSizeMaxSizeAndVisibleFrameWithoutFlipping() {
        let initial = NSRect(x: 400, y: 300, width: 420, height: 320)
        let minSize = CGSize(width: 280, height: 200)
        let maxSize = PopupPanelResizeGeometry.defaultMaxSize
        let bigScreen = NSRect(x: 0, y: 0, width: 2_560, height: 1_440)

        // Shrinking left edge far past right edge must clamp to minSize without flipping or moving maxX
        let shrunkLeft = PopupPanelResizeGeometry.resizedFrame(
            initialFrame: initial, region: .left, deltaX: 900, deltaY: 0,
            minSize: minSize, maxSize: maxSize, visibleFrame: visibleFrame
        )
        #expect(shrunkLeft.width == minSize.width)
        #expect(shrunkLeft.maxX == initial.maxX)

        // Expanding right edge on huge display caps at maxSize.width (1100)
        let cappedMaxWidth = PopupPanelResizeGeometry.resizedFrame(
            initialFrame: initial, region: .right, deltaX: 1_500, deltaY: 0,
            minSize: minSize, maxSize: maxSize, visibleFrame: bigScreen
        )
        #expect(cappedMaxWidth.width == 1100)
        #expect(cappedMaxWidth.minX == initial.minX)

        // Expanding top edge on huge display caps at maxSize.height (960)
        let cappedMaxHeight = PopupPanelResizeGeometry.resizedFrame(
            initialFrame: initial, region: .top, deltaX: 0, deltaY: 1_500,
            minSize: minSize, maxSize: maxSize, visibleFrame: bigScreen
        )
        #expect(cappedMaxHeight.height == 960)
        #expect(cappedMaxHeight.minY == initial.minY)

        // Expanding beyond visibleFrame clamps strictly inside visibleFrame padding (8pt)
        let screenRightClamped = PopupPanelResizeGeometry.resizedFrame(
            initialFrame: initial, region: .right, deltaX: 2_000, deltaY: 0,
            minSize: minSize, maxSize: maxSize, visibleFrame: visibleFrame
        )
        #expect(screenRightClamped.maxX <= visibleFrame.maxX - 8)
        #expect(screenRightClamped.minX == initial.minX)

        let screenLeftClamped = PopupPanelResizeGeometry.resizedFrame(
            initialFrame: initial, region: .left, deltaX: -2_000, deltaY: 0,
            minSize: minSize, maxSize: maxSize, visibleFrame: visibleFrame
        )
        #expect(screenLeftClamped.minX >= visibleFrame.minX + 8)
        #expect(screenLeftClamped.maxX == initial.maxX)

        let screenBottomClamped = PopupPanelResizeGeometry.resizedFrame(
            initialFrame: initial, region: .bottom, deltaX: 0, deltaY: -2_000,
            minSize: minSize, maxSize: maxSize, visibleFrame: visibleFrame
        )
        #expect(screenBottomClamped.minY >= visibleFrame.minY + 8)
        #expect(screenBottomClamped.maxY == initial.maxY)
    }

    @Test @MainActor func manualResizeMarksGenerationAndPreventsAutoReflowSnapBack() async {
        let savedWidth = Defaults[.popupDefaultWidth]
        let savedHeight = Defaults[.popupDefaultHeight]
        defer {
            Defaults[.popupDefaultWidth] = savedWidth
            Defaults[.popupDefaultHeight] = savedHeight
        }

        let registry = TranslationProviderRegistry(
            providers: [],
            enabledProviderIDs: { [] },
            providerOrder: { [] },
            onDemandProviderIDs: { [] }
        )
        let coordinator = TranslationCoordinator(
            permissionManager: PermissionManager(),
            registry: registry
        )
        let controller = PopupPanelController(coordinator: coordinator, suppressWindowOrdering: true)
        controller.showAtScreenCenter()
        defer { controller.dismiss() }

        guard let panel = controller.testingPanel else {
            Issue.record("Expected headless PopupPanel to be initialized")
            return
        }
        #expect(panel.maxSize == CGSize(width: 1100, height: 960))

        let initialFrame = panel.frame
        let manuallyResizedFrame = NSRect(
            x: initialFrame.origin.x,
            y: initialFrame.origin.y,
            width: 640,
            height: 510
        )
        panel.setFrame(manuallyResizedFrame, display: false)
        panel.finishUserResize(region: PopupResizeRegion.topRight, initialFrame: initialFrame)

        #expect(Defaults[.popupDefaultWidth] == 640)
        #expect(Defaults[.popupDefaultHeight] == 510)
        #expect(panel.manualResizeGeneration == coordinator.translationGeneration)

        // Subsequent automatic result layout measurement must NOT snap the manually resized height back.
        controller.applyResultLayoutForTesting(
            PopupResultLayout(contentHeight: 90, viewportHeight: 200, containerHeight: 300)
        )
        await Task.yield()
        try? await Task.sleep(for: .milliseconds(30))
        #expect(panel.frame.height == 510)
        #expect(panel.frame.width == 640)
    }

    @Test func autoResizeMaximumHeightCapsLongContentAtScreenRatioWhilePreservingBaseline() {
        let standardScreen = NSRect(x: 0, y: 0, width: 1_440, height: 900)
        let capped = PopupPanelSizing.autoResizeMaximumHeight(
            visibleFrame: standardScreen,
            baselineHeight: 350,
            panelMaximumHeight: 960
        )
        #expect(capped == 648) // floor(900 * 0.72)

        // Tall 4K/5K display still caps auto-growth at 680pt ceiling (leaving 960pt for manual drag).
        let tallDisplay = NSRect(x: 0, y: 0, width: 2_560, height: 1_440)
        let tallCapped = PopupPanelSizing.autoResizeMaximumHeight(
            visibleFrame: tallDisplay,
            baselineHeight: 350,
            panelMaximumHeight: 960
        )
        #expect(tallCapped == 680)

        // When user explicitly chose a taller baseline (e.g. 720pt), never cap below baseline.
        let respectsBaseline = PopupPanelSizing.autoResizeMaximumHeight(
            visibleFrame: standardScreen,
            baselineHeight: 720,
            panelMaximumHeight: 960
        )
        #expect(respectsBaseline == 720)

        // Small screen still respects visibleFrame - 16pt padding.
        let smallScreen = NSRect(x: 0, y: 0, width: 800, height: 400)
        let smallCapped = PopupPanelSizing.autoResizeMaximumHeight(
            visibleFrame: smallScreen,
            baselineHeight: 350,
            panelMaximumHeight: 960
        )
        #expect(smallCapped == 350)
    }

    @Test @MainActor func switchingFromLongTranslateToShortExplainShrinksPopupBackToBaseline() async {
        let savedWidth = Defaults[.popupDefaultWidth]
        let savedHeight = Defaults[.popupDefaultHeight]
        Defaults[.popupDefaultWidth] = 520
        Defaults[.popupDefaultHeight] = 350
        defer {
            Defaults[.popupDefaultWidth] = savedWidth
            Defaults[.popupDefaultHeight] = savedHeight
        }

        let registry = TranslationProviderRegistry(
            providers: [],
            enabledProviderIDs: { [] },
            providerOrder: { [] },
            onDemandProviderIDs: { [] }
        )
        let coordinator = TranslationCoordinator(
            permissionManager: PermissionManager(),
            registry: registry
        )
        let controller = PopupPanelController(coordinator: coordinator, suppressWindowOrdering: true)
        controller.showAtScreenCenter()
        defer { controller.dismiss() }

        guard let panel = controller.testingPanel else {
            Issue.record("Expected headless PopupPanel to be initialized")
            return
        }

        // 1. Long translation content grows the popup (capped comfortably by autoResizeMaximumHeight, not full screen).
        controller.applyResultLayoutForTesting(
            PopupResultLayout(contentHeight: 1_200, viewportHeight: 220, containerHeight: 350)
        )
        await Task.yield()
        try? await Task.sleep(for: .milliseconds(40))
        let grownHeight = panel.frame.height
        #expect(grownHeight > 350)
        #expect(grownHeight < 960)

        // 2. Switching to short Explain (KISS) reports compact content height and shrinks cleanly back to baseline.
        let explainViewport = max(grownHeight - 120, 100)
        controller.applyResultLayoutForTesting(
            PopupResultLayout(contentHeight: 155, viewportHeight: explainViewport, containerHeight: grownHeight)
        )
        await Task.yield()
        try? await Task.sleep(for: .milliseconds(40))
        #expect(panel.frame.height == 350)
    }
}
