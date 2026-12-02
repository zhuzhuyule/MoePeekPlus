import AppKit
import CoreImage
import CoreImage.CIFilterBuiltins
import SwiftUI
import UniformTypeIdentifiers

@MainActor @Observable
final class TriggerCapsuleViewModel {
    var isExpanded = false
    var isBallHovered = false
    var isMoreMenuOpen = false
    var context: TriggerCapsuleContext = .selection
    var actionConfig: CapsuleActionConfig = .default
    var smartResolution: SmartTrailingResolution = .empty

    var actions: [TriggerCapsuleAction] {
        TriggerCapsuleAction.actions(for: context, config: actionConfig)
    }

    var expandedVisualSize: CGSize {
        TriggerCapsuleMetrics.expandedVisualSize(
            forActionCount: actions.count,
            smartResolution: smartResolution
        )
    }

    var expandedWindowSize: CGSize {
        TriggerCapsuleMetrics.expandedWindowSize(
            forActionCount: actions.count,
            smartResolution: smartResolution
        )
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
    let onPrimaryClick: () -> Void
    let onSelectAction: (PopupActionSlot) -> Void
    var onCopyAndDismiss: () -> Void = {}
    var onSearchInBrowser: () -> Void = {}
    var onSmartAction: (SmartTrailingAction) -> Void = { _ in }
    var onToggleMoreMenu: () -> Void = {}
    var onHoverMoreButton: (Bool) -> Void = { _ in }

    @State private var hoveredAction: TriggerCapsuleAction?
    @State private var isSmartPrimaryHovered = false
    @State private var isMoreHovered = false

    init(
        viewModel: TriggerCapsuleViewModel,
        isPreview: Bool = false,
        onPrimaryClick: @escaping () -> Void = {},
        onSelectAction: @escaping (PopupActionSlot) -> Void = { _ in },
        onCopyAndDismiss: @escaping () -> Void = {},
        onSearchInBrowser: @escaping () -> Void = {},
        onSmartAction: @escaping (SmartTrailingAction) -> Void = { _ in },
        onToggleMoreMenu: @escaping () -> Void = {},
        onHoverMoreButton: @escaping (Bool) -> Void = { _ in }
    ) {
        self.viewModel = viewModel
        self.isPreview = isPreview
        self.onPrimaryClick = onPrimaryClick
        self.onSelectAction = onSelectAction
        self.onCopyAndDismiss = onCopyAndDismiss
        self.onSearchInBrowser = onSearchInBrowser
        self.onSmartAction = onSmartAction
        self.onToggleMoreMenu = onToggleMoreMenu
        self.onHoverMoreButton = onHoverMoreButton
    }

    /// Convenience initializer for live preview mode in Settings.
    init(
        isPreview: Bool,
        mode: CapsuleActionMode,
        config: CapsuleActionConfig,
        smartResolution: SmartTrailingResolution = .empty,
        isMoreMenuOpen: Bool = false,
        onToggleMoreMenu: @escaping () -> Void = {}
    ) {
        let vm = TriggerCapsuleViewModel()
        vm.isExpanded = true
        vm.isMoreMenuOpen = isMoreMenuOpen
        vm.context = mode == .selection ? .selection : .screenshot
        vm.actionConfig = config
        vm.smartResolution = smartResolution
        self.init(viewModel: vm, isPreview: isPreview, onToggleMoreMenu: onToggleMoreMenu)
    }

    private var showsExpanded: Bool {
        isPreview || viewModel.isExpanded
    }

    var body: some View {
        let expandedWindow = viewModel.expandedWindowSize
        ZStack {
            if showsExpanded {
                expandedCapsule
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
        .preferredColorScheme(.light)
    }

    private var collapsedBall: some View {
        Button {
            guard !isPreview else { return }
            onPrimaryClick()
        } label: {
            ZStack(alignment: .topTrailing) {
                ZStack {
                    Circle()
                        .fill(Color.white.opacity(0.96))
                    Circle()
                        .strokeBorder(
                            viewModel.isBallHovered ? LightThemeTokens.activePillBorder : LightThemeTokens.toastBorder,
                            lineWidth: 1
                        )
                    MoePeekPlusBrandGlyph(size: 16, tint: LightThemeTokens.pinnedAccent)
                }
                .frame(
                    width: TriggerCapsuleMetrics.collapsedVisualSize.width,
                    height: TriggerCapsuleMetrics.collapsedVisualSize.height
                )
                .shadow(
                    color: Color(red: 15.0 / 255.0, green: 23.0 / 255.0, blue: 42.0 / 255.0).opacity(0.14),
                    radius: 4,
                    x: 0,
                    y: 2
                )

                if viewModel.smartResolution.hasContextualPrimary {
                    Circle()
                        .fill(LightThemeTokens.pinnedAccent)
                        .frame(width: 7, height: 7)
                        .overlay(Circle().stroke(Color.white, lineWidth: 1.2))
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
                .fill(Color.white.opacity(0.97))
        )
        .overlay(
            Capsule(style: .continuous)
                .strokeBorder(LightThemeTokens.toastBorder, lineWidth: 1)
        )
        .shadow(
            color: Color(red: 15.0 / 255.0, green: 23.0 / 255.0, blue: 42.0 / 255.0).opacity(0.16),
            radius: 5,
            x: 0,
            y: 2
        )
    }

    private func capsuleActionButton(for action: TriggerCapsuleAction) -> some View {
        let isHovered = hoveredAction == action
        return Button {
            guard !isPreview else { return }
            switch action {
            case let .slot(slot):
                onSelectAction(slot)
            case .copyAndDismiss:
                onCopyAndDismiss()
            case .searchInBrowser:
                onSearchInBrowser()
            }
        } label: {
            HStack(spacing: 3) {
                Image(systemName: action.iconSystemName)
                    .font(.system(size: 11, weight: .medium))
                Text(action.title)
                    .font(.system(size: 11.5, weight: .medium))
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
            }
            .foregroundStyle(isHovered ? LightThemeTokens.activePillText : LightThemeTokens.textPrimary)
            .frame(maxWidth: .infinity, maxHeight: 26)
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
                        .font(.system(size: 11, weight: .semibold))
                }
                Text(action.title)
                    .font(.system(size: 11.5, weight: .semibold))
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .foregroundStyle(LightThemeTokens.activePillText)
            .padding(.horizontal, 7)
            .frame(width: width, height: 26)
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
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(isActive ? LightThemeTokens.activePillText : LightThemeTokens.textSecondary)
                .frame(width: TriggerCapsuleMetrics.smartMoreButtonWidth, height: 26)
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
        .help(String(localized: "更多智能操作（悬停或点击展开，支持数字键 1–9）"))
    }
}

// MARK: - Smart "More ▾" Borderless Floating Menu (Shared by Live Panel & Settings Preview)

@MainActor @Observable
final class SmartMoreMenuViewModel {
    var resolution: SmartTrailingResolution
    var highlightedIndex: Int?

    init(resolution: SmartTrailingResolution, highlightedIndex: Int? = nil) {
        self.resolution = resolution
        self.highlightedIndex = highlightedIndex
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
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 5) {
                Image(systemName: "sparkles")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(LightThemeTokens.activePillText)
                Text(String(localized: "更多智能操作"))
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(LightThemeTokens.textSecondary)
                Spacer(minLength: 4)
                Text(String(localized: "1–9 快选 · Esc"))
                    .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                    .foregroundStyle(LightThemeTokens.textTertiary)
            }
            .padding(.horizontal, 10)
            .padding(.top, 7)
            .padding(.bottom, 6)

            SettingsLightDivider()
                .padding(.horizontal, 6)

            ScrollViewReader { proxy in
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(Array(sections.enumerated()), id: \.element.section) { secIdx, group in
                            if secIdx > 0 {
                                SettingsLightDivider()
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 3)
                            }

                            Text(group.section.title)
                                .font(.system(size: 9.5, weight: .semibold))
                                .foregroundStyle(LightThemeTokens.textTertiary)
                                .padding(.horizontal, 10)
                                .padding(.top, secIdx == 0 ? 4 : 2)
                                .padding(.bottom, 2)

                            ForEach(group.entries, id: \.action.id) { entry in
                                menuRow(action: entry.action, index: entry.index)
                                    .id(entry.action.id)
                            }
                        }
                    }
                    .padding(.vertical, 4)
                    .padding(.horizontal, 5)
                }
                .onChange(of: viewModel.highlightedIndex) { _, _ in
                    if let action = viewModel.highlightedAction {
                        proxy.scrollTo(action.id, anchor: .center)
                    }
                }
            }
            .frame(maxHeight: isPreview ? 320 : 300)
        }
        .frame(width: 268)
        .background(Color.white.opacity(0.98))
        .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(LightThemeTokens.toastBorder, lineWidth: 1)
        )
        .shadow(
            color: Color(red: 15.0 / 255.0, green: 23.0 / 255.0, blue: 42.0 / 255.0).opacity(0.16),
            radius: 6,
            x: 0,
            y: 3
        )
        .preferredColorScheme(.light)
    }

    var body: some View {
        if includesShadowPadding {
            menuCard
                .padding(6)
        } else {
            menuCard
        }
    }

    private func menuRow(action: SmartTrailingAction, index: Int) -> some View {
        let isHighlighted = viewModel.highlightedIndex == index
        return Button {
            guard !isPreview else { return }
            onSelect(action)
        } label: {
            HStack(spacing: 8) {
                Image(systemName: action.iconSystemName)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(isHighlighted ? LightThemeTokens.activePillText : LightThemeTokens.textSecondary)
                    .frame(width: 16)

                VStack(alignment: .leading, spacing: 1) {
                    Text(action.title)
                        .font(.system(size: 12, weight: isHighlighted ? .semibold : .medium))
                        .foregroundStyle(isHighlighted ? LightThemeTokens.activePillText : LightThemeTokens.textPrimary)
                        .lineLimit(1)
                    if let subtitle = action.subtitle, !subtitle.isEmpty {
                        Text(subtitle)
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(LightThemeTokens.textTertiary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }

                Spacer(minLength: 4)

                if index < 9 {
                    Text("\(index + 1)")
                        .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                        .foregroundStyle(isHighlighted ? LightThemeTokens.activePillText : LightThemeTokens.textTertiary)
                        .frame(width: 16, height: 16)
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
            .padding(.horizontal, 8)
            .padding(.vertical, 5.5)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(isHighlighted ? LightThemeTokens.activePillBackground : Color.clear)
            )
            .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            if hovering {
                viewModel.highlightedIndex = index
            } else if viewModel.highlightedIndex == index {
                viewModel.highlightedIndex = nil
            }
        }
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
        .background(LightThemeTokens.cardBackground)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(LightThemeTokens.toastBorder, lineWidth: 1)
        )
        .preferredColorScheme(.light)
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
        panel.hasShadow = true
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
