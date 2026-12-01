import AppKit
import Defaults
import SwiftUI

/// Pure display helpers for the slim 3-layer `PureOCRView` so footer visibility,
/// privacy redlines, and compact-width copy affordances are deterministically unit-tested.
enum PureOCRDisplayPolicy: Sendable {
    static let compactFooterWidthThreshold: CGFloat = 360
    static let iconOnlyPreviewWidthThreshold: CGFloat = 320

    /// Default on-device `.appleVision` stays visually silent (zero badge noise).
    /// Any non-local / outbound OCR engine MUST surface an explicit privacy badge.
    static func outboundPrivacyBadgeKind(for result: OCRResult?) -> PrivacyBadgeKind? {
        guard let result, result.engine != .appleVision else { return nil }
        return PrivacyBadgeKind.forOCREngine(result.engine, endpointURL: result.endpointURL)
    }

    /// Formats the single-row footer character count without any `ms` timing noise.
    static func characterCountLabel(
        selectedCount: Int,
        totalCount: Int,
        containerWidth: CGFloat
    ) -> String? {
        if selectedCount > 0 {
            if containerWidth < compactFooterWidthThreshold {
                return String(localized: "已选 \(selectedCount) 字")
            }
            return String(localized: "已选 \(selectedCount) / \(totalCount) 字")
        }
        if totalCount > 0 {
            return String(localized: "共 \(totalCount) 字")
        }
        return nil
    }

    static func showsCleanLineBreakTitle(containerWidth: CGFloat) -> Bool {
        containerWidth >= compactFooterWidthThreshold
    }

    static func showsOriginalImageTitle(containerWidth: CGFloat) -> Bool {
        containerWidth >= iconOnlyPreviewWidthThreshold
    }

    static func primaryCopyTitle(hasSelection: Bool) -> String {
        hasSelection ? String(localized: "复制选区") : String(localized: "复制")
    }

    static func primaryCopyTooltip(hasSelection: Bool) -> String {
        hasSelection ? String(localized: "复制选区 (⌘C)") : String(localized: "复制全部 (⌘⇧C)")
    }
}

/// Dedicated light-theme Pure OCR view (Phase 4.1 slim 3-layer layout):
/// - Layer 1: Top 30pt `ActionSlotBarView` (owned by `PopupView`, with `📷` recapture button)
/// - Layer 2: Editable white rounded OCR text card (or cobalt `emptyImageGuideContent` for pure images),
///            with sanitized `fallbackNotice` banner shown only on fallback
/// - Layer 3: Single-row lightweight footer (`[🖼 原图]` + conditional outbound `PrivacyBadgeView` |
///            character count + `[去换行]` + primary `[复制]`/`[复制选区]`), trailing inset clear of `ResizeGripView`
struct PureOCRView: View {
    let coordinator: TranslationCoordinator
    let containerWidth: CGFloat
    let onShowCopyToast: (String) -> Void

    @Environment(\.popupPanel) private var panel
    @Default(.popupFontSize) private var fontSize
    @Default(.popupFontName) private var fontName

    @State private var previewAnchorView: NSView?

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

    private var totalCount: Int {
        coordinator.sourceText.trimmingCharacters(in: .whitespacesAndNewlines).count
    }

    private var isEmptyImageOnlyState: Bool {
        coordinator.capturedScreenshot != nil
            && coordinator.sourceText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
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
                // Layer 2: Editable OCR text area (white rounded card + selection observer)
                PureOCRTextEditorView(
                    text: Binding(
                        get: { coordinator.sourceText },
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
                .padding(.top, 8)
                .padding(.bottom, 4)

                // Layer 3: Single-row lightweight footer bar
                lightweightFooterBar
            }
        }
        .background(alignment: .bottomLeading) {
            PopoverAnchorRepresentable { view in
                previewAnchorView = view
            }
            .frame(width: 1, height: 1)
            .allowsHitTesting(false)
        }
    }

    // MARK: - Single-Row Lightweight Footer Bar

    private var lightweightFooterBar: some View {
        let countLabel = PureOCRDisplayPolicy.characterCountLabel(
            selectedCount: selectedCount,
            totalCount: totalCount,
            containerWidth: containerWidth
        )
        let showCleanTitle = PureOCRDisplayPolicy.showsCleanLineBreakTitle(containerWidth: containerWidth)
        let showImageTitle = PureOCRDisplayPolicy.showsOriginalImageTitle(containerWidth: containerWidth)

        return HStack(spacing: 6) {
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
                    .padding(.horizontal, showImageTitle ? 7 : 6)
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
                .background {
                    PopoverAnchorRepresentable { view in
                        previewAnchorView = view
                    }
                    .allowsHitTesting(false)
                }
                .background { InteractiveMarker() }
                .layoutPriority(2)
            }

            if let badgeKind = outboundPrivacyBadgeKind {
                PrivacyBadgeView(kind: badgeKind, compact: true)
                    .layoutPriority(0)
            }

            Spacer(minLength: 4)

            if let countLabel {
                if hasSelection {
                    Text(countLabel)
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(LightThemeTokens.activePillText)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(LightThemeTokens.activePillBackground, in: Capsule())
                        .layoutPriority(1)
                } else {
                    Text(countLabel)
                        .font(.system(size: 10.5))
                        .foregroundStyle(LightThemeTokens.textTertiary)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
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
                .padding(.horizontal, showCleanTitle ? 7 : 6)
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
            .background { InteractiveMarker() }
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
                .padding(.horizontal, 8.5)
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
            .background { InteractiveMarker() }
            .layoutPriority(3)
        }
        .padding(.leading, 12)
        .padding(.trailing, 18)
        .frame(height: 34)
    }

    // MARK: - Empty-Text OCR_IMAGE_ONLY Light Cobalt Guide Card

    private func emptyImageGuideContent(screenshot: CapturedScreenshot) -> some View {
        VStack(alignment: .leading, spacing: 10) {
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
                        if let badgeKind = outboundPrivacyBadgeKind {
                            PrivacyBadgeView(kind: badgeKind, compact: true)
                        }
                    }
                    Text("这张截图可能是图表、示意图或纯图片，可直接交给视觉模型直识分析。")
                        .font(.system(size: 11.5))
                        .foregroundStyle(LightThemeTokens.textSecondary)
                }
            }

            HStack(spacing: 8) {
                Button {
                    coordinator.handoffFromPureOCR(to: .ask, forceVLMDirect: true)
                } label: {
                    Label("VLM 直识原图", systemImage: "eye.fill")
                        .font(.system(size: 12, weight: .semibold))
                }
                .buttonStyle(.borderedProminent)
                .tint(LightThemeTokens.pinnedAccent)
                .controlSize(.regular)

                Button {
                    showOriginalImagePopover(screenshot: screenshot)
                } label: {
                    Label("看原图", systemImage: "magnifyingglass")
                        .font(.system(size: 11.5, weight: .medium))
                }
                .buttonStyle(.bordered)
                .controlSize(.regular)
                .background {
                    PopoverAnchorRepresentable { view in
                        previewAnchorView = view
                    }
                    .allowsHitTesting(false)
                }

                Button {
                    if coordinator.copyScreenshotToPasteboard() {
                        onShowCopyToast(String(localized: "已复制图片"))
                    }
                } label: {
                    Label("复制图", systemImage: "photo.on.rectangle")
                        .font(.system(size: 11.5, weight: .medium))
                }
                .buttonStyle(.bordered)
                .controlSize(.regular)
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
    }

    // MARK: - Light `.aqua` Original Image NSPopover

    private func showOriginalImagePopover(screenshot: CapturedScreenshot) {
        guard let nsImage = screenshot.makeNSImage(),
              let anchor = previewAnchorView ?? panel?.contentView
        else { return }

        panel?.dismissActivePopoverIfOpen()

        let popover = NSPopover()
        popover.behavior = .transient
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
                .help(String(localized: "复制截图到剪贴板"))

                Text("Esc 关闭预览")
                    .font(.system(size: 10.5))
                    .foregroundStyle(LightThemeTokens.textTertiary)
                    .lineLimit(1)
            }
        }
        .padding(10)
        .background(LightThemeTokens.cardBackground)
        .preferredColorScheme(.light)

        let hostingController = NSHostingController(rootView: previewContent)
        hostingController.view.frame = NSRect(x: 0, y: 0, width: previewWidth + 20, height: previewHeight + 48)
        popover.contentViewController = hostingController
        popover.contentSize = hostingController.view.frame.size

        panel?.activePopover = popover
        popover.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .maxX)
    }
}

// MARK: - Anchor Helper for NSPopover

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
        textView.textColor = NSColor(red: 15.0 / 255.0, green: 23.0 / 255.0, blue: 42.0 / 255.0, alpha: 1.0)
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
