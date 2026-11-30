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
        VStack(spacing: 16) {
            Spacer()

            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 80, height: 80)

            Text("MoePeekPlus")
                .font(.title.bold())
                .foregroundStyle(LightThemeTokens.textPrimary)

            Text("Version \(appVersion) (\(buildNumber))")
                .font(.subheadline)
                .foregroundStyle(LightThemeTokens.textSecondary)

            Text("Copyright © 2025-2026 MoePeekPlus. All rights reserved.")
                .font(.caption)
                .foregroundStyle(LightThemeTokens.textTertiary)

            Text("Licensed under AGPL-3.0")
                .font(.caption)
                .foregroundStyle(LightThemeTokens.textTertiary)

            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .preferredColorScheme(.light)
    }
}
