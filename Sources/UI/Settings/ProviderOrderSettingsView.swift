import Defaults
import SwiftUI

/// Settings view for reordering enabled translation providers via drag-and-drop.
struct ProviderOrderSettingsView: View {
    let registry: TranslationProviderRegistry

    @Default(.enabledProviders) private var enabledProviders
    @Default(.providerOrder) private var providerOrder

    /// Enabled providers sorted by the user's preferred order.
    /// Uses `@Default` wrappers so SwiftUI re-renders on changes.
    private var orderedProviders: [any TranslationProvider] {
        let enabled = registry.providers.filter { enabledProviders.contains($0.id) }
        return TranslationProviderRegistry.sorted(enabled, by: providerOrder)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            SettingsLightSectionHeader(
                String(localized: "Provider Display Order"),
                subtitle: String(localized: "Drag to reorder. This controls the display order of translation results.")
            )

            if orderedProviders.isEmpty {
                SettingsLightCard(padding: 24) {
                    ContentUnavailableView(
                        "No Providers Enabled",
                        systemImage: "globe",
                        description: Text("Enable at least one provider in the Services tab to configure display order.")
                    )
                    .frame(maxWidth: .infinity)
                }
            } else {
                List {
                    ForEach(orderedProviders, id: \.id) { provider in
                        HStack(spacing: 10) {
                            Image(systemName: "line.3.horizontal")
                                .foregroundStyle(LightThemeTokens.textTertiary)
                                .font(.callout)

                            ProviderIconView(provider: provider, size: 18)

                            Text(provider.displayName)
                                .font(.system(size: 13, weight: .medium))
                                .foregroundStyle(LightThemeTokens.textPrimary)

                            Spacer()
                        }
                        .padding(.vertical, 4)
                    }
                    .onMove { source, destination in
                        moveProviders(from: source, to: destination)
                    }
                }
                .listStyle(.inset(alternatesRowBackgrounds: false))
                .scrollContentBackground(.hidden)
                .padding(6)
                .lightCardSurface(cornerRadius: 10)
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(LightThemeTokens.subtleSurface)
        .preferredColorScheme(.light)
    }

    // MARK: - Helpers

    private func moveProviders(from source: IndexSet, to destination: Int) {
        var ids = orderedProviders.map(\.id)
        ids.move(fromOffsets: source, toOffset: destination)
        providerOrder = ids
    }
}
