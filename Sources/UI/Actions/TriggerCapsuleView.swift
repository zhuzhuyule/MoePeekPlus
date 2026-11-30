import SwiftUI

@MainActor @Observable
final class TriggerCapsuleViewModel {
    var isExpanded = false
    var isBallHovered = false
    var context: TriggerCapsuleContext = .selection
    var actionConfig: CapsuleActionConfig = .default

    var actions: [TriggerCapsuleAction] {
        TriggerCapsuleAction.actions(for: context, config: actionConfig)
    }

    var expandedVisualSize: CGSize {
        TriggerCapsuleMetrics.expandedVisualSize(forActionCount: actions.count)
    }

    var expandedWindowSize: CGSize {
        TriggerCapsuleMetrics.expandedWindowSize(forActionCount: actions.count)
    }
}

/// Light floating trigger ball (`30×30pt` visual inside `42×42pt` panel) that expands on hover
/// into a dynamically sized light capsule driven by `CapsuleActionConfig`.
/// Also supports `isPreview: true` so Settings can embed the exact production capsule live.
struct TriggerCapsuleView: View {
    let viewModel: TriggerCapsuleViewModel
    var isPreview: Bool = false
    let onPrimaryClick: () -> Void
    let onSelectAction: (PopupActionSlot) -> Void
    var onCopyAndDismiss: () -> Void = {}
    var onSearchInBrowser: () -> Void = {}

    @State private var hoveredAction: TriggerCapsuleAction?

    init(
        viewModel: TriggerCapsuleViewModel,
        isPreview: Bool = false,
        onPrimaryClick: @escaping () -> Void = {},
        onSelectAction: @escaping (PopupActionSlot) -> Void = { _ in },
        onCopyAndDismiss: @escaping () -> Void = {},
        onSearchInBrowser: @escaping () -> Void = {}
    ) {
        self.viewModel = viewModel
        self.isPreview = isPreview
        self.onPrimaryClick = onPrimaryClick
        self.onSelectAction = onSelectAction
        self.onCopyAndDismiss = onCopyAndDismiss
        self.onSearchInBrowser = onSearchInBrowser
    }

    /// Convenience initializer for live preview mode in Settings.
    init(
        isPreview: Bool,
        mode: CapsuleActionMode,
        config: CapsuleActionConfig
    ) {
        let vm = TriggerCapsuleViewModel()
        vm.isExpanded = true
        vm.context = mode == .selection ? .selection : .screenshot
        vm.actionConfig = config
        self.init(viewModel: vm, isPreview: isPreview)
    }

    private var showsExpanded: Bool {
        isPreview || viewModel.isExpanded
    }

    var body: some View {
        let expandedWindow = viewModel.expandedWindowSize
        ZStack {
            if showsExpanded {
                expandedCapsule
            } else {
                collapsedBall
            }
        }
        .padding(TriggerCapsuleMetrics.shadowPadding)
        .frame(
            width: showsExpanded
                ? expandedWindow.width
                : TriggerCapsuleMetrics.collapsedWindowSize.width,
            height: showsExpanded
                ? expandedWindow.height
                : TriggerCapsuleMetrics.collapsedWindowSize.height
        )
        .preferredColorScheme(.light)
    }

    private var collapsedBall: some View {
        Button {
            guard !isPreview else { return }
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
        let visualSize = TriggerCapsuleMetrics.expandedVisualSize(forActionCount: actions.count)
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
        .frame(width: visualSize.width, height: visualSize.height)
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
            guard !isPreview else { return }
            switch action {
            case let .slot(slot):
                onSelectAction(slot)
            case .copyAndDismiss:
                onCopyAndDismiss()
            case .searchInBrowser:
                onSearchInBrowser()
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
