import AppKit
import Defaults
import SwiftUI

/// Fixed 32pt single-row configurable action bar for the top of the main popup (including Pure OCR):
/// `[🌐 翻译] [💡 解释 ▾] [💬 询问] [⬚ 纯OCR] | [✨] [📋 复制 / 📷] [🕒] [📌] [⚙]`
/// Supports user-configured slot visibility/order, split「解释 ▾」multi-lens popover (single-click or
/// multi-select ≤3 perspectives), and OCR special post-processing actions popover.
struct ActionSlotBarView: View {
    let activeSlot: PopupActionSlot
    let isPinned: Bool
    let canCopy: Bool
    let copyButtonTitle: String
    let containerWidth: CGFloat
    let toolbarConfig: PopupToolbarConfig
    let selectedExplainLensIDs: [String]
    let hasScreenshotContext: Bool
    let isOCRSpecialActionActive: Bool
    let onSelectSlot: (PopupActionSlot) -> Void
    let onApplyExplainLenses: (([String]) -> Void)?
    let onTriggerOCRAction: ((OCRSpecialAction) -> Void)?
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
        toolbarConfig: PopupToolbarConfig = .default,
        selectedExplainLensIDs: [String] = [BuiltInExplainLens.kiss.id],
        hasScreenshotContext: Bool = false,
        isOCRSpecialActionActive: Bool = false,
        onSelectSlot: @escaping (PopupActionSlot) -> Void,
        onApplyExplainLenses: (([String]) -> Void)? = nil,
        onTriggerOCRAction: ((OCRSpecialAction) -> Void)? = nil,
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
        self.toolbarConfig = toolbarConfig
        self.selectedExplainLensIDs = selectedExplainLensIDs
        self.hasScreenshotContext = hasScreenshotContext
        self.isOCRSpecialActionActive = isOCRSpecialActionActive
        self.onSelectSlot = onSelectSlot
        self.onApplyExplainLenses = onApplyExplainLenses
        self.onTriggerOCRAction = onTriggerOCRAction
        self.onQuickCopy = onQuickCopy
        self.onRecaptureOCR = onRecaptureOCR
        self.onOpenHistory = onOpenHistory
        self.onTogglePin = onTogglePin
        self.onOpenSettings = onOpenSettings
    }

    @Environment(\.popupPanel) private var panel
    @State private var hoveredSlot: PopupActionSlot?
    @State private var isExplainChevronHovered = false
    @State private var isOCRToolsHovered = false
    @State private var isCopyHovered = false
    @State private var isRecaptureHovered = false
    @State private var explainAnchorView: NSView?
    @State private var ocrToolsAnchorView: NSView?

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
        guard showsOCRQuickToolsButton else {
            return Self.density(for: containerWidth)
        }
        // Account for the extra OCR tools button (and split explain chevron when enabled)
        // so single-row top bar stays zero-overflow down to 280pt.
        let extraToolsWidth: CGFloat = (onApplyExplainLenses != nil && toolbarConfig.showExplainDropdown) ? 56 : 32
        return Self.density(for: containerWidth - extraToolsWidth)
    }

    private var isUltraCompactWithOCRTools: Bool {
        showsOCRQuickToolsButton && containerWidth < 305
    }

    private var utilityIconWidth: CGFloat {
        isUltraCompactWithOCRTools ? 20 : 24
    }

    private var slotHorizontalPadding: CGFloat {
        switch density {
        case .full, .fullSlotsIconCopy: 7
        case .compact: 6
        case .iconOnly: isUltraCompactWithOCRTools ? 4.5 : 6
        }
    }

    static func showsOCRQuickToolsButton(
        activeSlot: PopupActionSlot,
        hasScreenshotContext: Bool,
        isOCRSpecialActionActive: Bool,
        toolbarConfig: PopupToolbarConfig,
        hasTriggerHandler: Bool
    ) -> Bool {
        let slotAllowsTools = activeSlot == .pureOCR
            || (hasScreenshotContext && activeSlot == .explain && isOCRSpecialActionActive)
        return slotAllowsTools
            && toolbarConfig.showOCRQuickToolsInToolbar
            && !toolbarConfig.enabledOCRActions.isEmpty
            && hasTriggerHandler
    }

    private var showsOCRQuickToolsButton: Bool {
        Self.showsOCRQuickToolsButton(
            activeSlot: activeSlot,
            hasScreenshotContext: hasScreenshotContext,
            isOCRSpecialActionActive: isOCRSpecialActionActive,
            toolbarConfig: toolbarConfig,
            hasTriggerHandler: onTriggerOCRAction != nil
        )
    }

    private var showsOCRQuickToolsTitle: Bool {
        density == .full && (showsRecaptureButton || containerWidth >= 520)
    }

    private var showsQuickCopyTitle: Bool {
        density == .full && (!showsOCRQuickToolsButton || containerWidth >= 510)
    }

    private var visibleSlots: [PopupActionSlot] {
        toolbarConfig.visibleSlots(including: activeSlot)
    }

    var body: some View {
        HStack(spacing: density == .iconOnly ? 2 : 3) {
            HStack(spacing: density == .iconOnly ? 2 : 3) {
                ForEach(visibleSlots) { slot in
                    if slot == .explain, toolbarConfig.showExplainDropdown, onApplyExplainLenses != nil {
                        explainSplitButton
                    } else {
                        slotButton(for: slot)
                    }
                }
            }

            Spacer(minLength: 2)

            Rectangle()
                .fill(LightThemeTokens.cardBorder)
                .frame(width: 1, height: 14)

            if showsOCRQuickToolsButton {
                ocrSpecialToolsButton
            }

            if showsRecaptureButton, let onRecaptureOCR {
                recaptureOCRButton(action: onRecaptureOCR)
            } else {
                quickCopyButton
            }

            Button(action: onOpenHistory) {
                Image(systemName: "clock.arrow.circlepath")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(LightThemeTokens.textSecondary)
                    .frame(width: utilityIconWidth, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(String(localized: "历史记录"))
            .background { InteractiveMarker() }

            Button(action: onTogglePin) {
                Image(systemName: isPinned ? "pin.fill" : "pin")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(isPinned ? LightThemeTokens.pinnedAccent : LightThemeTokens.textSecondary)
                    .frame(width: utilityIconWidth, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(isPinned ? String(localized: "取消置顶 (⌘P)") : String(localized: "置顶弹窗 (⌘P)"))
            .background { InteractiveMarker() }

            Button(action: onOpenSettings) {
                Image(systemName: "gearshape")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(LightThemeTokens.textSecondary)
                    .frame(width: utilityIconWidth, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(String(localized: "打开设置"))
            .background { InteractiveMarker() }
        }
        .padding(.horizontal, isUltraCompactWithOCRTools ? 6 : 10)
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
        isExplainChevronHovered = false
        isOCRToolsHovered = false
        isCopyHovered = false
        isRecaptureHovered = false
    }

    /// Split pill `[💡 解释 | ▾]`: left tap switches immediately to Explain; right `▾` opens the
    /// multi-lens popover supporting both 1-click single lens and checkbox multi-select (≤3).
    private var explainSplitButton: some View {
        let isActive = activeSlot == .explain
        let isBodyHovered = hoveredSlot == .explain
        let isEitherHovered = isBodyHovered || isExplainChevronHovered
        let multiCount = selectedExplainLensIDs.count

        return HStack(spacing: 0) {
            Button {
                onSelectSlot(.explain)
            } label: {
                HStack(spacing: 3.5) {
                    Image(systemName: PopupActionSlot.explain.iconSystemName)
                        .font(.system(size: 12, weight: isActive ? .semibold : .medium))
                    switch density {
                    case .full, .fullSlotsIconCopy:
                        Text(PopupActionSlot.explain.title)
                            .font(.system(size: 12.5, weight: isActive ? .semibold : .medium))
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                    case .compact:
                        Text(PopupActionSlot.explain.compactTitle)
                            .font(.system(size: 12, weight: isActive ? .semibold : .medium))
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                    case .iconOnly:
                        EmptyView()
                    }
                    if multiCount > 1, !isOCRSpecialActionActive, density != .iconOnly {
                        Text("×\(multiCount)")
                            .font(.system(size: 10, weight: .semibold, design: .monospaced))
                            .foregroundStyle(LightThemeTokens.activePillText)
                    }
                }
                .foregroundStyle(isActive ? LightThemeTokens.activePillText : LightThemeTokens.textSecondary)
                .padding(.leading, slotHorizontalPadding)
                .padding(.trailing, 4)
                .frame(height: 24)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { hovering in
                if hovering {
                    hoveredSlot = .explain
                } else if hoveredSlot == .explain {
                    hoveredSlot = nil
                }
            }
            .help(String(localized: "解释 (⌘2)"))

            Rectangle()
                .fill(isActive ? LightThemeTokens.activePillBorder.opacity(0.65) : LightThemeTokens.cardBorder.opacity(0.75))
                .frame(width: 1, height: 12)

            Button {
                showExplainLensPopover()
            } label: {
                Image(systemName: "chevron.down")
                    .font(.system(size: 8.5, weight: .semibold))
                    .foregroundStyle(
                        (isActive || isExplainChevronHovered)
                            ? LightThemeTokens.activePillText
                            : LightThemeTokens.textTertiary
                    )
                    .frame(width: 17, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { isExplainChevronHovered = $0 }
            .help(String(localized: "选择或组合多种解释视角（支持多选 ≤3）"))
        }
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(
                    isActive
                        ? LightThemeTokens.activePillBackground
                        : (isEitherHovered ? LightThemeTokens.cardBorder.opacity(0.45) : Color.clear)
                )
        )
        .overlay(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .strokeBorder(
                    isActive ? LightThemeTokens.activePillBorder : Color.clear,
                    lineWidth: 1
                )
        )
        .background {
            ToolbarAnchorProbe { view in
                explainAnchorView = view
            }
        }
        .background { InteractiveMarker() }
    }

    private var ocrSpecialToolsButton: some View {
        Button {
            showOCRSpecialActionsPopover()
        } label: {
            HStack(spacing: 3) {
                Image(systemName: "sparkles")
                    .font(.system(size: 11.5, weight: .medium))
                if showsOCRQuickToolsTitle {
                    Text(String(localized: "处理"))
                        .font(.system(size: 12, weight: .medium))
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                }
                if !isUltraCompactWithOCRTools {
                    Image(systemName: "chevron.down")
                        .font(.system(size: 8, weight: .semibold))
                }
            }
            .foregroundStyle(isOCRToolsHovered ? LightThemeTokens.activePillText : LightThemeTokens.textSecondary)
            .padding(.horizontal, showsOCRQuickToolsTitle ? 6.5 : (isUltraCompactWithOCRTools ? 4 : 5))
            .frame(height: 24)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(isOCRToolsHovered ? LightThemeTokens.activePillBackground : Color.clear)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(isOCRToolsHovered ? LightThemeTokens.activePillBorder : Color.clear, lineWidth: 0.75)
            )
            .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { isOCRToolsHovered = $0 }
        .help(String(localized: "OCR 专项处理（表格转 Markdown / 公式转 LaTeX / 代码还原 / 票据抽取 / 智能排版）"))
        .background {
            ToolbarAnchorProbe { view in
                ocrToolsAnchorView = view
            }
        }
        .background { InteractiveMarker() }
    }

    private func showExplainLensPopover() {
        guard let onApplyExplainLenses,
              let anchor = PureOCRDisplayPolicy.resolvePopoverAnchor(
                  preferred: explainAnchorView,
                  fallback: panel?.contentView
              )
        else { return }

        let popover = NSPopover()
        popover.behavior = .applicationDefined
        popover.animates = false
        LightThemeTokens.applySystemAppearance(to: popover)

        let lenses = toolbarConfig.availableExplainLenses
        let initialSelected = selectedExplainLensIDs
        let content = ExplainLensMultiSelectPopoverView(
            lenses: lenses,
            initialSelectedIDs: initialSelected,
            onApplySingle: { lensID in
                popover.close()
                onApplyExplainLenses([lensID])
            },
            onApplyCombined: { ids in
                popover.close()
                onApplyExplainLenses(ids)
            }
        )

        let hosting = NSHostingController(rootView: content)
        let measured = hosting.sizeThatFits(in: CGSize(width: 268, height: 1_200))
        let size = NSSize(width: max(268, ceil(measured.width)), height: max(100, ceil(measured.height)))
        hosting.view.frame = NSRect(origin: .zero, size: size)
        popover.contentViewController = hosting
        popover.contentSize = size

        if let panel {
            panel.presentControlledPopover(popover, relativeTo: anchor.bounds, of: anchor, preferredEdge: .minY)
        } else {
            popover.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .minY)
        }
    }

    private func showOCRSpecialActionsPopover() {
        guard let onTriggerOCRAction,
              let anchor = PureOCRDisplayPolicy.resolvePopoverAnchor(
                  preferred: ocrToolsAnchorView,
                  fallback: panel?.contentView
              )
        else { return }

        let actions = toolbarConfig.enabledOCRActions
        guard !actions.isEmpty else { return }

        let popover = NSPopover()
        popover.behavior = .applicationDefined
        popover.animates = false
        LightThemeTokens.applySystemAppearance(to: popover)

        let content = OCRSpecialActionsPopoverView(actions: actions) { action in
            popover.close()
            onTriggerOCRAction(action)
        }
        let hosting = NSHostingController(rootView: content)
        let measured = hosting.sizeThatFits(in: CGSize(width: 264, height: 1_000))
        let size = NSSize(width: max(264, ceil(measured.width)), height: max(80, ceil(measured.height)))
        hosting.view.frame = NSRect(origin: .zero, size: size)
        popover.contentViewController = hosting
        popover.contentSize = size

        if let panel {
            panel.presentControlledPopover(popover, relativeTo: anchor.bounds, of: anchor, preferredEdge: .minY)
        } else {
            popover.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .minY)
        }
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
                .frame(width: utilityIconWidth, height: 24)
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
                if showsQuickCopyTitle {
                    Text(copyButtonTitle)
                        .font(.system(size: 12, weight: .medium))
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                }
            }
            .foregroundStyle(canCopy ? LightThemeTokens.textPrimary : LightThemeTokens.textTertiary)
            .padding(.horizontal, showsQuickCopyTitle ? 7 : (isUltraCompactWithOCRTools ? 3.5 : 5))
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

// MARK: - Controlled Popover Content Views (Explain Multi-Lens & OCR Special Actions)

private struct ExplainLensMultiSelectPopoverView: View {
    let lenses: [ExplainLensDescriptor]
    let onApplySingle: (String) -> Void
    let onApplyCombined: ([String]) -> Void

    @State private var checkedIDs: [String]
    @State private var hoveredID: String?
    @State private var hitLimitHint = false

    init(
        lenses: [ExplainLensDescriptor],
        initialSelectedIDs: [String],
        onApplySingle: @escaping (String) -> Void,
        onApplyCombined: @escaping ([String]) -> Void
    ) {
        self.lenses = lenses
        self.onApplySingle = onApplySingle
        self.onApplyCombined = onApplyCombined
        let validSet = Set(lenses.map(\.id))
        let filtered = initialSelectedIDs.filter { validSet.contains($0) }
        _checkedIDs = State(initialValue: filtered.isEmpty ? (lenses.first.map { [$0.id] } ?? []) : Array(filtered.prefix(PopupToolbarConfig.maxMultiSelectLenses)))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text(String(localized: "解释视角（点名称直达 · 勾选可多选）"))
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(LightThemeTokens.textSecondary)
                Spacer(minLength: 4)
                Text("\(checkedIDs.count)/\(PopupToolbarConfig.maxMultiSelectLenses)")
                    .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                    .foregroundStyle(LightThemeTokens.textTertiary)
            }
            .padding(.horizontal, 8)
            .padding(.top, 4)
            .padding(.bottom, 2)

            ForEach(lenses) { lens in
                let isChecked = checkedIDs.contains(lens.id)
                let isHovered = hoveredID == lens.id
                HStack(spacing: 8) {
                    Image(systemName: isChecked ? "checkmark.square.fill" : "square")
                        .font(.system(size: 13.5, weight: .medium))
                        .foregroundStyle(isChecked ? LightThemeTokens.activePillText : LightThemeTokens.textTertiary)
                        .frame(width: 20, height: 22)
                        .contentShape(Rectangle())
                        .onTapGesture {
                            toggleCheck(lens.id)
                        }
                        .help(String(localized: "勾选以加入多视角组合"))

                    HStack(spacing: 7) {
                        Image(systemName: lens.iconSystemName)
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(isHovered ? LightThemeTokens.activePillText : LightThemeTokens.textSecondary)
                            .frame(width: 16)

                        VStack(alignment: .leading, spacing: 1) {
                            Text(lens.title)
                                .font(.system(size: 13, weight: .medium))
                                .foregroundStyle(isHovered ? LightThemeTokens.activePillText : LightThemeTokens.textPrimary)
                                .lineLimit(1)
                            if !lens.subtitle.isEmpty {
                                Text(lens.subtitle)
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(LightThemeTokens.textTertiary)
                                    .lineLimit(1)
                                    .truncationMode(.tail)
                            }
                        }

                        Spacer(minLength: 4)
                    }
                    .contentShape(Rectangle())
                    .onTapGesture {
                        onApplySingle(lens.id)
                    }
                }
                .padding(.horizontal, 6)
                .padding(.vertical, 5)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(isHovered ? LightThemeTokens.activePillBackground : Color.clear)
                )
                .onHover { hovering in
                    if hovering {
                        hoveredID = lens.id
                    } else if hoveredID == lens.id {
                        hoveredID = nil
                    }
                }
            }

            if hitLimitHint {
                Text(String(localized: "最多同时组合 \(PopupToolbarConfig.maxMultiSelectLenses) 种视角，取消一项后再勾选。"))
                    .font(.system(size: 10.5))
                    .foregroundStyle(LightThemeTokens.fallbackBannerText)
                    .padding(.horizontal, 8)
            }

            Divider()
                .padding(.horizontal, 6)
                .padding(.vertical, 2)

            HStack(spacing: 8) {
                Text(String(localized: "重置"))
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(LightThemeTokens.textSecondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 4)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        hitLimitHint = false
                        checkedIDs = lenses.first.map { [$0.id] } ?? []
                    }

                Spacer(minLength: 4)

                let canCombine = checkedIDs.count >= 2
                HStack(spacing: 4) {
                    Image(systemName: "square.stack.3d.up")
                        .font(.system(size: 11, weight: .semibold))
                    Text(
                        canCombine
                            ? String(localized: "组合解释（\(checkedIDs.count) 项）")
                            : String(localized: "勾选 ≥2 项可组合")
                    )
                    .font(.system(size: 12, weight: .semibold))
                }
                .foregroundStyle(canCombine ? Color.white : LightThemeTokens.textTertiary)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(canCombine ? LightThemeTokens.pinnedAccent : LightThemeTokens.subtleSurface)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .strokeBorder(canCombine ? Color.clear : LightThemeTokens.cardBorder, lineWidth: 0.75)
                )
                .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                .onTapGesture {
                    guard canCombine else { return }
                    onApplyCombined(checkedIDs)
                }
            }
            .padding(.horizontal, 6)
            .padding(.bottom, 4)
        }
        .padding(6)
        .frame(width: 268, alignment: .leading)
        .background(LightThemeTokens.flatPatchFill)
        .focusEffectDisabled()
    }

    private func toggleCheck(_ id: String) {
        if let idx = checkedIDs.firstIndex(of: id) {
            hitLimitHint = false
            if checkedIDs.count > 1 {
                checkedIDs.remove(at: idx)
            }
        } else if checkedIDs.count < PopupToolbarConfig.maxMultiSelectLenses {
            hitLimitHint = false
            checkedIDs.append(id)
        } else {
            hitLimitHint = true
        }
    }
}

struct OCRSpecialActionsPopoverView: View {
    let actions: [OCRSpecialAction]
    let onSelect: (OCRSpecialAction) -> Void

    @State private var hoveredAction: OCRSpecialAction?

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(String(localized: "OCR 专项处理（作用于选区或全文）"))
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(LightThemeTokens.textSecondary)
                .padding(.horizontal, 8)
                .padding(.top, 4)
                .padding(.bottom, 2)

            ForEach(actions) { action in
                let isHovered = hoveredAction == action
                HStack(spacing: 8) {
                    Image(systemName: action.iconSystemName)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(isHovered ? LightThemeTokens.activePillText : LightThemeTokens.textSecondary)
                        .frame(width: 18)

                    VStack(alignment: .leading, spacing: 1) {
                        Text(action.title)
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(isHovered ? LightThemeTokens.activePillText : LightThemeTokens.textPrimary)
                            .lineLimit(1)
                        Text(action.subtitle)
                            .font(.system(size: 10.5))
                            .foregroundStyle(LightThemeTokens.textTertiary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }

                    Spacer(minLength: 4)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(isHovered ? LightThemeTokens.activePillBackground : Color.clear)
                )
                .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                .onTapGesture {
                    onSelect(action)
                }
                .onHover { hovering in
                    if hovering {
                        hoveredAction = action
                    } else if hoveredAction == action {
                        hoveredAction = nil
                    }
                }
            }
        }
        .padding(6)
        .frame(width: 264, alignment: .leading)
        .background(LightThemeTokens.flatPatchFill)
        .focusEffectDisabled()
    }
}

private struct ToolbarAnchorProbe: NSViewRepresentable {
    let onReady: (NSView) -> Void

    func makeNSView(context: Context) -> NSView {
        let view = NSView(frame: .zero)
        Task { @MainActor in
            onReady(view)
        }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        Task { @MainActor in
            onReady(nsView)
        }
    }
}
