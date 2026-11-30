import SwiftUI

/// Fixed 30pt single-row 4-slot action bar for the top of the main popup:
/// `[🌐 翻译] [💡 解释] [💬 询问] [⬚ 纯OCR] | [📋 复制] [📌] [⚙]`
/// Adapts smoothly across 440pt, 360pt, and 280pt widths with zero wrapping or clipping.
struct ActionSlotBarView: View {
    let activeSlot: PopupActionSlot
    let isPinned: Bool
    let canCopy: Bool
    let copyButtonTitle: String
    let containerWidth: CGFloat
    let onSelectSlot: (PopupActionSlot) -> Void
    let onQuickCopy: () -> Void
    let onTogglePin: () -> Void
    let onOpenSettings: () -> Void

    @State private var hoveredSlot: PopupActionSlot?
    @State private var isCopyHovered = false

    private enum Density {
        case full      // >= 380pt: icon + full title + copy text
        case compact   // 320..<380pt: icon + compact title + icon copy
        case iconOnly  // < 320pt: icon-only pills (zero wrap at 280pt)
    }

    private var density: Density {
        if containerWidth >= 380 { return .full }
        if containerWidth >= 320 { return .compact }
        return .iconOnly
    }

    var body: some View {
        HStack(spacing: density == .iconOnly ? 3 : 4) {
            HStack(spacing: density == .iconOnly ? 2 : 3) {
                ForEach(PopupActionSlot.allCases) { slot in
                    slotButton(for: slot)
                }
            }

            Spacer(minLength: 2)

            Rectangle()
                .fill(LightThemeTokens.cardBorder)
                .frame(width: 1, height: 14)

            quickCopyButton

            Button(action: onTogglePin) {
                Image(systemName: isPinned ? "pin.fill" : "pin")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(isPinned ? LightThemeTokens.pinnedAccent : LightThemeTokens.textSecondary)
                    .frame(width: 22, height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(isPinned ? String(localized: "取消置顶 (⌘P)") : String(localized: "置顶弹窗 (⌘P)"))
            .background { InteractiveMarker() }

            Button(action: onOpenSettings) {
                Image(systemName: "gearshape")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(LightThemeTokens.textSecondary)
                    .frame(width: 22, height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(String(localized: "打开设置"))
            .background { InteractiveMarker() }
        }
        .padding(.horizontal, 10)
        .frame(height: 30)
    }

    private func slotButton(for slot: PopupActionSlot) -> some View {
        let isActive = slot == activeSlot
        let isHovered = hoveredSlot == slot

        return Button {
            onSelectSlot(slot)
        } label: {
            HStack(spacing: 3) {
                Image(systemName: slot.iconSystemName)
                    .font(.system(size: 10.5, weight: isActive ? .semibold : .medium))
                switch density {
                case .full:
                    Text(slot.title)
                        .font(.system(size: 11.5, weight: isActive ? .semibold : .medium))
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                case .compact:
                    Text(slot.compactTitle)
                        .font(.system(size: 11, weight: isActive ? .semibold : .medium))
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                case .iconOnly:
                    EmptyView()
                }
            }
            .foregroundStyle(isActive ? LightThemeTokens.activePillText : LightThemeTokens.textSecondary)
            .padding(.horizontal, density == .iconOnly ? 7 : 7)
            .frame(height: 22)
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

    private var quickCopyButton: some View {
        Button(action: onQuickCopy) {
            HStack(spacing: 3) {
                Image(systemName: "doc.on.doc")
                    .font(.system(size: 10.5, weight: .medium))
                if density == .full {
                    Text(copyButtonTitle)
                        .font(.system(size: 11, weight: .medium))
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                }
            }
            .foregroundStyle(canCopy ? LightThemeTokens.textPrimary : LightThemeTokens.textTertiary)
            .padding(.horizontal, density == .full ? 6 : 5)
            .frame(height: 22)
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
