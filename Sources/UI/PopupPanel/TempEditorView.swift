import AppKit
import Defaults
import SwiftUI

/// Lightweight plain-text scratchpad inside `PopupView` (zero disk persistence, zero history records).
/// Reuses `LightThemeTokens` and wraps native `NSTextView` to preserve `⌘Z`/`⇧⌘Z` undo/redo and IME `markedText`.
struct TempEditorView: View {
    @Binding var text: String
    let isPinned: Bool
    let onTogglePin: () -> Void
    let onCopyAndClose: () -> Void
    let onSendToTranslate: () -> Void
    let onExit: () -> Void
    var onShowToast: ((String) -> Void)?

    @Default(.popupFontSize) private var fontSize
    @Default(.popupFontName) private var fontName

    @State private var selectedRange = NSRange(location: 0, length: 0)
    @State private var isMonospaced = false
    @State private var pendingProgrammaticTransform: ProgrammaticTransformRequest?

    private struct ProgrammaticTransformRequest: Equatable {
        let id = UUID()
        let text: String
        let selectedRange: NSRange
    }

    private var metrics: LocalTextMetrics {
        LocalTextMetrics.analyze(text)
    }

    private var hasNonEmptyText: Bool {
        !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            headerBar
                .padding(.top, isPinned ? LightThemeTokens.pinnedAccentHeight : 0)

            Divider()

            transformToolbar

            Divider()

            TempEditorTextView(
                text: $text,
                selectedRange: $selectedRange,
                pendingTransform: $pendingProgrammaticTransform,
                fontSize: CGFloat(fontSize),
                fontName: fontName,
                isMonospaced: isMonospaced,
                onCopyAndClose: onCopyAndClose
            )
            .padding(8)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .lightCardSurface(cornerRadius: 8)
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background { InteractiveMarker() }

            Divider()

            footerActionBar
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Header

    private var headerBar: some View {
        HStack(spacing: 6) {
            Image(systemName: "square.and.pencil")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(LightThemeTokens.activePillText)

            Text(String(localized: "临时编辑"))
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(LightThemeTokens.textPrimary)

            Text(String(localized: "\(metrics.characterCount) 字 · \(metrics.lineCount) 行"))
                .font(.system(size: 10.5, design: .monospaced))
                .foregroundStyle(LightThemeTokens.textTertiary)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(LightThemeTokens.subtleSurface, in: Capsule())
                .overlay(
                    Capsule()
                        .strokeBorder(LightThemeTokens.cardBorder, lineWidth: 0.75)
                )

            Spacer(minLength: 4)

            Button {
                onTogglePin()
            } label: {
                Image(systemName: isPinned ? "pin.fill" : "pin")
                    .font(.system(size: 11))
                    .foregroundStyle(isPinned ? LightThemeTokens.pinnedAccent : LightThemeTokens.textSecondary)
                    .frame(width: 22, height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(String(localized: "固定窗口 (⌘P)"))
            .background { InteractiveMarker() }

            Button {
                onExit()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(LightThemeTokens.textSecondary)
                    .frame(width: 22, height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(String(localized: "退出编辑 (Esc)"))
            .background { InteractiveMarker() }
        }
        .padding(.horizontal, 12)
        .frame(height: 32)
    }

    // MARK: - Compact Single-Row Transform Toolbar

    private var transformToolbar: some View {
        HStack(spacing: 6) {
            toolbarChip(
                icon: "list.number",
                label: String(localized: "1. 2. 3."),
                help: String(localized: "为选区或全文非空行添加/剥离数字编号")
            ) {
                applyTransform(
                    TempEditorTransformEngine.toggleNumberedList(in: text, selectedRange: selectedRange),
                    addedToast: nil,
                    removedToast: nil
                )
            }

            toolbarChip(
                icon: "chevron.left.forwardslash.chevron.right",
                label: String(localized: "代码块"),
                help: String(localized: "本地识别语言并包裹/剥离 Markdown 代码块")
            ) {
                let res = TempEditorTransformEngine.toggleCodeBlock(in: text, selectedRange: selectedRange)
                let addedMsg = res.detectedLanguage.map { String(localized: "已包裹 \($0) 代码块") }
                applyTransform(res, addedToast: addedMsg, removedToast: nil)
            }

            toolbarChip(
                icon: "list.bullet",
                label: String(localized: "列表"),
                help: String(localized: "添加/剥离无序列表前缀 (- )")
            ) {
                applyTransform(
                    TempEditorTransformEngine.toggleBulletList(in: text, selectedRange: selectedRange),
                    addedToast: nil,
                    removedToast: nil
                )
            }

            toolbarChip(
                icon: "text.alignleft",
                label: String(localized: "整理"),
                help: String(localized: "去除多余空行、多余换行与首尾冗余空白")
            ) {
                applyTransform(
                    TempEditorTransformEngine.cleanupWhitespace(in: text, selectedRange: selectedRange),
                    addedToast: nil,
                    removedToast: nil
                )
            }

            Spacer(minLength: 4)

            Button {
                isMonospaced.toggle()
            } label: {
                HStack(spacing: 3) {
                    Image(systemName: "textformat.abc")
                        .font(.system(size: 10.5, weight: .medium))
                    Text(String(localized: "等宽"))
                        .font(.system(size: 11, weight: isMonospaced ? .semibold : .medium))
                }
                .foregroundStyle(isMonospaced ? LightThemeTokens.activePillText : LightThemeTokens.textSecondary)
                .padding(.horizontal, 7)
                .padding(.vertical, 3.5)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(isMonospaced ? LightThemeTokens.activePillBackground : LightThemeTokens.cardBackground)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .strokeBorder(isMonospaced ? LightThemeTokens.activePillBorder : LightThemeTokens.cardBorder, lineWidth: 1)
                )
            }
            .buttonStyle(.plain)
            .help(String(localized: "切换等宽字体"))
            .background { InteractiveMarker() }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(LightThemeTokens.subtleSurface)
    }

    private func toolbarChip(icon: String, label: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: icon)
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(LightThemeTokens.activePillText)
                Text(label)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(LightThemeTokens.textPrimary)
            }
            .padding(.horizontal, 7.5)
            .padding(.vertical, 3.5)
            .background(LightThemeTokens.cardBackground, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(LightThemeTokens.cardBorder, lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
        .disabled(!hasNonEmptyText)
        .opacity(hasNonEmptyText ? 1 : 0.48)
        .help(help)
        .background { InteractiveMarker() }
    }

    private func applyTransform(
        _ result: TempEditorTransformResult,
        addedToast: String?,
        removedToast: String?
    ) {
        guard result.text != text || result.selectedRange != selectedRange else { return }
        pendingProgrammaticTransform = ProgrammaticTransformRequest(
            text: result.text,
            selectedRange: result.selectedRange
        )
        text = result.text
        selectedRange = result.selectedRange
        if result.wasRemoved, let removedToast {
            onShowToast?(removedToast)
        } else if !result.wasRemoved, let addedToast {
            onShowToast?(addedToast)
        }
    }

    // MARK: - Footer Action Bar

    private var footerActionBar: some View {
        HStack(spacing: 8) {
            Text(String(localized: "⌘Z 撤销 · ⌘↵ 复制关闭 · Esc 退出"))
                .font(.system(size: 10.5))
                .foregroundStyle(LightThemeTokens.textTertiary)
                .lineLimit(1)
                .truncationMode(.tail)

            Spacer(minLength: 4)

            Button {
                onExit()
            } label: {
                Text(String(localized: "退出编辑"))
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(LightThemeTokens.textSecondary)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4.5)
                    .background(LightThemeTokens.cardBackground, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .strokeBorder(LightThemeTokens.cardBorder, lineWidth: 1)
                    )
            }
            .buttonStyle(.plain)
            .background { InteractiveMarker() }

            Button {
                onSendToTranslate()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "character.book.closed")
                        .font(.system(size: 10.5, weight: .semibold))
                    Text(String(localized: "代入翻译"))
                        .font(.system(size: 11.5, weight: .medium))
                }
                .foregroundStyle(LightThemeTokens.activePillText)
                .padding(.horizontal, 9)
                .padding(.vertical, 4.5)
                .background(LightThemeTokens.activePillBackground, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .strokeBorder(LightThemeTokens.activePillBorder, lineWidth: 1)
                )
            }
            .buttonStyle(.plain)
            .disabled(!hasNonEmptyText)
            .opacity(hasNonEmptyText ? 1 : 0.48)
            .background { InteractiveMarker() }

            Button {
                onCopyAndClose()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "doc.on.doc")
                        .font(.system(size: 10.5, weight: .semibold))
                    Text(String(localized: "复制并关闭"))
                        .font(.system(size: 11.5, weight: .semibold))
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 10)
                .padding(.vertical, 4.5)
                .background(LightThemeTokens.pinnedAccent, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            }
            .buttonStyle(.plain)
            .disabled(!hasNonEmptyText)
            .opacity(hasNonEmptyText ? 1 : 0.48)
            .background { InteractiveMarker() }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(LightThemeTokens.subtleSurface)
    }

    // MARK: - Native Plain-Text NSTextView Wrapper

    private struct TempEditorTextView: NSViewRepresentable {
        @Binding var text: String
        @Binding var selectedRange: NSRange
        @Binding var pendingTransform: ProgrammaticTransformRequest?
        let fontSize: CGFloat
        let fontName: String
        let isMonospaced: Bool
        let onCopyAndClose: () -> Void

        private var resolvedFont: NSFont {
            if isMonospaced {
                return .monospacedSystemFont(ofSize: max(fontSize - 0.5, 11), weight: .regular)
            }
            return .popup(name: fontName, size: fontSize)
        }

        func makeCoordinator() -> Coordinator {
            Coordinator(text: $text, selectedRange: $selectedRange)
        }

        func makeNSView(context: Context) -> NSScrollView {
            let coordinator = context.coordinator
            let scrollView = NSScrollView()
            scrollView.borderType = .noBorder
            scrollView.hasVerticalScroller = true
            scrollView.hasHorizontalScroller = false
            scrollView.autohidesScrollers = true
            scrollView.drawsBackground = false
            scrollView.contentView.drawsBackground = false

            let contentSize = scrollView.contentSize
            let textView = ScratchpadNSTextView(frame: NSRect(origin: .zero, size: contentSize))
            textView.identifier = NSUserInterfaceItemIdentifier(PopupPanelViewIdentifier.tempEditorTextView)
            textView.isRichText = false
            textView.isAutomaticQuoteSubstitutionEnabled = false
            textView.isAutomaticDashSubstitutionEnabled = false
            textView.isAutomaticTextReplacementEnabled = false
            textView.isContinuousSpellCheckingEnabled = false
            textView.importsGraphics = false
            textView.allowsUndo = true
            textView.drawsBackground = false
            textView.backgroundColor = .clear
            textView.minSize = NSSize(width: 0, height: contentSize.height)
            textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
            textView.isVerticallyResizable = true
            textView.isHorizontallyResizable = false
            textView.autoresizingMask = [.width]
            textView.delegate = coordinator
            textView.textContainerInset = NSSize(width: 2, height: 2)
            textView.textContainer?.containerSize = NSSize(
                width: max(contentSize.width - 4, 40),
                height: CGFloat.greatestFiniteMagnitude
            )
            textView.textContainer?.widthTracksTextView = true
            textView.textContainer?.lineFragmentPadding = 0
            textView.onCopyAndClose = onCopyAndClose
            textView.applyDisplayFont(resolvedFont)
            textView.setInitialText(text)

            scrollView.documentView = textView
            coordinator.textView = textView
            return scrollView
        }

        func updateNSView(_ nsView: NSScrollView, context: Context) {
            guard let textView = context.coordinator.textView else { return }
            textView.onCopyAndClose = onCopyAndClose
            textView.applyDisplayFont(resolvedFont)
            textView.updateLayout(for: nsView.contentSize)

            // Apply undo-aware programmatic toolbar transform when requested (never mid-IME composition).
            if let req = pendingTransform,
               context.coordinator.lastAppliedTransformID != req.id,
               !textView.hasMarkedText()
            {
                context.coordinator.lastAppliedTransformID = req.id
                context.coordinator.isApplyingProgrammaticUpdate = true
                textView.applyUndoableReplacement(newText: req.text, newSelection: req.selectedRange)
                context.coordinator.isApplyingProgrammaticUpdate = false
                DispatchQueue.main.async {
                    if pendingTransform?.id == req.id {
                        pendingTransform = nil
                    }
                }
                return
            }

            if !textView.hasMarkedText(), textView.string != text {
                context.coordinator.isApplyingProgrammaticUpdate = true
                textView.setInitialText(text)
                context.coordinator.isApplyingProgrammaticUpdate = false
            }
        }

        @MainActor
        final class Coordinator: NSObject, NSTextViewDelegate {
            @Binding var text: String
            @Binding var selectedRange: NSRange
            weak var textView: ScratchpadNSTextView?
            var isApplyingProgrammaticUpdate = false
            var lastAppliedTransformID: UUID?

            init(text: Binding<String>, selectedRange: Binding<NSRange>) {
                _text = text
                _selectedRange = selectedRange
            }

            func textDidChange(_ notification: Notification) {
                guard !isApplyingProgrammaticUpdate,
                      let tv = notification.object as? ScratchpadNSTextView
                else { return }
                text = tv.string
                selectedRange = tv.selectedRange()
            }

            func textViewDidChangeSelection(_ notification: Notification) {
                guard !isApplyingProgrammaticUpdate,
                      let tv = notification.object as? ScratchpadNSTextView
                else { return }
                let current = tv.selectedRange()
                if current != selectedRange {
                    DispatchQueue.main.async {
                        self.selectedRange = current
                    }
                }
            }
        }
    }
}

private final class ScratchpadNSTextView: NSTextView {
    var onCopyAndClose: (() -> Void)?
    private var displayFont: NSFont = .systemFont(ofSize: NSFont.systemFontSize)

    func applyDisplayFont(_ font: NSFont) {
        let fontChanged = displayFont != font
        displayFont = font
        self.font = font
        textColor = .labelColor
        insertionPointColor = .labelColor
        var attrs = typingAttributes
        attrs[.font] = font
        attrs[.foregroundColor] = NSColor.labelColor
        typingAttributes = attrs
        selectedTextAttributes = [
            .foregroundColor: NSColor.selectedTextColor,
            .backgroundColor: NSColor.selectedTextBackgroundColor,
        ]
        if fontChanged, let textStorage, textStorage.length > 0 {
            let full = NSRange(location: 0, length: textStorage.length)
            textStorage.beginEditing()
            textStorage.addAttributes([.font: font, .foregroundColor: NSColor.labelColor], range: full)
            textStorage.endEditing()
            needsDisplay = true
        }
    }

    func setInitialText(_ value: String) {
        string = value
        applyDisplayFont(displayFont)
        let len = (value as NSString).length
        setSelectedRange(NSRange(location: len, length: 0))
    }

    /// Replaces entire buffer through `NSTextView`'s native undo-aware text change protocol so `⌘Z` / `⇧⌘Z`
    /// cleanly undoes/redoes toolbar transforms (numbering, code block, bullets, cleanup).
    func applyUndoableReplacement(newText: String, newSelection: NSRange) {
        let full = NSRange(location: 0, length: (string as NSString).length)
        if shouldChangeText(in: full, replacementString: newText) {
            textStorage?.replaceCharacters(in: full, with: newText)
            didChangeText()
        } else {
            string = newText
        }
        applyDisplayFont(displayFont)
        let totalLen = (string as NSString).length
        let safeLoc = max(0, min(newSelection.location, totalLen))
        let safeLen = max(0, min(newSelection.length, totalLen - safeLoc))
        setSelectedRange(NSRange(location: safeLoc, length: safeLen))
    }

    func updateLayout(for contentSize: NSSize) {
        minSize = NSSize(width: 0, height: contentSize.height)
        if let textContainer {
            textContainer.containerSize = NSSize(
                width: max(contentSize.width - 4, 40),
                height: CGFloat.greatestFiniteMagnitude
            )
            textContainer.widthTracksTextView = true
        }
        frame.size.width = contentSize.width
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyDisplayFont(displayFont)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let panel = window as? PopupPanel else { return }
        panel.consumePendingTempEditorFocus(into: self)
    }

    override func keyDown(with event: NSEvent) {
        let isReturn = event.keyCode == 36 || event.keyCode == 76
        let hasCommand = event.modifierFlags.contains(.command)
        let hasShift = event.modifierFlags.contains(.shift)
        if isReturn, hasCommand, !hasShift, !hasMarkedText() {
            if !string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                onCopyAndClose?()
            }
            return
        }
        super.keyDown(with: event)
    }
}
