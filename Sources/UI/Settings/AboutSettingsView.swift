import SwiftUI

struct AboutSettingsView: View {
    let updaterController: UpdaterController?

    private var appVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
    }

    private var buildNumber: String {
        Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?"
    }

    var body: some View {
        VStack {
            Spacer()

            SettingsLightCard(spacing: 12, padding: 28, cornerRadius: 12) {
                VStack(spacing: 12) {
                    Image(nsImage: NSApp.applicationIconImage)
                        .resizable()
                        .frame(width: 80, height: 80)

                    Text("MoePeekPlus")
                        .font(.title2.bold())
                        .foregroundStyle(LightThemeTokens.textPrimary)

                    Text("Version \(appVersion) (\(buildNumber))")
                        .font(.subheadline)
                        .foregroundStyle(LightThemeTokens.textSecondary)

                    SettingsLightDivider()
                        .frame(maxWidth: 220)

                    Text("Copyright © 2025-2026 MoePeekPlus. All rights reserved.")
                        .font(.caption)
                        .foregroundStyle(LightThemeTokens.textTertiary)

                    Text("Licensed under AGPL-3.0")
                        .font(.caption)
                        .foregroundStyle(LightThemeTokens.textTertiary)
                }
                .frame(maxWidth: .infinity)
            }
            .frame(maxWidth: 380)

            Spacer()
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(LightThemeTokens.subtleSurface)
        .preferredColorScheme(.light)
    }
}
