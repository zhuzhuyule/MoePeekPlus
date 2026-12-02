import AppKit

struct PopupResultLayout: Equatable {
    var contentHeight: CGFloat?
    var viewportHeight: CGFloat?
    var containerHeight: CGFloat?
}

/// Interactive resize hot-zones along all 4 edges and 4 corners of `PopupPanel`.
enum PopupResizeRegion: String, CaseIterable, Equatable, Hashable, Sendable {
    case top
    case bottom
    case left
    case right
    case topLeft
    case topRight
    case bottomLeft
    case bottomRight

    var affectsWidth: Bool {
        switch self {
        case .left, .right, .topLeft, .topRight, .bottomLeft, .bottomRight:
            return true
        case .top, .bottom:
            return false
        }
    }

    var affectsHeight: Bool {
        switch self {
        case .top, .bottom, .topLeft, .topRight, .bottomLeft, .bottomRight:
            return true
        case .left, .right:
            return false
        }
    }

    var dragsLeft: Bool {
        self == .left || self == .topLeft || self == .bottomLeft
    }

    var dragsRight: Bool {
        self == .right || self == .topRight || self == .bottomRight
    }

    var dragsTop: Bool {
        self == .top || self == .topLeft || self == .topRight
    }

    var dragsBottom: Bool {
        self == .bottom || self == .bottomLeft || self == .bottomRight
    }
}

/// Pure, unit-testable geometry calculator for 8-direction `PopupPanel` resizing.
enum PopupPanelResizeGeometry: Sendable {
    static let defaultEdgeThickness: CGFloat = 7
    static let defaultCornerSize: CGFloat = 14
    static let defaultMaxSize = CGSize(width: 1100, height: 960)
    static let defaultScreenPadding: CGFloat = 8

    /// Hit-tests a point in AppKit window coordinates (`(0, 0)` at bottom-left) against all 4 corners and 4 edges.
    /// Corners always take priority over edges. Returns `nil` outside `bounds` or inside the non-border interior.
    static func hitTest(
        pointInWindow point: NSPoint,
        bounds: NSRect,
        edgeThickness: CGFloat = defaultEdgeThickness,
        cornerSize: CGFloat = defaultCornerSize
    ) -> PopupResizeRegion? {
        guard bounds.width > 0, bounds.height > 0,
              point.x >= bounds.minX, point.x <= bounds.maxX,
              point.y >= bounds.minY, point.y <= bounds.maxY
        else {
            return nil
        }

        let effectiveCorner = max(0, min(cornerSize, bounds.width / 3, bounds.height / 3))
        let effectiveEdge = max(0, min(edgeThickness, effectiveCorner))

        let inLeftCorner = point.x <= bounds.minX + effectiveCorner
        let inRightCorner = point.x >= bounds.maxX - effectiveCorner
        let inBottomCorner = point.y <= bounds.minY + effectiveCorner
        let inTopCorner = point.y >= bounds.maxY - effectiveCorner

        // Corner priority over edges
        if inLeftCorner && inTopCorner { return .topLeft }
        if inRightCorner && inTopCorner { return .topRight }
        if inLeftCorner && inBottomCorner { return .bottomLeft }
        if inRightCorner && inBottomCorner { return .bottomRight }

        // Edge strips
        if point.x <= bounds.minX + effectiveEdge { return .left }
        if point.x >= bounds.maxX - effectiveEdge { return .right }
        if point.y <= bounds.minY + effectiveEdge { return .bottom }
        if point.y >= bounds.maxY - effectiveEdge { return .top }

        return nil
    }

    /// Computes the resized frame from `initialFrame` and screen-space mouse deltas (`deltaX`, `deltaY`),
    /// anchoring the opposite edge/corner cleanly and clamping strictly within `[minSize, maxSize]` and `visibleFrame`.
    private static func finiteOr(_ value: CGFloat, fallback: CGFloat) -> CGFloat {
        value.isFinite ? value : fallback
    }

    static func resizedFrame(
        initialFrame: NSRect,
        region: PopupResizeRegion,
        deltaX: CGFloat,
        deltaY: CGFloat,
        minSize: CGSize,
        maxSize: CGSize,
        visibleFrame: NSRect,
        screenPadding: CGFloat = defaultScreenPadding
    ) -> NSRect {
        let fallbackVisible = NSRect(x: 0, y: 0, width: 1440, height: 900)
        let visibleFrameValid = visibleFrame.origin.x.isFinite
            && visibleFrame.origin.y.isFinite
            && visibleFrame.size.width.isFinite
            && visibleFrame.size.height.isFinite
            && visibleFrame.size.width > 0
            && visibleFrame.size.height > 0
        let visibleFrame = visibleFrameValid ? visibleFrame : fallbackVisible

        let minW = max(0, finiteOr(minSize.width, fallback: 280))
        let minH = max(0, finiteOr(minSize.height, fallback: 200))
        let minSize = CGSize(width: minW, height: minH)

        let maxW = max(minW, finiteOr(maxSize.width, fallback: max(minW, visibleFrame.width)))
        let maxH = max(minH, finiteOr(maxSize.height, fallback: max(minH, visibleFrame.height)))
        let maxSize = CGSize(width: maxW, height: maxH)

        let initX = finiteOr(initialFrame.origin.x, fallback: visibleFrame.minX)
        let initY = finiteOr(initialFrame.origin.y, fallback: visibleFrame.minY)
        let initW = initialFrame.size.width.isFinite && initialFrame.size.width > 0
            ? initialFrame.size.width
            : minW
        let initH = initialFrame.size.height.isFinite && initialFrame.size.height > 0
            ? initialFrame.size.height
            : minH
        let initialFrame = NSRect(x: initX, y: initY, width: initW, height: initH)

        let deltaX = finiteOr(deltaX, fallback: 0)
        let deltaY = finiteOr(deltaY, fallback: 0)
        let padding = max(0, finiteOr(screenPadding, fallback: defaultScreenPadding))
        let safeMinX: CGFloat
        let safeMaxX: CGFloat
        if visibleFrame.width > 2 * padding {
            safeMinX = visibleFrame.minX + padding
            safeMaxX = visibleFrame.maxX - padding
        } else {
            safeMinX = visibleFrame.minX
            safeMaxX = visibleFrame.maxX
        }

        let safeMinY: CGFloat
        let safeMaxY: CGFloat
        if visibleFrame.height > 2 * padding {
            safeMinY = visibleFrame.minY + padding
            safeMaxY = visibleFrame.maxY - padding
        } else {
            safeMinY = visibleFrame.minY
            safeMaxY = visibleFrame.maxY
        }

        let screenCapW = max(safeMaxX - safeMinX, 0)
        let screenCapH = max(safeMaxY - safeMinY, 0)

        let effectiveMaxW = screenCapW > 0 ? min(maxSize.width, screenCapW) : maxSize.width
        let effectiveMaxH = screenCapH > 0 ? min(maxSize.height, screenCapH) : maxSize.height
        let effectiveMinW = min(minSize.width, effectiveMaxW)
        let effectiveMinH = min(minSize.height, effectiveMaxH)

        // Horizontal axis
        var x = initialFrame.origin.x
        var width = initialFrame.width
        if region.dragsRight {
            // Anchor left edge
            let anchorLeft = max(safeMinX, initialFrame.minX)
            let allowedMaxW = min(effectiveMaxW, max(safeMaxX - anchorLeft, 0))
            if allowedMaxW < effectiveMinW {
                width = effectiveMinW
                x = max(safeMinX, safeMaxX - width)
            } else {
                width = min(max(initialFrame.width + deltaX, effectiveMinW), allowedMaxW)
                x = anchorLeft
            }
        } else if region.dragsLeft {
            // Anchor right edge
            let anchorRight = min(safeMaxX, initialFrame.maxX)
            let allowedMaxW = min(effectiveMaxW, max(anchorRight - safeMinX, 0))
            if allowedMaxW < effectiveMinW {
                width = effectiveMinW
                x = safeMinX
            } else {
                width = min(max(initialFrame.width - deltaX, effectiveMinW), allowedMaxW)
                x = anchorRight - width
            }
        }

        // Vertical axis (AppKit Y grows upward)
        var y = initialFrame.origin.y
        var height = initialFrame.height
        if region.dragsTop {
            // Anchor bottom edge; positive deltaY expands upward
            let anchorBottom = max(safeMinY, initialFrame.minY)
            let allowedMaxH = min(effectiveMaxH, max(safeMaxY - anchorBottom, 0))
            if allowedMaxH < effectiveMinH {
                height = effectiveMinH
                y = max(safeMinY, safeMaxY - height)
            } else {
                height = min(max(initialFrame.height + deltaY, effectiveMinH), allowedMaxH)
                y = anchorBottom
            }
        } else if region.dragsBottom {
            // Anchor top edge; negative deltaY expands downward
            let anchorTop = min(safeMaxY, initialFrame.maxY)
            let allowedMaxH = min(effectiveMaxH, max(anchorTop - safeMinY, 0))
            if allowedMaxH < effectiveMinH {
                height = effectiveMinH
                y = safeMinY
            } else {
                height = min(max(initialFrame.height - deltaY, effectiveMinH), allowedMaxH)
                y = anchorTop - height
            }
        }

        return NSRect(x: x, y: y, width: width, height: height)
    }
}

enum PopupPanelSizing {
    static let lookupDefaultWidth: CGFloat = 440
    static let lookupMinWidth: CGFloat = 360
    static let lookupEmptyHeight: CGFloat = 132
    static let lookupActiveBaselineHeight: CGFloat = 280
    /// Caps automatic content-driven growth to 72% of visible screen height and at most 680pt
    /// so long translations/explanations scroll comfortably even on tall 4K/5K displays.
    /// Manual edge/corner resizing still allows growing up to `panel.maxSize.height`.
    static let autoResizeScreenHeightRatio: CGFloat = 0.72
    static let autoResizeDefaultCeiling: CGFloat = 680

    static func autoResizeMaximumHeight(
        visibleFrame: NSRect,
        baselineHeight: CGFloat,
        panelMaximumHeight: CGFloat
    ) -> CGFloat {
        let padding: CGFloat = 8
        let screenLimit = max(visibleFrame.height - 2 * padding, 0)
        let ratioCap = min(floor(visibleFrame.height * autoResizeScreenHeightRatio), autoResizeDefaultCeiling)
        return min(panelMaximumHeight, screenLimit, max(baselineHeight, ratioCap))
    }

    static func lookupInitialSize(hasQuery: Bool) -> CGSize {
        CGSize(
            width: lookupDefaultWidth,
            height: hasQuery ? lookupActiveBaselineHeight : lookupEmptyHeight
        )
    }

    static func frameToFit(
        currentFrame: NSRect,
        contentHeight: CGFloat,
        viewportHeight: CGFloat,
        measuredContainerHeight: CGFloat,
        baselineHeight: CGFloat,
        maximumHeight: CGFloat,
        visibleFrame: NSRect
    ) -> NSRect {
        let padding: CGFloat = 8
        let chromeHeight = max(measuredContainerHeight - viewportHeight, 0)
        let desiredHeight = max(baselineHeight, chromeHeight + contentHeight)
        let screenLimit = max(visibleFrame.height - 2 * padding, 0)
        let height = min(desiredHeight, maximumHeight, screenLimit)
        let top = currentFrame.maxY
        let minY = visibleFrame.minY + padding
        let maxY = visibleFrame.maxY - height - padding
        let y = maxY >= minY ? min(max(top - height, minY), maxY) : minY
        return NSRect(x: currentFrame.minX, y: y, width: currentFrame.width, height: height)
    }
}
