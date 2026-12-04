import AppKit
import Defaults
import SwiftUI

enum PureOCRViewIdentifier {
    static let footerBar = "PureOCRFooterBar"
    static let outboundPrivacyBadge = "PureOCROutboundPrivacyBadge"
    static let primaryCopyButton = "PureOCRPrimaryCopyButton"
    static let cleanLineBreakButton = "PureOCRCleanLineBreakButton"
    static let originalImageButton = "PureOCROriginalImageButton"
    static let emptyImageGuideCard = "PureOCREmptyImageGuideCard"
    static let quickActionStrip = "PureOCRQuickActionStrip"
    static let scopeBadge = "PureOCRScopeBadge"
    static let quickCopyButton = "PureOCRQuickCopyButton"
    static let quickSmartReflowButton = "PureOCRQuickSmartReflowButton"
    static let quickExtractKeyInfoButton = "PureOCRQuickExtractKeyInfoButton"
    static let quickTranslateButton = "PureOCRQuickTranslateButton"
    static let quickVLMDirectButton = "PureOCRQuickVLMDirectButton"
    static let quickSpecialActionsButton = "PureOCRQuickSpecialActionsButton"
}

/// Pure display helpers for the slim 3-layer `PureOCRView` so footer visibility,
/// privacy redlines, resize-grip clearance, and narrow-width breakpoints are deterministically unit-tested.
enum PureOCRDisplayPolicy: Sendable {
    static let footerLeadingInset: CGFloat = 12
    /// Strictly greater than `PopupPanelMetrics.resizeGripHitSize` (24pt) to guarantee zero hit-target overlap.
    static let footerTrailingInset: CGFloat = PopupPanelMetrics.resizeGripHitSize + 2 // 26pt
    static let footerHeight: CGFloat = 34

    static let iconOnlyPreviewWidthThreshold: CGFloat = 320
    static let cleanLineBreakLocalWidthThreshold: CGFloat = 380
    static let cleanLineBreakOutboundWidthThreshold: CGFloat = 420
    static let outboundShowCountWidthThreshold: CGFloat = 390
    static let localFractionCountWidthThreshold: CGFloat = 420
    static let outboundFractionCountWidthThreshold: CGFloat = 480
    static let emptyImageStackedButtonsThreshold: CGFloat = 350

    /// Default on-device `.appleVision` stays visually silent (zero badge noise).
    /// Any non-local / outbound OCR engine MUST surface an explicit privacy badge.
    static func outboundPrivacyBadgeKind(for result: OCRResult?) -> PrivacyBadgeKind? {
        guard let result, result.engine != .appleVision else { return nil }
        return PrivacyBadgeKind.forOCREngine(result.engine, endpointURL: result.endpointURL)
    }

    /// Formats the single-row footer character count without any `ms` timing noise.
    /// Yields space first when an outbound privacy badge is present so the badge never collapses.
    static func characterCountLabel(
        selectedCount: Int,
        totalCount: Int,
        containerWidth: CGFloat,
        hasOutboundBadge: Bool = false
    ) -> String? {
        if hasOutboundBadge && containerWidth < outboundShowCountWidthThreshold {
            return nil
        }

        if selectedCount > 0 {
            let fractionThreshold = hasOutboundBadge
                ? outboundFractionCountWidthThreshold
                : localFractionCountWidthThreshold
            if containerWidth < fractionThreshold {
                return String(localized: "已选 \(selectedCount) 字")
            }
            return String(localized: "已选 \(selectedCount) / \(totalCount) 字")
        }
        if totalCount > 0 {
            return String(localized: "共 \(totalCount) 字")
        }
        return nil
    }

    static func showsCleanLineBreakTitle(
        containerWidth: CGFloat,
        hasOutboundBadge: Bool = false
    ) -> Bool {
        let threshold = hasOutboundBadge
            ? cleanLineBreakOutboundWidthThreshold
            : cleanLineBreakLocalWidthThreshold
        return containerWidth >= threshold
    }

    static func showsOriginalImageTitle(
        containerWidth: CGFloat,
        hasOutboundBadge: Bool = false
    ) -> Bool {
        _ = hasOutboundBadge
        return containerWidth >= iconOnlyPreviewWidthThreshold
    }

    static func usesStackedEmptyImageActions(containerWidth: CGFloat) -> Bool {
        containerWidth < emptyImageStackedButtonsThreshold
    }

    static let topActionStripHeight: CGFloat = 28

    /// Promoted high-frequency OCR special actions surfaced directly in the top action strip.
    static let promotedTopBarOCRActions: Set<OCRSpecialAction> = [
        .smartReflow,
        .extractReceipt,
    ]

    /// Remaining overflow OCR special actions shown inside the trailing「更多专项 ▾」menu
    /// (zero duplication with promoted top-bar actions).
    static func overflowOCRActions(from enabledActions: [OCRSpecialAction]) -> [OCRSpecialAction] {
        enabledActions.filter { !promotedTopBarOCRActions.contains($0) }
    }

    static func scopeBadgeTitle(hasSelection: Bool) -> String {
        hasSelection ? String(localized: "作用于选中文本") : String(localized: "作用于全文")
    }

    static func scopeBadgeSystemImage(hasSelection: Bool) -> String {
        hasSelection ? "selection.pin.in.out" : "doc.text"
    }

    static func primaryCopyTitle(hasSelection: Bool) -> String {
        hasSelection ? String(localized: "复制选区") : String(localized: "复制")
    }

    static func primaryCopyTooltip(hasSelection: Bool) -> String {
        hasSelection ? String(localized: "复制选区 (⌘C)") : String(localized: "复制全部 (⌘⇧C)")
    }

    /// Resolves a live in-window anchor view for `NSPopover.show`, preventing AppKit crashes on detached views.
    @MainActor
    static func resolvePopoverAnchor(preferred: NSView?, fallback: NSView?) -> NSView? {
        if let preferred, preferred.window != nil {
            return preferred
        }
        if let fallback, fallback.window != nil {
            return fallback
        }
        return nil
    }
}

/// Dedicated light-theme Pure OCR view (Phase 4.1 slim 3-layer layout):
/// - Layer 1: Top 30pt `ActionSlotBarView` (owned by `PopupView`, with `📷` recapture button)
/// - Layer 2: Editable white rounded OCR text card (or cobalt `emptyImageGuideContent` for pure images),
///            with sanitized `fallbackNotice` banner shown only on fallback
/// - Layer 3: Single-row lightweight footer (`[🖼 原图]` + conditional outbound `PrivacyBadgeView` |
///            character count + `[去换行]` + primary `[复制]`/`[复制选区]`), trailing inset clear of 24×24pt `ResizeGripView`
struct PureOCRView: View {
    let coordinator: TranslationCoordinator
    let containerWidth: CGFloat
    let onShowCopyToast: (String) -> Void

    @Environment(\.popupPanel) private var panel
    @Default(.popupFontSize) private var fontSize
    @Default(.popupFontName) private var fontName
    @Default(.popupToolbarConfig) private var toolbarConfig

    @State private var previewAnchorView: NSView?
    @State private var specialActionsAnchorView: NSView?

    init(
        coordinator: TranslationCoordinator,
        containerWidth: CGFloat = CGFloat(Defaults[.popupDefaultWidth]),
        onShowCopyToast: @escaping (String) -> Void
    ) {
        self.coordinator = coordinator
        self.containerWidth = containerWidth
        self.onShowCopyToast = onShowCopyToast
    }

    private var selectedTextTrimmed: String {
        coordinator.pureOCRSelectedText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var hasSelection: Bool {
        !selectedTextTrimmed.isEmpty
    }

    private var selectedCount: Int {
        selectedTextTrimmed.count
    }

    private var displayText: String {
        coordinator.pureOCRDisplayText
    }

    private var totalCount: Int {
        displayText.trimmingCharacters(in: .whitespacesAndNewlines).count
    }

    private var isEmptyImageOnlyState: Bool {
        coordinator.capturedScreenshot != nil
            && displayText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var outboundPrivacyBadgeKind: PrivacyBadgeKind? {
        PureOCRDisplayPolicy.outboundPrivacyBadgeKind(for: coordinator.ocrResult)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let fallbackNotice = coordinator.ocrResult?.fallbackNotice, !fallbackNotice.isEmpty {
                HStack(spacing: 5) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 10))
                    Text(fallbackNotice)
                        .font(.system(size: 10.5))
                        .lineLimit(2)
                }
                .foregroundStyle(LightThemeTokens.fallbackBannerText)
                .padding(.horizontal, 12)
                .padding(.vertical, 5)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(LightThemeTokens.fallbackBannerBackground)
            }

            if isEmptyImageOnlyState, let screenshot = coordinator.capturedScreenshot {
                emptyImageGuideContent(screenshot: screenshot)
            } else {
                if totalCount > 0 {
                    quickActionStrip
                        .padding(.top, 6)
                }

                // Layer 2: Editable OCR text area (white rounded card + selection observer)
                PureOCRTextEditorView(
                    text: Binding(
                        get: { coordinator.pureOCRDisplayText },
                        set: { coordinator.updatePureOCRText($0) }
                    ),
                    font: NSFont.popup(name: fontName, size: CGFloat(fontSize)),
                    onSelectionChange: { selected in
                        coordinator.pureOCRSelectedText = selected
                    },
                    onNativeSelectionCopied: { count in
                        onShowCopyToast(String(localized: "已复制选区 (\(count)字)"))
                    }
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(6)
                .lightCardSurface(cornerRadius: 8)
                .padding(.horizontal, 12)
                .padding(.top, totalCount > 0 ? 4 : 8)
                .padding(.bottom, 4)

                // Layer 3: Single-row lightweight footer bar
                lightweightFooterBar
            }
        }
    }

    // MARK: - Top High-Frequency Action Strip (Scope Badge + 5 Direct Actions + Trailing Overflow)

    private var overflowOCRActions: [OCRSpecialAction] {
        PureOCRDisplayPolicy.overflowOCRActions(from: toolbarConfig.enabledOCRActions)
    }

    private var quickActionStrip: some View {
        let scopeTarget = hasSelection ? String(localized: "选中文本") : String(localized: "全文")
        let remainingSpecialActions = overflowOCRActions

        return HStack(spacing: 6) {
            scopeBadgeView

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 5) {
                    quickActionPill(
                        title: String(localized: "纯复制"),
                        systemImage: "doc.on.doc",
                        tooltip: hasSelection
                            ? String(localized: "复制当前选中文本")
                            : String(localized: "复制 OCR 全文"),
                        identifier: PureOCRViewIdentifier.quickCopyButton
                    ) {
                        if hasSelection {
                            if coordinator.copyActiveResult(preferSelection: true, cleanLineBreaks: false) != nil {
                                onShowCopyToast(String(localized: "已复制选区 (\(selectedCount)字)"))
                            }
                        } else {
                            if coordinator.copyActiveResult(preferSelection: false, cleanLineBreaks: false) != nil {
                                onShowCopyToast(String(localized: "已复制全部 (\(totalCount)字)"))
                            }
                        }
                    }

                    quickActionPill(
                        title: String(localized: "智能转写"),
                        systemImage: "text.alignleft",
                        tooltip: String(localized: "对\(scopeTarget)清理断行并保留段落结构"),
                        identifier: PureOCRViewIdentifier.quickSmartReflowButton
                    ) {
                        coordinator.triggerOCRSpecialAction(.smartReflow)
                    }

                    quickActionPill(
                        title: String(localized: "提取关键信息"),
                        systemImage: "doc.text.magnifyingglass",
                        tooltip: String(localized: "从\(scopeTarget)抽取结论、时间、人物、链接、金额单号与错误要点"),
                        identifier: PureOCRViewIdentifier.quickExtractKeyInfoButton
                    ) {
                        coordinator.triggerOCRSpecialAction(.extractReceipt)
                    }

                    quickActionPill(
                        title: String(localized: "翻译"),
                        systemImage: "character.bubble",
                        tooltip: String(localized: "翻译\(scopeTarget)"),
                        identifier: PureOCRViewIdentifier.quickTranslateButton
                    ) {
                        coordinator.handoffFromPureOCR(to: .translate)
                    }

                    if coordinator.capturedScreenshot != nil {
                        quickActionPill(
                            title: String(localized: "看图直识"),
                            systemImage: "eye",
                            tooltip: String(localized: "忽略 OCR 误差，直接将截图原图交给视觉模型分析"),
                            identifier: PureOCRViewIdentifier.quickVLMDirectButton
                        ) {
                            coordinator.handoffFromPureOCR(to: .ask, forceVLMDirect: true)
                        }
                    }

                    if !remainingSpecialActions.isEmpty {
                        Button {
                            showSpecialActionsPopover(actions: remainingSpecialActions)
                        } label: {
                            HStack(spacing: 3.5) {
                                Image(systemName: "sparkles")
                                    .font(.system(size: 10.5, weight: .medium))
                                Text(String(localized: "更多专项"))
                                    .font(.system(size: 11, weight: .medium))
                                    .lineLimit(1)
                                    .fixedSize(horizontal: true, vertical: false)
                                Image(systemName: "chevron.down")
                                    .font(.system(size: 8, weight: .semibold))
                            }
                            .foregroundStyle(LightThemeTokens.textSecondary)
                            .padding(.horizontal, 7)
                            .frame(height: 22)
                            .background(LightThemeTokens.cardBackground, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .strokeBorder(LightThemeTokens.cardBorder, lineWidth: 1)
                            )
                            .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                        }
                        .buttonStyle(.plain)
                        .help(String(localized: "更多 OCR 专项：表格→Markdown / 公式→LaTeX / 代码还原"))
                        .accessibilityIdentifier(PureOCRViewIdentifier.quickSpecialActionsButton)
                        .background {
                            PopoverAnchorRepresentable { view in
                                specialActionsAnchorView = view
                            }
                            .allowsHitTesting(false)
                        }
                        .background { InteractiveMarker(identifier: PureOCRViewIdentifier.quickSpecialActionsButton) }
                    }
                }
                .padding(.vertical, 2)
            }
            .frame(maxWidth: .infinity)
        }
        .padding(.horizontal, 12)
        .frame(maxWidth: .infinity)
        .frame(height: PureOCRDisplayPolicy.topActionStripHeight)
        .focusEffectDisabled()
        .accessibilityIdentifier(PureOCRViewIdentifier.quickActionStrip)
        .background {
            LayoutFrameProbe(identifier: PureOCRViewIdentifier.quickActionStrip)
                .allowsHitTesting(false)
        }
    }

    private var scopeBadgeView: some View {
        HStack(spacing: 3.5) {
            Image(systemName: PureOCRDisplayPolicy.scopeBadgeSystemImage(hasSelection: hasSelection))
                .font(.system(size: 10, weight: .semibold))
            Text(PureOCRDisplayPolicy.scopeBadgeTitle(hasSelection: hasSelection))
                .font(.system(size: 10.5, weight: .semibold))
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
        }
        .foregroundStyle(hasSelection ? LightThemeTokens.activePillText : LightThemeTokens.textSecondary)
        .padding(.horizontal, 7)
        .frame(height: 22)
        .background(
            hasSelection ? LightThemeTokens.activePillBackground : LightThemeTokens.subtleSurface,
            in: Capsule()
        )
        .overlay(
            Capsule()
                .strokeBorder(
                    hasSelection ? LightThemeTokens.activePillBorder : LightThemeTokens.cardBorder,
                    lineWidth: 1
                )
        )
        .accessibilityIdentifier(PureOCRViewIdentifier.scopeBadge)
        .background {
            LayoutFrameProbe(identifier: PureOCRViewIdentifier.scopeBadge)
                .allowsHitTesting(false)
        }
        .layoutPriority(3)
    }

    private func quickActionPill(
        title: String,
        systemImage: String,
        tooltip: String,
        identifier: String? = nil,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 3.5) {
                Image(systemName: systemImage)
                    .font(.system(size: 10.5, weight: .medium))
                Text(title)
                    .font(.system(size: 11, weight: .medium))
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
            }
            .foregroundStyle(LightThemeTokens.textSecondary)
            .padding(.horizontal, 7)
            .frame(height: 22)
            .background(LightThemeTokens.cardBackground, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(LightThemeTokens.cardBorder, lineWidth: 1)
            )
            .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .buttonStyle(.plain)
        .help(tooltip)
        .accessibilityIdentifier(identifier ?? "")
        .background { InteractiveMarker(identifier: identifier) }
    }

    private func showSpecialActionsPopover(actions: [OCRSpecialAction]) {
        guard !actions.isEmpty,
              let anchor = PureOCRDisplayPolicy.resolvePopoverAnchor(
                  preferred: specialActionsAnchorView,
                  fallback: panel?.contentView
              )
        else { return }

        let popover = NSPopover()
        popover.behavior = .applicationDefined
        popover.animates = false
        LightThemeTokens.applySystemAppearance(to: popover)

        let coordinatorRef = coordinator
        let content = OCRSpecialActionsPopoverView(actions: actions) { action in
            popover.close()
            coordinatorRef.triggerOCRSpecialAction(action)
        }
        let hosting = NSHostingController(rootView: content)
        let measured = hosting.sizeThatFits(in: CGSize(width: 264, height: 1_000))
        let size = NSSize(width: max(264, ceil(measured.width)), height: max(80, ceil(measured.height)))
        hosting.view.frame = NSRect(origin: .zero, size: size)
        popover.contentViewController = hosting
        popover.contentSize = size

        if let panel {
            panel.presentControlledPopover(popover, relativeTo: anchor.bounds, of: anchor, preferredEdge: .maxY)
        } else {
            popover.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .maxY)
        }
    }

    // MARK: - Single-Row Lightweight Footer Bar

    private var lightweightFooterBar: some View {
        let hasOutboundBadge = outboundPrivacyBadgeKind != nil
        let countLabel = PureOCRDisplayPolicy.characterCountLabel(
            selectedCount: selectedCount,
            totalCount: totalCount,
            containerWidth: containerWidth,
            hasOutboundBadge: hasOutboundBadge
        )
        let showCleanTitle = PureOCRDisplayPolicy.showsCleanLineBreakTitle(
            containerWidth: containerWidth,
            hasOutboundBadge: hasOutboundBadge
        )
        let showImageTitle = PureOCRDisplayPolicy.showsOriginalImageTitle(
            containerWidth: containerWidth,
            hasOutboundBadge: hasOutboundBadge
        )
        let barSpacing: CGFloat = containerWidth < 320 ? 4 : 5

        return HStack(spacing: barSpacing) {
            if let screenshot = coordinator.capturedScreenshot {
                Button {
                    showOriginalImagePopover(screenshot: screenshot)
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: "photo")
                            .font(.system(size: 10.5, weight: .medium))
                        if showImageTitle {
                            Text("原图")
                                .font(.system(size: 11, weight: .medium))
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                        }
                    }
                    .foregroundStyle(LightThemeTokens.textSecondary)
                    .padding(.horizontal, showImageTitle ? 7 : 5.5)
                    .frame(height: 22)
                    .background(LightThemeTokens.cardBackground, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .strokeBorder(LightThemeTokens.cardBorder, lineWidth: 1)
                    )
                    .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                }
                .buttonStyle(.plain)
                .help(String(localized: "预览完整原图（按 Esc 优先关闭预览）"))
                .accessibilityIdentifier(PureOCRViewIdentifier.originalImageButton)
                .background {
                    PopoverAnchorRepresentable { view in
                        previewAnchorView = view
                    }
                    .allowsHitTesting(false)
                }
                .background { InteractiveMarker(identifier: PureOCRViewIdentifier.originalImageButton) }
                .layoutPriority(2)
            }

            if let badgeKind = outboundPrivacyBadgeKind {
                PrivacyBadgeView(kind: badgeKind, compact: true)
                    .accessibilityIdentifier(PureOCRViewIdentifier.outboundPrivacyBadge)
                    .background {
                        LayoutFrameProbe(identifier: PureOCRViewIdentifier.outboundPrivacyBadge)
                            .allowsHitTesting(false)
                    }
                    .layoutPriority(3)
            }

            Spacer(minLength: 2)

            if let countLabel {
                let metrics = hasSelection
                    ? LocalTextMetrics.analyze(coordinator.pureOCRSelectedText)
                    : (displayText == coordinator.sourceText ? coordinator.sourceMetrics : LocalTextMetrics.analyze(displayText))
                if hasSelection {
                    Text(countLabel)
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(LightThemeTokens.activePillText)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(LightThemeTokens.activePillBackground, in: Capsule())
                        .help(metrics.detailedTooltip)
                        .layoutPriority(1)
                } else {
                    let displayLabel = (!hasOutboundBadge && containerWidth >= 460 && metrics.estimatedTokens > 0)
                        ? "\(countLabel) · ~\(metrics.estimatedTokens) tok"
                        : countLabel
                    Text(displayLabel)
                        .font(.system(size: 11.5))
                        .foregroundStyle(LightThemeTokens.textTertiary)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .help(metrics.detailedTooltip)
                        .layoutPriority(1)
                }
            }

            // Secondary action: clean line breaks copy (prioritizes selection)
            Button {
                if coordinator.copyActiveResult(preferSelection: true, cleanLineBreaks: true) != nil {
                    onShowCopyToast(String(localized: "已去换行复制"))
                }
            } label: {
                HStack(spacing: 3) {
                    Image(systemName: "text.alignleft")
                        .font(.system(size: 10.5, weight: .medium))
                    if showCleanTitle {
                        Text("去换行")
                            .font(.system(size: 11, weight: .medium))
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                }
                .foregroundStyle(totalCount > 0 ? LightThemeTokens.textPrimary : LightThemeTokens.textTertiary)
                .padding(.horizontal, showCleanTitle ? 7 : 5.5)
                .frame(height: 22)
                .background(LightThemeTokens.cardBackground, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .strokeBorder(LightThemeTokens.cardBorder, lineWidth: 1)
                )
                .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            }
            .buttonStyle(.plain)
            .disabled(totalCount == 0)
            .help(String(localized: "去换行复制 (⌘⇧N)"))
            .accessibilityIdentifier(PureOCRViewIdentifier.cleanLineBreakButton)
            .background { InteractiveMarker(identifier: PureOCRViewIdentifier.cleanLineBreakButton) }
            .layoutPriority(2)

            // Primary action: copy all or copy selection
            Button {
                if hasSelection {
                    if coordinator.copyActiveResult(preferSelection: true, cleanLineBreaks: false) != nil {
                        onShowCopyToast(String(localized: "已复制选区 (\(selectedCount)字)"))
                    }
                } else {
                    if coordinator.copyActiveResult(preferSelection: false, cleanLineBreaks: false) != nil {
                        onShowCopyToast(String(localized: "已复制全部 (\(totalCount)字)"))
                    }
                }
            } label: {
                HStack(spacing: 3.5) {
                    Image(systemName: "doc.on.doc.fill")
                        .font(.system(size: 10, weight: .semibold))
                    Text(PureOCRDisplayPolicy.primaryCopyTitle(hasSelection: hasSelection))
                        .font(.system(size: 11, weight: .semibold))
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                }
                .foregroundStyle(Color.white)
                .padding(.horizontal, 8)
                .frame(height: 22)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(totalCount > 0 ? LightThemeTokens.pinnedAccent : LightThemeTokens.textTertiary)
                )
                .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            }
            .buttonStyle(.plain)
            .disabled(totalCount == 0)
            .help(PureOCRDisplayPolicy.primaryCopyTooltip(hasSelection: hasSelection))
            .accessibilityIdentifier(PureOCRViewIdentifier.primaryCopyButton)
            .background { InteractiveMarker(identifier: PureOCRViewIdentifier.primaryCopyButton) }
            .layoutPriority(3)
        }
        .padding(.leading, PureOCRDisplayPolicy.footerLeadingInset)
        .padding(.trailing, PureOCRDisplayPolicy.footerTrailingInset)
        .frame(height: PureOCRDisplayPolicy.footerHeight)
        .focusEffectDisabled()
        .accessibilityIdentifier(PureOCRViewIdentifier.footerBar)
        .background {
            LayoutFrameProbe(identifier: PureOCRViewIdentifier.footerBar)
                .allowsHitTesting(false)
        }
    }

    // MARK: - Empty-Text OCR_IMAGE_ONLY Light Cobalt Guide Card

    private func emptyImageGuideContent(screenshot: CapturedScreenshot) -> some View {
        let usesStackedActions = PureOCRDisplayPolicy.usesStackedEmptyImageActions(containerWidth: containerWidth)

        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                if let nsImage = screenshot.makeNSImage() {
                    Image(nsImage: nsImage)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .frame(width: 64, height: 44)
                        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .strokeBorder(LightThemeTokens.emptyImageGuideBorder, lineWidth: 1)
                        )
                }

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text("未识别到文字")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(LightThemeTokens.emptyImageGuideText)
                            .lineLimit(1)
                        if let badgeKind = outboundPrivacyBadgeKind {
                            PrivacyBadgeView(kind: badgeKind, compact: true)
                                .background {
                                    LayoutFrameProbe(identifier: PureOCRViewIdentifier.outboundPrivacyBadge)
                                        .allowsHitTesting(false)
                                }
                        }
                    }
                    Text("这张截图可能是图表、示意图或纯图片，可直接交给视觉模型直识分析。")
                        .font(.system(size: 11.5))
                        .foregroundStyle(LightThemeTokens.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            if usesStackedActions {
                VStack(alignment: .leading, spacing: 8) {
                    emptyImageVLMButton
                    HStack(spacing: 8) {
                        emptyImagePreviewButton(screenshot: screenshot)
                        emptyImageCopyButton
                    }
                }
            } else {
                HStack(spacing: 8) {
                    emptyImageVLMButton
                    emptyImagePreviewButton(screenshot: screenshot)
                    emptyImageCopyButton
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(LightThemeTokens.emptyImageGuideBackground)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(LightThemeTokens.emptyImageGuideBorder, lineWidth: 1)
        )
        .padding(12)
        .frame(maxHeight: .infinity, alignment: .top)
        .accessibilityIdentifier(PureOCRViewIdentifier.emptyImageGuideCard)
    }

    private var emptyImageVLMButton: some View {
        Button {
            coordinator.handoffFromPureOCR(to: .ask, forceVLMDirect: true)
        } label: {
            Label("VLM 直识原图", systemImage: "eye.fill")
                .font(.system(size: 12, weight: .semibold))
                .lineLimit(1)
        }
        .buttonStyle(.borderedProminent)
        .tint(LightThemeTokens.pinnedAccent)
        .controlSize(.regular)
    }

    private func emptyImagePreviewButton(screenshot: CapturedScreenshot) -> some View {
        Button {
            showOriginalImagePopover(screenshot: screenshot)
        } label: {
            Label("看原图", systemImage: "magnifyingglass")
                .font(.system(size: 11.5, weight: .medium))
                .lineLimit(1)
        }
        .buttonStyle(.bordered)
        .controlSize(.regular)
        .background {
            PopoverAnchorRepresentable { view in
                previewAnchorView = view
            }
            .allowsHitTesting(false)
        }
    }

    private var emptyImageCopyButton: some View {
        Button {
            if coordinator.copyScreenshotToPasteboard() {
                onShowCopyToast(String(localized: "已复制图片"))
            }
        } label: {
            Label("复制图", systemImage: "photo.on.rectangle")
                .font(.system(size: 11.5, weight: .medium))
                .lineLimit(1)
        }
        .buttonStyle(.bordered)
        .controlSize(.regular)
    }

    // MARK: - Light `.aqua` Controlled Original Image NSPopover

    private func showOriginalImagePopover(screenshot: CapturedScreenshot) {
        guard let nsImage = screenshot.makeNSImage(),
              let anchor = PureOCRDisplayPolicy.resolvePopoverAnchor(
                  preferred: previewAnchorView,
                  fallback: panel?.contentView
              )
        else { return }

        let popover = NSPopover()
        popover.behavior = .applicationDefined
        popover.animates = true
        LightThemeTokens.applyLightAppearance(to: popover)

        let maxSide: CGFloat = 420
        let aspect = nsImage.size.height > 0 ? nsImage.size.width / nsImage.size.height : 1.5
        let previewWidth: CGFloat
        let previewHeight: CGFloat
        if aspect >= 1 {
            previewWidth = min(maxSide, max(240, nsImage.size.width))
            previewHeight = min(maxSide, max(140, previewWidth / aspect))
        } else {
            previewHeight = min(maxSide, max(200, nsImage.size.height))
            previewWidth = min(maxSide, max(240, previewHeight * aspect))
        }

        let coordinatorRef = coordinator
        let showToast = onShowCopyToast
        let previewContent = VStack(spacing: 8) {
            Image(nsImage: nsImage)
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(maxWidth: previewWidth, maxHeight: previewHeight)
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))

            HStack(spacing: 8) {
                Text(screenshot.dimensionsLabel)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(LightThemeTokens.textSecondary)
                    .lineLimit(1)

                Spacer(minLength: 4)

                Button {
                    if coordinatorRef.copyScreenshotToPasteboard() {
                        showToast(String(localized: "已复制图片"))
                    }
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: "photo.on.rectangle")
                            .font(.system(size: 10, weight: .medium))
                        Text("复制图")
                            .font(.system(size: 10.5, weight: .medium))
                            .lineLimit(1)
                    }
                    .foregroundStyle(LightThemeTokens.textPrimary)
                    .padding(.horizontal, 6.5)
                    .padding(.vertical, 2.5)
                    .background(LightThemeTokens.subtleSurface, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .strokeBorder(LightThemeTokens.cardBorder, lineWidth: 1)
                    )
                }
                .buttonStyle(.plain)
                .focusEffectDisabled()
                .help(String(localized: "复制截图到剪贴板"))

                Text("Esc 关闭预览")
                    .font(.system(size: 10.5))
                    .foregroundStyle(LightThemeTokens.textTertiary)
                    .lineLimit(1)
            }
        }
        .padding(10)
        .background(LightThemeTokens.cardBackground)

        let hostingController = NSHostingController(rootView: previewContent)
        hostingController.view.frame = NSRect(x: 0, y: 0, width: previewWidth + 20, height: previewHeight + 48)
        popover.contentViewController = hostingController
        popover.contentSize = hostingController.view.frame.size

        if let panel {
            panel.presentControlledPopover(
                popover,
                relativeTo: anchor.bounds,
                of: anchor,
                preferredEdge: .maxX
            )
        } else {
            popover.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .maxX)
        }
    }
}

// MARK: - Anchor & Geometry Probe Helpers

private struct PopoverAnchorRepresentable: NSViewRepresentable {
    let onReady: (NSView) -> Void

    func makeNSView(context: Context) -> NSView {
        let view = NSView(frame: .zero)
        Task { @MainActor in
            onReady(view)
        }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {}
}

private final class NonHitTestingProbeView: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

private struct LayoutFrameProbe: NSViewRepresentable {
    let identifier: String

    func makeNSView(context: Context) -> NonHitTestingProbeView {
        let view = NonHitTestingProbeView(frame: .zero)
        view.identifier = NSUserInterfaceItemIdentifier(identifier)
        return view
    }

    func updateNSView(_ nsView: NonHitTestingProbeView, context: Context) {
        nsView.identifier = NSUserInterfaceItemIdentifier(identifier)
    }
}

// MARK: - Editable Pure OCR NSTextView with Selection Tracking

private struct PureOCRTextEditorView: NSViewRepresentable {
    @Binding var text: String
    let font: NSFont
    let onSelectionChange: (String) -> Void
    let onNativeSelectionCopied: (Int) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSScrollView()
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        ThinOverlayScroller.configure(scrollView, bottomInset: 4)

        let textView = PureOCRNSTextView()
        textView.identifier = NSUserInterfaceItemIdentifier(PopupPanelViewIdentifier.pureOCRTextView)
        textView.isEditable = true
        textView.isSelectable = true
        textView.isRichText = false
        textView.importsGraphics = false
        textView.allowsUndo = true
        textView.usesFindBar = true
        textView.drawsBackground = false
        textView.font = font
        textView.textColor = LightThemeTokens.textPrimaryNSColor
        textView.insertionPointColor = NSColor(red: 37.0 / 255.0, green: 99.0 / 255.0, blue: 235.0 / 255.0, alpha: 1.0)
        textView.textContainerInset = NSSize(width: 4, height: 4)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true
        textView.string = text
        textView.delegate = context.coordinator
        textView.onNativeSelectionCopied = onNativeSelectionCopied

        scrollView.documentView = textView
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        context.coordinator.parent = self
        guard let textView = scrollView.documentView as? PureOCRNSTextView else { return }
        textView.onNativeSelectionCopied = onNativeSelectionCopied
        if textView.font != font {
            textView.font = font
        }
        if textView.string != text {
            let previousSelection = textView.selectedRange()
            textView.string = text
            let maxLoc = (text as NSString).length
            let clampedLoc = min(previousSelection.location, maxLoc)
            let clampedLen = min(previousSelection.length, max(0, maxLoc - clampedLoc))
            textView.setSelectedRange(NSRange(location: clampedLoc, length: clampedLen))
        }
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: PureOCRTextEditorView

        init(_ parent: PureOCRTextEditorView) {
            self.parent = parent
        }

        func textDidChange(_ notification: Notification) {
            guard let textView = notification.object as? NSTextView else { return }
            let newValue = textView.string
            if parent.text != newValue {
                parent.text = newValue
            }
            reportSelection(from: textView)
        }

        func textViewDidChangeSelection(_ notification: Notification) {
            guard let textView = notification.object as? NSTextView else { return }
            reportSelection(from: textView)
        }

        private func reportSelection(from textView: NSTextView) {
            let range = textView.selectedRange()
            guard range.length > 0 else {
                parent.onSelectionChange("")
                return
            }
            let nsString = textView.string as NSString
            guard range.location + range.length <= nsString.length else {
                parent.onSelectionChange("")
                return
            }
            parent.onSelectionChange(nsString.substring(with: range))
        }
    }
}

private final class PureOCRNSTextView: NSTextView {
    var onNativeSelectionCopied: ((Int) -> Void)?

    override var mouseDownCanMoveWindow: Bool { false }

    override func copy(_ sender: Any?) {
        let range = selectedRange()
        super.copy(sender)
        if range.length > 0 {
            onNativeSelectionCopied?(range.length)
        }
    }
}
