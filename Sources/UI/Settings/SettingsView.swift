import Defaults
import SwiftUI

struct SettingsView: View {
    let registry: TranslationProviderRegistry
    let ttsRegistry: TTSProviderRegistry
    let ttsCoordinator: TTSCoordinator
    let updaterController: UpdaterController?

    @Default(.selectedSettingsTab) private var selectedTab

    private var tabHeight: CGFloat {
        switch selectedTab {
        case .general: return 840
        case .quickInteraction: return 680
        case .excludedApps: return 480
        case .services: return 620
        case .modelRouting: return 640
        case .providerOrder: return 520
        case .audio: return 520
        case .about: return 420
        }
    }

    var body: some View {
        TabView(selection: $selectedTab) {
            GeneralSettingsView()
                .tabItem {
                    Label("General", systemImage: "gear")
                }
                .tag(SettingsTab.general)

            CapsuleCustomizationView()
                .tabItem {
                    Label("快捷交互", systemImage: "capsule.portrait")
                }
                .tag(SettingsTab.quickInteraction)

            ExcludedAppsSettingsView()
                .tabItem {
                    Label("Excluded Apps", systemImage: "xmark.app")
                }
                .tag(SettingsTab.excludedApps)

            ServiceSettingsView(registry: registry)
                .tabItem {
                    Label("Services", systemImage: "globe")
                }
                .tag(SettingsTab.services)

            ModelRoutingSettingsView(registry: registry)
                .tabItem {
                    Label("模型路由", systemImage: "point.3.connected.trianglepath.dotted")
                }
                .tag(SettingsTab.modelRouting)

            ProviderOrderSettingsView(registry: registry)
                .tabItem {
                    Label("Order", systemImage: "list.number")
                }
                .tag(SettingsTab.providerOrder)

            TTSSettingsView(registry: ttsRegistry, translationRegistry: registry, coordinator: ttsCoordinator)
                .tabItem {
                    Label("Audio", systemImage: "speaker.wave.2")
                }
                .tag(SettingsTab.audio)

            AboutSettingsView(updaterController: updaterController)
                .tabItem {
                    Label("About", systemImage: "info.circle")
                }
                .tag(SettingsTab.about)
        }
        .background(LightThemeTokens.subtleSurface)
        .preferredColorScheme(.light)
        .frame(minWidth: 720, idealWidth: 720, minHeight: tabHeight, idealHeight: tabHeight)
    }
}
