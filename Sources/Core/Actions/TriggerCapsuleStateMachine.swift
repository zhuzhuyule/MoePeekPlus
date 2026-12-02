import CoreGraphics
import Foundation

/// Visual and window metrics for the floating trigger capsule (Lead-PM arbitrated + Phase 2.5 dynamic width).
enum TriggerCapsuleMetrics {
    static let shadowPadding: CGFloat = 6
    static let collapsedVisualSize = CGSize(width: 30, height: 30)
    static let collapsedWindowSize = CGSize(
        width: collapsedVisualSize.width + shadowPadding * 2,
        height: collapsedVisualSize.height + shadowPadding * 2
    ) // 42 x 42 pt

    static let expandedHeight: CGFloat = 34
    static let singleActionMinWidth: CGFloat = 76
    static let perActionWidth: CGFloat = 60
    static let capsuleHorizontalChrome: CGFloat = 8
    static let overflowWarningThreshold: Int = 5
    static let smartTrailingDividerExtra: CGFloat = 6
    static let smartMoreButtonWidth: CGFloat = 26

    /// Dynamic visual capsule size based on enabled action count (1 -> 76pt, 4 -> 248pt, 5 -> 308pt, 6 -> 368pt).
    static func expandedVisualSize(forActionCount count: Int) -> CGSize {
        let clamped = max(1, count)
        let width = clamped == 1
            ? singleActionMinWidth
            : CGFloat(clamped) * perActionWidth + capsuleHorizontalChrome
        return CGSize(width: width, height: expandedHeight)
    }

    /// Estimates a compact visual width for the dynamic trailing smart primary action button.
    static func smartPrimaryWidth(for action: SmartTrailingAction) -> CGFloat {
        var textWidth: CGFloat = 0
        for scalar in action.title.unicodeScalars {
            textWidth += scalar.isASCII ? 7.2 : 11.8
        }
        let iconAndPadding: CGFloat = 32
        return min(max(ceil(textWidth + iconAndPadding), 78), 132)
    }

    /// Dynamic visual capsule size combining fixed actions + optional trailing smart slot + "More ▾".
    static func expandedVisualSize(
        forActionCount count: Int,
        smartResolution: SmartTrailingResolution
    ) -> CGSize {
        var base = expandedVisualSize(forActionCount: count)
        guard smartResolution.hasAnySlot else { return base }
        var extra = smartTrailingDividerExtra
        if let primary = smartResolution.primary {
            extra += smartPrimaryWidth(for: primary)
        }
        if !smartResolution.moreItems.isEmpty {
            extra += smartMoreButtonWidth
        }
        base.width += extra
        return base
    }

    /// Dynamic window frame size (visual size + shadow padding on all sides).
    static func expandedWindowSize(forActionCount count: Int) -> CGSize {
        let visual = expandedVisualSize(forActionCount: count)
        return CGSize(
            width: visual.width + shadowPadding * 2,
            height: visual.height + shadowPadding * 2
        )
    }

    static func expandedWindowSize(
        forActionCount count: Int,
        smartResolution: SmartTrailingResolution
    ) -> CGSize {
        let visual = expandedVisualSize(forActionCount: count, smartResolution: smartResolution)
        return CGSize(
            width: visual.width + shadowPadding * 2,
            height: visual.height + shadowPadding * 2
        )
    }

    /// Returns `true` when enabled count exceeds the recommended compact capsule threshold (> 5).
    static func shouldShowOverflowWarning(enabledCount: Int) -> Bool {
        enabledCount > overflowWarningThreshold
    }

    /// Default 4-action visual & window metrics kept for backward compatibility.
    static let expandedVisualSize = expandedVisualSize(forActionCount: 4)
    static let expandedWindowSize = expandedWindowSize(forActionCount: 4)

    static let cursorOffset: CGFloat = 8
    static let screenEdgeMargin: CGFloat = 8

    static let hoverExpandDelay: TimeInterval = 0.18
    static let legacyHoverTriggerDelay: TimeInterval = 0.30
    static let leaveGraceDelay: TimeInterval = 0.35
    static let collapsedAutoDismissDelay: TimeInterval = 3.5
}

/// Trigger origin for the floating capsule so selection and screenshot modes can carry independent action configs.
enum TriggerCapsuleContext: Equatable, Sendable {
    case selection
    case screenshot

    var actionMode: CapsuleActionMode {
        switch self {
        case .selection: .selection
        case .screenshot: .screenshot
        }
    }
}

/// Concrete action displayed inside the expanded floating capsule.
enum TriggerCapsuleAction: Equatable, Hashable, Identifiable, Sendable {
    case slot(PopupActionSlot)
    case explainWithStyle(SmartPromptStyle)
    case copyAndDismiss
    case searchInBrowser

    var id: String {
        switch self {
        case let .slot(slot): "slot:\(slot.rawValue)"
        case let .explainWithStyle(style): "explainStyle:\(style.rawValue)"
        case .copyAndDismiss: "copyAndDismiss"
        case .searchInBrowser: "searchInBrowser"
        }
    }

    var title: String {
        switch self {
        case let .slot(slot): slot.title
        case let .explainWithStyle(style): style.explainPickerShortTitle
        case .copyAndDismiss: String(localized: "复制")
        case .searchInBrowser: String(localized: "搜索")
        }
    }

    var iconSystemName: String {
        switch self {
        case let .slot(slot): slot.iconSystemName
        case .explainWithStyle(.eli5): "face.smiling"
        case .explainWithStyle(.kiss): "bolt"
        case .explainWithStyle: "lightbulb"
        case .copyAndDismiss: "doc.on.doc"
        case .searchInBrowser: "magnifyingglass"
        }
    }

    var helpText: String {
        switch self {
        case let .slot(slot): "\(slot.title) (\(slot.shortcutLabel))"
        case let .explainWithStyle(style): style.explainPickerTooltip
        case .copyAndDismiss: String(localized: "复制选中文本并结束")
        case .searchInBrowser: String(localized: "使用默认浏览器搜索并结束")
        }
    }

    static func from(_ kind: CapsuleActionKind) -> TriggerCapsuleAction {
        switch kind {
        case .translate: .slot(.translate)
        case .explain: .slot(.explain)
        case .explainELI5: .explainWithStyle(.eli5)
        case .explainKISS: .explainWithStyle(.kiss)
        case .ask: .slot(.ask)
        case .copy: .copyAndDismiss
        case .search: .searchInBrowser
        case .pureOCR: .slot(.pureOCR)
        }
    }

    static func actions(
        for context: TriggerCapsuleContext,
        config: CapsuleActionConfig = .default
    ) -> [TriggerCapsuleAction] {
        config.enabledKinds(for: context.actionMode).map(from)
    }
}

/// Pure, testable state machine governing the floating trigger ball / dynamic-width capsule.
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
        case styledExplainClicked(SmartPromptStyle)
        case copyAndDismissClicked
        case searchClicked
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
        case triggerStyledExplain(SmartPromptStyle)
        case copyAndDismiss
        case searchInBrowser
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
            guard state != .hidden else { return [] }
            state = .hidden
            return [
                .cancelHoverExpandTimer,
                .cancelLeaveGraceTimer,
                .cancelAutoDismissTimer,
                .triggerAction(slot),
            ]

        case let .styledExplainClicked(style):
            guard state != .hidden else { return [] }
            state = .hidden
            return [
                .cancelHoverExpandTimer,
                .cancelLeaveGraceTimer,
                .cancelAutoDismissTimer,
                .triggerStyledExplain(style),
            ]

        case .copyAndDismissClicked:
            guard state != .hidden else { return [] }
            state = .hidden
            return [
                .cancelHoverExpandTimer,
                .cancelLeaveGraceTimer,
                .cancelAutoDismissTimer,
                .copyAndDismiss,
            ]

        case .searchClicked:
            guard state != .hidden else { return [] }
            state = .hidden
            return [
                .cancelHoverExpandTimer,
                .cancelLeaveGraceTimer,
                .cancelAutoDismissTimer,
                .searchInBrowser,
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

/// Pure geometry calculator for collapsed ball and dynamically sized expanded capsule frames within `visibleFrame`.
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

    /// Computes the expanded window frame anchored to `collapsedFrame` for `actionCount` enabled items.
    /// Flips leftward when `circleVisualRect.minX + expandedVisual.width > visibleFrame.maxX - 8`, while
    /// preserving vertical centering and clamping to `visibleFrame` with `8pt` margin.
    static func expandedFrame(
        from collapsedFrame: CGRect,
        visibleFrame: CGRect,
        actionCount: Int = 4
    ) -> ExpandedPlacement {
        expandedFrame(
            from: collapsedFrame,
            visibleFrame: visibleFrame,
            expandedVisual: TriggerCapsuleMetrics.expandedVisualSize(forActionCount: actionCount)
        )
    }

    static func expandedFrame(
        from collapsedFrame: CGRect,
        visibleFrame: CGRect,
        expandedVisual: CGSize
    ) -> ExpandedPlacement {
        let pad = TriggerCapsuleMetrics.shadowPadding
        let expandedWindow = CGSize(
            width: expandedVisual.width + pad * 2,
            height: expandedVisual.height + pad * 2
        )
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
            width: expandedWindow.width,
            height: expandedWindow.height
        )

        return ExpandedPlacement(frame: windowFrame, flippedLeft: overflowsRight)
    }
}
