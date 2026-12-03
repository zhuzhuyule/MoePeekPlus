import AppKit
import CoreImage
import CoreImage.CIFilterBuiltins
import SwiftUI
import UniformTypeIdentifiers

/// Unified item represented as an annular sector inside the expanded Radial Wheel (`转盘模式`).
enum TriggerRadialWheelItem: Identifiable, Equatable, Sendable {
    case action(TriggerCapsuleAction)
    case smartPrimary(SmartTrailingAction)
    case smartMore(count: Int)

    var id: String {
        switch self {
        case let .action(action): "action:\(action.id)"
        case let .smartPrimary(smart): "smart:\(smart.id)"
        case let .smartMore(count): "more:\(count)"
        }
    }

    var shortTitle: String {
        switch self {
        case let .action(action): action.title
        case let .smartPrimary(smart): smart.title
        case .smartMore: String(localized: "更多")
        }
    }

    var hubTitle: String {
        switch self {
        case let .action(action): action.title
        case let .smartPrimary(smart): smart.title
        case let .smartMore(count): String(localized: "更多 \(count)")
        }
    }

    var iconSystemName: String {
        switch self {
        case let .action(action): action.iconSystemName
        case let .smartPrimary(smart): smart.iconSystemName
        case .smartMore: "ellipsis"
        }
    }

    var swatch: SmartColorSwatch? {
        if case let .smartPrimary(smart) = self {
            return smart.swatch
        }
        return nil
    }

    var isSmartPrimary: Bool {
        if case .smartPrimary = self { return true }
        return false
    }

    var isSmartMore: Bool {
        if case .smartMore = self { return true }
        return false
    }

    var helpText: String {
        switch self {
        case let .action(action): action.helpText
        case let .smartPrimary(smart):
            smart.subtitle.map { "\(smart.title) · \($0)" } ?? smart.title
        case let .smartMore(count):
            String(localized: "更多快捷操作（\(count) 项，悬停或点击展开）")
        }
    }
}

/// Descriptor for the radial wheel center hub's left-click or right-click action.
struct RadialHubActionInfo: Equatable, Sendable {
    let title: String
    let iconSystemName: String
    let swatch: SmartColorSwatch?
    let isContextualSmart: Bool

    init(
        title: String,
        iconSystemName: String,
        swatch: SmartColorSwatch? = nil,
        isContextualSmart: Bool = false
    ) {
        self.title = title
        self.iconSystemName = iconSystemName
        self.swatch = swatch
        self.isContextualSmart = isContextualSmart
    }
}

/// Interactive press/hold state for the radial wheel center orb supporting
/// hold-to-preview, release-to-commit, and drag-away-to-cancel on both mouse buttons.
enum RadialHubPressState: Equatable, Sendable {
    case idle
    case holdingLeft(inside: Bool)
    case holdingRight(inside: Bool)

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
    var context: TriggerCapsuleContext = .selection
    var actionConfig: CapsuleActionConfig = .default
    var smartResolution: SmartTrailingResolution = .empty
    var visualTheme: TriggerVisualTheme = .capsule
    var showRadialLabels: Bool = true

    var actions: [TriggerCapsuleAction] {
        TriggerCapsuleAction.actions(for: context, config: actionConfig, theme: visualTheme)
    }

    /// Canonical radial wheel outer-ring sector order: enabled fixed actions → optional "More".
    /// `smartResolution.primary` is intentionally NOT placed on the outer ring — it lives exclusively
    /// on Center Hub Right-Click so contextual detections never shift the 8 orthogonal compass bearings.
    var radialItems: [TriggerRadialWheelItem] {
        var items: [TriggerRadialWheelItem] = actions.map { .action($0) }
        if !smartResolution.moreItems.isEmpty {
            items.append(.smartMore(count: smartResolution.moreItems.count))
        }
        return items
    }

    /// Center Hub Left-Click action (always direct Translate).
    var radialHubLeftAction: RadialHubActionInfo {
        RadialHubActionInfo(
            title: String(localized: "翻译"),
            iconSystemName: "character.bubble"
        )
    }

    /// Center Hub Right-Click action: detected contextual `smartResolution.primary` when available,
    /// otherwise Smart Mode (`sparkles` + `"智能"`).
    var radialHubRightAction: RadialHubActionInfo {
        if let primary = smartResolution.primary {
            return RadialHubActionInfo(
                title: primary.title,
                iconSystemName: primary.iconSystemName,
                swatch: primary.swatch,
                isContextualSmart: true
            )
        }
        return RadialHubActionInfo(
            title: String(localized: "智能"),
            iconSystemName: "sparkles"
        )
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

/// Transparent circular AppKit overlay for the radial wheel center hub that accepts first mouse
/// inside a non-activating `NSPanel`, tracking hold-to-preview, release-to-commit, and drag-away-to-cancel
/// for both left-click (direct Translate) and right-click / Control-click (Smart Primary / Smart Mode)
/// with zero system context menu interference.
final class RadialHubInteractiveNSView: NSView {
    var onLeftClick: (() -> Void)?
    var onRightClick: (() -> Void)?
    var onPressStateChanged: ((RadialHubPressState) -> Void)?

    private(set) var pressState: RadialHubPressState = .idle

    private enum ActiveTrackingButton {
        case left
        case right
    }

    private var activeButton: ActiveTrackingButton?
    private var startedViaControlClick = false

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        nil
    }

    func isPointInsideCircle(_ localPoint: NSPoint) -> Bool {
        let radius = min(bounds.width, bounds.height) / 2
        guard radius > 0 else { return false }
        let dx = localPoint.x - bounds.midX
        let dy = localPoint.y - bounds.midY
        return hypot(dx, dy) <= radius
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = convert(point, from: superview)
        return isPointInsideCircle(local) ? self : nil
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if newWindow == nil {
            cancelTracking()
        }
    }

    override func cancelOperation(_ sender: Any?) {
        cancelTracking()
    }

    func cancelTracking() {
        activeButton = nil
        startedViaControlClick = false
        updatePressState(.idle)
    }

    private func updatePressState(_ next: RadialHubPressState) {
        guard pressState != next else { return }
        pressState = next
        onPressStateChanged?(next)
    }

    override func mouseDown(with event: NSEvent) {
        guard activeButton == nil else { return }
        let local = convert(event.locationInWindow, from: nil)
        guard isPointInsideCircle(local) else { return }
        if event.modifierFlags.contains(.control) {
            activeButton = .right
            startedViaControlClick = true
            updatePressState(.holdingRight(inside: true))
        } else {
            activeButton = .left
            startedViaControlClick = false
            updatePressState(.holdingLeft(inside: true))
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let activeButton else { return }
        guard activeButton == .left || startedViaControlClick else { return }
        let local = convert(event.locationInWindow, from: nil)
        let inside = isPointInsideCircle(local)
        if startedViaControlClick {
            updatePressState(.holdingRight(inside: inside))
        } else {
            updatePressState(.holdingLeft(inside: inside))
        }
    }

    override func mouseUp(with event: NSEvent) {
        guard let activeButton else { return }
        guard activeButton == .left || startedViaControlClick else { return }
        let isControlRight = startedViaControlClick
        let local = convert(event.locationInWindow, from: nil)
        let wasInside = isPointInsideCircle(local)

        self.activeButton = nil
        self.startedViaControlClick = false
        updatePressState(.idle)

        if wasInside {
            if isControlRight {
                onRightClick?()
            } else {
                onLeftClick?()
            }
        }
    }

    override func rightMouseDown(with event: NSEvent) {
        guard activeButton == nil else { return }
        let local = convert(event.locationInWindow, from: nil)
        guard isPointInsideCircle(local) else { return }
        activeButton = .right
        startedViaControlClick = false
        updatePressState(.holdingRight(inside: true))
    }

    override func rightMouseDragged(with event: NSEvent) {
        guard activeButton == .right, !startedViaControlClick else { return }
        let local = convert(event.locationInWindow, from: nil)
        let inside = isPointInsideCircle(local)
        updatePressState(.holdingRight(inside: inside))
    }

    override func rightMouseUp(with event: NSEvent) {
        guard activeButton == .right, !startedViaControlClick else { return }
        let local = convert(event.locationInWindow, from: nil)
        let wasInside = isPointInsideCircle(local)

        activeButton = nil
        startedViaControlClick = false
        updatePressState(.idle)

        if wasInside {
            onRightClick?()
        }
    }
}

private struct RadialHubClickOverlay: NSViewRepresentable {
    let toolTip: String
    let onLeftClick: () -> Void
    let onRightClick: () -> Void
    let onPressStateChanged: (RadialHubPressState) -> Void

    func makeNSView(context: Context) -> RadialHubInteractiveNSView {
        let view = RadialHubInteractiveNSView()
        view.onLeftClick = onLeftClick
        view.onRightClick = onRightClick
        view.onPressStateChanged = onPressStateChanged
        view.toolTip = toolTip
        return view
    }

    func updateNSView(_ nsView: RadialHubInteractiveNSView, context: Context) {
        nsView.onLeftClick = onLeftClick
        nsView.onRightClick = onRightClick
        nsView.onPressStateChanged = onPressStateChanged
        nsView.toolTip = toolTip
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
    @State private var hubPressState: RadialHubPressState = .idle
    @State private var replayTask: Task<Void, Never>?

    init(
        viewModel: TriggerCapsuleViewModel,
        isPreview: Bool = false,
        replayTrigger: Int = 0,
        onPrimaryClick: @escaping () -> Void = {},
        onSelectAction: @escaping (PopupActionSlot) -> Void = { _ in },
        onHubLeftClick: (() -> Void)? = nil,
        onHubRightClick: (() -> Void)? = nil,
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
                hubPressState = .idle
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
            hubPressState = .idle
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

    private var collapsedBall: some View {
        Button {
            guard !isPreview else { return }
            onPrimaryClick()
        } label: {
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
        }
        .buttonStyle(.plain)
        .help(
            viewModel.smartResolution.primary.map {
                String(localized: "单击智能处理 · 悬停展开（已识别：\($0.title)）")
            } ?? String(localized: "单击智能处理 · 悬停展开")
        )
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

    // MARK: - Radial Wheel Expanded Theme (转盘模式 V3 · Liquid Frosted Glass)

    private var expandedRadialWheel: some View {
        let items = viewModel.radialItems
        let itemCount = max(1, items.count)
        let showLabels = viewModel.showRadialLabels
        let visualSize = TriggerRadialWheelMetrics.visualSize(forItemCount: itemCount, showLabels: showLabels)
        let outerRadius = TriggerRadialWheelMetrics.outerRadius(forItemCount: itemCount, showLabels: showLabels)
        let innerRadius = TriggerRadialWheelMetrics.innerRadius
        let centerHubRadius = TriggerRadialWheelMetrics.centerHubRadius
        let center = CGPoint(x: visualSize.width / 2, y: visualSize.height / 2)
        let sectors = RadialSectorGeometry.sectors(count: items.count)
        let maxLabelWidth = TriggerRadialWheelMetrics.maxLabelWidth(forItemCount: itemCount)
        let ringShape = AnnularRingShape(innerRadius: innerRadius, outerRadius: outerRadius)
        let isRingRevealed = reduceMotion || radialSectorsRevealed
        let backdropMaterial: NSVisualEffectView.Material = isPreview ? .popover : .hudWindow
        let backdropBlending: NSVisualEffectView.BlendingMode = isPreview ? .withinWindow : .behindWindow

        let hoveredItem: TriggerRadialWheelItem? = {
            if case let .sector(idx) = hoveredRadialHit, items.indices.contains(idx) {
                return items[idx]
            }
            return nil
        }()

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
        let cobaltBorder = LightThemeTokens.activePillBorderToken.color(opacity: 0.88)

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

            // Delicate frosted-glass radial dividers between sectors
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

            // Layer 3: Per-Sector Glass Wedge & Hover Illumination + Dual-Ring Icon & Label
            ForEach(sectors, id: \.index) { sector in
                let item = items[sector.index]
                let isHovered = !hubPressState.isHolding && hoveredRadialHit == .sector(sector.index)
                let isMoreActive = item.isSmartMore && (isHovered || viewModel.isMoreMenuOpen)
                let isHighlighted = isHovered || isMoreActive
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
                let hitShape = AnnularSectorShape(
                    startDegrees: sector.startDegrees,
                    endDegrees: sector.endDegrees,
                    innerRadius: innerRadius,
                    outerRadius: outerRadius + TriggerRadialWheelMetrics.hitOuterMargin,
                    gapWidth: 0
                )
                let sectorIconRadius = TriggerRadialWheelMetrics.iconRadius(
                    forItemCount: itemCount,
                    showLabels: showLabels,
                    midDegrees: sector.midDegrees
                )
                let sectorTextRadius = TriggerRadialWheelMetrics.textRadius(
                    forItemCount: itemCount,
                    midDegrees: sector.midDegrees
                )
                let iconPoint = RadialSectorGeometry.labelPoint(
                    center: center,
                    midDegrees: sector.midDegrees,
                    radius: sectorIconRadius
                )
                let textPoint = RadialSectorGeometry.labelPoint(
                    center: center,
                    midDegrees: sector.midDegrees,
                    radius: sectorTextRadius
                )
                let foregroundColor: Color = {
                    if isHighlighted || item.isSmartPrimary {
                        return cobaltInk
                    }
                    if item.isSmartMore {
                        return inkSecondary
                    }
                    return inkPrimary
                }()

                Button {
                    handleRadialItemClick(item)
                } label: {
                    ZStack {
                        if isHighlighted {
                            visualShape
                                .fill(
                                    RadialGradient(
                                        colors: [
                                            Color(red: 0.145, green: 0.388, blue: 0.922).opacity(0.20),
                                            Color(red: 0.145, green: 0.388, blue: 0.922).opacity(0.10),
                                        ],
                                        center: .center,
                                        startRadius: innerRadius,
                                        endRadius: outerRadius
                                    )
                                )
                            visualShape
                                .fill(
                                    LinearGradient(
                                        colors: [
                                            Color.white.opacity(0.35),
                                            Color.clear,
                                        ],
                                        startPoint: .top,
                                        endPoint: .bottom
                                    )
                                )
                            visualShape
                                .stroke(cobaltBorder, lineWidth: 1.25)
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

                        // Inner concentric ring: icon or color swatch
                        radialSectorIcon(
                            for: item,
                            isHighlighted: isHighlighted,
                            showLabels: showLabels
                        )
                        .foregroundStyle(foregroundColor)
                        .position(iconPoint)
                        .allowsHitTesting(false)

                        // Outer concentric ring: upright 1-line text label (when enabled)
                        if showLabels {
                            Text(item.shortTitle)
                                .font(.system(
                                    size: 9.5,
                                    weight: (isHighlighted || item.isSmartPrimary) ? .semibold : .medium
                                ))
                                .foregroundStyle(foregroundColor)
                                .lineLimit(1)
                                .minimumScaleFactor(0.82)
                                .truncationMode(.tail)
                                .frame(maxWidth: maxLabelWidth)
                                .position(textPoint)
                                .allowsHitTesting(false)
                        }
                    }
                    .frame(width: visualSize.width, height: visualSize.height)
                    .scaleEffect(isHighlighted ? 1.028 : 1.0, anchor: .center)
                    .shadow(
                        color: isHighlighted ? Color(red: 0.145, green: 0.388, blue: 0.922).opacity(0.22) : .clear,
                        radius: isHighlighted ? 5 : 0,
                        x: 0,
                        y: isHighlighted ? 1 : 0
                    )
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.11), value: isHighlighted)
                    .contentShape(hitShape)
                }
                .buttonStyle(.plain)
                .contentShape(hitShape)
                .help(item.helpText)
                .scaleEffect(isRevealed ? 1.0 : 0.80, anchor: .center)
                .rotationEffect(.degrees(isRevealed ? 0 : -10), anchor: .center)
                .opacity(isRevealed ? 1.0 : 0.0)
                .animation(enterAnimation, value: radialSectorsRevealed)
                .zIndex(isHighlighted ? 3 : 1)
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

            // Raised Floating Glass Center Orb
            radialCenterHub(
                hoveredItem: hoveredItem,
                isHubHovered: hoveredRadialHit == .centerHub,
                centerHubRadius: centerHubRadius,
                innerRadius: innerRadius,
                backdropMaterial: backdropMaterial,
                backdropBlending: backdropBlending
            )
            .zIndex(5)
        }
        .frame(width: visualSize.width, height: visualSize.height)
        .environment(\.colorScheme, .light)
        .onAppear {
            if !isPreview && !radialSectorsRevealed && replayTask == nil {
                scheduleRadialReveal(resetFirst: false)
            }
        }
        .onContinuousHover { phase in
            let nextHit: RadialHitResult = switch phase {
            case let .active(location):
                RadialSectorGeometry.hitTest(
                    point: location,
                    center: center,
                    itemCount: items.count,
                    innerRadius: innerRadius,
                    outerRadius: outerRadius,
                    centerHubRadius: centerHubRadius
                )
            case .ended:
                .outside
            }
            hoveredRadialHit = nextHit

            let hoveringMoreNow: Bool = {
                guard !hubPressState.isHolding else { return false }
                if case let .sector(idx) = nextHit, items.indices.contains(idx) {
                    return items[idx].isSmartMore
                }
                return false
            }()
            if hoveringMoreNow != isHoveringRadialMore {
                isHoveringRadialMore = hoveringMoreNow
                if !isPreview {
                    onHoverMoreButton(hoveringMoreNow)
                }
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
                    weight: (isHighlighted || item.isSmartPrimary) ? .semibold : .medium
                ))
        }
    }

    private func radialCenterHub(
        hoveredItem: TriggerRadialWheelItem?,
        isHubHovered: Bool,
        centerHubRadius: CGFloat,
        innerRadius: CGFloat,
        backdropMaterial: NSVisualEffectView.Material,
        backdropBlending: NSVisualEffectView.BlendingMode
    ) -> some View {
        let hubDiameter = centerHubRadius * 2
        let hitDiameter = innerRadius * 2
        let leftAction = viewModel.radialHubLeftAction
        let rightAction = viewModel.radialHubRightAction
        let isDirectHubHover = !hubPressState.isHolding && isHubHovered && hoveredItem == nil

        let cobaltInk = LightThemeTokens.activePillTextToken.color()
        let smartIndigoInk = LightThemeTokens.indraBadgeTextToken.color()
        let mutedInk = LightThemeTokens.textSecondaryToken.color()
        let pinnedCobalt = LightThemeTokens.pinnedAccentToken.color()

        let hubScale: CGFloat = switch hubPressState {
        case .holdingLeft(inside: true), .holdingRight(inside: true):
            0.95
        case .idle, .holdingLeft(inside: false), .holdingRight(inside: false):
            1.0
        }

        let hubOuterBorderColor: Color = switch hubPressState {
        case .holdingLeft(inside: true):
            LightThemeTokens.activePillBorderToken.color(opacity: 0.95)
        case .holdingRight(inside: true):
            Color(red: 0.388, green: 0.400, blue: 0.945).opacity(0.85)
        case .holdingLeft(inside: false), .holdingRight(inside: false):
            Color.black.opacity(0.14)
        case .idle:
            if isDirectHubHover || hoveredItem != nil {
                LightThemeTokens.activePillBorderToken.color(opacity: 0.85)
            } else {
                Color.black.opacity(0.10)
            }
        }

        let hubOuterBorderWidth: CGFloat = switch hubPressState {
        case .holdingLeft(inside: true), .holdingRight(inside: true):
            1.35
        case .holdingLeft(inside: false), .holdingRight(inside: false):
            1.0
        case .idle:
            (isDirectHubHover || hoveredItem != nil) ? 1.15 : 0.75
        }

        let hubTooltip = String(
            localized: "左键长按/点击：翻译 · 右键长按/点击：\(rightAction.title)（移开松手取消）"
        )

        return ZStack {
            ZStack(alignment: .topTrailing) {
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
                    switch hubPressState {
                    case .holdingLeft(inside: true):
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
                    case .holdingRight(inside: true):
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
                    case .holdingLeft(inside: false), .holdingRight(inside: false):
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
                    case .idle:
                        if isDirectHubHover {
                            Circle()
                                .fill(Color(red: 0.145, green: 0.388, blue: 0.922).opacity(0.08))
                        }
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

                    // Center readout morphing smoothly across hold / cancel / hover / idle states
                    switch hubPressState {
                    case .holdingLeft(inside: true):
                        VStack(spacing: 1) {
                            Image(systemName: leftAction.iconSystemName)
                                .font(.system(size: 12, weight: .semibold))
                            Text(leftAction.title)
                                .font(.system(size: 8.5, weight: .semibold))
                                .lineLimit(1)
                                .minimumScaleFactor(0.68)
                                .truncationMode(.tail)
                                .frame(maxWidth: hubDiameter - 12)
                        }
                        .foregroundStyle(cobaltInk)

                    case .holdingRight(inside: true):
                        VStack(spacing: 1) {
                            if let swatch = rightAction.swatch {
                                RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                                    .fill(
                                        Color(
                                            red: Double(swatch.red) / 255.0,
                                            green: Double(swatch.green) / 255.0,
                                            blue: Double(swatch.blue) / 255.0
                                        )
                                    )
                                    .frame(width: 10, height: 10)
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                                            .strokeBorder(LightThemeTokens.cardBorderToken.color(), lineWidth: 0.75)
                                    )
                            } else {
                                Image(systemName: rightAction.iconSystemName)
                                    .font(.system(size: 12, weight: .semibold))
                            }
                            Text(rightAction.title)
                                .font(.system(size: 8.5, weight: .semibold))
                                .lineLimit(1)
                                .minimumScaleFactor(0.68)
                                .truncationMode(.tail)
                                .frame(maxWidth: hubDiameter - 12)
                        }
                        .foregroundStyle(smartIndigoInk)

                    case .holdingLeft(inside: false), .holdingRight(inside: false):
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

                    case .idle:
                        if let hoveredItem {
                            VStack(spacing: 1) {
                                if let swatch = hoveredItem.swatch {
                                    RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                                        .fill(
                                            Color(
                                                red: Double(swatch.red) / 255.0,
                                                green: Double(swatch.green) / 255.0,
                                                blue: Double(swatch.blue) / 255.0
                                            )
                                        )
                                        .frame(width: 10, height: 10)
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                                                .strokeBorder(LightThemeTokens.cardBorderToken.color(), lineWidth: 0.75)
                                        )
                                } else {
                                    Image(systemName: hoveredItem.iconSystemName)
                                        .font(.system(size: 12, weight: .semibold))
                                }
                                Text(hoveredItem.hubTitle)
                                    .font(.system(size: 8.5, weight: .semibold))
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.68)
                                    .truncationMode(.tail)
                                    .frame(maxWidth: hubDiameter - 12)
                            }
                            .foregroundStyle(cobaltInk)
                        } else {
                            MoePeekPlusBrandGlyph(size: 19, tint: pinnedCobalt)
                        }
                    }
                }
                .frame(width: hubDiameter, height: hubDiameter)
                .scaleEffect(hubScale)
                .shadow(color: Color.black.opacity(0.12), radius: 6, x: 0, y: 2)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.11), value: isDirectHubHover)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.10), value: hubPressState)

                if hubPressState == .idle, hoveredItem == nil, viewModel.smartResolution.hasContextualPrimary {
                    Circle()
                        .fill(pinnedCobalt)
                        .frame(width: 7, height: 7)
                        .overlay(Circle().stroke(Color.white.opacity(0.92), lineWidth: 1.2))
                        .shadow(color: pinnedCobalt.opacity(0.45), radius: 2.5, x: 0, y: 0)
                        .offset(x: -1, y: 1)
                }
            }

            RadialHubClickOverlay(
                toolTip: hubTooltip,
                onLeftClick: {
                    guard !isPreview else { return }
                    if let onHubLeftClick {
                        onHubLeftClick()
                    } else {
                        onSelectAction(.translate)
                    }
                },
                onRightClick: {
                    guard !isPreview else { return }
                    if let onHubRightClick {
                        onHubRightClick()
                    } else {
                        onPrimaryClick()
                    }
                },
                onPressStateChanged: { state in
                    hubPressState = state
                }
            )
            .frame(width: hitDiameter, height: hitDiameter)
        }
        .frame(width: hitDiameter, height: hitDiameter)
        .contentShape(Circle())
        .help(hubTooltip)
    }

    private func handleRadialItemClick(_ item: TriggerRadialWheelItem) {
        switch item {
        case let .action(action):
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
        case let .smartPrimary(smart):
            guard !isPreview else { return }
            onSmartAction(smart)
        case .smartMore:
            onToggleMoreMenu()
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

        let panel = NSPanel(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = .floating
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
