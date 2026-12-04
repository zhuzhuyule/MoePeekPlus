import AppKit
import Defaults
import SwiftUI

/// Centralized pasteboard helper for per-region inline copy buttons.
/// Strips internal attachment placeholders and suppresses clipboard self-trigger loops.
enum InlineCopyPasteboard {
    @MainActor
    @discardableResult
    static func copy(_ rawText: String, pasteboard: NSPasteboard = .general) -> String? {
        let cleaned = MarkdownSupport.removingAttachmentPlaceholders(rawText)
        guard !cleaned.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        ClipboardWriteCoordinator.suppressNextChange(matching: cleaned)
        pasteboard.clearContents()
        guard pasteboard.setString(cleaned, forType: .string) else { return nil }
        return cleaned
    }
}

/// Reusable bottom-trailing inline copy button shared across popup content regions.
/// Matches `ProviderResultCard`'s bordered-mini visual language and provides a compact
/// icon-only variant for collapsed source strips.
struct InlineCopyButton: View {
    enum Variant: Equatable {
        /// Standard card / source-input footer button (`.bordered` + `.mini`).
        case borderedMini
        /// Compact 20×20pt icon-only button for collapsed source strips.
        case compactIcon
    }

    let variant: Variant
    let title: String
    let copiedTitle: String
    let helpText: String
    let isDisabled: Bool
    let identifier: String?
    let toastMessage: String?
    let onShowCopyToast: ((String) -> Void)?
    let action: () -> Bool

    @Default(.popupFontSize) private var fontSize
    @Default(.popupFontName) private var fontName
    @State private var isCopied = false
    @State private var isPulsing = false
    @State private var isHovered = false
    @State private var resetTask: Task<Void, Never>?
    @State private var pulseTask: Task<Void, Never>?

    init(
        variant: Variant = .borderedMini,
        title: String = String(localized: "复制"),
        copiedTitle: String = String(localized: "已复制"),
        helpText: String = String(localized: "复制"),
        isDisabled: Bool = false,
        identifier: String? = nil,
        toastMessage: String? = nil,
        onShowCopyToast: ((String) -> Void)? = nil,
        action: @escaping () -> Bool
    ) {
        self.variant = variant
        self.title = title
        self.copiedTitle = copiedTitle
        self.helpText = helpText
        self.isDisabled = isDisabled
        self.identifier = identifier
        self.toastMessage = toastMessage
        self.onShowCopyToast = onShowCopyToast
        self.action = action
    }

    init(
        variant: Variant = .borderedMini,
        title: String = String(localized: "复制"),
        copiedTitle: String = String(localized: "已复制"),
        helpText: String = String(localized: "复制"),
        isDisabled: Bool = false,
        identifier: String? = nil,
        toastMessage: String? = nil,
        onShowCopyToast: ((String) -> Void)? = nil,
        action: @escaping () -> Void
    ) {
        self.init(
            variant: variant,
            title: title,
            copiedTitle: copiedTitle,
            helpText: helpText,
            isDisabled: isDisabled,
            identifier: identifier,
            toastMessage: toastMessage,
            onShowCopyToast: onShowCopyToast,
            action: {
                action()
                return true
            }
        )
    }

    var body: some View {
        Group {
            switch variant {
            case .borderedMini:
                borderedMiniButton
            case .compactIcon:
                compactIconButton
            }
        }
        .onDisappear {
            resetTask?.cancel()
            resetTask = nil
            pulseTask?.cancel()
            pulseTask = nil
        }
    }

    private var borderedMiniButton: some View {
        Button(action: triggerCopy) {
            Label(
                isCopied ? copiedTitle : title,
                systemImage: isCopied ? "checkmark" : "doc.on.doc"
            )
            .font(.popup(name: fontName, size: CGFloat(max(fontSize - 2, 10))))
            .lineLimit(1)
        }
        .buttonStyle(.bordered)
        .controlSize(.mini)
        .tint(isCopied ? LightThemeTokens.toastCheckmark : nil)
        .scaleEffect(isPulsing ? 1.06 : 1.0)
        .animation(.easeInOut(duration: 0.12), value: isCopied)
        .fixedSize()
        .disabled(isDisabled)
        .help(helpText)
        .background { InteractiveMarker(identifier: identifier) }
    }

    private var compactIconButton: some View {
        Button(action: triggerCopy) {
            Image(systemName: isCopied ? "checkmark" : "doc.on.doc")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(
                    isCopied
                        ? LightThemeTokens.toastCheckmark
                        : (isDisabled ? LightThemeTokens.textTertiary.opacity(0.5) : LightThemeTokens.textSecondary)
                )
                .frame(width: 20, height: 20)
                .background(
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(isHovered && !isDisabled ? LightThemeTokens.cardBorder.opacity(0.45) : Color.clear)
                )
                .contentShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
        }
        .buttonStyle(.plain)
        .focusEffectDisabled()
        .scaleEffect(isPulsing ? 1.06 : 1.0)
        .animation(.easeInOut(duration: 0.12), value: isCopied)
        .fixedSize()
        .disabled(isDisabled)
        .onHover { isHovered = $0 }
        .help(helpText)
        .background { InteractiveMarker(identifier: identifier) }
    }

    private func triggerCopy() {
        guard !isDisabled else { return }
        guard action() else { return }

        if let toastMessage, !toastMessage.isEmpty {
            onShowCopyToast?(toastMessage)
        }

        resetTask?.cancel()
        pulseTask?.cancel()

        isCopied = true
        withAnimation(.spring(response: 0.18, dampingFraction: 0.6)) {
            isPulsing = true
        }

        pulseTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(180))
            guard !Task.isCancelled else { return }
            withAnimation(.spring(response: 0.22, dampingFraction: 0.8)) {
                isPulsing = false
            }
        }

        resetTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(1200))
            guard !Task.isCancelled else { return }
            isCopied = false
        }
    }
}
