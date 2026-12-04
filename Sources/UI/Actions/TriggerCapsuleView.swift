import AppKit
import CoreImage
import CoreImage.CIFilterBuiltins
import SwiftUI
import UniformTypeIdentifiers

/// Unified item represented as an annular sector inside the expanded Radial Wheel (`转盘模式`).
/// V5 layout: `1...7` user-configured actions + 1 fixed trailing adaptive-sweep Smart/More sector (`2...8` sectors total).
enum TriggerRadialWheelItem: Identifiable, Equatable, Sendable {
    case action(TriggerCapsuleAction)
    case smartSlot(primary: SmartTrailingAction?, moreCount: Int)

    var id: String {
        switch self {
        case let .action(action): "action:\(action.id)"
        case let .smartSlot(primary, _): "smartSlot:\(primary?.id ?? "more")"
        }
    }

    var shortTitle: String {
        switch self {
        case let .action(action): action.title
        case let .smartSlot(primary, _): primary?.title ?? String(localized: "更多")
        }
    }

    var hubTitle: String {
        switch self {
        case let .action(action): action.title
        case let .smartSlot(primary, _): primary?.title ?? String(localized: "更多")
        }
    }

    var hubSubtitle: String? {
        switch self {
        case let .action(action):
            return action.shortSubtitle
        case let .smartSlot(primary, moreCount):
            if let primary {
                if let sub = primary.subtitle, !sub.isEmpty {
                    return sub
                }
                return moreCount > 0
                    ? String(localized: "+\(moreCount) 项更多")
                    : String(localized: "智能直达")
            }
            return moreCount > 0
                ? String(localized: "\(moreCount) 项选项")
                : String(localized: "更多选项")
        }
    }

    var iconSystemName: String {
        switch self {
        case let .action(action): action.iconSystemName
        case let .smartSlot(primary, _): primary?.iconSystemName ?? "ellipsis"
        }
    }

    var swatch: SmartColorSwatch? {
        if case let .smartSlot(primary, _) = self {
            return primary?.swatch
        }
        return nil
    }

    var isSmartSlot: Bool {
        if case .smartSlot = self { return true }
        return false
    }

    var hasContextualSmartPrimary: Bool {
        smartPrimaryAction != nil
    }

    var smartPrimaryAction: SmartTrailingAction? {
        if case let .smartSlot(primary, _) = self {
            return primary
        }
        return nil
    }

    var smartMoreCount: Int {
        if case let .smartSlot(_, moreCount) = self {
            return moreCount
        }
        return 0
    }

    var helpText: String {
        switch self {
        case let .action(action):
            return action.helpText
        case let .smartSlot(primary, moreCount):
            if let primary {
                let base = primary.subtitle.map { "\(primary.title) · \($0)" } ?? primary.title
                if moreCount > 0 {
                    return String(localized: "\(base)（左键直达 · 悬停或右键展开 \(moreCount) 项更多）")
                }
                return base
            }
            if moreCount > 0 {
                return String(localized: "更多快捷操作（\(moreCount) 项，悬停或点击展开）")
            }
            return String(localized: "更多快捷操作")
        }
    }
}

/// Pure, unit-testable readout displayed inside the radial wheel center orb across idle, hover, and hold states.
enum RadialHubReadout: Equatable, Sendable {
    case brandGlyph
    case cancel
    case action(
        title: String,
        subtitle: String?,
        iconSystemName: String,
        swatch: SmartColorSwatch?,
        isSmartAccent: Bool
    )

    var transitionID: String {
        switch self {
        case .brandGlyph:
            return "brand"
        case .cancel:
            return "cancel"
        case let .action(title, subtitle, icon, swatch, isSmart):
            return "action:\(title):\(subtitle ?? ""):\(icon):\(swatch != nil):\(isSmart)"
        }
    }
}

/// Descriptor for the radial wheel center hub's left-click or right-click action.
struct RadialHubActionInfo: Equatable, Sendable {
    let title: String
    let subtitle: String?
    let iconSystemName: String
    let swatch: SmartColorSwatch?
    let isContextualSmart: Bool

    init(
        title: String,
        subtitle: String? = nil,
        iconSystemName: String,
        swatch: SmartColorSwatch? = nil,
        isContextualSmart: Bool = false
    ) {
        self.title = title
        self.subtitle = subtitle
        self.iconSystemName = iconSystemName
        self.swatch = swatch
        self.isContextualSmart = isContextualSmart
    }
}

/// Unified interactive press/hold state across the entire radial wheel (center orb + all outer sectors),
/// supporting hold-to-preview, release-to-commit, and drag-away-to-cancel on both mouse buttons.
enum RadialWheelPressState: Equatable, Sendable {
    case idle
    case holdingCenterLeft(inside: Bool)
    case holdingRightSmart(inside: Bool)
    case holdingSector(index: Int, inside: Bool)

    var isHolding: Bool {
        self != .idle
    }
}

/// Full continuous 360° annular donut shape between `innerRadius` and `outerRadius`
/// using opposite-winding arcs so the center aperture stays cleanly transparent under both
/// even-odd and non-zero fill/clip rules.
struct AnnularRingShape: Shape {
    let innerRadius: CGFloat
    let outerRadius: CGFloat

    func path(in rect: CGRect) -> Path {
        var path = Path()
        guard outerRadius > innerRadius, innerRadius >= 0 else { return path }
        let center = CGPoint(x: rect.midX, y: rect.midY)
        path.addArc(
            center: center,
            radius: outerRadius,
            startAngle: .degrees(0),
            endAngle: .degrees(360),
            clockwise: false
        )
        path.closeSubpath()
        if innerRadius > 0 {
            path.addArc(
                center: center,
                radius: innerRadius,
                startAngle: .degrees(360),
                endAngle: .degrees(0),
                clockwise: true
            )
            path.closeSubpath()
        }
        return path
    }
}

/// Mask geometry applied via `NSVisualEffectView.maskImage` so WindowServer behind-window blur
/// renders crisp circular and annular frosted-glass silhouettes with transparent corners and aperture.
enum FrostedGlassMask: Equatable, Sendable {
    case annularRing(size: CGSize, innerRadius: CGFloat, outerRadius: CGFloat)
    case circle(diameter: CGFloat)
}

/// Pure, testable rasterizer generating non-template `NSImage` alpha masks for `NSVisualEffectView.maskImage`.
enum FrostedGlassMaskRenderer {
    static func makeMaskImage(for mask: FrostedGlassMask) -> NSImage {
        let canvasSize: NSSize = switch mask {
        case let .annularRing(size, _, _):
            NSSize(width: max(1, size.width), height: max(1, size.height))
        case let .circle(diameter):
            NSSize(width: max(1, diameter), height: max(1, diameter))
        }

        let image = NSImage(size: canvasSize, flipped: false) { rect in
            NSColor.black.setFill()
            switch mask {
            case let .annularRing(_, innerRadius, outerRadius):
                guard outerRadius > innerRadius, innerRadius >= 0 else { return true }
                let cx = rect.midX
                let cy = rect.midY
                let path = NSBezierPath()
                path.windingRule = .evenOdd
                path.appendOval(in: NSRect(
                    x: cx - outerRadius,
                    y: cy - outerRadius,
                    width: outerRadius * 2,
                    height: outerRadius * 2
                ))
                if innerRadius > 0 {
                    path.appendOval(in: NSRect(
                        x: cx - innerRadius,
                        y: cy - innerRadius,
                        width: innerRadius * 2,
                        height: innerRadius * 2
                    ))
                }
                path.fill()

            case let .circle(diameter):
                let safeDiameter = max(1, diameter)
                NSBezierPath(
                    ovalIn: NSRect(
                        x: rect.midX - safeDiameter / 2,
                        y: rect.midY - safeDiameter / 2,
                        width: safeDiameter,
                        height: safeDiameter
                    )
                ).fill()
            }
            return true
        }
        image.isTemplate = false
        image.capInsets = NSEdgeInsetsZero
        return image
    }
}

/// AppKit passthrough `NSVisualEffectView` subclass that never intercepts clicks/tooltips
/// and caches its last applied configuration to avoid redundant work during hover updates.
final class PassthroughVisualEffectView: NSVisualEffectView {
    private var appliedMaterial: NSVisualEffectView.Material?
    private var appliedBlendingMode: NSVisualEffectView.BlendingMode?
    private var appliedMask: FrostedGlassMask?

    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    func applyConfiguration(
        material: NSVisualEffectView.Material,
        blendingMode: NSVisualEffectView.BlendingMode,
        mask: FrostedGlassMask
    ) {
        if appliedMaterial != material {
            self.material = material
            appliedMaterial = material
        }
        if appliedBlendingMode != blendingMode {
            self.blendingMode = blendingMode
            appliedBlendingMode = blendingMode
        }
        if state != .active {
            state = .active
        }
        if appearance?.name != .aqua {
            appearance = NSAppearance(named: .aqua)
        }
        if isEmphasized {
            isEmphasized = false
        }
        if appliedMask != mask {
            maskImage = FrostedGlassMaskRenderer.makeMaskImage(for: mask)
            appliedMask = mask
        }
    }
}

/// Live macOS Aqua frosted-glass backdrop wrapping `PassthroughVisualEffectView` with explicit `maskImage`.
private struct FrostedGlassBackdrop: NSViewRepresentable {
    let material: NSVisualEffectView.Material
    let blendingMode: NSVisualEffectView.BlendingMode
    let mask: FrostedGlassMask

    func makeNSView(context: Context) -> PassthroughVisualEffectView {
        let view = PassthroughVisualEffectView()
        view.applyConfiguration(material: material, blendingMode: blendingMode, mask: mask)
        return view
    }

    func updateNSView(_ nsView: PassthroughVisualEffectView, context: Context) {
        nsView.applyConfiguration(material: material, blendingMode: blendingMode, mask: mask)
    }
}

/// Pure vector annular wedge shape between `innerRadius` and `outerRadius`.
/// Renders a clean parallel radial gap of `gapWidth` between adjacent sectors, or a seamless 360° donut ring when full.
struct AnnularSectorShape: Shape {
    let startDegrees: Double
    let endDegrees: Double
    let innerRadius: CGFloat
    let outerRadius: CGFloat
    var gapWidth: CGFloat = 2.0

    func path(in rect: CGRect) -> Path {
        let center = CGPoint(x: rect.midX, y: rect.midY)
        let sweep = endDegrees - startDegrees
        var path = Path()

        guard outerRadius > innerRadius, innerRadius >= 0, sweep > 0 else {
            return path
        }

        if sweep >= 359.99 {
            path.addArc(
                center: center,
                radius: outerRadius,
                startAngle: .degrees(0),
                endAngle: .degrees(360),
                clockwise: false
            )
            path.closeSubpath()
            if innerRadius > 0 {
                path.addArc(
                    center: center,
                    radius: innerRadius,
                    startAngle: .degrees(360),
                    endAngle: .degrees(0),
                    clockwise: true
                )
                path.closeSubpath()
            }
            return path
        }

        let halfGap = max(0, gapWidth / 2.0)
        let maxInset = sweep * 0.25
        let outerInsetDeg = halfGap > 0 && outerRadius > halfGap
            ? min(asin(Double(halfGap / outerRadius)) * 180.0 / .pi, maxInset)
            : 0
        let innerInsetDeg = halfGap > 0 && innerRadius > halfGap
            ? min(asin(Double(halfGap / innerRadius)) * 180.0 / .pi, maxInset)
            : 0

        let outerStart = startDegrees + outerInsetDeg
        let outerEnd = endDegrees - outerInsetDeg
        let innerStart = startDegrees + innerInsetDeg
        let innerEnd = endDegrees - innerInsetDeg

        guard outerEnd > outerStart, innerEnd > innerStart else {
            return path
        }

        let outerStartPoint = RadialSectorGeometry.labelPoint(
            center: center,
            midDegrees: outerStart,
            radius: outerRadius
        )
        let innerEndPoint = RadialSectorGeometry.labelPoint(
            center: center,
            midDegrees: innerEnd,
            radius: innerRadius
        )

        path.move(to: outerStartPoint)
        path.addArc(
            center: center,
            radius: outerRadius,
            startAngle: .degrees(outerStart),
            endAngle: .degrees(outerEnd),
            clockwise: false
        )
        path.addLine(to: innerEndPoint)
        path.addArc(
            center: center,
            radius: innerRadius,
            startAngle: .degrees(innerEnd),
            endAngle: .degrees(innerStart),
            clockwise: true
        )
        path.closeSubpath()
        return path
    }
}

@MainActor @Observable
final class TriggerCapsuleViewModel {
    var isExpanded = false
    var isBallHovered = false
    var isMoreMenuOpen = false
    /// `true` while right-click jumped focus directly onto the trailing Smart/More sector.
    var isRadialSmartFocused = false
    var context: TriggerCapsuleContext = .selection
    var actionConfig: CapsuleActionConfig = .default
    var smartResolution: SmartTrailingResolution = .empty
    /// Resolved `SmartIntentRouter` preview/action shown on right-click when no micro-data primary exists.
    var smartIntentAction: SmartTrailingAction?
    /// Controller-driven wheel press state used during cross-expansion collapsed-ball right-hold.
    var externalWheelPressState: RadialWheelPressState?
    var visualTheme: TriggerVisualTheme = .capsule
    var showRadialLabels: Bool = true

    var actions: [TriggerCapsuleAction] {
        TriggerCapsuleAction.actions(for: context, config: actionConfig, theme: visualTheme)
    }

    /// Canonical radial wheel outer-ring sector order (V5):
    /// `1...7` user-configured actions + 1 fixed trailing adaptive-sweep Smart/More sector (`2...8` sectors total).
    var radialItems: [TriggerRadialWheelItem] {
        let userActions = Array(actions.prefix(CapsuleActionConfig.maxRadialUserActions))
        var items: [TriggerRadialWheelItem] = userActions.map { .action($0) }
        items.append(
            .smartSlot(
                primary: smartResolution.primary,
                moreCount: smartResolution.moreItems.count
            )
        )
        return items
    }

    /// Adaptive sector angular weights matching `radialItems` (`1.0` per user action, adaptive `1.0...1.85` for Smart/More).
    var radialSectorWeights: [Double] {
        radialItems.map { item in
            if item.isSmartSlot {
                return TriggerRadialWheelMetrics.smartSectorWeight(forTitle: item.shortTitle)
            }
            return 1.0
        }
    }

    /// Variable-sweep 360° sectors for `radialItems` with sector `0` anchored strictly at `+90°` bottom.
    var radialSectors: [RadialSectorGeometry] {
        RadialSectorGeometry.sectors(for: radialSectorWeights)
    }

    /// Center Hub Left-Click & Hover action (always direct Translate).
    var radialHubLeftAction: RadialHubActionInfo {
        RadialHubActionInfo(
            title: String(localized: "翻译"),
            subtitle: String(localized: "立即翻译"),
            iconSystemName: "character.bubble"
        )
    }

    /// Right-Click / Control-Click preview action: prioritizes contextual micro-data `primary`,
    /// otherwise previews the `SmartIntentRouter` action (`isContextualSmart: true`), and falls back to `"智能 · 更多"`.
    var radialHubRightAction: RadialHubActionInfo {
        if let primary = smartResolution.primary {
            return RadialHubActionInfo(
                title: primary.title,
                subtitle: String(localized: "更多选项"),
                iconSystemName: primary.iconSystemName,
                swatch: primary.swatch,
                isContextualSmart: true
            )
        }
        if let smartIntentAction {
            return RadialHubActionInfo(
                title: smartIntentAction.title,
                subtitle: smartIntentAction.subtitle ?? String(localized: "智能模式"),
                iconSystemName: smartIntentAction.iconSystemName,
                swatch: smartIntentAction.swatch,
                isContextualSmart: true
            )
        }
        return RadialHubActionInfo(
            title: String(localized: "智能 · 更多"),
            subtitle: smartResolution.moreItems.isEmpty
                ? String(localized: "智能模式")
                : String(localized: "\(smartResolution.moreItems.count) 项选项"),
            iconSystemName: "sparkles"
        )
    }

    /// Resolves the exact readout displayed inside the center orb for any `(hoveredHit, pressState)` pair:
    /// - Dragging outside while holding -> `.cancel`
    /// - Holding center left -> `"翻译"` + `"立即翻译"`
    /// - Holding right/Control smart -> contextual `primary` or `smartIntentAction` or `"智能 · 更多"`
    /// - Holding outer sector `i` -> sector `i`'s full icon/swatch + title + subtitle
    /// - Idle + hovering valid `.sector(i)` -> sector `i`'s icon/swatch + title
    /// - Idle + `.centerHub` / `.outside` (or invalid sector) -> default `"翻译"` (`character.bubble`, `subtitle: nil`)
    func radialHubReadout(
        hoveredHit: RadialHitResult,
        pressState: RadialWheelPressState
    ) -> RadialHubReadout {
        let items = radialItems
        let leftAction = radialHubLeftAction
        let rightAction = radialHubRightAction

        switch pressState {
        case .holdingCenterLeft(inside: false),
             .holdingRightSmart(inside: false),
             .holdingSector(_, inside: false):
            return .cancel

        case .holdingCenterLeft(inside: true):
            return .action(
                title: leftAction.title,
                subtitle: leftAction.subtitle,
                iconSystemName: leftAction.iconSystemName,
                swatch: leftAction.swatch,
                isSmartAccent: false
            )

        case .holdingRightSmart(inside: true):
            return .action(
                title: rightAction.title,
                subtitle: rightAction.subtitle,
                iconSystemName: rightAction.iconSystemName,
                swatch: rightAction.swatch,
                isSmartAccent: true
            )

        case let .holdingSector(idx, inside: true):
            if items.indices.contains(idx) {
                let item = items[idx]
                return .action(
                    title: item.hubTitle,
                    subtitle: item.hubSubtitle,
                    iconSystemName: item.iconSystemName,
                    swatch: item.swatch,
                    isSmartAccent: item.isSmartSlot
                )
            }
            return .action(
                title: leftAction.title,
                subtitle: nil,
                iconSystemName: leftAction.iconSystemName,
                swatch: nil,
                isSmartAccent: false
            )

        case .idle:
            switch hoveredHit {
            case let .sector(idx) where items.indices.contains(idx):
                let item = items[idx]
                return .action(
                    title: item.hubTitle,
                    subtitle: nil,
                    iconSystemName: item.iconSystemName,
                    swatch: item.swatch,
                    isSmartAccent: item.isSmartSlot && item.hasContextualSmartPrimary
                )
            case .centerHub, .sector, .outside:
                return .action(
                    title: leftAction.title,
                    subtitle: nil,
                    iconSystemName: leftAction.iconSystemName,
                    swatch: nil,
                    isSmartAccent: false
                )
            }
        }
    }

    var expandedVisualSize: CGSize {
        switch visualTheme {
        case .capsule:
            TriggerCapsuleMetrics.expandedVisualSize(
                forActionCount: actions.count,
                smartResolution: smartResolution
            )
        case .radialWheel:
            TriggerRadialWheelMetrics.visualSize(
                forItemCount: radialItems.count,
                showLabels: showRadialLabels
            )
        }
    }

    var expandedWindowSize: CGSize {
        switch visualTheme {
        case .capsule:
            TriggerCapsuleMetrics.expandedWindowSize(
                forActionCount: actions.count,
                smartResolution: smartResolution
            )
        case .radialWheel:
            TriggerRadialWheelMetrics.windowSize(
                forItemCount: radialItems.count,
                showLabels: showRadialLabels
            )
        }
    }
}

/// Unified transparent AppKit overlay covering the radial wheel canvas (`isFlipped == true`, matching SwiftUI Y-down)
/// that accepts first mouse inside a non-activating `NSPanel`, suppresses system context menus,
/// passes transparent corners outside `outerRadius + 4` through via circular `hitTest(_:)`,
/// drives hover + dynamic tooltips via `.inVisibleRect` tracking area, and implements deterministic
/// hold-to-preview / release-to-commit / drag-away-to-cancel for Center Translate, Right-Click Smart,
/// Control+Left Smart, and Left-Holding any outer sector.
final class RadialWheelInteractiveNSView: NSView {
    static let defaultRightLongPressThreshold: TimeInterval = 0.28

    var sectors: [RadialSectorGeometry] = []
    var smartSectorIndices: Set<Int> = []
    var innerRadius: CGFloat = TriggerRadialWheelMetrics.innerRadius
    var outerRadius: CGFloat = TriggerRadialWheelMetrics.outerRadius(forItemCount: 8, showLabels: true)
    var centerHubRadius: CGFloat = TriggerRadialWheelMetrics.centerHubRadius
    var rightLongPressThreshold: TimeInterval = RadialWheelInteractiveNSView.defaultRightLongPressThreshold

    var tooltipProvider: ((RadialHitResult) -> String?)?
    var onHoverHitChanged: ((RadialHitResult) -> Void)?
    var onPressStateChanged: ((RadialWheelPressState) -> Void)?
    var onCenterLeftClick: (() -> Void)?
    var onRightSmartClick: (() -> Void)?
    var onRightSmartShortClick: (() -> Void)?
    var onRightSmartLongPress: (() -> Void)?
    var onSectorClick: ((Int) -> Void)?

    private(set) var hoveredHit: RadialHitResult = .outside
    private(set) var pressState: RadialWheelPressState = .idle

    private enum ActiveTrackKind {
        case leftCenter
        case leftSector(Int)
        case leftControlSmartCenter
        case leftControlSmartSector(Int)
        case rightSmartCenter
        case rightSmartSector(Int)
    }

    private var activeTrackKind: ActiveTrackKind?
    private var trackingArea: NSTrackingArea?
    nonisolated(unsafe) private var rightLongPressTimer: Timer?
    private var didTriggerRightLongPress = false

    deinit {
        rightLongPressTimer?.invalidate()
    }

    override var isFlipped: Bool {
        true
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        nil
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingArea {
            removeTrackingArea(existing)
        }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    func isPointInsideOuterWheel(_ localPoint: NSPoint) -> Bool {
        let radius = outerRadius + TriggerRadialWheelMetrics.hitOuterMargin
        guard radius > 0 else { return false }
        let dx = localPoint.x - bounds.midX
        let dy = localPoint.y - bounds.midY
        return hypot(dx, dy) <= radius
    }

    func hitTestRadial(localPoint: NSPoint) -> RadialHitResult {
        RadialSectorGeometry.hitTest(
            point: localPoint,
            center: CGPoint(x: bounds.midX, y: bounds.midY),
            sectors: sectors,
            innerRadius: innerRadius,
            outerRadius: outerRadius,
            centerHubRadius: centerHubRadius
        )
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = convert(point, from: superview)
        return isPointInsideOuterWheel(local) ? self : nil
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if newWindow == nil {
            cancelRightLongPressTimer()
            didTriggerRightLongPress = false
            activeTrackKind = nil
            let hadPress = pressState != .idle
            let hadHover = hoveredHit != .outside
            pressState = .idle
            hoveredHit = .outside
            toolTip = nil
            if hadPress || hadHover {
                let notifyPress = hadPress ? onPressStateChanged : nil
                let notifyHover = hadHover ? onHoverHitChanged : nil
                Task { @MainActor in
                    notifyPress?(.idle)
                    notifyHover?(.outside)
                }
            }
        }
    }

    override func cancelOperation(_ sender: Any?) {
        cancelTracking()
    }

    func cancelTracking() {
        cancelRightLongPressTimer()
        didTriggerRightLongPress = false
        activeTrackKind = nil
        updatePressState(.idle)
        updateHoveredHit(.outside)
        toolTip = nil
    }

    private func startRightLongPressTimer() {
        cancelRightLongPressTimer()
        let threshold = max(0, rightLongPressThreshold)
        let timer = Timer(timeInterval: threshold, repeats: false) { [weak self] _ in
            Task { @MainActor in
                self?.handleRightLongPressTimerFired()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        rightLongPressTimer = timer
    }

    private func cancelRightLongPressTimer() {
        rightLongPressTimer?.invalidate()
        rightLongPressTimer = nil
    }

    private func handleRightLongPressTimerFired() {
        rightLongPressTimer = nil
        guard !didTriggerRightLongPress else { return }
        switch activeTrackKind {
        case .rightSmartCenter, .rightSmartSector, .leftControlSmartCenter, .leftControlSmartSector:
            guard pressState == .holdingRightSmart(inside: true) else { return }
            didTriggerRightLongPress = true
            updatePressState(.idle)
            (onRightSmartLongPress ?? onRightSmartClick)?()
        default:
            break
        }
    }

    private func updatePressState(_ next: RadialWheelPressState) {
        guard pressState != next else { return }
        pressState = next
        onPressStateChanged?(next)
    }

    private func updateHoveredHit(_ next: RadialHitResult) {
        if hoveredHit != next {
            hoveredHit = next
            onHoverHitChanged?(next)
        }
        let nextTooltip = tooltipProvider?(next)
        if toolTip != nextTooltip {
            toolTip = nextTooltip
        }
    }

    override func mouseEntered(with event: NSEvent) {
        let local = convert(event.locationInWindow, from: nil)
        updateHoveredHit(hitTestRadial(localPoint: local))
    }

    override func mouseMoved(with event: NSEvent) {
        let local = convert(event.locationInWindow, from: nil)
        updateHoveredHit(hitTestRadial(localPoint: local))
    }

    override func mouseExited(with event: NSEvent) {
        updateHoveredHit(.outside)
    }

    override func mouseDown(with event: NSEvent) {
        guard pressState == .idle, activeTrackKind == nil else { return }
        let local = convert(event.locationInWindow, from: nil)
        let hit = hitTestRadial(localPoint: local)
        guard hit != .outside else { return }

        if event.modifierFlags.contains(.control) {
            switch hit {
            case .centerHub:
                didTriggerRightLongPress = false
                activeTrackKind = .leftControlSmartCenter
                updatePressState(.holdingRightSmart(inside: true))
                startRightLongPressTimer()
            case let .sector(index) where smartSectorIndices.contains(index):
                didTriggerRightLongPress = false
                activeTrackKind = .leftControlSmartSector(index)
                updatePressState(.holdingRightSmart(inside: true))
                startRightLongPressTimer()
            case .sector, .outside:
                // Outer non-smart sectors strictly ignore Control+Left (never route to Smart Mode).
                break
            }
            return
        }

        switch hit {
        case .centerHub:
            activeTrackKind = .leftCenter
            updatePressState(.holdingCenterLeft(inside: true))
        case let .sector(index):
            activeTrackKind = .leftSector(index)
            updatePressState(.holdingSector(index: index, inside: true))
        case .outside:
            break
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let activeTrackKind else { return }
        let local = convert(event.locationInWindow, from: nil)
        let hit = hitTestRadial(localPoint: local)
        switch activeTrackKind {
        case .leftCenter:
            updatePressState(.holdingCenterLeft(inside: hit == .centerHub))
        case let .leftSector(index):
            updatePressState(.holdingSector(index: index, inside: hit == .sector(index)))
        case .leftControlSmartCenter:
            guard !didTriggerRightLongPress else { return }
            let wasInside = (pressState == .holdingRightSmart(inside: true))
            let isInside = (hit == .centerHub)
            updatePressState(.holdingRightSmart(inside: isInside))
            if !isInside {
                cancelRightLongPressTimer()
            } else if !wasInside {
                startRightLongPressTimer()
            }
        case let .leftControlSmartSector(index):
            guard !didTriggerRightLongPress else { return }
            let wasInside = (pressState == .holdingRightSmart(inside: true))
            let isInside = (hit == .sector(index))
            updatePressState(.holdingRightSmart(inside: isInside))
            if !isInside {
                cancelRightLongPressTimer()
            } else if !wasInside {
                startRightLongPressTimer()
            }
        case .rightSmartCenter, .rightSmartSector:
            break
        }
    }

    override func mouseUp(with event: NSEvent) {
        guard let activeTrackKind else { return }
        switch activeTrackKind {
        case .rightSmartCenter, .rightSmartSector:
            return
        default:
            break
        }
        let local = convert(event.locationInWindow, from: nil)
        let hit = hitTestRadial(localPoint: local)

        let triggeredLongPress = didTriggerRightLongPress
        cancelRightLongPressTimer()
        didTriggerRightLongPress = false
        self.activeTrackKind = nil
        updatePressState(.idle)
        updateHoveredHit(hit)

        switch activeTrackKind {
        case .leftCenter:
            if hit == .centerHub {
                onCenterLeftClick?()
            }
        case let .leftSector(index):
            if hit == .sector(index) {
                onSectorClick?(index)
            }
        case .leftControlSmartCenter:
            if !triggeredLongPress, hit == .centerHub {
                (onRightSmartShortClick ?? onRightSmartClick)?()
            }
        case .leftControlSmartSector:
            // Smart/More sector opens SmartMoreMenuView on long-press (>= 0.28s); short right/Ctrl+Left does not fire Smart Mode directly.
            break
        case .rightSmartCenter, .rightSmartSector:
            break
        }
    }

    override func rightMouseDown(with event: NSEvent) {
        guard pressState == .idle, activeTrackKind == nil else { return }
        let local = convert(event.locationInWindow, from: nil)
        let hit = hitTestRadial(localPoint: local)

        switch hit {
        case .centerHub:
            didTriggerRightLongPress = false
            activeTrackKind = .rightSmartCenter
            updatePressState(.holdingRightSmart(inside: true))
            startRightLongPressTimer()
        case let .sector(index) where smartSectorIndices.contains(index):
            didTriggerRightLongPress = false
            activeTrackKind = .rightSmartSector(index)
            updatePressState(.holdingRightSmart(inside: true))
            startRightLongPressTimer()
        case .sector, .outside:
            // Outer non-smart sectors strictly ignore right-click (never enter .rightSmart or trigger Smart Mode).
            return
        }
    }

    override func rightMouseDragged(with event: NSEvent) {
        guard let activeTrackKind else { return }
        guard !didTriggerRightLongPress else { return }
        let local = convert(event.locationInWindow, from: nil)
        let hit = hitTestRadial(localPoint: local)
        let isInside: Bool
        switch activeTrackKind {
        case .rightSmartCenter:
            isInside = (hit == .centerHub)
        case let .rightSmartSector(index):
            isInside = (hit == .sector(index))
        default:
            return
        }
        let wasInside = (pressState == .holdingRightSmart(inside: true))
        updatePressState(.holdingRightSmart(inside: isInside))
        if !isInside {
            cancelRightLongPressTimer()
        } else if !wasInside {
            startRightLongPressTimer()
        }
    }

    override func rightMouseUp(with event: NSEvent) {
        guard let activeTrackKind else { return }
        switch activeTrackKind {
        case .rightSmartCenter, .rightSmartSector:
            break
        default:
            return
        }
        let local = convert(event.locationInWindow, from: nil)
        let hit = hitTestRadial(localPoint: local)

        let triggeredLongPress = didTriggerRightLongPress
        cancelRightLongPressTimer()
        didTriggerRightLongPress = false
        self.activeTrackKind = nil
        updatePressState(.idle)
        updateHoveredHit(hit)

        if case .rightSmartCenter = activeTrackKind, !triggeredLongPress, hit == .centerHub {
            (onRightSmartShortClick ?? onRightSmartClick)?()
        }
    }
}

/// Transparent AppKit overlay covering the collapsed floating ball (`30×30pt` circle):
/// - Accepts first mouse inside a non-activating panel and suppresses system context menus.
/// - Uses exact circular `hitTest(_:)` while preserving parent `TriggerCapsuleContainerView` hover expansion.
/// - Left-click dispatches direct Translate (`onLeftClick`); right-click or Control+left-click immediately hands off
///   to `TriggerIconController.beginCollapsedRightSmartHold` so expanding the panel never drops the hold gesture.
final class CollapsedBallInteractiveNSView: NSView {
    var onLeftClick: (() -> Void)?
    var onRightSmartPressStart: ((_ isControlLeft: Bool) -> Void)?

    private var isTrackingLeftClick = false

    override var isFlipped: Bool {
        true
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        nil
    }

    func isPointInsideBall(_ localPoint: NSPoint) -> Bool {
        let radius = min(bounds.width, bounds.height) / 2.0
        guard radius > 0 else { return false }
        let dx = localPoint.x - bounds.midX
        let dy = localPoint.y - bounds.midY
        return hypot(dx, dy) <= radius
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = convert(point, from: superview)
        return isPointInsideBall(local) ? self : nil
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if newWindow == nil {
            isTrackingLeftClick = false
        }
    }

    override func mouseDown(with event: NSEvent) {
        let local = convert(event.locationInWindow, from: nil)
        guard isPointInsideBall(local) else { return }
        if event.modifierFlags.contains(.control) {
            isTrackingLeftClick = false
            onRightSmartPressStart?(true)
            return
        }
        isTrackingLeftClick = true
    }

    override func mouseDragged(with event: NSEvent) {
        guard isTrackingLeftClick else { return }
        let local = convert(event.locationInWindow, from: nil)
        if !isPointInsideBall(local) {
            isTrackingLeftClick = false
        }
    }

    override func mouseUp(with event: NSEvent) {
        guard isTrackingLeftClick else { return }
        isTrackingLeftClick = false
        let local = convert(event.locationInWindow, from: nil)
        if isPointInsideBall(local) {
            onLeftClick?()
        }
    }

    override func rightMouseDown(with event: NSEvent) {
        isTrackingLeftClick = false
        let local = convert(event.locationInWindow, from: nil)
        guard isPointInsideBall(local) else { return }
        onRightSmartPressStart?(false)
    }
}

private struct CollapsedBallInteractionOverlay: NSViewRepresentable {
    let tooltip: String
    let onLeftClick: () -> Void
    let onRightSmartPressStart: (_ isControlLeft: Bool) -> Void

    func makeNSView(context: Context) -> CollapsedBallInteractiveNSView {
        let view = CollapsedBallInteractiveNSView()
        apply(to: view)
        return view
    }

    func updateNSView(_ nsView: CollapsedBallInteractiveNSView, context: Context) {
        apply(to: nsView)
    }

    private func apply(to view: CollapsedBallInteractiveNSView) {
        if view.toolTip != tooltip {
            view.toolTip = tooltip
        }
        view.onLeftClick = onLeftClick
        view.onRightSmartPressStart = onRightSmartPressStart
    }
}

private struct RadialWheelInteractionOverlay: NSViewRepresentable {
    let sectors: [RadialSectorGeometry]
    let smartSectorIndices: Set<Int>
    let innerRadius: CGFloat
    let outerRadius: CGFloat
    let centerHubRadius: CGFloat
    let tooltipProvider: (RadialHitResult) -> String?
    let onHoverHitChanged: (RadialHitResult) -> Void
    let onPressStateChanged: (RadialWheelPressState) -> Void
    let onCenterLeftClick: () -> Void
    let onRightSmartShortClick: () -> Void
    let onRightSmartLongPress: () -> Void
    let onSectorClick: (Int) -> Void

    func makeNSView(context: Context) -> RadialWheelInteractiveNSView {
        let view = RadialWheelInteractiveNSView()
        apply(to: view)
        return view
    }

    func updateNSView(_ nsView: RadialWheelInteractiveNSView, context: Context) {
        apply(to: nsView)
    }

    private func apply(to view: RadialWheelInteractiveNSView) {
        view.sectors = sectors
        view.smartSectorIndices = smartSectorIndices
        view.innerRadius = innerRadius
        view.outerRadius = outerRadius
        view.centerHubRadius = centerHubRadius
        view.tooltipProvider = tooltipProvider
        view.onHoverHitChanged = onHoverHitChanged
        view.onPressStateChanged = onPressStateChanged
        view.onCenterLeftClick = onCenterLeftClick
        view.onRightSmartShortClick = onRightSmartShortClick
        view.onRightSmartLongPress = onRightSmartLongPress
        view.onSectorClick = onSectorClick
    }
}

/// Crisp vector SwiftUI brand mark (geometric speech bubble + optical peek iris) echoing AppIcon.
struct MoePeekPlusBrandGlyph: View {
    var size: CGFloat = 15
    var tint: Color = LightThemeTokens.pinnedAccent

    var body: some View {
        Canvas { context, canvasSize in
            let w = canvasSize.width
            let h = canvasSize.height
            let cx = w * 0.50
            let cy = h * 0.46

            let bubbleW = w * 0.86
            let bubbleH = h * 0.66
            let bx = cx - bubbleW / 2
            let by = cy - bubbleH / 2
            let r = w * 0.21

            // SwiftUI Canvas origin is top-left (y down)
            var bubble = Path()
            bubble.move(to: CGPoint(x: bx + r, y: by))
            bubble.addLine(to: CGPoint(x: bx + bubbleW - r, y: by))
            bubble.addArc(tangent1End: CGPoint(x: bx + bubbleW, y: by),
                          tangent2End: CGPoint(x: bx + bubbleW, y: by + r), radius: r)
            bubble.addLine(to: CGPoint(x: bx + bubbleW, y: by + bubbleH - r))
            bubble.addArc(tangent1End: CGPoint(x: bx + bubbleW, y: by + bubbleH),
                          tangent2End: CGPoint(x: bx + bubbleW - r, y: by + bubbleH), radius: r)
            let tailRight = bx + bubbleW * 0.36
            let tailTip = CGPoint(x: bx + bubbleW * 0.14, y: by + bubbleH + h * 0.14)
            let tailLeft = bx + bubbleW * 0.18
            bubble.addLine(to: CGPoint(x: tailRight, y: by + bubbleH))
            bubble.addQuadCurve(to: tailTip, control: CGPoint(x: tailRight - w * 0.09, y: by + bubbleH + h * 0.04))
            bubble.addQuadCurve(to: CGPoint(x: tailLeft, y: by + bubbleH - h * 0.05), control: CGPoint(x: tailTip.x - w * 0.02, y: tailTip.y - h * 0.04))
            bubble.addCurve(to: CGPoint(x: bx, y: by + bubbleH - r),
                            control1: CGPoint(x: bx + w * 0.04, y: by + bubbleH - h * 0.08),
                            control2: CGPoint(x: bx, y: by + bubbleH - r * 0.55))
            bubble.addLine(to: CGPoint(x: bx, y: by + r))
            bubble.addArc(tangent1End: CGPoint(x: bx, y: by),
                          tangent2End: CGPoint(x: bx + r, y: by), radius: r)
            bubble.closeSubpath()

            let eyeHalfW = w * 0.27
            let eyeCtrlY = h * 0.24
            var eye = Path()
            eye.move(to: CGPoint(x: cx - eyeHalfW, y: cy))
            eye.addQuadCurve(to: CGPoint(x: cx + eyeHalfW, y: cy), control: CGPoint(x: cx, y: cy - eyeCtrlY))
            eye.addQuadCurve(to: CGPoint(x: cx - eyeHalfW, y: cy), control: CGPoint(x: cx, y: cy + eyeCtrlY))
            eye.closeSubpath()

            let pupilR = w * 0.088
            let pupil = Path(ellipseIn: CGRect(x: cx - pupilR, y: cy - pupilR, width: pupilR * 2, height: pupilR * 2))

            var combined = Path()
            combined.addPath(bubble)
            combined.addPath(eye)
            combined.addPath(pupil)
            context.fill(combined, with: .color(tint), style: FillStyle(eoFill: true))
        }
        .frame(width: size, height: size)
    }
}

/// Light floating trigger ball (`30×30pt` visual inside `42×42pt` panel) that expands on hover
/// into a dynamically sized light capsule driven by `CapsuleActionConfig` + trailing smart slot.
/// Also supports `isPreview: true` so Settings can embed the exact production capsule live.
struct TriggerCapsuleView: View {
    let viewModel: TriggerCapsuleViewModel
    var isPreview: Bool = false
    var replayTrigger: Int = 0
    let onPrimaryClick: () -> Void
    let onSelectAction: (PopupActionSlot) -> Void
    var onHubLeftClick: (() -> Void)?
    var onHubRightClick: (() -> Void)?
    var onHubRightShortClick: (() -> Void)?
    var onHubRightLongPress: (() -> Void)?
    var onCollapsedRightSmartPressStart: ((_ isControlLeft: Bool) -> Void)?
    var onRadialWheelHoldingChanged: ((Bool) -> Void)?
    var onSelectStyledExplain: (SmartPromptStyle) -> Void = { _ in }
    var onCopyAndDismiss: () -> Void = {}
    var onSearchInBrowser: () -> Void = {}
    var onSmartAction: (SmartTrailingAction) -> Void = { _ in }
    var onToggleMoreMenu: () -> Void = {}
    var onHoverMoreButton: (Bool) -> Void = { _ in }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hoveredAction: TriggerCapsuleAction?
    @State private var isSmartPrimaryHovered = false
    @State private var isMoreHovered = false
    @State private var hoveredRadialHit: RadialHitResult = .outside
    @State private var isHoveringRadialMore = false
    @State private var radialSectorsRevealed: Bool
    @State private var wheelPressState: RadialWheelPressState = .idle
    @State private var replayTask: Task<Void, Never>?

    init(
        viewModel: TriggerCapsuleViewModel,
        isPreview: Bool = false,
        replayTrigger: Int = 0,
        onPrimaryClick: @escaping () -> Void = {},
        onSelectAction: @escaping (PopupActionSlot) -> Void = { _ in },
        onHubLeftClick: (() -> Void)? = nil,
        onHubRightClick: (() -> Void)? = nil,
        onHubRightShortClick: (() -> Void)? = nil,
        onHubRightLongPress: (() -> Void)? = nil,
        onCollapsedRightSmartPressStart: ((_ isControlLeft: Bool) -> Void)? = nil,
        onRadialWheelHoldingChanged: ((Bool) -> Void)? = nil,
        onSelectStyledExplain: @escaping (SmartPromptStyle) -> Void = { _ in },
        onCopyAndDismiss: @escaping () -> Void = {},
        onSearchInBrowser: @escaping () -> Void = {},
        onSmartAction: @escaping (SmartTrailingAction) -> Void = { _ in },
        onToggleMoreMenu: @escaping () -> Void = {},
        onHoverMoreButton: @escaping (Bool) -> Void = { _ in }
    ) {
        self.viewModel = viewModel
        self.isPreview = isPreview
        self.replayTrigger = replayTrigger
        self.onPrimaryClick = onPrimaryClick
        self.onSelectAction = onSelectAction
        self.onHubLeftClick = onHubLeftClick
        self.onHubRightClick = onHubRightClick
        self.onHubRightShortClick = onHubRightShortClick
        self.onHubRightLongPress = onHubRightLongPress
        self.onCollapsedRightSmartPressStart = onCollapsedRightSmartPressStart
        self.onRadialWheelHoldingChanged = onRadialWheelHoldingChanged
        self.onSelectStyledExplain = onSelectStyledExplain
        self.onCopyAndDismiss = onCopyAndDismiss
        self.onSearchInBrowser = onSearchInBrowser
        self.onSmartAction = onSmartAction
        self.onToggleMoreMenu = onToggleMoreMenu
        self.onHoverMoreButton = onHoverMoreButton
        self._radialSectorsRevealed = State(initialValue: isPreview)
    }

    /// Convenience initializer for live preview mode in Settings.
    init(
        isPreview: Bool,
        mode: CapsuleActionMode,
        config: CapsuleActionConfig,
        smartResolution: SmartTrailingResolution = .empty,
        visualTheme: TriggerVisualTheme = .capsule,
        showRadialLabels: Bool = true,
        isMoreMenuOpen: Bool = false,
        replayTrigger: Int = 0,
        onToggleMoreMenu: @escaping () -> Void = {}
    ) {
        let vm = TriggerCapsuleViewModel()
        vm.isExpanded = true
        vm.isMoreMenuOpen = isMoreMenuOpen
        vm.context = mode == .selection ? .selection : .screenshot
        vm.actionConfig = config
        vm.smartResolution = smartResolution
        vm.visualTheme = visualTheme
        vm.showRadialLabels = showRadialLabels
        self.init(
            viewModel: vm,
            isPreview: isPreview,
            replayTrigger: replayTrigger,
            onToggleMoreMenu: onToggleMoreMenu
        )
    }

    private var showsExpanded: Bool {
        isPreview || viewModel.isExpanded
    }

    private var effectiveWheelPressState: RadialWheelPressState {
        viewModel.externalWheelPressState ?? wheelPressState
    }

    var body: some View {
        let expandedWindow = viewModel.expandedWindowSize
        ZStack {
            if showsExpanded {
                switch viewModel.visualTheme {
                case .capsule:
                    expandedCapsule
                case .radialWheel:
                    expandedRadialWheel
                }
            } else {
                collapsedBall
            }
        }
        .padding(TriggerCapsuleMetrics.shadowPadding)
        .frame(
            width: showsExpanded
                ? expandedWindow.width
                : TriggerCapsuleMetrics.collapsedWindowSize.width,
            height: showsExpanded
                ? expandedWindow.height
                : TriggerCapsuleMetrics.collapsedWindowSize.height
        )
        .focusEffectDisabled()
        .onChange(of: viewModel.isExpanded) { _, expanded in
            if !expanded {
                replayTask?.cancel()
                replayTask = nil
                var noAnim = Transaction()
                noAnim.disablesAnimations = true
                withTransaction(noAnim) {
                    radialSectorsRevealed = false
                }
                hoveredRadialHit = .outside
                let wasHolding = wheelPressState.isHolding
                wheelPressState = .idle
                if wasHolding, !isPreview {
                    onRadialWheelHoldingChanged?(false)
                }
                if isHoveringRadialMore {
                    isHoveringRadialMore = false
                    if !isPreview {
                        onHoverMoreButton(false)
                    }
                }
            }
        }
        .onChange(of: replayTrigger) { _, _ in
            if showsExpanded && viewModel.visualTheme == .radialWheel {
                scheduleRadialReveal(resetFirst: true)
            }
        }
        .onDisappear {
            replayTask?.cancel()
            replayTask = nil
            let wasHolding = wheelPressState.isHolding
            wheelPressState = .idle
            if wasHolding, !isPreview {
                onRadialWheelHoldingChanged?(false)
            }
        }
    }

    private func scheduleRadialReveal(resetFirst: Bool) {
        replayTask?.cancel()
        if reduceMotion {
            radialSectorsRevealed = true
            return
        }
        if resetFirst {
            var noAnim = Transaction()
            noAnim.disablesAnimations = true
            withTransaction(noAnim) {
                radialSectorsRevealed = false
            }
        }
        replayTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(resetFirst ? 24 : 10))
            guard !Task.isCancelled else { return }
            radialSectorsRevealed = true
        }
    }

    private var collapsedBallTooltip: String {
        viewModel.smartResolution.primary.map {
            String(localized: "左键单击：翻译 · 右键/长按右键：智能模式 · 悬停展开（已识别：\($0.title)）")
        } ?? String(localized: "左键单击：翻译 · 右键/长按右键：智能模式 · 悬停展开")
    }

    private var collapsedBall: some View {
        ZStack(alignment: .topTrailing) {
            ZStack {
                Circle()
                    .fill(LightThemeTokens.flatPatchFill)
                Circle()
                    .inset(by: 1)
                    .strokeBorder(LightThemeTokens.flatPatchOuterRing, lineWidth: 0.75)
                Circle()
                    .strokeBorder(
                        viewModel.isBallHovered ? LightThemeTokens.activePillBorder : LightThemeTokens.flatPatchBorder,
                        lineWidth: 1
                    )
                MoePeekPlusBrandGlyph(size: 16, tint: LightThemeTokens.pinnedAccent)
            }
            .frame(
                width: TriggerCapsuleMetrics.collapsedVisualSize.width,
                height: TriggerCapsuleMetrics.collapsedVisualSize.height
            )

            if viewModel.smartResolution.hasContextualPrimary {
                Circle()
                    .fill(LightThemeTokens.pinnedAccent)
                    .frame(width: 7, height: 7)
                    .overlay(Circle().stroke(LightThemeTokens.flatPatchFill, lineWidth: 1.2))
                    .offset(x: 1, y: -1)
            }
        }
        .overlay {
            if !isPreview {
                CollapsedBallInteractionOverlay(
                    tooltip: collapsedBallTooltip,
                    onLeftClick: {
                        onPrimaryClick()
                    },
                    onRightSmartPressStart: { isControlLeft in
                        onCollapsedRightSmartPressStart?(isControlLeft)
                    }
                )
            }
        }
        .frame(
            width: TriggerCapsuleMetrics.collapsedVisualSize.width,
            height: TriggerCapsuleMetrics.collapsedVisualSize.height
        )
        .help(collapsedBallTooltip)
    }

    private var expandedCapsule: some View {
        let actions = viewModel.actions
        let smart = viewModel.smartResolution
        let visualSize = viewModel.expandedVisualSize
        return HStack(spacing: 0) {
            // Fixed user-configured actions always preserve their exact order
            ForEach(Array(actions.enumerated()), id: \.element.id) { index, action in
                if index > 0 {
                    Rectangle()
                        .fill(LightThemeTokens.cardBorder)
                        .frame(width: 1, height: 16)
                }
                capsuleActionButton(for: action)
            }

            // Dynamic trailing smart slot appended strictly at the end
            if smart.hasAnySlot {
                Rectangle()
                    .fill(LightThemeTokens.activePillBorder.opacity(0.85))
                    .frame(width: 1, height: 16)
                    .padding(.horizontal, 2)

                if let primary = smart.primary {
                    smartPrimaryButton(for: primary)
                }

                if !smart.moreItems.isEmpty {
                    smartMoreButton(count: smart.moreItems.count)
                }
            }
        }
        .padding(.horizontal, 4)
        .frame(width: visualSize.width, height: visualSize.height)
        .background(
            Capsule(style: .continuous)
                .fill(LightThemeTokens.flatPatchFill)
        )
        .overlay(
            Capsule(style: .continuous)
                .inset(by: 1)
                .strokeBorder(LightThemeTokens.flatPatchOuterRing, lineWidth: 0.75)
        )
        .overlay(
            Capsule(style: .continuous)
                .strokeBorder(LightThemeTokens.flatPatchBorder, lineWidth: 1)
        )
    }

    private func capsuleActionButton(for action: TriggerCapsuleAction) -> some View {
        let isHovered = hoveredAction == action
        return Button {
            guard !isPreview else { return }
            switch action {
            case let .slot(slot):
                onSelectAction(slot)
            case let .explainWithStyle(style):
                onSelectStyledExplain(style)
            case .copyAndDismiss:
                onCopyAndDismiss()
            case .searchInBrowser:
                onSearchInBrowser()
            }
        } label: {
            HStack(spacing: 3) {
                Image(systemName: action.iconSystemName)
                    .font(.system(size: 12, weight: .medium))
                Text(action.title)
                    .font(.system(size: 12.5, weight: .medium))
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
            }
            .foregroundStyle(isHovered ? LightThemeTokens.activePillText : LightThemeTokens.textPrimary)
            .frame(maxWidth: .infinity, maxHeight: 28)
            .background(
                Capsule(style: .continuous)
                    .fill(isHovered ? LightThemeTokens.activePillBackground : Color.clear)
            )
            .contentShape(Capsule(style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            if hovering {
                hoveredAction = action
            } else if hoveredAction == action {
                hoveredAction = nil
            }
        }
        .help(action.helpText)
    }

    private func smartPrimaryButton(for action: SmartTrailingAction) -> some View {
        let width = TriggerCapsuleMetrics.smartPrimaryWidth(for: action)
        return Button {
            guard !isPreview else { return }
            onSmartAction(action)
        } label: {
            HStack(spacing: 4) {
                if let swatch = action.swatch {
                    RoundedRectangle(cornerRadius: 3, style: .continuous)
                        .fill(
                            Color(
                                red: Double(swatch.red) / 255.0,
                                green: Double(swatch.green) / 255.0,
                                blue: Double(swatch.blue) / 255.0
                            )
                        )
                        .frame(width: 11, height: 11)
                        .overlay(
                            RoundedRectangle(cornerRadius: 3, style: .continuous)
                                .strokeBorder(LightThemeTokens.cardBorder, lineWidth: 0.75)
                        )
                } else {
                    Image(systemName: action.iconSystemName)
                        .font(.system(size: 12, weight: .semibold))
                }
                Text(action.title)
                    .font(.system(size: 12.5, weight: .semibold))
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .foregroundStyle(LightThemeTokens.activePillText)
            .padding(.horizontal, 7)
            .frame(width: width, height: 28)
            .background(
                Capsule(style: .continuous)
                    .fill(
                        isSmartPrimaryHovered
                            ? LightThemeTokens.activePillBorder.opacity(0.32)
                            : LightThemeTokens.activePillBackground
                    )
            )
            .contentShape(Capsule(style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { isSmartPrimaryHovered = $0 }
        .help(action.subtitle.map { "\(action.title) · \($0)" } ?? action.title)
    }

    private func smartMoreButton(count: Int) -> some View {
        let isActive = isMoreHovered || viewModel.isMoreMenuOpen
        return Button {
            onToggleMoreMenu()
        } label: {
            Image(systemName: viewModel.isMoreMenuOpen ? "chevron.up" : "chevron.down")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(isActive ? LightThemeTokens.activePillText : LightThemeTokens.textSecondary)
                .frame(width: TriggerCapsuleMetrics.smartMoreButtonWidth, height: 28)
                .background(
                    Capsule(style: .continuous)
                        .fill(isActive ? LightThemeTokens.activePillBackground : Color.clear)
                )
                .contentShape(Capsule(style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            isMoreHovered = hovering
            if !isPreview {
                onHoverMoreButton(hovering)
            }
        }
        .help(String(localized: "更多快捷操作（悬停或点击展开）"))
    }

    // MARK: - Radial Wheel Expanded Theme (转盘模式 V5 · 7+1 Merged Smart/More & Intrinsic Diffusing Bloom)

    private var expandedRadialWheel: some View {
        let items = viewModel.radialItems
        let itemCount = max(1, items.count)
        let showLabels = viewModel.showRadialLabels
        let visualSize = TriggerRadialWheelMetrics.visualSize(forItemCount: itemCount, showLabels: showLabels)
        let outerRadius = TriggerRadialWheelMetrics.outerRadius(forItemCount: itemCount, showLabels: showLabels)
        let innerRadius = TriggerRadialWheelMetrics.innerRadius
        let centerHubRadius = TriggerRadialWheelMetrics.centerHubRadius
        let center = CGPoint(x: visualSize.width / 2, y: visualSize.height / 2)
        let sectors = viewModel.radialSectors
        let regularMaxLabelWidth = TriggerRadialWheelMetrics.maxLabelWidth(forItemCount: itemCount)
        let ringShape = AnnularRingShape(innerRadius: innerRadius, outerRadius: outerRadius)
        let isRingRevealed = reduceMotion || radialSectorsRevealed
        let backdropMaterial: NSVisualEffectView.Material = isPreview ? .popover : .hudWindow
        let backdropBlending: NSVisualEffectView.BlendingMode = isPreview ? .withinWindow : .behindWindow

        let specularRimGradient = LinearGradient(
            stops: [
                .init(color: Color.white.opacity(0.92), location: 0.0),
                .init(color: Color.white.opacity(0.30), location: 0.50),
                .init(color: Color.black.opacity(0.10), location: 1.0),
            ],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )

        let inkPrimary = LightThemeTokens.textPrimaryToken.color()
        let inkSecondary = LightThemeTokens.textSecondaryToken.color()
        let cobaltInk = LightThemeTokens.activePillTextToken.color()
        let pinnedCobalt = LightThemeTokens.pinnedAccentToken.color()
        let cobaltInnerRim = LightThemeTokens.activePillBorderToken.color(opacity: 0.62)
        let smartRestRim = LightThemeTokens.activePillBorderToken.color(opacity: 0.55)
        let smartIndigoRim = Color(red: 0.388, green: 0.400, blue: 0.945).opacity(0.72)
        let rightAction = viewModel.radialHubRightAction
        let hubTooltip = String(
            localized: "左键点击：翻译 · 右键/长按右键：\(rightAction.title)（移开松手取消）"
        )
        let activePressState = effectiveWheelPressState

        return ZStack {
            // Layer 1: Continuous live frosted-glass backdrop masked via NSVisualEffectView.maskImage
            FrostedGlassBackdrop(
                material: backdropMaterial,
                blendingMode: backdropBlending,
                mask: .annularRing(size: visualSize, innerRadius: innerRadius, outerRadius: outerRadius)
            )
            .frame(width: visualSize.width, height: visualSize.height)
            .clipShape(ringShape, style: FillStyle(eoFill: true))
            .allowsHitTesting(false)
            .scaleEffect(isRingRevealed ? 1.0 : 0.88, anchor: .center)
            .opacity(isRingRevealed ? 1.0 : 0.0)
            .animation(
                reduceMotion ? nil : .spring(response: 0.22, dampingFraction: 0.82),
                value: radialSectorsRevealed
            )

            // Layer 2 + Layer 5: Translucent Pearl Milk-Glass Glaze + Airy Floating Ambient Shadow
            ringShape
                .fill(
                    LinearGradient(
                        colors: [
                            Color.white.opacity(0.68),
                            Color.white.opacity(0.50),
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    style: FillStyle(eoFill: true)
                )
                .shadow(color: Color.black.opacity(0.11), radius: 10, x: 0, y: 4)
                .allowsHitTesting(false)
                .scaleEffect(isRingRevealed ? 1.0 : 0.88, anchor: .center)
                .opacity(isRingRevealed ? 1.0 : 0.0)
                .animation(
                    reduceMotion ? nil : .spring(response: 0.22, dampingFraction: 0.82),
                    value: radialSectorsRevealed
                )

            // Delicate frosted-glass radial dividers between sectors (always stationary, zero border squeeze)
            if sectors.count > 1 {
                radialGlassDividers(
                    sectors: sectors,
                    center: center,
                    innerRadius: innerRadius,
                    outerRadius: outerRadius
                )
                .allowsHitTesting(false)
                .scaleEffect(isRingRevealed ? 1.0 : 0.88, anchor: .center)
                .opacity(isRingRevealed ? 1.0 : 0.0)
                .animation(
                    reduceMotion ? nil : .spring(response: 0.22, dampingFraction: 0.82),
                    value: radialSectorsRevealed
                )
            }

            // Layer 3: Per-Sector Stationary Glass Wedge with Intrinsic Diffusing Radial Bloom & Dual-Ring Icon + Label
            ForEach(sectors, id: \.index) { sector in
                let item = items[sector.index]
                let isSectorHeldInside = activePressState == .holdingSector(index: sector.index, inside: true)
                let isRightSmartHeldInside = item.isSmartSlot && activePressState == .holdingRightSmart(inside: true)
                let isPressedInside = isSectorHeldInside || isRightSmartHeldInside
                let isHovered = !activePressState.isHolding && hoveredRadialHit == .sector(sector.index)
                let isSmartMenuActive = item.isSmartSlot && (viewModel.isMoreMenuOpen || viewModel.isRadialSmartFocused)
                let isHighlighted = isPressedInside || isHovered || isSmartMenuActive
                let isRevealed = reduceMotion || radialSectorsRevealed
                let enterAnimation: Animation? = reduceMotion
                    ? nil
                    : (radialSectorsRevealed
                        ? .spring(response: 0.20, dampingFraction: 0.78).delay(Double(sector.index) * 0.020)
                        : nil)
                let visualShape = AnnularSectorShape(
                    startDegrees: sector.startDegrees,
                    endDegrees: sector.endDegrees,
                    innerRadius: innerRadius,
                    outerRadius: outerRadius,
                    gapWidth: items.count > 1 ? 0.8 : 0
                )

                // Inner-mid bloom anchor inside this sector so highlight emanates organically from within the glass
                let bloomRadius = innerRadius + (outerRadius - innerRadius) * 0.34
                let bloomPoint = RadialSectorGeometry.labelPoint(
                    center: center,
                    midDegrees: sector.midDegrees,
                    radius: bloomRadius
                )
                let bloomAnchor = UnitPoint(
                    x: bloomPoint.x / visualSize.width,
                    y: bloomPoint.y / visualSize.height
                )

                let smartLayout: TriggerRadialWheelMetrics.SmartSectorContentLayout? = item.isSmartSlot
                    ? TriggerRadialWheelMetrics.smartSectorContentLayout(
                        center: center,
                        sector: sector,
                        itemCount: itemCount,
                        showLabels: showLabels,
                        innerRadius: innerRadius,
                        outerRadius: outerRadius
                    )
                    : nil

                let iconPoint: CGPoint = {
                    if let smartLayout {
                        return smartLayout.iconPoint
                    }
                    let sectorIconRadius = TriggerRadialWheelMetrics.iconRadius(
                        forItemCount: itemCount,
                        showLabels: showLabels,
                        midDegrees: sector.midDegrees
                    )
                    return RadialSectorGeometry.labelPoint(
                        center: center,
                        midDegrees: sector.midDegrees,
                        radius: sectorIconRadius
                    )
                }()

                let textPoint: CGPoint = {
                    if let smartTextPoint = smartLayout?.textPoint {
                        return smartTextPoint
                    }
                    let sectorTextRadius = TriggerRadialWheelMetrics.textRadius(
                        forItemCount: itemCount,
                        midDegrees: sector.midDegrees
                    )
                    return RadialSectorGeometry.labelPoint(
                        center: center,
                        midDegrees: sector.midDegrees,
                        radius: sectorTextRadius
                    )
                }()

                let sectorLabelMaxWidth: CGFloat = smartLayout?.maxLabelWidth ?? regularMaxLabelWidth

                let foregroundColor: Color = {
                    if isHighlighted || item.hasContextualSmartPrimary {
                        return cobaltInk
                    }
                    if item.isSmartSlot {
                        return inkSecondary
                    }
                    return inkPrimary
                }()

                ZStack {
                    // Clipped intrinsic sector glass surface (never bleeds outside wedge, never scales or squeezes dividers)
                    ZStack {
                        // Resting glass surface tint
                        if item.isSmartSlot && item.hasContextualSmartPrimary {
                            // Luminous translucent indigo-cobalt pearl tint for active contextual Smart detection
                            visualShape
                                .fill(
                                    LinearGradient(
                                        colors: [
                                            Color(red: 0.145, green: 0.388, blue: 0.922).opacity(0.15),
                                            Color(red: 0.388, green: 0.400, blue: 0.945).opacity(0.09),
                                        ],
                                        startPoint: .topLeading,
                                        endPoint: .bottomTrailing
                                    )
                                )
                            visualShape
                                .stroke(smartRestRim, lineWidth: 1.0)
                        } else if item.isSmartSlot {
                            // Calm cool-slate pearl tint gently distinguishing trailing "更多"
                            visualShape
                                .fill(
                                    LinearGradient(
                                        colors: [
                                            Color(red: 0.38, green: 0.46, blue: 0.58).opacity(0.075),
                                            Color(red: 0.50, green: 0.58, blue: 0.68).opacity(0.035),
                                        ],
                                        startPoint: .topLeading,
                                        endPoint: .bottomTrailing
                                    )
                                )
                        } else {
                            visualShape
                                .fill(
                                    LinearGradient(
                                        colors: [
                                            Color.white.opacity(0.14),
                                            Color.clear,
                                        ],
                                        startPoint: .top,
                                        endPoint: .bottom
                                    )
                                )
                        }

                        // Intrinsic diffusing radial bloom emanating outward inside the clipped wedge
                        visualShape
                            .fill(
                                RadialGradient(
                                    stops: item.isSmartSlot
                                        ? [
                                            .init(
                                                color: Color(red: 0.145, green: 0.388, blue: 0.922)
                                                    .opacity(isPressedInside ? 0.34 : 0.28),
                                                location: 0.0
                                            ),
                                            .init(
                                                color: Color(red: 0.388, green: 0.400, blue: 0.945)
                                                    .opacity(isPressedInside ? 0.21 : 0.16),
                                                location: 0.55
                                            ),
                                            .init(
                                                color: Color(red: 0.388, green: 0.400, blue: 0.945)
                                                    .opacity(isPressedInside ? 0.12 : 0.09),
                                                location: 1.0
                                            ),
                                        ]
                                        : [
                                            .init(
                                                color: Color(red: 0.145, green: 0.388, blue: 0.922)
                                                    .opacity(isPressedInside ? 0.28 : 0.22),
                                                location: 0.0
                                            ),
                                            .init(
                                                color: Color(red: 0.145, green: 0.388, blue: 0.922)
                                                    .opacity(isPressedInside ? 0.17 : 0.13),
                                                location: 0.55
                                            ),
                                            .init(
                                                color: Color(red: 0.231, green: 0.510, blue: 0.965)
                                                    .opacity(isPressedInside ? 0.10 : 0.07),
                                                location: 1.0
                                            ),
                                        ],
                                    center: bloomAnchor,
                                    startRadius: 2,
                                    endRadius: isHighlighted ? (outerRadius - innerRadius) * 1.15 : 8
                                )
                            )
                            .opacity(isHighlighted ? 1.0 : 0.0)

                        // Delicate luminous inner rim strictly clipped inside the wedge (zero outward border shift)
                        visualShape
                            .stroke(
                                item.isSmartSlot ? smartIndigoRim : cobaltInnerRim,
                                lineWidth: 1.1
                            )
                            .opacity(isHighlighted ? 1.0 : 0.0)
                    }
                    .clipShape(visualShape)
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: isHighlighted)
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: isPressedInside)

                    // Delicate glowing live-detection dot perched cleanly on the Smart icon shoulder (zero overlap)
                    if item.isSmartSlot && item.hasContextualSmartPrimary, let smartLayout {
                        Circle()
                            .fill(pinnedCobalt)
                            .frame(
                                width: TriggerRadialWheelMetrics.smartIndicatorDotDiameter,
                                height: TriggerRadialWheelMetrics.smartIndicatorDotDiameter
                            )
                            .shadow(color: pinnedCobalt.opacity(0.55), radius: 2.5, x: 0, y: 0)
                            .position(smartLayout.indicatorDotPoint)
                    }

                    // Icon or color swatch (subtle tactile lift while sector shell stays 100% stationary)
                    radialSectorIcon(
                        for: item,
                        isHighlighted: isHighlighted,
                        showLabels: showLabels
                    )
                    .foregroundStyle(foregroundColor)
                    .scaleEffect(isPressedInside ? 0.95 : (isHighlighted ? 1.08 : 1.0))
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: isHighlighted)
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.10), value: isPressedInside)
                    .position(iconPoint)

                    // Upright 1-line text label (when enabled)
                    if showLabels {
                        Text(item.shortTitle)
                            .font(.system(
                                size: 9.5,
                                weight: (isHighlighted || item.hasContextualSmartPrimary) ? .semibold : .medium
                            ))
                            .foregroundStyle(foregroundColor)
                            .lineLimit(1)
                            .minimumScaleFactor(0.80)
                            .truncationMode(.tail)
                            .frame(maxWidth: sectorLabelMaxWidth)
                            .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: isHighlighted)
                            .position(textPoint)
                    }
                }
                .frame(width: visualSize.width, height: visualSize.height)
                .allowsHitTesting(false)
                .scaleEffect(isRevealed ? 1.0 : 0.80, anchor: .center)
                .rotationEffect(.degrees(isRevealed ? 0 : -10), anchor: .center)
                .opacity(isRevealed ? 1.0 : 0.0)
                .animation(enterAnimation, value: radialSectorsRevealed)
                .zIndex(1)
            }

            // Layer 4: Outer & Inner Optical Specular Glass Rims + Razor-Sharp Hairline Contour
            ZStack {
                Circle()
                    .strokeBorder(specularRimGradient, lineWidth: 1.2)
                    .frame(width: outerRadius * 2, height: outerRadius * 2)
                Circle()
                    .stroke(Color.black.opacity(0.08), lineWidth: 0.75)
                    .frame(width: outerRadius * 2, height: outerRadius * 2)
                Circle()
                    .stroke(specularRimGradient, lineWidth: 1.2)
                    .frame(width: innerRadius * 2, height: innerRadius * 2)
                Circle()
                    .stroke(Color.black.opacity(0.07), lineWidth: 0.6)
                    .frame(width: innerRadius * 2, height: innerRadius * 2)
            }
            .allowsHitTesting(false)
            .scaleEffect(isRingRevealed ? 1.0 : 0.88, anchor: .center)
            .opacity(isRingRevealed ? 1.0 : 0.0)
            .animation(
                reduceMotion ? nil : .spring(response: 0.22, dampingFraction: 0.82),
                value: radialSectorsRevealed
            )
            .zIndex(2)

            // Raised Floating Glass Center Orb (pure visual; interaction driven by unified overlay at zIndex 10)
            radialCenterHub(
                centerHubRadius: centerHubRadius,
                backdropMaterial: backdropMaterial,
                backdropBlending: backdropBlending
            )
            .allowsHitTesting(false)
            .zIndex(5)

            // Single Unified Non-Activating AppKit Interactive Overlay (zIndex 10)
            RadialWheelInteractionOverlay(
                sectors: sectors,
                smartSectorIndices: Set(items.indices.filter { items[$0].isSmartSlot }),
                innerRadius: innerRadius,
                outerRadius: outerRadius,
                centerHubRadius: centerHubRadius,
                tooltipProvider: { hit in
                    switch hit {
                    case .centerHub:
                        return hubTooltip
                    case let .sector(idx) where items.indices.contains(idx):
                        return items[idx].helpText
                    case .sector, .outside:
                        return nil
                    }
                },
                onHoverHitChanged: { nextHit in
                    hoveredRadialHit = nextHit
                    let hoveringSmartMoreNow: Bool = {
                        guard !effectiveWheelPressState.isHolding else { return false }
                        if case let .sector(idx) = nextHit, items.indices.contains(idx) {
                            return items[idx].isSmartSlot && items[idx].smartMoreCount > 0
                        }
                        return false
                    }()
                    if hoveringSmartMoreNow != isHoveringRadialMore {
                        isHoveringRadialMore = hoveringSmartMoreNow
                        if !isPreview {
                            onHoverMoreButton(hoveringSmartMoreNow)
                        }
                    }
                },
                onPressStateChanged: { nextPress in
                    let wasHolding = wheelPressState.isHolding
                    wheelPressState = nextPress
                    let isHolding = nextPress.isHolding
                    if isHolding != wasHolding, !isPreview {
                        onRadialWheelHoldingChanged?(isHolding)
                    }
                    if nextPress.isHolding && isHoveringRadialMore {
                        isHoveringRadialMore = false
                        if !isPreview {
                            onHoverMoreButton(false)
                        }
                    }
                },
                onCenterLeftClick: {
                    guard !isPreview else { return }
                    if let onHubLeftClick {
                        onHubLeftClick()
                    } else {
                        onSelectAction(.translate)
                    }
                },
                onRightSmartShortClick: {
                    guard !isPreview else { return }
                    if let onHubRightShortClick {
                        onHubRightShortClick()
                    } else if let onHubRightClick {
                        onHubRightClick()
                    } else {
                        onToggleMoreMenu()
                    }
                },
                onRightSmartLongPress: {
                    guard !isPreview else { return }
                    if let onHubRightLongPress {
                        onHubRightLongPress()
                    } else if let onHubRightClick {
                        onHubRightClick()
                    } else {
                        onToggleMoreMenu()
                    }
                },
                onSectorClick: { idx in
                    guard !isPreview, items.indices.contains(idx) else { return }
                    handleRadialItemClick(items[idx])
                }
            )
            .frame(width: visualSize.width, height: visualSize.height)
            .zIndex(10)
        }
        .frame(width: visualSize.width, height: visualSize.height)
        .environment(\.colorScheme, .light)
        .onAppear {
            if !isPreview && !radialSectorsRevealed && replayTask == nil {
                scheduleRadialReveal(resetFirst: false)
            }
        }
    }

    private func radialGlassDividers(
        sectors: [RadialSectorGeometry],
        center: CGPoint,
        innerRadius: CGFloat,
        outerRadius: CGFloat
    ) -> some View {
        Canvas { context, _ in
            for sector in sectors {
                let rad = sector.startDegrees * .pi / 180.0
                let cosA = CGFloat(cos(rad))
                let sinA = CGFloat(sin(rad))
                let startPt = CGPoint(x: center.x + cosA * (innerRadius + 1), y: center.y + sinA * (innerRadius + 1))
                let endPt = CGPoint(x: center.x + cosA * (outerRadius - 1), y: center.y + sinA * (outerRadius - 1))

                var groove = Path()
                groove.move(to: startPt)
                groove.addLine(to: endPt)
                context.stroke(groove, with: .color(Color.black.opacity(0.06)), lineWidth: 1.0)

                // Perpendicular 0.6pt luminous frosted catchlight beside the groove
                let nx = -sinA * 0.65
                let ny = cosA * 0.65
                var highlight = Path()
                highlight.move(to: CGPoint(x: startPt.x + nx, y: startPt.y + ny))
                highlight.addLine(to: CGPoint(x: endPt.x + nx, y: endPt.y + ny))
                context.stroke(highlight, with: .color(Color.white.opacity(0.60)), lineWidth: 0.75)
            }
        }
    }

    @ViewBuilder
    private func radialSectorIcon(
        for item: TriggerRadialWheelItem,
        isHighlighted: Bool,
        showLabels: Bool
    ) -> some View {
        if let swatch = item.swatch {
            RoundedRectangle(cornerRadius: 3, style: .continuous)
                .fill(
                    Color(
                        red: Double(swatch.red) / 255.0,
                        green: Double(swatch.green) / 255.0,
                        blue: Double(swatch.blue) / 255.0
                    )
                )
                .frame(width: showLabels ? 12 : 14, height: showLabels ? 12 : 14)
                .overlay(
                    RoundedRectangle(cornerRadius: 3, style: .continuous)
                        .strokeBorder(LightThemeTokens.cardBorderToken.color(), lineWidth: 0.75)
                )
        } else {
            Image(systemName: item.iconSystemName)
                .font(.system(
                    size: showLabels ? 13.5 : 15.5,
                    weight: (isHighlighted || item.hasContextualSmartPrimary) ? .semibold : .medium
                ))
        }
    }

    private func radialCenterHub(
        centerHubRadius: CGFloat,
        backdropMaterial: NSVisualEffectView.Material,
        backdropBlending: NSVisualEffectView.BlendingMode
    ) -> some View {
        let hubDiameter = centerHubRadius * 2
        let activePressState = effectiveWheelPressState
        let readout = viewModel.radialHubReadout(
            hoveredHit: hoveredRadialHit,
            pressState: activePressState
        )
        let isDirectHubHover = !activePressState.isHolding && hoveredRadialHit == .centerHub
        let isAnyHover = !activePressState.isHolding && hoveredRadialHit != .outside

        let isCancelledHold: Bool = (readout == .cancel)
        let isSmartActiveHold: Bool = {
            guard activePressState.isHolding else { return false }
            if case let .action(_, _, _, _, isSmart) = readout {
                return isSmart
            }
            return false
        }()

        let cobaltInk = LightThemeTokens.activePillTextToken.color()
        let smartIndigoInk = LightThemeTokens.indraBadgeTextToken.color()
        let mutedInk = LightThemeTokens.textSecondaryToken.color()
        let pinnedCobalt = LightThemeTokens.pinnedAccentToken.color()

        let hubScale: CGFloat = switch activePressState {
        case .holdingCenterLeft(inside: true), .holdingRightSmart(inside: true):
            0.95
        case .holdingSector(_, inside: true):
            0.96
        case .idle, .holdingCenterLeft(inside: false), .holdingRightSmart(inside: false), .holdingSector(_, inside: false):
            1.0
        }

        let hubOuterBorderColor: Color = {
            if isCancelledHold {
                return Color.black.opacity(0.14)
            }
            if isSmartActiveHold {
                return Color(red: 0.388, green: 0.400, blue: 0.945).opacity(0.85)
            }
            if activePressState.isHolding {
                return LightThemeTokens.activePillBorderToken.color(opacity: 0.95)
            }
            if isAnyHover {
                return LightThemeTokens.activePillBorderToken.color(opacity: 0.85)
            }
            return Color.black.opacity(0.10)
        }()

        let hubOuterBorderWidth: CGFloat = {
            if isCancelledHold { return 1.0 }
            if activePressState.isHolding { return 1.35 }
            return isAnyHover ? 1.15 : 0.75
        }()

        return ZStack(alignment: .topTrailing) {
            ZStack {
                // Live frosted glass orb base masked via NSVisualEffectView.maskImage
                FrostedGlassBackdrop(
                    material: backdropMaterial,
                    blendingMode: backdropBlending,
                    mask: .circle(diameter: hubDiameter)
                )
                .frame(width: hubDiameter, height: hubDiameter)
                .clipShape(Circle())
                .allowsHitTesting(false)

                // Convex pearl dome glaze
                Circle()
                    .fill(
                        LinearGradient(
                            colors: [
                                Color.white.opacity(0.88),
                                Color.white.opacity(0.62),
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )

                // Dynamic glass tint reflecting hold/cancel/hover state
                if isCancelledHold {
                    Circle()
                        .fill(
                            LinearGradient(
                                colors: [
                                    Color(red: 0.58, green: 0.64, blue: 0.72).opacity(0.18),
                                    Color(red: 0.80, green: 0.84, blue: 0.89).opacity(0.12),
                                ],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )
                } else if isSmartActiveHold {
                    Circle()
                        .fill(
                            LinearGradient(
                                colors: [
                                    Color(red: 0.310, green: 0.275, blue: 0.898).opacity(0.22),
                                    Color(red: 0.051, green: 0.580, blue: 0.533).opacity(0.14),
                                ],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                } else if activePressState.isHolding {
                    Circle()
                        .fill(
                            LinearGradient(
                                colors: [
                                    Color(red: 0.145, green: 0.388, blue: 0.922).opacity(0.24),
                                    Color(red: 0.231, green: 0.510, blue: 0.965).opacity(0.12),
                                ],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                } else if isDirectHubHover {
                    Circle()
                        .fill(Color(red: 0.145, green: 0.388, blue: 0.922).opacity(0.10))
                }

                // Directional white specular rim + crisp hairline contour
                Circle()
                    .strokeBorder(
                        LinearGradient(
                            colors: [
                                Color.white.opacity(0.95),
                                Color.black.opacity(0.10),
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        lineWidth: 1.2
                    )
                Circle()
                    .stroke(hubOuterBorderColor, lineWidth: hubOuterBorderWidth)

                // Center readout with smooth cross-fade + subtle scale transition across center/sector/hold states
                ZStack {
                    switch readout {
                    case .cancel:
                        VStack(spacing: 1) {
                            Image(systemName: "xmark")
                                .font(.system(size: 12, weight: .semibold))
                            Text(String(localized: "取消"))
                                .font(.system(size: 8.5, weight: .semibold))
                                .lineLimit(1)
                                .minimumScaleFactor(0.68)
                                .frame(maxWidth: hubDiameter - 12)
                        }
                        .foregroundStyle(mutedInk)

                    case let .action(title, subtitle, iconSystemName, swatch, isSmartAccent):
                        hubReadout(
                            iconSystemName: iconSystemName,
                            swatch: swatch,
                            title: title,
                            subtitle: subtitle,
                            hubDiameter: hubDiameter,
                            tint: isSmartAccent ? smartIndigoInk : cobaltInk
                        )

                    case .brandGlyph:
                        MoePeekPlusBrandGlyph(size: 19, tint: pinnedCobalt)
                    }
                }
                .id(readout.transitionID)
                .transition(.opacity.combined(with: .scale(scale: 0.94)))
                .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: readout.transitionID)
            }
            .frame(width: hubDiameter, height: hubDiameter)
            .scaleEffect(hubScale)
            .shadow(color: Color.black.opacity(0.12), radius: 6, x: 0, y: 2)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: isAnyHover)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: activePressState)

            if !activePressState.isHolding,
               (hoveredRadialHit == .outside || hoveredRadialHit == .centerHub),
               viewModel.smartResolution.hasContextualPrimary
            {
                Circle()
                    .fill(pinnedCobalt)
                    .frame(width: 7, height: 7)
                    .overlay(Circle().stroke(Color.white.opacity(0.92), lineWidth: 1.2))
                    .shadow(color: pinnedCobalt.opacity(0.45), radius: 2.5, x: 0, y: 0)
                    .offset(x: -1, y: 1)
            }
        }
    }

    @ViewBuilder
    private func hubReadout(
        iconSystemName: String,
        swatch: SmartColorSwatch?,
        title: String,
        subtitle: String?,
        hubDiameter: CGFloat,
        tint: Color
    ) -> some View {
        let hasSubtitle = subtitle.map { !$0.isEmpty } ?? false
        VStack(spacing: hasSubtitle ? 0.5 : 1.0) {
            if let swatch {
                RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                    .fill(
                        Color(
                            red: Double(swatch.red) / 255.0,
                            green: Double(swatch.green) / 255.0,
                            blue: Double(swatch.blue) / 255.0
                        )
                    )
                    .frame(width: hasSubtitle ? 9 : 10, height: hasSubtitle ? 9 : 10)
                    .overlay(
                        RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                            .strokeBorder(LightThemeTokens.cardBorderToken.color(), lineWidth: 0.75)
                    )
            } else {
                Image(systemName: iconSystemName)
                    .font(.system(size: hasSubtitle ? 10.5 : 12, weight: .semibold))
            }

            Text(title)
                .font(.system(size: 8.5, weight: .semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.65)
                .truncationMode(.tail)
                .frame(maxWidth: hubDiameter - 10)

            if let subtitle, !subtitle.isEmpty {
                Text(subtitle)
                    .font(.system(size: 6.5, weight: .medium))
                    .opacity(0.80)
                    .lineLimit(1)
                    .minimumScaleFactor(0.70)
                    .truncationMode(.tail)
                    .frame(maxWidth: hubDiameter - 14)
            }
        }
        .foregroundStyle(tint)
    }

    private func handleRadialItemClick(_ item: TriggerRadialWheelItem) {
        guard !isPreview else { return }
        switch item {
        case let .action(action):
            switch action {
            case let .slot(slot):
                onSelectAction(slot)
            case let .explainWithStyle(style):
                onSelectStyledExplain(style)
            case .copyAndDismiss:
                onCopyAndDismiss()
            case .searchInBrowser:
                onSearchInBrowser()
            }
        case let .smartSlot(primary, moreCount):
            if let primary {
                onSmartAction(primary)
            } else if moreCount > 0 {
                onToggleMoreMenu()
            } else if let onHubRightShortClick {
                onHubRightShortClick()
            } else {
                onToggleMoreMenu()
            }
        }
    }
}

// MARK: - Smart "More ▾" Borderless Floating Menu (Shared by Live Panel & Settings Preview)

@MainActor @Observable
final class SmartMoreMenuViewModel {
    var resolution: SmartTrailingResolution
    var highlightedIndex: Int?
    /// `true` when the menu is click-locked (key window swallows `1–8` shortcuts) or in Settings preview;
    /// `false` on non-key hover open so digit badges never mislead users into leaking keystrokes.
    var showsShortcutBadges: Bool

    init(
        resolution: SmartTrailingResolution,
        highlightedIndex: Int? = nil,
        showsShortcutBadges: Bool = false
    ) {
        self.resolution = resolution
        self.highlightedIndex = highlightedIndex
        self.showsShortcutBadges = showsShortcutBadges
    }

    func moveHighlight(delta: Int) {
        let count = resolution.moreItems.count
        guard count > 0 else {
            highlightedIndex = nil
            return
        }
        if let current = highlightedIndex {
            highlightedIndex = (current + delta + count) % count
        } else {
            highlightedIndex = delta >= 0 ? 0 : count - 1
        }
    }

    var highlightedAction: SmartTrailingAction? {
        guard let idx = highlightedIndex, resolution.moreItems.indices.contains(idx) else { return nil }
        return resolution.moreItems[idx]
    }
}

struct SmartMoreMenuView: View {
    let viewModel: SmartMoreMenuViewModel
    var isPreview: Bool = false
    var includesShadowPadding: Bool = false
    var onSelect: (SmartTrailingAction) -> Void = { _ in }

    init(
        viewModel: SmartMoreMenuViewModel,
        isPreview: Bool = false,
        includesShadowPadding: Bool = false,
        onSelect: @escaping (SmartTrailingAction) -> Void = { _ in }
    ) {
        self.viewModel = viewModel
        self.isPreview = isPreview
        self.includesShadowPadding = includesShadowPadding
        self.onSelect = onSelect
    }

    init(
        resolution: SmartTrailingResolution,
        isPreview: Bool = false,
        onSelect: @escaping (SmartTrailingAction) -> Void = { _ in }
    ) {
        self.init(
            viewModel: SmartMoreMenuViewModel(resolution: resolution),
            isPreview: isPreview,
            includesShadowPadding: false,
            onSelect: onSelect
        )
    }

    private var menuCard: some View {
        let sections = viewModel.resolution.sectionedMoreItems
        let showSectionHeaders = sections.count > 1

        return VStack(alignment: .leading, spacing: 2) {
            ForEach(Array(sections.enumerated()), id: \.element.section) { secIdx, group in
                if secIdx > 0 {
                    SettingsLightDivider()
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                }

                if showSectionHeaders {
                    Text(group.section.title)
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(LightThemeTokens.textTertiary)
                        .padding(.horizontal, 10)
                        .padding(.top, secIdx == 0 ? 2 : 1)
                        .padding(.bottom, 2)
                }

                ForEach(group.entries, id: \.action.id) { entry in
                    menuRow(action: entry.action, index: entry.index)
                }
            }
        }
        .padding(.vertical, 6)
        .padding(.horizontal, 6)
        .frame(width: 256, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .flatPatchSurface(cornerRadius: 9)
        .focusEffectDisabled()
    }

    var body: some View {
        if includesShadowPadding {
            menuCard
                .padding(4)
        } else {
            menuCard
        }
    }

    /// Computes the exact SwiftUI layout size for the floating non-scrolling menu panel
    /// using `NSHostingController.sizeThatFits(in:)` with unconstrained height so top/bottom
    /// borders and items can NEVER be clipped by an initial container frame.
    @MainActor
    static func measuredPanelSize(
        for viewModel: SmartMoreMenuViewModel,
        includesShadowPadding: Bool = true
    ) -> NSSize {
        let pad: CGFloat = includesShadowPadding ? 4 : 0
        let proposedWidth: CGFloat = 256 + pad * 2
        let view = SmartMoreMenuView(
            viewModel: viewModel,
            isPreview: false,
            includesShadowPadding: includesShadowPadding
        )
        let controller = NSHostingController(rootView: view)
        let measured = controller.sizeThatFits(in: CGSize(width: proposedWidth, height: 2_000))
        return NSSize(
            width: max(proposedWidth, ceil(measured.width)),
            height: max(48 + pad * 2, ceil(measured.height))
        )
    }

    private func menuRow(action: SmartTrailingAction, index: Int) -> some View {
        let isHighlighted = viewModel.highlightedIndex == index
        return HStack(spacing: 8) {
            Image(systemName: action.iconSystemName)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(isHighlighted ? LightThemeTokens.activePillText : LightThemeTokens.textSecondary)
                .frame(width: 18)

            VStack(alignment: .leading, spacing: 1) {
                Text(action.title)
                    .font(.system(size: 13.5, weight: .medium))
                    .foregroundStyle(isHighlighted ? LightThemeTokens.activePillText : LightThemeTokens.textPrimary)
                    .lineLimit(1)
                if let subtitle = action.subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(LightThemeTokens.textTertiary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }

            Spacer(minLength: 6)

            if viewModel.showsShortcutBadges, index < SmartTrailingResolver.maxMoreItems {
                Text("\(index + 1)")
                    .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                    .foregroundStyle(isHighlighted ? LightThemeTokens.activePillText : LightThemeTokens.textTertiary)
                    .frame(width: 18, height: 18)
                    .background(
                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                            .fill(isHighlighted ? LightThemeTokens.activePillBorder.opacity(0.28) : LightThemeTokens.subtleSurface)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                            .strokeBorder(isHighlighted ? LightThemeTokens.activePillBorder : LightThemeTokens.cardBorder, lineWidth: 0.75)
                    )
            }
        }
        .frame(minHeight: 20)
        .padding(.horizontal, 9)
        .padding(.vertical, 6.5)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(isHighlighted ? LightThemeTokens.activePillBackground : Color.clear)
        )
        .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        .onTapGesture {
            guard !isPreview else { return }
            onSelect(action)
        }
        .onHover { hovering in
            if hovering {
                viewModel.highlightedIndex = index
            } else if viewModel.highlightedIndex == index {
                viewModel.highlightedIndex = nil
            }
        }
        .transaction { $0.animation = nil }
    }
}

// MARK: - Offline QR Code Generator & Floating Preview Panel

enum QRCodeImageRenderer {
    static func renderQRCode(for text: String, targetSize: CGFloat = 440) -> NSImage? {
        guard let data = text.data(using: .utf8), !data.isEmpty else { return nil }
        let filter = CIFilter.qrCodeGenerator()
        filter.message = data
        filter.correctionLevel = "M"
        guard let output = filter.outputImage else { return nil }

        let extent = output.extent.integral
        guard extent.width > 0, extent.height > 0 else { return nil }
        let scale = max(1, floor(targetSize / max(extent.width, extent.height)))
        let transformed = output.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let ciContext = CIContext(options: [.useSoftwareRenderer: false])
        guard let cgImage = ciContext.createCGImage(transformed, from: transformed.extent) else { return nil }
        return NSImage(cgImage: cgImage, size: NSSize(width: transformed.extent.width, height: transformed.extent.height))
    }
}

struct QRCodePreviewView: View {
    let payload: String
    let displaySubtitle: String
    let onCopyImage: (NSImage) -> Void
    let onSavePNG: (NSImage) -> Void
    let onOpenURL: ((URL) -> Void)?
    let onClose: () -> Void

    private let qrImage: NSImage?
    private let openableURL: URL?

    init(
        payload: String,
        displaySubtitle: String,
        onCopyImage: @escaping (NSImage) -> Void,
        onSavePNG: @escaping (NSImage) -> Void,
        onOpenURL: ((URL) -> Void)? = nil,
        onClose: @escaping () -> Void
    ) {
        self.payload = payload
        self.displaySubtitle = displaySubtitle
        self.onCopyImage = onCopyImage
        self.onSavePNG = onSavePNG
        self.onOpenURL = onOpenURL
        self.onClose = onClose
        self.qrImage = QRCodeImageRenderer.renderQRCode(for: payload)
        if let url = URL(string: payload), LocalMicroDataDetector.isSafeWebURL(url) {
            self.openableURL = url
        } else {
            self.openableURL = nil
        }
    }

    var body: some View {
        VStack(spacing: 12) {
            HStack {
                HStack(spacing: 6) {
                    Image(systemName: "qrcode")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(LightThemeTokens.activePillText)
                    Text(String(localized: "二维码"))
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(LightThemeTokens.textPrimary)
                }
                Spacer()
                Button(action: onClose) {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 14))
                        .foregroundStyle(LightThemeTokens.textTertiary)
                }
                .buttonStyle(.plain)
                .help(String(localized: "关闭 (Esc)"))
            }

            if let qrImage {
                Image(nsImage: qrImage)
                    .interpolation(.none)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 210, height: 210)
                    .padding(12)
                    .background(Color.white, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(LightThemeTokens.cardBorder, lineWidth: 1)
                    )
            } else {
                Text(String(localized: "内容过长，无法生成二维码"))
                    .font(.system(size: 12))
                    .foregroundStyle(LightThemeTokens.errorText)
                    .frame(width: 210, height: 120)
            }

            Text(displaySubtitle)
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(LightThemeTokens.textSecondary)
                .lineLimit(3)
                .truncationMode(.middle)
                .multilineTextAlignment(.center)
                .textSelection(.enabled)
                .frame(maxWidth: 236)

            HStack(spacing: 8) {
                if let qrImage {
                    Button {
                        onCopyImage(qrImage)
                    } label: {
                        Label(String(localized: "复制图片"), systemImage: "doc.on.doc")
                            .font(.system(size: 11.5, weight: .medium))
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)

                    Button {
                        onSavePNG(qrImage)
                    } label: {
                        Label(String(localized: "保存"), systemImage: "square.and.arrow.down")
                            .font(.system(size: 11.5, weight: .medium))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }

                if let url = openableURL, let onOpenURL {
                    Button {
                        onOpenURL(url)
                    } label: {
                        Image(systemName: "safari")
                            .font(.system(size: 11.5, weight: .medium))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .help(String(localized: "在浏览器打开"))
                }
            }
        }
        .padding(14)
        .frame(width: 268)
        .flatPatchSurface(cornerRadius: 10)
        .focusEffectDisabled()
    }
}

private final class QRCodeFloatingPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// Lightweight floating Aqua panel displaying an offline-generated QR code near the cursor.
@MainActor
final class QRCodePanelController: NSObject, NSWindowDelegate {
    private var panel: NSPanel?
    nonisolated(unsafe) private var localKeyMonitor: Any?
    nonisolated(unsafe) private var localClickMonitor: Any?
    nonisolated(unsafe) private var globalKeyMonitor: Any?
    nonisolated(unsafe) private var globalClickMonitor: Any?
    var onToast: ((String) -> Void)?
    var urlOpener: (URL) -> Bool = { NSWorkspace.shared.open($0) }

    func ownsWindow(_ window: NSWindow) -> Bool {
        if let panel, window === panel { return true }
        return window is QRCodeFloatingPanel
    }

    deinit {
        if let localKeyMonitor { NSEvent.removeMonitor(localKeyMonitor) }
        if let localClickMonitor { NSEvent.removeMonitor(localClickMonitor) }
        if let globalKeyMonitor { NSEvent.removeMonitor(globalKeyMonitor) }
        if let globalClickMonitor { NSEvent.removeMonitor(globalClickMonitor) }
    }

    func show(payload: String, displaySubtitle: String, near point: NSPoint) {
        dismiss()

        let content = QRCodePreviewView(
            payload: payload,
            displaySubtitle: displaySubtitle,
            onCopyImage: { [weak self] image in
                NSPasteboard.general.clearContents()
                NSPasteboard.general.writeObjects([image])
                self?.onToast?(String(localized: "已复制二维码图片"))
                self?.dismiss()
            },
            onSavePNG: { [weak self] image in
                self?.savePNG(image)
            },
            onOpenURL: { [weak self] url in
                guard LocalMicroDataDetector.isSafeWebURL(url) else { return }
                _ = self?.urlOpener(url)
                self?.dismiss()
            },
            onClose: { [weak self] in
                self?.dismiss()
            }
        )

        let hosting = NSHostingView(rootView: content)
        let fitting = hosting.fittingSize
        let size = NSSize(width: max(268, fitting.width), height: max(320, fitting.height))

        let panel = QRCodeFloatingPanel(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = TriggerIconPanel.floatingOverlayLevel
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        LightThemeTokens.applyLightAppearance(to: panel)
        panel.contentView = hosting
        panel.delegate = self

        let screen = NSScreen.screens.first(where: { $0.frame.contains(point) }) ?? NSScreen.main
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        var x = point.x - size.width / 2
        var y = point.y - size.height - 16
        if y < visible.minY + 12 {
            y = point.y + 16
        }
        x = min(max(x, visible.minX + 12), max(visible.minX + 12, visible.maxX - size.width - 12))
        y = min(max(y, visible.minY + 12), max(visible.minY + 12, visible.maxY - size.height - 12))
        panel.setFrameOrigin(NSPoint(x: x, y: y))
        panel.orderFront(nil)
        self.panel = panel

        localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            if event.keyCode == 53 { // Escape
                self?.dismiss()
                return nil
            }
            return event
        }
        globalKeyMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
            if event.keyCode == 53 {
                Task { @MainActor in
                    self?.dismiss()
                }
            }
        }
        localClickMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
            guard let self, let panel = self.panel else { return event }
            if event.window !== panel && !panel.frame.contains(NSEvent.mouseLocation) {
                self.dismiss()
            }
            return event
        }
        globalClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            Task { @MainActor in
                guard let self, let panel = self.panel else { return }
                if !panel.frame.contains(NSEvent.mouseLocation) {
                    self.dismiss()
                }
            }
        }
    }

    func dismiss() {
        if let localKeyMonitor {
            NSEvent.removeMonitor(localKeyMonitor)
            self.localKeyMonitor = nil
        }
        if let localClickMonitor {
            NSEvent.removeMonitor(localClickMonitor)
            self.localClickMonitor = nil
        }
        if let globalKeyMonitor {
            NSEvent.removeMonitor(globalKeyMonitor)
            self.globalKeyMonitor = nil
        }
        if let globalClickMonitor {
            NSEvent.removeMonitor(globalClickMonitor)
            self.globalClickMonitor = nil
        }
        panel?.delegate = nil
        panel?.orderOut(nil)
        panel?.contentView = nil
        panel = nil
    }

    private func savePNG(_ image: NSImage) {
        guard let tiff = image.tiffRepresentation,
              let rep = NSBitmapImageRep(data: tiff),
              let pngData = rep.representation(using: .png, properties: [:])
        else {
            onToast?(String(localized: "二维码导出失败"))
            return
        }

        dismiss()
        let savePanel = NSSavePanel()
        savePanel.allowedContentTypes = [.png]
        savePanel.nameFieldStringValue = "MoePeekPlus-QR.png"
        NSApp.activate(ignoringOtherApps: true)
        if savePanel.runModal() == .OK, let url = savePanel.url {
            do {
                try pngData.write(to: url, options: .atomic)
                onToast?(String(localized: "二维码已保存"))
            } catch {
                onToast?(String(localized: "保存失败：\(error.localizedDescription)"))
            }
        }
    }
}
