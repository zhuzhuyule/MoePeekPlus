import AppKit
import SwiftUI

/// Fixed 30pt single-row 4-slot action bar for the top of the main popup:
/// `[🌐 翻译] [💡 解释] [💬 询问] [⬚ 纯OCR] | [📋 复制 / 📷] [🕒] [📌] [⚙]`
/// Adapts cleanly across 280 / 320 / 360 / 380 / 384 / 388 / 420 / 440pt widths
/// with zero line-wrapping or clipping (P2-02).
struct ActionSlotBarView: View {
    let activeSlot: PopupActionSlot
    let isPinned: Bool
    let canCopy: Bool
    let copyButtonTitle: String
    let containerWidth: CGFloat
    let onSelectSlot: (PopupActionSlot) -> Void
    let onQuickCopy: () -> Void
    let onRecaptureOCR: (() -> Void)?
    let onOpenHistory: () -> Void
    let onTogglePin: () -> Void
    let onOpenSettings: () -> Void

    init(
        activeSlot: PopupActionSlot,
        isPinned: Bool,
        canCopy: Bool,
        copyButtonTitle: String,
        containerWidth: CGFloat,
        onSelectSlot: @escaping (PopupActionSlot) -> Void,
        onQuickCopy: @escaping () -> Void,
        onRecaptureOCR: (() -> Void)? = nil,
        onOpenHistory: @escaping () -> Void = {},
        onTogglePin: @escaping () -> Void,
        onOpenSettings: @escaping () -> Void
    ) {
        self.activeSlot = activeSlot
        self.isPinned = isPinned
        self.canCopy = canCopy
        self.copyButtonTitle = copyButtonTitle
        self.containerWidth = containerWidth
        self.onSelectSlot = onSelectSlot
        self.onQuickCopy = onQuickCopy
        self.onRecaptureOCR = onRecaptureOCR
        self.onOpenHistory = onOpenHistory
        self.onTogglePin = onTogglePin
        self.onOpenSettings = onOpenSettings
    }

    @Environment(\.popupPanel) private var panel
    @State private var hoveredSlot: PopupActionSlot?
    @State private var isCopyHovered = false
    @State private var isRecaptureHovered = false

    enum Density: Equatable {
        case full              // >= 430pt: full slot titles + copy text
        case fullSlotsIconCopy // 390..<430pt: full slot titles + icon-only copy
        case compact           // 332..<390pt: compact titles + icon-only copy (fixes 380-388pt overflow)
        case iconOnly          // < 332pt: icon-only pills (zero wrap at 280pt & 320pt)
    }

    static func density(for containerWidth: CGFloat) -> Density {
        if containerWidth >= 430 { return .full }
        if containerWidth >= 390 { return .fullSlotsIconCopy }
        if containerWidth >= 332 { return .compact }
        return .iconOnly
    }

    static func showsRecaptureButton(activeSlot: PopupActionSlot, hasRecaptureHandler: Bool) -> Bool {
        activeSlot == .pureOCR && hasRecaptureHandler
    }

    private var showsRecaptureButton: Bool {
        Self.showsRecaptureButton(activeSlot: activeSlot, hasRecaptureHandler: onRecaptureOCR != nil)
    }

    private var density: Density {
        Self.density(for: containerWidth)
    }

    private var slotHorizontalPadding: CGFloat {
        switch density {
        case .full, .fullSlotsIconCopy: 7
        case .compact: 6
        case .iconOnly: 6
        }
    }

    var body: some View {
        HStack(spacing: density == .iconOnly ? 2 : 3) {
            HStack(spacing: density == .iconOnly ? 2 : 3) {
                ForEach(PopupActionSlot.allCases) { slot in
                    slotButton(for: slot)
                }
            }

            Spacer(minLength: 2)

            Rectangle()
                .fill(LightThemeTokens.cardBorder)
                .frame(width: 1, height: 14)

            if showsRecaptureButton, let onRecaptureOCR {
                recaptureOCRButton(action: onRecaptureOCR)
            } else {
                quickCopyButton
            }

            Button(action: onOpenHistory) {
                Image(systemName: "clock.arrow.circlepath")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(LightThemeTokens.textSecondary)
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(String(localized: "历史记录"))
            .background { InteractiveMarker() }

            Button(action: onTogglePin) {
                Image(systemName: isPinned ? "pin.fill" : "pin")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(isPinned ? LightThemeTokens.pinnedAccent : LightThemeTokens.textSecondary)
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(isPinned ? String(localized: "取消置顶 (⌘P)") : String(localized: "置顶弹窗 (⌘P)"))
            .background { InteractiveMarker() }

            Button(action: onOpenSettings) {
                Image(systemName: "gearshape")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(LightThemeTokens.textSecondary)
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(String(localized: "打开设置"))
            .background { InteractiveMarker() }
        }
        .padding(.horizontal, 10)
        .frame(height: 32)
        .focusEffectDisabled()
        .onChange(of: activeSlot) { _, _ in
            clearTransientHoverStates()
        }
        .onChange(of: canCopy) { _, newValue in
            if !newValue {
                isCopyHovered = false
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { notification in
            guard let panel,
                  let resignedWindow = notification.object as? NSWindow,
                  resignedWindow === panel
            else { return }
            clearTransientHoverStates()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
            clearTransientHoverStates()
        }
    }

    private func clearTransientHoverStates() {
        hoveredSlot = nil
        isCopyHovered = false
        isRecaptureHovered = false
    }

    private func slotButton(for slot: PopupActionSlot) -> some View {
        let isActive = slot == activeSlot
        let isHovered = hoveredSlot == slot

        return Button {
            onSelectSlot(slot)
        } label: {
            HStack(spacing: 3.5) {
                Image(systemName: slot.iconSystemName)
                    .font(.system(size: 12, weight: isActive ? .semibold : .medium))
                switch density {
                case .full, .fullSlotsIconCopy:
                    Text(slot.title)
                        .font(.system(size: 12.5, weight: isActive ? .semibold : .medium))
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                case .compact:
                    Text(slot.compactTitle)
                        .font(.system(size: 12, weight: isActive ? .semibold : .medium))
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                case .iconOnly:
                    EmptyView()
                }
            }
            .foregroundStyle(isActive ? LightThemeTokens.activePillText : LightThemeTokens.textSecondary)
            .padding(.horizontal, slotHorizontalPadding)
            .frame(height: 24)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(
                        isActive
                            ? LightThemeTokens.activePillBackground
                            : (isHovered ? LightThemeTokens.cardBorder.opacity(0.45) : Color.clear)
                    )
            )
            .overlay(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(
                        isActive ? LightThemeTokens.activePillBorder : Color.clear,
                        lineWidth: 1
                    )
            )
            .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            if hovering {
                hoveredSlot = slot
            } else if hoveredSlot == slot {
                hoveredSlot = nil
            }
        }
        .help("\(slot.title) (\(slot.shortcutLabel))")
        .background { InteractiveMarker() }
    }

    private func recaptureOCRButton(action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: "camera.viewfinder")
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(isRecaptureHovered ? LightThemeTokens.textPrimary : LightThemeTokens.textSecondary)
                .frame(width: 24, height: 24)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(isRecaptureHovered ? LightThemeTokens.cardBorder.opacity(0.45) : Color.clear)
                )
                .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { isRecaptureHovered = $0 }
        .help(String(localized: "重新截图识别 (⌥S)"))
        .background { InteractiveMarker() }
    }

    private var quickCopyButton: some View {
        Button(action: onQuickCopy) {
            HStack(spacing: 3.5) {
                Image(systemName: "doc.on.doc")
                    .font(.system(size: 11.5, weight: .medium))
                if density == .full {
                    Text(copyButtonTitle)
                        .font(.system(size: 12, weight: .medium))
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                }
            }
            .foregroundStyle(canCopy ? LightThemeTokens.textPrimary : LightThemeTokens.textTertiary)
            .padding(.horizontal, density == .full ? 7 : 5)
            .frame(height: 24)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(isCopyHovered && canCopy ? LightThemeTokens.cardBorder.opacity(0.45) : Color.clear)
            )
            .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(!canCopy)
        .onHover { isCopyHovered = $0 }
        .help(String(localized: "复制结果 (⌘C / ⌘⇧C)"))
        .background { InteractiveMarker() }
    }
}
