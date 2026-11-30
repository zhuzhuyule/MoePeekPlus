import SwiftUI

/// Lightweight horizontal bar in the Translate slot allowing concurrent「+ 对比翻译」
/// without disturbing already-completed primary translation cards.
struct ComparisonTranslateBarView: View {
    let candidates: [any TranslationProvider]
    let activeComparisonIDs: Set<String>
    let onToggleProvider: (any TranslationProvider) -> Void

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                HStack(spacing: 3) {
                    Image(systemName: "plus.rectangle.on.rectangle")
                        .font(.system(size: 10, weight: .semibold))
                    Text("对比翻译")
                        .font(.system(size: 10.5, weight: .medium))
                }
                .foregroundStyle(LightThemeTokens.textTertiary)

                ForEach(candidates, id: \.id) { provider in
                    let isActive = activeComparisonIDs.contains(provider.id)
                    Button {
                        onToggleProvider(provider)
                    } label: {
                        HStack(spacing: 3) {
                            Image(systemName: isActive ? "checkmark.circle.fill" : "plus.circle")
                                .font(.system(size: 10, weight: .medium))
                            Text(provider.displayName)
                                .font(.system(size: 10.5, weight: isActive ? .semibold : .medium))
                                .lineLimit(1)
                        }
                        .foregroundStyle(isActive ? LightThemeTokens.activePillText : LightThemeTokens.textSecondary)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(
                            Capsule()
                                .fill(isActive ? LightThemeTokens.activePillBackground : LightThemeTokens.cardBackground)
                        )
                        .overlay(
                            Capsule()
                                .strokeBorder(isActive ? LightThemeTokens.activePillBorder : LightThemeTokens.cardBorder, lineWidth: 1)
                        )
                    }
                    .buttonStyle(.plain)
                    .help(isActive ? String(localized: "移除对比卡片") : String(localized: "并发追加 \(provider.displayName) 对比翻译"))
                    .background { InteractiveMarker() }
                }
            }
            .padding(.horizontal, 2)
            .padding(.vertical, 2)
        }
    }
}
