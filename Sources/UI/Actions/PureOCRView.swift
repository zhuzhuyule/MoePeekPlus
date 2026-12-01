import AppKit
import Defaults
import SwiftUI

/// Dedicated Pure OCR light popup view (Phase 1 P1-4):
/// - Phase 1 local badge `🔒 Vision 本地` + duration
/// - Collapsible `48×32pt` thumbnail bar + `[🔍 看原图]` light `.aqua` NSPopover + `[📋 复制图]`
/// - Editable `NSTextView` with selection tracking (`已选 N 字`, `InteractiveMarker`)
/// - 3 copy actions (`复制选区 ⌘C` / `复制全部 ⌘⇧C` / `去换行复制 ⌘⇧N`)
/// - Bottom handoff (`[🌐 转翻译]` `[💡 转解释]` `[💬 转询问]`) prioritizing selection & keeping screenshot in memory
/// - Empty-text `OCR_IMAGE_ONLY` light cobalt guide card (`#EFF6FF`/`#BFDBFE`/`#1E40AF`) with `64×44pt` thumb & `👁 VLM 直识原图` CTA
struct PureOCRView: View {
    let coordinator: TranslationCoordinator
    let onShowCopyToast: (String) -> Void
    let onRecaptureOCR: () -> Void

    @Environment(\.popupPanel) private var panel
    @Default(.popupFontSize) private var fontSize
    @Default(.popupFontName) private var fontName

    @State private var isThumbnailCollapsed = false
    @State private var previewAnchorView: NSView?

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

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            statusHeaderBar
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
            Divider()
                .padding(.horizontal, 12)

            if isEmptyImageOnlyState, let screenshot = coordinator.capturedScreenshot {
                emptyImageGuideContent(screenshot: screenshot)
            } else {
                if let screenshot = coordinator.capturedScreenshot {
                    thumbnailMetadataBar(screenshot: screenshot)
                    Divider()
                        .padding(.horizontal, 12)
                }

                // Editable OCR text area (white card + selection observer)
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
                .padding(.bottom, 6)

                // Copy bar (3 copy buttons + live selection count)
                copyActionsBar
                    .padding(.horizontal, 12)
                    .padding(.bottom, 6)

                Divider()
                    .padding(.horizontal, 12)

                // Bottom handoff bar
                handoffBar
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
            }
        }
        .background(alignment: .topTrailing) {
            PopoverAnchorRepresentable { view in
                previewAnchorView = view
            }
            .frame(width: 1, height: 1)
            .allowsHitTesting(false)
        }
    }

    // MARK: - Top Status Header (`🔒 Vision 本地`)

    private var statusHeaderBar: some View {
        HStack(spacing: 6) {
            PrivacyBadgeView(
                kind: PrivacyBadgeKind.forOCREngine(
                    coordinator.ocrResult?.engine ?? .appleVision,
                    endpointURL: coordinator.ocrResult?.endpointURL
                )
            )

            if let ocr = coordinator.ocrResult {
                Text("\(ocr.durationMs)ms")
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(LightThemeTokens.textTertiary)
            }

            if hasSelection {
                Text("已选 \(selectedCount) 字")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(LightThemeTokens.activePillText)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1.5)
                    .background(LightThemeTokens.activePillBackground, in: Capsule())
            } else if totalCount > 0 {
                Text("共 \(totalCount) 字")
                    .font(.system(size: 10.5))
                    .foregroundStyle(LightThemeTokens.textSecondary)
            }

            Spacer(minLength: 0)

            Button {
                onRecaptureOCR()
            } label: {
                HStack(spacing: 3) {
                    Image(systemName: "text.viewfinder")
                        .font(.system(size: 10.5, weight: .medium))
                    Text("重新截图")
                        .font(.system(size: 11, weight: .medium))
                }
                .foregroundStyle(LightThemeTokens.textSecondary)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(String(localized: "重新截屏识别 (⌥S)"))
            .background { InteractiveMarker() }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
    }

    // MARK: - Collapsible Thumbnail & Metadata Bar

    private func thumbnailMetadataBar(screenshot: CapturedScreenshot) -> some View {
        HStack(spacing: 8) {
            Button {
                withAnimation(.easeInOut(duration: 0.15)) {
                    isThumbnailCollapsed.toggle()
                }
            } label: {
                Image(systemName: isThumbnailCollapsed ? "chevron.right" : "chevron.down")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(LightThemeTokens.textTertiary)
                    .frame(width: 14, height: 14)
            }
            .buttonStyle(.plain)
            .background { InteractiveMarker() }

            if !isThumbnailCollapsed, let nsImage = screenshot.makeNSImage() {
                Image(nsImage: nsImage)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(width: 48, height: 32)
                    .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                            .strokeBorder(LightThemeTokens.cardBorder, lineWidth: 1)
                    )
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(screenshot.dimensionsLabel)
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .foregroundStyle(LightThemeTokens.textPrimary)
                if !isThumbnailCollapsed {
                    Text(
                        coordinator.ocrResult.map { "识别 \($0.characterCount) 字 · \($0.durationMs)ms" }
                            ?? "内存截图 · 关闭弹窗自动释放"
                    )
                    .font(.system(size: 10.5))
                    .foregroundStyle(LightThemeTokens.textSecondary)
                }
            }

            Spacer(minLength: 0)

            Button {
                showOriginalImagePopover(screenshot: screenshot)
            } label: {
                HStack(spacing: 3) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 10))
                    Text("看原图")
                        .font(.system(size: 11, weight: .medium))
                }
                .foregroundStyle(LightThemeTokens.textPrimary)
                .padding(.horizontal, 7)
                .padding(.vertical, 4)
                .background(LightThemeTokens.cardBackground, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .strokeBorder(LightThemeTokens.cardBorder, lineWidth: 1)
                )
            }
            .buttonStyle(.plain)
            .help(String(localized: "预览完整原图（按 Esc 优先关闭预览）"))
            .background { InteractiveMarker() }

            Button {
                if coordinator.copyScreenshotToPasteboard() {
                    onShowCopyToast(String(localized: "已复制图片"))
                }
            } label: {
                HStack(spacing: 3) {
                    Image(systemName: "photo.on.rectangle")
                        .font(.system(size: 10))
                    Text("复制图")
                        .font(.system(size: 11, weight: .medium))
                }
                .foregroundStyle(LightThemeTokens.textPrimary)
                .padding(.horizontal, 7)
                .padding(.vertical, 4)
                .background(LightThemeTokens.cardBackground, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .strokeBorder(LightThemeTokens.cardBorder, lineWidth: 1)
                )
            }
            .buttonStyle(.plain)
            .help(String(localized: "复制截图到剪贴板"))
            .background { InteractiveMarker() }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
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
                    Text("未识别到文字")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(LightThemeTokens.emptyImageGuideText)
                    Text("这张截图可能是图表、示意图或纯图片（\(screenshot.dimensionsLabel)），可直接交给视觉模型直识分析。")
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

    // MARK: - Copy Actions Bar (3 Buttons)

    private var copyActionsBar: some View {
        HStack(spacing: 6) {
            if hasSelection {
                primaryCopyButton(
                    title: "复制选区 ⌘C",
                    icon: "doc.on.doc.fill"
                ) {
                    if coordinator.copyActiveResult(preferSelection: true, cleanLineBreaks: false) != nil {
                        onShowCopyToast(String(localized: "已复制选区 (\(selectedCount)字)"))
                    }
                }
            }

            if hasSelection {
                secondaryCopyButton(title: "复制全部 ⌘⇧C", icon: "doc.on.doc") {
                    if coordinator.copyActiveResult(preferSelection: false, cleanLineBreaks: false) != nil {
                        onShowCopyToast(String(localized: "已复制全部 (\(totalCount)字)"))
                    }
                }
            } else {
                primaryCopyButton(title: "复制全部 ⌘⇧C", icon: "doc.on.doc.fill") {
                    if coordinator.copyActiveResult(preferSelection: false, cleanLineBreaks: false) != nil {
                        onShowCopyToast(String(localized: "已复制全部 (\(totalCount)字)"))
                    }
                }
            }

            secondaryCopyButton(title: "去换行复制 ⌘⇧N", icon: "text.alignleft") {
                if coordinator.copyActiveResult(preferSelection: true, cleanLineBreaks: true) != nil {
                    onShowCopyToast(String(localized: "已去换行复制"))
                }
            }

            Spacer(minLength: 0)
        }
    }

    private func primaryCopyButton(title: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: icon)
                    .font(.system(size: 10.5, weight: .semibold))
                Text(title)
                    .font(.system(size: 11, weight: .semibold))
                    .lineLimit(1)
            }
            .foregroundStyle(Color.white)
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(totalCount > 0 ? LightThemeTokens.pinnedAccent : LightThemeTokens.textTertiary)
            )
        }
        .buttonStyle(.plain)
        .disabled(totalCount == 0)
        .background { InteractiveMarker() }
    }

    private func secondaryCopyButton(title: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: icon)
                    .font(.system(size: 10.5, weight: .medium))
                Text(title)
                    .font(.system(size: 11, weight: .medium))
                    .lineLimit(1)
            }
            .foregroundStyle(totalCount > 0 ? LightThemeTokens.textPrimary : LightThemeTokens.textTertiary)
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(LightThemeTokens.cardBackground, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(LightThemeTokens.cardBorder, lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
        .disabled(totalCount == 0)
        .background { InteractiveMarker() }
    }

    // MARK: - Bottom Handoff Bar

    private var handoffBar: some View {
        HStack(spacing: 6) {
            Text(hasSelection ? "处理选区 (\(selectedCount)字)：" : "继续处理：")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(LightThemeTokens.textSecondary)
                .lineLimit(1)

            handoffButton(title: "转翻译", icon: "globe") {
                coordinator.handoffFromPureOCR(to: .translate)
            }
            handoffButton(title: "转解释", icon: "lightbulb") {
                coordinator.handoffFromPureOCR(to: .explain)
            }
            handoffButton(title: "转询问", icon: "bubble.left.and.text.bubble.right") {
                coordinator.handoffFromPureOCR(to: .ask)
            }

            Spacer(minLength: 0)
        }
    }

    private func handoffButton(title: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 3) {
                Image(systemName: icon)
                    .font(.system(size: 10.5, weight: .medium))
                Text(title)
                    .font(.system(size: 11, weight: .medium))
                    .lineLimit(1)
            }
            .foregroundStyle(LightThemeTokens.activePillText)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(LightThemeTokens.activePillBackground, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(LightThemeTokens.activePillBorder, lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
        .disabled(totalCount == 0 && coordinator.capturedScreenshot == nil)
        .background { InteractiveMarker() }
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
            previewWidth = min(maxSide, max(220, nsImage.size.width))
            previewHeight = min(maxSide, max(140, previewWidth / aspect))
        } else {
            previewHeight = min(maxSide, max(200, nsImage.size.height))
            previewWidth = min(maxSide, max(160, previewHeight * aspect))
        }

        let previewContent = VStack(spacing: 8) {
            Image(nsImage: nsImage)
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(maxWidth: previewWidth, maxHeight: previewHeight)
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))

            HStack {
                Text(screenshot.dimensionsLabel)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(LightThemeTokens.textSecondary)
                Spacer()
                Text("Esc 关闭预览")
                    .font(.system(size: 10.5))
                    .foregroundStyle(LightThemeTokens.textTertiary)
            }
        }
        .padding(10)
        .background(LightThemeTokens.cardBackground)
        .preferredColorScheme(.light)

        let hostingController = NSHostingController(rootView: previewContent)
        hostingController.view.frame = NSRect(x: 0, y: 0, width: previewWidth + 20, height: previewHeight + 44)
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
