import CoreGraphics
import Foundation

/// Visual and window metrics for the floating trigger capsule (Lead-PM arbitrated).
enum TriggerCapsuleMetrics {
    static let shadowPadding: CGFloat = 6
    static let collapsedVisualSize = CGSize(width: 30, height: 30)
    static let collapsedWindowSize = CGSize(
        width: collapsedVisualSize.width + shadowPadding * 2,
        height: collapsedVisualSize.height + shadowPadding * 2
    ) // 42 x 42 pt

    static let expandedVisualSize = CGSize(width: 248, height: 34)
    static let expandedWindowSize = CGSize(
        width: expandedVisualSize.width + shadowPadding * 2,
        height: expandedVisualSize.height + shadowPadding * 2
    ) // 260 x 46 pt

    static let cursorOffset: CGFloat = 8
    static let screenEdgeMargin: CGFloat = 8

    static let hoverExpandDelay: TimeInterval = 0.18
    static let legacyHoverTriggerDelay: TimeInterval = 0.30
    static let leaveGraceDelay: TimeInterval = 0.35
    static let collapsedAutoDismissDelay: TimeInterval = 3.5
}


/// Trigger origin for the floating capsule so selection mode replaces redundant `纯OCR` with `复制`.
enum TriggerCapsuleContext: Equatable, Sendable {
    case selection
    case screenshot
}

/// Concrete action displayed inside the 4-slot expanded floating capsule.
enum TriggerCapsuleAction: Equatable, Hashable, Identifiable, Sendable {
    case slot(PopupActionSlot)
    case copyAndDismiss

    var id: String {
        switch self {
        case let .slot(slot): "slot:\(slot.rawValue)"
        case .copyAndDismiss: "copyAndDismiss"
        }
    }

    var title: String {
        switch self {
        case let .slot(slot): slot.title
        case .copyAndDismiss: String(localized: "复制")
        }
    }

    var iconSystemName: String {
        switch self {
        case let .slot(slot): slot.iconSystemName
        case .copyAndDismiss: "doc.on.doc"
        }
    }

    var helpText: String {
        switch self {
        case let .slot(slot): "\(slot.title) (\(slot.shortcutLabel))"
        case .copyAndDismiss: String(localized: "复制选中文本并结束")
        }
    }

    static func actions(for context: TriggerCapsuleContext) -> [TriggerCapsuleAction] {
        switch context {
        case .selection:
            [.slot(.translate), .slot(.explain), .slot(.ask), .copyAndDismiss]
        case .screenshot:
            [.slot(.translate), .slot(.explain), .slot(.ask), .slot(.pureOCR)]
        }
    }
}

/// Pure, testable state machine governing the floating trigger ball / 4-action capsule.
struct TriggerCapsuleStateMachine: Sendable, Equatable {
    enum State: Equatable, Sendable {
        case hidden
        case collapsed
        case hoveringPreExpand
        case expanded
        case leavingGrace
    }

    enum Event: Equatable, Sendable {
        case show
        case mouseEntered
        case mouseExited
        case hoverDelayFired
        case leaveGraceFired
        case autoDismissFired
        case primaryCircleClicked
        case actionClicked(PopupActionSlot)
        case copyAndDismissClicked
        case dismiss
    }

    enum Effect: Equatable, Sendable {
        case startAutoDismissTimer(TimeInterval)
        case cancelAutoDismissTimer
        case startHoverExpandTimer(TimeInterval)
        case cancelHoverExpandTimer
        case startLeaveGraceTimer(TimeInterval)
        case cancelLeaveGraceTimer
        case expandWindow
        case collapseWindow
        case dismissWindow
        case triggerAction(PopupActionSlot)
        case copyAndDismiss
    }

    let mode: TriggerActivationMode
    private(set) var state: State = .hidden

    init(mode: TriggerActivationMode = .clickTranslateHoverExpand) {
        self.mode = mode
    }

    var isExpanded: Bool {
        state == .expanded || state == .leavingGrace
    }

    mutating func send(_ event: Event) -> [Effect] {
        switch event {
        case .show:
            state = .collapsed
            return [
                .cancelHoverExpandTimer,
                .cancelLeaveGraceTimer,
                .startAutoDismissTimer(TriggerCapsuleMetrics.collapsedAutoDismissDelay),
            ]

        case .dismiss:
            guard state != .hidden else { return [] }
            state = .hidden
            return [
                .cancelHoverExpandTimer,
                .cancelLeaveGraceTimer,
                .cancelAutoDismissTimer,
                .dismissWindow,
            ]

        case .primaryCircleClicked:
            guard state == .collapsed || state == .hoveringPreExpand else { return [] }
            state = .hidden
            return [
                .cancelHoverExpandTimer,
                .cancelLeaveGraceTimer,
                .cancelAutoDismissTimer,
                .triggerAction(.translate),
            ]

        case let .actionClicked(slot):
            guard state == .expanded || state == .leavingGrace || state == .collapsed || state == .hoveringPreExpand else {
                return []
            }
            state = .hidden
            return [
                .cancelHoverExpandTimer,
                .cancelLeaveGraceTimer,
                .cancelAutoDismissTimer,
                .triggerAction(slot),
            ]

        case .copyAndDismissClicked:
            guard state == .expanded || state == .leavingGrace || state == .collapsed || state == .hoveringPreExpand else {
                return []
            }
            state = .hidden
            return [
                .cancelHoverExpandTimer,
                .cancelLeaveGraceTimer,
                .cancelAutoDismissTimer,
                .copyAndDismiss,
            ]

        case .mouseEntered:
            return handleMouseEntered()

        case .mouseExited:
            return handleMouseExited()

        case .hoverDelayFired:
            return handleHoverDelayFired()

        case .leaveGraceFired:
            guard state == .leavingGrace else { return [] }
            state = .collapsed
            return [
                .cancelLeaveGraceTimer,
                .collapseWindow,
                .startAutoDismissTimer(TriggerCapsuleMetrics.collapsedAutoDismissDelay),
            ]

        case .autoDismissFired:
            guard state == .collapsed else { return [] }
            state = .hidden
            return [
                .cancelAutoDismissTimer,
                .dismissWindow,
            ]
        }
    }

    private mutating func handleMouseEntered() -> [Effect] {
        switch mode {
        case .clickTranslateHoverExpand:
            switch state {
            case .collapsed:
                state = .hoveringPreExpand
                return [
                    .cancelAutoDismissTimer,
                    .startHoverExpandTimer(TriggerCapsuleMetrics.hoverExpandDelay),
                ]
            case .leavingGrace:
                state = .expanded
                return [.cancelLeaveGraceTimer]
            case .hidden, .hoveringPreExpand, .expanded:
                return []
            }

        case .hover:
            switch state {
            case .collapsed:
                state = .hoveringPreExpand
                return [
                    .cancelAutoDismissTimer,
                    .startHoverExpandTimer(TriggerCapsuleMetrics.legacyHoverTriggerDelay),
                ]
            case .hidden, .hoveringPreExpand, .expanded, .leavingGrace:
                return []
            }

        case .click:
            switch state {
            case .collapsed:
                return [.cancelAutoDismissTimer]
            case .hidden, .hoveringPreExpand, .expanded, .leavingGrace:
                return []
            }
        }
    }

    private mutating func handleMouseExited() -> [Effect] {
        switch mode {
        case .clickTranslateHoverExpand:
            switch state {
            case .hoveringPreExpand:
                state = .collapsed
                return [
                    .cancelHoverExpandTimer,
                    .startAutoDismissTimer(TriggerCapsuleMetrics.collapsedAutoDismissDelay),
                ]
            case .expanded:
                state = .leavingGrace
                return [.startLeaveGraceTimer(TriggerCapsuleMetrics.leaveGraceDelay)]
            case .hidden, .collapsed, .leavingGrace:
                return []
            }

        case .hover:
            switch state {
            case .hoveringPreExpand:
                state = .collapsed
                return [
                    .cancelHoverExpandTimer,
                    .startAutoDismissTimer(TriggerCapsuleMetrics.collapsedAutoDismissDelay),
                ]
            case .hidden, .collapsed, .expanded, .leavingGrace:
                return []
            }

        case .click:
            switch state {
            case .collapsed:
                return [.startAutoDismissTimer(TriggerCapsuleMetrics.collapsedAutoDismissDelay)]
            case .hidden, .hoveringPreExpand, .expanded, .leavingGrace:
                return []
            }
        }
    }

    private mutating func handleHoverDelayFired() -> [Effect] {
        guard state == .hoveringPreExpand else { return [] }
        switch mode {
        case .clickTranslateHoverExpand:
            state = .expanded
            return [
                .cancelHoverExpandTimer,
                .expandWindow,
            ]
        case .hover:
            state = .hidden
            return [
                .cancelHoverExpandTimer,
                .cancelAutoDismissTimer,
                .triggerAction(.translate),
            ]
        case .click:
            return []
        }
    }
}

/// Pure geometry calculator for collapsed ball and expanded capsule frames within a display's `visibleFrame`.
enum TriggerCapsuleGeometry {
    struct ExpandedPlacement: Equatable, Sendable {
        let frame: CGRect
        let flippedLeft: Bool
    }

    /// Computes the collapsed `42×42pt` window frame near `cursorPoint` (offset right & below),
    /// clamping the `30×30pt` visual ball inside `visibleFrame` with `8pt` edge margin.
    static func collapsedFrame(near cursorPoint: CGPoint, visibleFrame: CGRect) -> CGRect {
        let visualSize = TriggerCapsuleMetrics.collapsedVisualSize
        let pad = TriggerCapsuleMetrics.shadowPadding
        let offset = TriggerCapsuleMetrics.cursorOffset
        let margin = TriggerCapsuleMetrics.screenEdgeMargin

        var visualX = cursorPoint.x + offset
        var visualY = cursorPoint.y - offset - visualSize.height

        if visualX + visualSize.width > visibleFrame.maxX - margin {
            visualX = cursorPoint.x - offset - visualSize.width
        }
        if visualY < visibleFrame.minY + margin {
            visualY = cursorPoint.y + offset
        }

        let minX = visibleFrame.minX + margin
        let maxX = max(minX, visibleFrame.maxX - margin - visualSize.width)
        let minY = visibleFrame.minY + margin
        let maxY = max(minY, visibleFrame.maxY - margin - visualSize.height)

        visualX = min(max(visualX, minX), maxX)
        visualY = min(max(visualY, minY), maxY)

        return CGRect(
            x: visualX - pad,
            y: visualY - pad,
            width: TriggerCapsuleMetrics.collapsedWindowSize.width,
            height: TriggerCapsuleMetrics.collapsedWindowSize.height
        )
    }

    /// Computes the expanded `260×46pt` window frame anchored to `collapsedFrame`.
    /// Flips leftward when `circleVisualRect.minX + 248 > visibleFrame.maxX - 8`, while
    /// preserving vertical centering and clamping to `visibleFrame` with `8pt` margin.
    static func expandedFrame(from collapsedFrame: CGRect, visibleFrame: CGRect) -> ExpandedPlacement {
        let pad = TriggerCapsuleMetrics.shadowPadding
        let expandedVisual = TriggerCapsuleMetrics.expandedVisualSize
        let margin = TriggerCapsuleMetrics.screenEdgeMargin

        let circleVisual = collapsedFrame.insetBy(dx: pad, dy: pad)
        let overflowsRight = circleVisual.minX + expandedVisual.width > visibleFrame.maxX - margin

        var visualX = overflowsRight
            ? circleVisual.maxX - expandedVisual.width
            : circleVisual.minX
        var visualY = circleVisual.midY - expandedVisual.height / 2

        let minX = visibleFrame.minX + margin
        let maxX = max(minX, visibleFrame.maxX - margin - expandedVisual.width)
        let minY = visibleFrame.minY + margin
        let maxY = max(minY, visibleFrame.maxY - margin - expandedVisual.height)

        visualX = min(max(visualX, minX), maxX)
        visualY = min(max(visualY, minY), maxY)

        let windowFrame = CGRect(
            x: visualX - pad,
            y: visualY - pad,
            width: TriggerCapsuleMetrics.expandedWindowSize.width,
            height: TriggerCapsuleMetrics.expandedWindowSize.height
        )

        return ExpandedPlacement(frame: windowFrame, flippedLeft: overflowsRight)
    }
}
