import Defaults
import SwiftUI

/// Single white streaming Markdown card for the `解释` (Explain) slot.
/// Intentionally omits any follow-up input box (per PRD P1-2).
struct ExplainResultView: View {
    let coordinator: TranslationCoordinator
    let onCopy: () -> Void
    let onOpenSettings: () -> Void

    @Default(.popupFontSize) private var fontSize
    @Default(.popupFontName) private var fontName

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                // Header
                HStack(spacing: 6) {
                    PrivacyBadgeView(kind: coordinator.explainPrivacyBadgeKind)

                    if !coordinator.explainModelName.isEmpty {
                        Text(coordinator.explainModelName)
                            .font(.system(size: 10.5))
                            .foregroundStyle(LightThemeTokens.textTertiary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }

                    Spacer()

                    ModelTierToggleView(activeTier: coordinator.explainTier) { tier in
                        coordinator.switchExplainTier(tier)
                    }

                    if coordinator.explainState.isStreaming {
                        Button {
                            coordinator.stopActionStreaming(for: .explain)
                        } label: {
                            HStack(spacing: 3) {
                                Image(systemName: "stop.fill")
                                    .font(.system(size: 9))
                                Text("停止")
                                    .font(.system(size: 10.5, weight: .medium))
                            }
                            .foregroundStyle(LightThemeTokens.errorText)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(LightThemeTokens.errorText.opacity(0.08), in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .background { InteractiveMarker() }
                    } else {
                        Button {
                            coordinator.startExplain(forceRefresh: true)
                        } label: {
                            Image(systemName: "arrow.clockwise")
                                .font(.system(size: 11))
                                .foregroundStyle(LightThemeTokens.textSecondary)
                        }
                        .buttonStyle(.plain)
                        .help(String(localized: "重新生成解释"))
                        .background { InteractiveMarker() }

                        if coordinator.explainState.copyableText != nil {
                            Button(action: onCopy) {
                                Image(systemName: "doc.on.doc")
                                    .font(.system(size: 11))
                                    .foregroundStyle(LightThemeTokens.textSecondary)
                            }
                            .buttonStyle(.plain)
                            .help(String(localized: "复制解释 (⌘C)"))
                            .background { InteractiveMarker() }
                        }
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .focusEffectDisabled()

                if let notice = coordinator.tierFallbackNotice, !notice.isEmpty {
                    HStack(spacing: 5) {
                        Image(systemName: "info.circle")
                            .font(.system(size: 10))
                        Text(notice)
                            .font(.system(size: 10.5))
                            .lineLimit(2)
                    }
                    .foregroundStyle(LightThemeTokens.fallbackBannerText)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(LightThemeTokens.fallbackBannerBackground)
                }

                Divider()
                    .padding(.horizontal, 10)

                // Style switcher bar: 标准 / ELI5 (5岁听懂) / KISS (极简核心)
                explainStyleBar

                // Body
                Group {
                    switch coordinator.explainState {
                    case .idle, .loading:
                        HStack(spacing: 8) {
                            ProgressView()
                                .controlSize(.small)
                            Text(loadingHintText)
                                .font(.popup(name: fontName, size: CGFloat(fontSize)))
                                .foregroundStyle(LightThemeTokens.textSecondary)
                        }
                        .padding(.vertical, 8)

                    case let .streaming(partial), let .completed(partial):
                        MarkdownResultView(
                            text: partial,
                            font: .popup(name: fontName, size: CGFloat(fontSize))
                        )
                        .foregroundStyle(LightThemeTokens.textPrimary)
                        .frame(maxWidth: .infinity, alignment: .leading)

                    case let .error(message):
                        VStack(alignment: .leading, spacing: 8) {
                            HStack(alignment: .top, spacing: 6) {
                                Image(systemName: "exclamationmark.triangle.fill")
                                    .font(.system(size: 12))
                                    .foregroundStyle(LightThemeTokens.errorText)
                                Text(message)
                                    .font(.popup(name: fontName, size: CGFloat(fontSize)))
                                    .foregroundStyle(LightThemeTokens.errorText)
                                    .textSelection(.enabled)
                            }
                            HStack(spacing: 8) {
                                Button("重试") {
                                    coordinator.startExplain(forceRefresh: true)
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)

                                Button("打开设置") {
                                    onOpenSettings()
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                            }
                        }
                        .padding(.vertical, 4)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
            }
            .lightCardSurface(cornerRadius: 8)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
        }
    }

    private var loadingHintText: String {
        switch coordinator.activePromptStyle {
        case .eli5:
            String(localized: "正在用 5 岁小孩也能听懂的话解释…")
        case .kiss:
            String(localized: "正在用 KISS 极简方式提炼核心…")
        default:
            String(localized: "正在生成简明解释…")
        }
    }

    private var explainStyleBar: some View {
        let activePickerStyle = coordinator.activePromptStyle.normalizedExplainPickerStyle
        return HStack(spacing: 5) {
            ForEach(SmartPromptStyle.explainPickerStyles, id: \.self) { style in
                let isSelected = activePickerStyle == style
                Button {
                    coordinator.switchExplainStyle(style)
                } label: {
                    Text(style.explainPickerTitle)
                        .font(.system(size: 11.5, weight: isSelected ? .semibold : .medium))
                        .foregroundStyle(isSelected ? LightThemeTokens.activePillText : LightThemeTokens.textSecondary)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(
                            RoundedRectangle(cornerRadius: 5, style: .continuous)
                                .fill(isSelected ? LightThemeTokens.activePillBackground : Color.clear)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 5, style: .continuous)
                                .strokeBorder(
                                    isSelected ? LightThemeTokens.activePillBorder : LightThemeTokens.cardBorder.opacity(0.65),
                                    lineWidth: 0.75
                                )
                        )
                        .contentShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                }
                .buttonStyle(.plain)
                .focusEffectDisabled()
                .help(style.explainPickerTooltip)
                .background { InteractiveMarker() }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .padding(.top, 7)
        .padding(.bottom, 2)
    }
}
