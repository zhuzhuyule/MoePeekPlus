import Defaults
import SwiftUI
import UniformTypeIdentifiers

struct ExcludedAppsSettingsView: View {
    @Default(.excludedAppBundleIDs) private var excludedAppBundleIDs
    @Default(.optionOnlyTriggerAppBundleIDs) private var optionOnlyTriggerAppBundleIDs

    @State private var resolvedApps: [AppInfo] = []
    @State private var runningCandidates: [(bundleID: String, name: String)] = []
    @State private var selectedBundleID: String?

    private var allRuleBundleIDs: [String] {
        Array(excludedAppBundleIDs.union(optionOnlyTriggerAppBundleIDs)).sorted()
    }

    private func ruleMode(for bundleID: String) -> SelectionTriggerAppPolicy.Mode {
        if excludedAppBundleIDs.contains(bundleID) {
            return .disabled
        }
        return .optionOnly
    }

    private func setRuleMode(_ mode: SelectionTriggerAppPolicy.Mode, for bundleID: String) {
        // Insert into destination set BEFORE removing from source so bundleID is never transiently absent.
        switch mode {
        case .disabled:
            if !excludedAppBundleIDs.contains(bundleID) {
                excludedAppBundleIDs.insert(bundleID)
            }
            if optionOnlyTriggerAppBundleIDs.contains(bundleID) {
                optionOnlyTriggerAppBundleIDs.remove(bundleID)
            }
        case .optionOnly:
            if !optionOnlyTriggerAppBundleIDs.contains(bundleID) {
                optionOnlyTriggerAppBundleIDs.insert(bundleID)
            }
            if excludedAppBundleIDs.contains(bundleID) {
                excludedAppBundleIDs.remove(bundleID)
            }
        }
    }

    private func refreshRunningCandidates() {
        let existing = excludedAppBundleIDs.union(optionOnlyTriggerAppBundleIDs)
        let ownBundleID = Bundle.main.bundleIdentifier
        var seen = Set<String>()
        runningCandidates = NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular }
            .compactMap { app -> (String, String)? in
                guard let id = app.bundleIdentifier,
                      id != ownBundleID,
                      !existing.contains(id),
                      seen.insert(id).inserted
                else { return nil }
                return (id, app.localizedName ?? id)
            }
            .sorted { $0.1.localizedCaseInsensitiveCompare($1.1) == .orderedAscending }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            SettingsLightSectionHeader(
                String(localized: "应用划词规则"),
                subtitle: String(localized: "为特定应用单独设置「禁用划词」或「仅按住 ⌥ Option 划词触发」（推荐给 VS Code / 终端 / Figma 等高频编辑器）。")
            )

            VStack(spacing: 0) {
                if resolvedApps.isEmpty {
                    VStack(spacing: 6) {
                        Image(systemName: "app.badge.checkmark")
                            .font(.system(size: 24))
                            .foregroundStyle(LightThemeTokens.textTertiary)
                        Text(String(localized: "尚未配置应用规则"))
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(LightThemeTokens.textSecondary)
                        Text(String(localized: "点击下方 + 选择应用，或直接从「运行中应用」快速添加。"))
                            .font(.system(size: 11))
                            .foregroundStyle(LightThemeTokens.textTertiary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView {
                        VStack(spacing: 0) {
                            ForEach(resolvedApps, id: \.bundleID) { app in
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
                                    Spacer(minLength: 8)

                                    Picker(
                                        "",
                                        selection: Binding(
                                            get: { ruleMode(for: app.bundleID) },
                                            set: { setRuleMode($0, for: app.bundleID) }
                                        )
                                    ) {
                                        Text(String(localized: "仅按住 ⌥")).tag(SelectionTriggerAppPolicy.Mode.optionOnly)
                                        Text(String(localized: "禁用划词")).tag(SelectionTriggerAppPolicy.Mode.disabled)
                                    }
                                    .pickerStyle(.segmented)
                                    .labelsHidden()
                                    .controlSize(.small)
                                    .frame(width: 158)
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
                    .help(String(localized: "从应用程序文件夹添加"))

                    Divider().frame(height: 16)

                    Button(action: removeSelected) {
                        Image(systemName: "minus")
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                    .frame(width: 34, height: 28)
                    .disabled(selectedBundleID == nil)
                    .help(String(localized: "移除选中应用"))

                    Divider().frame(height: 16)

                    Menu {
                        if runningCandidates.isEmpty {
                            Text(String(localized: "暂无可添加的运行中应用"))
                        } else {
                            ForEach(runningCandidates, id: \.bundleID) { candidate in
                                Menu(candidate.name) {
                                    Button(String(localized: "设为「仅按住 ⌥ 触发」")) {
                                        setRuleMode(.optionOnly, for: candidate.bundleID)
                                    }
                                    Button(String(localized: "设为「禁用划词」")) {
                                        setRuleMode(.disabled, for: candidate.bundleID)
                                    }
                                }
                            }
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "macwindow.badge.plus")
                                .font(.system(size: 11))
                            Text(String(localized: "从运行中应用添加"))
                                .font(.system(size: 11.5))
                        }
                        .foregroundStyle(LightThemeTokens.textSecondary)
                        .padding(.horizontal, 10)
                        .frame(height: 28)
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()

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
        .task(id: allRuleBundleIDs) {
            refreshRunningCandidates()
            let sortedIDs = allRuleBundleIDs
            if let id = selectedBundleID, !sortedIDs.contains(id) {
                selectedBundleID = nil
            }
            // Instant display for already-cached apps; resolve uncached icons/names without stalling tab switch.
            if sortedIDs.allSatisfy({ AppInfo.cached($0) != nil }) {
                resolvedApps = sortedIDs.compactMap { AppInfo.cached($0) }
                return
            }
            await Task.yield()
            guard !Task.isCancelled else { return }
            resolvedApps = sortedIDs.map { AppInfo.resolve($0) }
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didLaunchApplicationNotification)) { _ in
            refreshRunningCandidates()
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didTerminateApplicationNotification)) { _ in
            refreshRunningCandidates()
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
                // Default newly added apps to Option-only (non-destructive) unless already excluded
                if !excludedAppBundleIDs.contains(bundleID) {
                    optionOnlyTriggerAppBundleIDs.insert(bundleID)
                }
            }
        }
    }

    private func removeSelected() {
        guard let bundleID = selectedBundleID else { return }
        excludedAppBundleIDs.remove(bundleID)
        optionOnlyTriggerAppBundleIDs.remove(bundleID)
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
