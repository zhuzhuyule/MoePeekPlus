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

    /// Canonical radial wheel sector order: enabled fixed actions → optional smart primary → optional "More".
    var radialItems: [TriggerRadialWheelItem] {
        var items: [TriggerRadialWheelItem] = actions.map { .action($0) }
        if let primary = smartResolution.primary {
            items.append(.smartPrimary(primary))
        }
        if !smartResolution.moreItems.isEmpty {
            items.append(.smartMore(count: smartResolution.moreItems.count))
        }
        return items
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
/// inside a non-activating `NSPanel`, dispatching left-click (direct Translate) and right-click
/// (Smart Mode) with zero system context menu interference.
private final class RadialHubInteractiveNSView: NSView {
    var onLeftClick: (() -> Void)?
    var onRightClick: (() -> Void)?
    var onPressChanged: ((Bool) -> Void)?

    private var isTrackingLeftClick = false

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        nil
    }

    private func isPointInsideCircle(_ localPoint: NSPoint) -> Bool {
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

    override func mouseDown(with event: NSEvent) {
        let local = convert(event.locationInWindow, from: nil)
        guard isPointInsideCircle(local) else { return }
        isTrackingLeftClick = true
        onPressChanged?(true)
    }

    override func mouseDragged(with event: NSEvent) {
        guard isTrackingLeftClick else { return }
        let local = convert(event.locationInWindow, from: nil)
        onPressChanged?(isPointInsideCircle(local))
    }

    override func mouseUp(with event: NSEvent) {
        guard isTrackingLeftClick else { return }
        isTrackingLeftClick = false
        onPressChanged?(false)
        let local = convert(event.locationInWindow, from: nil)
        if isPointInsideCircle(local) {
            onLeftClick?()
        }
    }

    override func rightMouseDown(with event: NSEvent) {
        let local = convert(event.locationInWindow, from: nil)
        guard isPointInsideCircle(local) else { return }
        onRightClick?()
    }
}

private struct RadialHubClickOverlay: NSViewRepresentable {
    let toolTip: String
    let onLeftClick: () -> Void
    let onRightClick: () -> Void
    let onPressChanged: (Bool) -> Void

    func makeNSView(context: Context) -> RadialHubInteractiveNSView {
        let view = RadialHubInteractiveNSView()
        view.onLeftClick = onLeftClick
        view.onRightClick = onRightClick
        view.onPressChanged = onPressChanged
        view.toolTip = toolTip
        return view
    }

    func updateNSView(_ nsView: RadialHubInteractiveNSView, context: Context) {
        nsView.onLeftClick = onLeftClick
        nsView.onRightClick = onRightClick
        nsView.onPressChanged = onPressChanged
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
    @State private var isHubPressed = false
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
            if expanded {
                if viewModel.visualTheme == .radialWheel {
                    scheduleRadialReveal(resetFirst: false)
                }
            } else {
                replayTask?.cancel()
                replayTask = nil
                var noAnim = Transaction()
                noAnim.disablesAnimations = true
                withTransaction(noAnim) {
                    radialSectorsRevealed = false
                }
                hoveredRadialHit = .outside
                isHubPressed = false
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

    // MARK: - Radial Wheel Expanded Theme (转盘模式 V2)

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
        let iconRadius = TriggerRadialWheelMetrics.iconRadius(forItemCount: itemCount, showLabels: showLabels)
        let textRadius = TriggerRadialWheelMetrics.textRadius(forItemCount: itemCount)
        let maxLabelWidth = TriggerRadialWheelMetrics.maxLabelWidth(forItemCount: itemCount)
        let hoveredItem: TriggerRadialWheelItem? = {
            if case let .sector(idx) = hoveredRadialHit, items.indices.contains(idx) {
                return items[idx]
            }
            return nil
        }()

        return ZStack {
            ForEach(sectors, id: \.index) { sector in
                let item = items[sector.index]
                let isHovered = hoveredRadialHit == .sector(sector.index)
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
                    gapWidth: items.count > 1 ? 2.0 : 0
                )
                let hitShape = AnnularSectorShape(
                    startDegrees: sector.startDegrees,
                    endDegrees: sector.endDegrees,
                    innerRadius: innerRadius,
                    outerRadius: outerRadius + TriggerRadialWheelMetrics.hitOuterMargin,
                    gapWidth: 0
                )
                let fillColor: Color = {
                    if isHighlighted {
                        return LightThemeTokens.activePillBackground
                    }
                    if item.isSmartPrimary {
                        return LightThemeTokens.activePillBackground.opacity(0.65)
                    }
                    return LightThemeTokens.flatPatchFill
                }()
                let strokeColor: Color = (isHighlighted || item.isSmartPrimary)
                    ? LightThemeTokens.activePillBorder
                    : LightThemeTokens.flatPatchBorder
                let strokeWidth: CGFloat = isHighlighted ? 1.5 : (item.isSmartPrimary ? 1.15 : 1.0)
                let iconPoint = RadialSectorGeometry.labelPoint(
                    center: center,
                    midDegrees: sector.midDegrees,
                    radius: iconRadius
                )
                let textPoint = RadialSectorGeometry.labelPoint(
                    center: center,
                    midDegrees: sector.midDegrees,
                    radius: textRadius
                )
                let foregroundColor: Color = {
                    if isHighlighted || item.isSmartPrimary {
                        return LightThemeTokens.activePillText
                    }
                    if item.isSmartMore {
                        return LightThemeTokens.textSecondary
                    }
                    return LightThemeTokens.textPrimary
                }()

                Button {
                    handleRadialItemClick(item)
                } label: {
                    ZStack {
                        visualShape
                            .fill(fillColor)
                        if isHighlighted {
                            visualShape
                                .fill(
                                    LinearGradient(
                                        colors: [
                                            Color.white.opacity(0.45),
                                            LightThemeTokens.activePillBorder.opacity(0.14),
                                        ],
                                        startPoint: .topLeading,
                                        endPoint: .bottomTrailing
                                    )
                                )
                        }
                        visualShape
                            .stroke(strokeColor, lineWidth: strokeWidth)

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
                    .scaleEffect(isHighlighted ? 1.035 : 1.0, anchor: .center)
                    .shadow(
                        color: isHighlighted ? LightThemeTokens.activePillBorder.opacity(0.22) : .clear,
                        radius: isHighlighted ? 4 : 0,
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
                .zIndex(isHighlighted ? 3 : (item.isSmartPrimary ? 1 : 0))
            }

            radialCenterHub(
                hoveredItem: hoveredItem,
                isHubHovered: hoveredRadialHit == .centerHub,
                centerHubRadius: centerHubRadius,
                innerRadius: innerRadius
            )
            .zIndex(5)
        }
        .frame(width: visualSize.width, height: visualSize.height)
        .onAppear {
            if !isPreview && !radialSectorsRevealed {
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
                        .strokeBorder(LightThemeTokens.cardBorder, lineWidth: 0.75)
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
        innerRadius: CGFloat
    ) -> some View {
        let hubDiameter = centerHubRadius * 2
        let hitDiameter = innerRadius * 2
        let isDirectHubHover = isHubHovered && hoveredItem == nil
        let borderColor: Color = {
            if isDirectHubHover {
                return LightThemeTokens.activePillBorder
            }
            if hoveredItem != nil {
                return LightThemeTokens.activePillBorder.opacity(0.80)
            }
            return LightThemeTokens.flatPatchBorder
        }()
        let borderWidth: CGFloat = isDirectHubHover ? 1.5 : (hoveredItem != nil ? 1.15 : 1.0)
        let hubFill: Color = isDirectHubHover
            ? LightThemeTokens.activePillBackground.opacity(0.75)
            : LightThemeTokens.flatPatchFill
        let hubTooltip = String(localized: "左键：直接翻译 · 右键：智能模式")

        return ZStack {
            ZStack(alignment: .topTrailing) {
                ZStack {
                    Circle()
                        .fill(hubFill)
                    Circle()
                        .inset(by: 1)
                        .strokeBorder(LightThemeTokens.flatPatchOuterRing, lineWidth: 0.75)
                    Circle()
                        .strokeBorder(borderColor, lineWidth: borderWidth)

                    if let hoveredItem {
                        VStack(spacing: 1.5) {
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
                                            .strokeBorder(LightThemeTokens.cardBorder, lineWidth: 0.75)
                                    )
                            } else {
                                Image(systemName: hoveredItem.iconSystemName)
                                    .font(.system(size: 12.5, weight: .semibold))
                            }
                            Text(hoveredItem.hubTitle)
                                .font(.system(size: 8.5, weight: .semibold))
                                .lineLimit(1)
                                .minimumScaleFactor(0.75)
                                .truncationMode(.tail)
                                .frame(maxWidth: hubDiameter - 8)
                        }
                        .foregroundStyle(LightThemeTokens.activePillText)
                    } else if isDirectHubHover {
                        VStack(spacing: 1) {
                            MoePeekPlusBrandGlyph(size: 16, tint: LightThemeTokens.pinnedAccent)
                            Text(String(localized: "翻译"))
                                .font(.system(size: 8.5, weight: .semibold))
                                .foregroundStyle(LightThemeTokens.activePillText)
                                .lineLimit(1)
                        }
                    } else {
                        MoePeekPlusBrandGlyph(size: 19, tint: LightThemeTokens.pinnedAccent)
                    }
                }
                .frame(width: hubDiameter, height: hubDiameter)
                .scaleEffect(isHubPressed ? 0.94 : 1.0)
                .shadow(
                    color: isDirectHubHover ? LightThemeTokens.activePillBorder.opacity(0.20) : .clear,
                    radius: isDirectHubHover ? 3 : 0,
                    x: 0,
                    y: isDirectHubHover ? 1 : 0
                )
                .animation(reduceMotion ? nil : .easeOut(duration: 0.11), value: isDirectHubHover)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.08), value: isHubPressed)

                if hoveredItem == nil, viewModel.smartResolution.hasContextualPrimary {
                    Circle()
                        .fill(LightThemeTokens.pinnedAccent)
                        .frame(width: 7, height: 7)
                        .overlay(Circle().stroke(LightThemeTokens.flatPatchFill, lineWidth: 1.2))
                        .offset(x: -1, y: 1)
                }
            }

            if !isPreview {
                RadialHubClickOverlay(
                    toolTip: hubTooltip,
                    onLeftClick: {
                        if let onHubLeftClick {
                            onHubLeftClick()
                        } else {
                            onSelectAction(.translate)
                        }
                    },
                    onRightClick: {
                        if let onHubRightClick {
                            onHubRightClick()
                        } else {
                            onPrimaryClick()
                        }
                    },
                    onPressChanged: { pressed in
                        isHubPressed = pressed
                    }
                )
                .frame(width: hitDiameter, height: hitDiameter)
            }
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
