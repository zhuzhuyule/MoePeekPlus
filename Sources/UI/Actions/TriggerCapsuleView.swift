import SwiftUI

@MainActor @Observable
final class TriggerCapsuleViewModel {
    var isExpanded = false
    var isBallHovered = false
    var context: TriggerCapsuleContext = .selection

    var actions: [TriggerCapsuleAction] {
        TriggerCapsuleAction.actions(for: context)
    }
}

/// Light floating trigger ball (`30×30pt` visual inside `42×42pt` panel) that expands on hover
/// into a `248×34pt` 4-action light capsule (`260×46pt` panel):
/// - Selection context: `[翻译 | 解释 | 询问 | 复制]`
/// - Screenshot context: `[翻译 | 解释 | 询问 | 纯OCR]`
struct TriggerCapsuleView: View {
    let viewModel: TriggerCapsuleViewModel
    let onPrimaryClick: () -> Void
    let onSelectAction: (PopupActionSlot) -> Void
    var onCopyAndDismiss: () -> Void = {}

    @State private var hoveredAction: TriggerCapsuleAction?

    var body: some View {
        ZStack {
            if viewModel.isExpanded {
                expandedCapsule
            } else {
                collapsedBall
            }
        }
        .padding(TriggerCapsuleMetrics.shadowPadding)
        .frame(
            width: viewModel.isExpanded
                ? TriggerCapsuleMetrics.expandedWindowSize.width
                : TriggerCapsuleMetrics.collapsedWindowSize.width,
            height: viewModel.isExpanded
                ? TriggerCapsuleMetrics.expandedWindowSize.height
                : TriggerCapsuleMetrics.collapsedWindowSize.height
        )
        .preferredColorScheme(.light)
    }

    private var collapsedBall: some View {
        Button {
            onPrimaryClick()
        } label: {
            ZStack {
                Circle()
                    .fill(Color.white.opacity(0.96))
                Circle()
                    .strokeBorder(
                        viewModel.isBallHovered ? LightThemeTokens.activePillBorder : LightThemeTokens.toastBorder,
                        lineWidth: 1
                    )
                Image(systemName: "character.bubble.fill")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(LightThemeTokens.pinnedAccent)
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
        }
        .buttonStyle(.plain)
        .help(String(localized: "单击智能处理 · 悬停展开"))
    }

    private var expandedCapsule: some View {
        let actions = viewModel.actions
        return HStack(spacing: 0) {
            ForEach(Array(actions.enumerated()), id: \.element.id) { index, action in
                if index > 0 {
                    Rectangle()
                        .fill(LightThemeTokens.cardBorder)
                        .frame(width: 1, height: 16)
                }
                capsuleActionButton(for: action)
            }
        }
        .padding(.horizontal, 4)
        .frame(
            width: TriggerCapsuleMetrics.expandedVisualSize.width,
            height: TriggerCapsuleMetrics.expandedVisualSize.height
        )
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
            switch action {
            case let .slot(slot):
                onSelectAction(slot)
            case .copyAndDismiss:
                onCopyAndDismiss()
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
}
