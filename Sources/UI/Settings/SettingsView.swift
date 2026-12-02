import Defaults
import SwiftUI

struct SettingsView: View {
    let registry: TranslationProviderRegistry
    let ttsRegistry: TTSProviderRegistry
    let ttsCoordinator: TTSCoordinator
    let updaterController: UpdaterController?

    @Default(.selectedSettingsTab) private var selectedTab
    @State private var mountedTabs: Set<SettingsTab>
    @State private var hoveredTab: SettingsTab?

    init(
        registry: TranslationProviderRegistry,
        ttsRegistry: TTSProviderRegistry,
        ttsCoordinator: TTSCoordinator,
        updaterController: UpdaterController?
    ) {
        self.registry = registry
        self.ttsRegistry = ttsRegistry
        self.ttsCoordinator = ttsCoordinator
        self.updaterController = updaterController
        self._mountedTabs = State(initialValue: [Defaults[.selectedSettingsTab]])
    }

    var body: some View {
        VStack(spacing: 0) {
            tabBar
            SettingsLightDivider()

            ZStack {
                ForEach(SettingsTab.allCases, id: \.self) { tab in
                    if mountedTabs.contains(tab) || selectedTab == tab {
                        KeepAliveVisibilityHost(isActive: selectedTab == tab, updatesRootView: false) {
                            tabContent(for: tab)
                                .preferredColorScheme(.light)
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .allowsHitTesting(selectedTab == tab)
                        .accessibilityHidden(selectedTab != tab)
                        .zIndex(selectedTab == tab ? 1 : 0)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(LightThemeTokens.subtleSurface)
        .preferredColorScheme(.light)
        .frame(
            minWidth: SettingsWindowSizing.minContentSize.width,
            maxWidth: .infinity,
            minHeight: SettingsWindowSizing.minContentSize.height,
            maxHeight: .infinity
        )
        .onChange(of: selectedTab, initial: true) { _, newTab in
            mountedTabs.insert(newTab)
        }
    }

    private var tabBar: some View {
        HStack(spacing: 4) {
            Spacer(minLength: 0)
            ForEach(SettingsTab.allCases, id: \.self) { tab in
                let isSelected = selectedTab == tab
                let isHovered = hoveredTab == tab
                Button {
                    selectedTab = tab
                } label: {
                    VStack(spacing: 3) {
                        Image(systemName: tab.iconSystemName)
                            .font(.system(size: 14, weight: isSelected ? .semibold : .regular))
                        Text(tab.title)
                            .font(.system(size: 11, weight: isSelected ? .semibold : .medium))
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    .foregroundStyle(isSelected ? LightThemeTokens.activePillText : LightThemeTokens.textSecondary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(
                                isSelected
                                    ? LightThemeTokens.activePillBackground
                                    : (isHovered ? LightThemeTokens.cardBorder.opacity(0.45) : Color.clear)
                            )
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(
                                isSelected ? LightThemeTokens.activePillBorder : Color.clear,
                                lineWidth: 1
                            )
                    )
                    .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
                .buttonStyle(.plain)
                .focusEffectDisabled()
                .onHover { hovering in
                    if hovering {
                        hoveredTab = tab
                    } else if hoveredTab == tab {
                        hoveredTab = nil
                    }
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(LightThemeTokens.cardBackground)
    }

    @ViewBuilder
    private func tabContent(for tab: SettingsTab) -> some View {
        switch tab {
        case .general:
            GeneralSettingsView(registry: registry)
        case .quickInteraction:
            CapsuleCustomizationView()
        case .excludedApps:
            ExcludedAppsSettingsView()
        case .services:
            ServiceSettingsView(registry: registry)
        case .modelRouting:
            ModelRoutingSettingsView(registry: registry)
        case .providerOrder:
            ProviderOrderSettingsView(registry: registry)
        case .audio:
            TTSSettingsView(registry: ttsRegistry, translationRegistry: registry, coordinator: ttsCoordinator)
        case .about:
            AboutSettingsView(updaterController: updaterController)
        }
    }
}

private extension SettingsTab {
    var title: String {
        switch self {
        case .general: String(localized: "General")
        case .quickInteraction: String(localized: "快捷交互")
        case .excludedApps: String(localized: "Excluded Apps")
        case .services: String(localized: "Services")
        case .modelRouting: String(localized: "模型路由")
        case .providerOrder: String(localized: "Order")
        case .audio: String(localized: "Audio")
        case .about: String(localized: "About")
        }
    }

    var iconSystemName: String {
        switch self {
        case .general: "gear"
        case .quickInteraction: "capsule.portrait"
        case .excludedApps: "xmark.app"
        case .services: "globe"
        case .modelRouting: "point.3.connected.trianglepath.dotted"
        case .providerOrder: "list.number"
        case .audio: "speaker.wave.2"
        case .about: "info.circle"
        }
    }
}
