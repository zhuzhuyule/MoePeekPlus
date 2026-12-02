import Defaults
import SwiftUI
import UniformTypeIdentifiers

struct ExcludedAppsSettingsView: View {
    @Default(.excludedAppBundleIDs) private var excludedAppBundleIDs

    @State private var resolvedExcludedApps: [AppInfo] = []
    @State private var selectedBundleID: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            SettingsLightSectionHeader(
                String(localized: "Excluded Apps"),
                subtitle: String(localized: "Apps in the blocklist will not trigger automatic text selection detection.")
            )

            VStack(spacing: 0) {
                if resolvedExcludedApps.isEmpty {
                    VStack(spacing: 6) {
                        Image(systemName: "app.badge.checkmark")
                            .font(.system(size: 24))
                            .foregroundStyle(LightThemeTokens.textTertiary)
                        Text("No excluded apps yet")
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(LightThemeTokens.textSecondary)
                        Text("Click + below to add applications.")
                            .font(.system(size: 11))
                            .foregroundStyle(LightThemeTokens.textTertiary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(resolvedExcludedApps, id: \.bundleID) { app in
                                HStack(spacing: 10) {
                                    Image(nsImage: app.icon)
                                        .resizable()
                                        .frame(width: 28, height: 28)
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(app.name)
                                            .font(.system(size: 12.5, weight: .medium))
                                            .foregroundStyle(LightThemeTokens.textPrimary)
                                        Text(app.bundleID)
                                            .font(.system(size: 10.5))
                                            .foregroundStyle(LightThemeTokens.textTertiary)
                                    }
                                    Spacer()
                                }
                                .padding(.horizontal, 12)
                                .padding(.vertical, 8)
                                .background(
                                    selectedBundleID == app.bundleID
                                        ? LightThemeTokens.activePillBackground
                                        : Color.clear
                                )
                                .contentShape(Rectangle())
                                .onTapGesture {
                                    selectedBundleID = app.bundleID
                                }

                                SettingsLightDivider()
                            }
                        }
                    }
                }

                SettingsLightDivider()

                HStack(spacing: 0) {
                    Button(action: addApp) {
                        Image(systemName: "plus")
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                    .frame(width: 34, height: 28)
                    .help(String(localized: "Add"))

                    Divider().frame(height: 16)

                    Button(action: removeSelected) {
                        Image(systemName: "minus")
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                    .frame(width: 34, height: 28)
                    .disabled(selectedBundleID == nil)
                    .help(String(localized: "Remove"))

                    Spacer()
                }
                .buttonStyle(.borderless)
                .padding(.horizontal, 4)
                .background(LightThemeTokens.subtleSurface)
            }
            .lightCardSurface(cornerRadius: 10)
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(LightThemeTokens.subtleSurface)
        .preferredColorScheme(.light)
        .task(id: excludedAppBundleIDs) {
            let sortedIDs = excludedAppBundleIDs.sorted()
            if let id = selectedBundleID, !excludedAppBundleIDs.contains(id) {
                selectedBundleID = nil
            }
            // Instant display for already-cached apps; resolve uncached icons/names without stalling tab switch.
            if sortedIDs.allSatisfy({ AppInfo.cached($0) != nil }) {
                resolvedExcludedApps = sortedIDs.compactMap { AppInfo.cached($0) }
                return
            }
            await Task.yield()
            guard !Task.isCancelled else { return }
            resolvedExcludedApps = sortedIDs.map { AppInfo.resolve($0) }
        }
    }

    private func addApp() {
        let panel = NSOpenPanel()
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.allowedContentTypes = [.application]
        panel.allowsMultipleSelection = true
        panel.prompt = String(localized: "Add")

        guard panel.runModal() == .OK else { return }

        for url in panel.urls {
            if let bundle = Bundle(url: url),
               let bundleID = bundle.bundleIdentifier
            {
                excludedAppBundleIDs.insert(bundleID)
            }
        }
    }

    private func removeSelected() {
        guard let bundleID = selectedBundleID else { return }
        excludedAppBundleIDs.remove(bundleID)
        selectedBundleID = nil
    }
}

// MARK: - App Info Resolution

@MainActor
private struct AppInfo {
    let bundleID: String
    let name: String
    let icon: NSImage

    private static var cache: [String: AppInfo] = [:]

    static func cached(_ bundleID: String) -> AppInfo? {
        cache[bundleID]
    }

    static func resolve(_ bundleID: String) -> AppInfo {
        if let hit = cache[bundleID] {
            return hit
        }
        let info: AppInfo
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
            let name = FileManager.default.displayName(atPath: url.path)
            let icon = NSWorkspace.shared.icon(forFile: url.path)
            info = AppInfo(bundleID: bundleID, name: name, icon: icon)
        } else {
            let fallbackIcon = NSImage(systemSymbolName: "app", accessibilityDescription: nil)
                ?? NSImage(size: NSSize(width: 20, height: 20))
            info = AppInfo(bundleID: bundleID, name: bundleID, icon: fallbackIcon)
        }
        cache[bundleID] = info
        return info
    }
}
