import SwiftUI

/// Compact light segmented capsule `[⚡ 快速 | 🧠 高级]` for switching Explain/Ask model tiers on the fly.
struct ModelTierToggleView: View {
    let activeTier: ModelTier
    let onSelect: (ModelTier) -> Void

    private static let interactiveTiers: [ModelTier] = [.fast, .advanced]

    var body: some View {
        HStack(spacing: 2) {
            ForEach(Self.interactiveTiers) { tier in
                let isSelected = tier == activeTier
                Button {
                    onSelect(tier)
                } label: {
                    Text(tier.shortLabel)
                        .font(.system(size: 10.5, weight: isSelected ? .semibold : .medium))
                        .foregroundStyle(isSelected ? LightThemeTokens.activePillText : LightThemeTokens.textSecondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(
                            Capsule()
                                .fill(isSelected ? LightThemeTokens.activePillBackground : Color.clear)
                        )
                        .overlay(
                            Capsule()
                                .strokeBorder(isSelected ? LightThemeTokens.activePillBorder : Color.clear, lineWidth: 1)
                        )
                }
                .buttonStyle(.plain)
                .background { InteractiveMarker() }
            }
        }
        .padding(2)
        .background(LightThemeTokens.subtleSurface, in: Capsule())
        .overlay(
            Capsule()
                .strokeBorder(LightThemeTokens.cardBorder, lineWidth: 1)
        )
    }
}
