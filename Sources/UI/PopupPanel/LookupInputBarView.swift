import AppKit
import SwiftUI

/// Pure key-event decision for the lightweight lookup input bar so IME composition protection
/// (`hasMarkedText() == true`) and `Enter` / `Shift+Enter` / `Esc` semantics are 100% unit-testable.
enum LookupInputKeyDecision: Equatable, Sendable {
    case submit
    case insertNewline
    case dismiss
    case passthroughToSystem

    static func evaluate(
        keyCode: UInt16,
        modifiers: NSEvent.ModifierFlags,
        hasMarkedText: Bool
    ) -> LookupInputKeyDecision {
        // Never hijack Return or Esc while Chinese/Japanese IME composition is active.
        guard !hasMarkedText else { return .passthroughToSystem }

        let relevant = modifiers
            .intersection(.deviceIndependentFlagsMask)
            .subtracting([.capsLock, .numericPad, .function])

        let isReturn = keyCode == 36 || keyCode == 76
        let isEscape = keyCode == 53

        if isEscape && relevant.isEmpty {
            return .dismiss
        }

        if isReturn {
            if relevant == .shift {
                return .insertNewline
            }
            if relevant.isEmpty {
                return .submit
            }
        }

        return .passthroughToSystem
    }
}

/// Compact 34pt light input bar for the lightweight Lookup popup (`输入查词`).
/// Wraps a native `NSTextView` with `hasMarkedText()` IME composition guard,
/// `Enter` submit, `Shift+Enter` newline, `Esc` dismiss, and one-click clear button.
struct LookupInputBarView: View {
    @Binding var text: String
    var placeholder: String = String(localized: "输入单词或句子，按 Enter 查询…")
    let onSubmit: () -> Void
    let onClear: () -> Void
    let onDismiss: () -> Void

    @State private var measuredTextHeight: CGFloat = 20
    @State private var isFocused: Bool = false

    private var barHeight: CGFloat {
        min(max(34, measuredTextHeight + 12), 72)
    }

    var body: some View {
        HStack(alignment: .center, spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(isFocused ? LightThemeTokens.pinnedAccent : LightThemeTokens.textTertiary)
                .frame(width: 16)

            ZStack(alignment: .leading) {
                if text.isEmpty {
                    Text(placeholder)
                        .font(.system(size: 13))
                        .foregroundStyle(LightThemeTokens.textTertiary)
                        .lineLimit(1)
                        .allowsHitTesting(false)
                }

                LookupNativeTextInput(
                    text: $text,
                    onSubmit: onSubmit,
                    onDismiss: onDismiss,
                    onFocusChange: { focused in
                        isFocused = focused
                    },
                    onContentHeightChange: { height in
                        measuredTextHeight = height
                    }
                )
                .frame(height: max(20, barHeight - 12))
            }

            if !text.isEmpty {
                Button {
                    text = ""
                    onClear()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 13))
                        .foregroundStyle(LightThemeTokens.textTertiary)
                }
                .buttonStyle(.plain)
                .focusEffectDisabled()
                .help(String(localized: "清空输入"))
                .background { InteractiveMarker() }
            }
        }
        .padding(.horizontal, 10)
        .frame(height: barHeight)
        .background(LightThemeTokens.cardBackground)
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(
                    isFocused ? LightThemeTokens.activePillBorder : LightThemeTokens.cardBorder,
                    lineWidth: 1
                )
        )
        .background { InteractiveMarker() }
    }
}

// MARK: - Native NSTextView Bridge with IME Composition Guard

private struct LookupNativeTextInput: NSViewRepresentable {
    @Binding var text: String
    let onSubmit: () -> Void
    let onDismiss: () -> Void
    let onFocusChange: (Bool) -> Void
    let onContentHeightChange: (CGFloat) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(
            text: $text,
            onFocusChange: onFocusChange,
            onContentHeightChange: onContentHeightChange
        )
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSScrollView()
        scrollView.hasVerticalScroller = false
        scrollView.hasHorizontalScroller = false
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.autohidesScrollers = true
        ThinOverlayScroller.configure(scrollView)

        let textView = LookupSubmitAwareTextView()
        textView.identifier = NSUserInterfaceItemIdentifier(PopupPanelViewIdentifier.sourceInputTextView)
        textView.delegate = context.coordinator
        textView.isRichText = false
        textView.allowsUndo = true
        textView.isEditable = true
        textView.isSelectable = true
        textView.drawsBackground = false
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainerInset = NSSize(width: 0, height: 2)
        textView.textContainer?.lineFragmentPadding = 0
        textView.textContainer?.widthTracksTextView = true
        textView.applyLightDisplayStyle()
        textView.setExternalText(text)
        textView.onSubmit = onSubmit
        textView.onDismiss = onDismiss
        textView.onFocusChange = onFocusChange

        scrollView.documentView = textView
        context.coordinator.textView = textView
        context.coordinator.reportContentHeight()
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        guard let textView = scrollView.documentView as? LookupSubmitAwareTextView else { return }
        textView.onSubmit = onSubmit
        textView.onDismiss = onDismiss
        textView.onFocusChange = onFocusChange

        // Never overwrite while user has active IME marked text.
        if !textView.hasMarkedText(), textView.string != text {
            textView.setExternalText(text)
            context.coordinator.reportContentHeight()
        }
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        @Binding private var text: String
        private let onFocusChange: (Bool) -> Void
        private let onContentHeightChange: (CGFloat) -> Void
        weak var textView: LookupSubmitAwareTextView?
        private var lastReportedHeight: CGFloat?

        init(
            text: Binding<String>,
            onFocusChange: @escaping (Bool) -> Void,
            onContentHeightChange: @escaping (CGFloat) -> Void
        ) {
            _text = text
            self.onFocusChange = onFocusChange
            self.onContentHeightChange = onContentHeightChange
        }

        func textDidChange(_ notification: Notification) {
            guard let tv = notification.object as? LookupSubmitAwareTextView else { return }
            text = tv.string
            reportContentHeight()
        }

        func textDidBeginEditing(_: Notification) {
            onFocusChange(true)
        }

        func textDidEndEditing(_: Notification) {
            onFocusChange(false)
        }

        func reportContentHeight() {
            guard let tv = textView else { return }
            let height = tv.measuredContentHeight()
            guard lastReportedHeight.map({ abs($0 - height) > 0.5 }) ?? true else { return }
            lastReportedHeight = height
            let callback = onContentHeightChange
            DispatchQueue.main.async {
                callback(height)
            }
        }
    }
}

final class LookupSubmitAwareTextView: NSTextView {
    var onSubmit: (() -> Void)?
    var onDismiss: (() -> Void)?
    var onFocusChange: ((Bool) -> Void)?

    private let displayFont = NSFont.systemFont(ofSize: 13)

    func applyLightDisplayStyle() {
        font = displayFont
        textColor = NSColor(red: 15.0 / 255.0, green: 23.0 / 255.0, blue: 42.0 / 255.0, alpha: 1.0)
        insertionPointColor = NSColor(red: 37.0 / 255.0, green: 99.0 / 255.0, blue: 235.0 / 255.0, alpha: 1.0)
        typingAttributes = [
            .font: displayFont,
            .foregroundColor: textColor ?? NSColor.labelColor,
        ]
    }

    func setExternalText(_ value: String) {
        string = value
        applyLightDisplayStyle()
        setSelectedRange(NSRange(location: (value as NSString).length, length: 0))
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let panel = window as? PopupPanel else { return }
        panel.consumePendingSourceInputFocus(into: self)
    }

    override func becomeFirstResponder() -> Bool {
        let result = super.becomeFirstResponder()
        if result {
            onFocusChange?(true)
        }
        return result
    }

    override func resignFirstResponder() -> Bool {
        let result = super.resignFirstResponder()
        if result {
            onFocusChange?(false)
        }
        return result
    }

    override func keyDown(with event: NSEvent) {
        switch LookupInputKeyDecision.evaluate(
            keyCode: event.keyCode,
            modifiers: event.modifierFlags,
            hasMarkedText: hasMarkedText()
        ) {
        case .submit:
            guard !string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
            onSubmit?()
        case .insertNewline:
            insertNewline(nil)
        case .dismiss:
            onDismiss?()
        case .passthroughToSystem:
            super.keyDown(with: event)
        }
    }

    func measuredContentHeight() -> CGFloat {
        guard let textContainer, let layoutManager else {
            return ceil(displayFont.lineHeight)
        }
        layoutManager.ensureLayout(for: textContainer)
        let used = layoutManager.usedRect(for: textContainer).height
        return ceil(max(displayFont.lineHeight, used + textContainerInset.height * 2))
    }
}
