import AppKit
import Foundation
import SwiftUI
import Testing
@testable import MoePeekPlus

@Suite("P0-1 Isolation & Light Theme Lock")
@MainActor
struct P0IsolationAndLightThemeTests {
    @Test func appIdentityAndNamespacesAreIsolatedFromUpstreamMoePeek() {
        #expect(AppIdentity.bundleIdentifier == "com.zac.MoePeekPlus")
        #expect(AppIdentity.displayName == "MoePeekPlus")
        #expect(AppIdentity.urlScheme == "moepeekplus")
        #expect(AppIdentity.keychainService == "com.zac.MoePeekPlus")
        #expect(AppIdentity.applicationSupportFolderName == "MoePeekPlus")
        #expect(AppIdentity.ocrTempFilePrefix == "moepeekplus_ocr_")

        #expect(KeychainHelper.service == "com.zac.MoePeekPlus")
        #expect(MenuBarIconStore.storageFolderName == "MoePeekPlus")
        #expect(ScreenCaptureOCR.tempFilePrefix == "moepeekplus_ocr_")
        #expect(AppDelegate.urlScheme == "moepeekplus")
        #expect(SwapLanguagesShortcut.didChangeNotification.rawValue == "com.zac.MoePeekPlus.SwapLanguagesShortcutDidChange")
    }

    @Test func hostBundleInfoPlistIsIsolatedAndConfiguredForSparkle2() throws {
        let info = try #require(Bundle.main.infoDictionary)
        #expect(Bundle.main.bundleIdentifier == "com.zac.MoePeekPlus")
        #expect(info["CFBundleDisplayName"] as? String == "MoePeekPlus")
        #expect(info["CFBundleShortVersionString"] as? String == "0.22.0")

        let feedURL = try #require(info["SUFeedURL"] as? String)
        #expect(feedURL == UpdaterController.allowedFeedURLString)
        #expect(UpdaterController.isAllowedFeedURL(feedURL))
        #expect(!feedURL.localizedCaseInsensitiveContains("coszone"))

        let publicEDKey = try #require(info["SUPublicEDKey"] as? String)
        let decodedKey = try #require(Data(base64Encoded: publicEDKey))
        #expect(decodedKey.count == 32)

        #expect(info["SUEnableAutomaticChecks"] as? Bool == true)
        #expect(info["SUScheduledCheckInterval"] as? Int == 604_800)

        let urlTypes = try #require(info["CFBundleURLTypes"] as? [[String: Any]])
        let schemes = urlTypes.flatMap { ($0["CFBundleURLSchemes"] as? [String]) ?? [] }
        let names = urlTypes.compactMap { $0["CFBundleURLName"] as? String }
        #expect(schemes == ["moepeekplus", "mopeekplus"])
        #expect(names == ["com.zac.MoePeekPlus"])

        let ats = try #require(info["NSAppTransportSecurity"] as? [String: Any])
        #expect(ats["NSAllowsArbitraryLoads"] as? Bool == true)
        #expect(ats["NSAllowsLocalNetworking"] as? Bool == true)
    }

    @Test func updaterControllerEnforcesFeedAllowlistAndSafeTestDefaults() {
        #expect(UpdaterController.isAllowedFeedURL("https://github.com/zhuzhuyule/MoePeekPlus/releases/latest/download/appcast.xml"))
        #expect(!UpdaterController.isAllowedFeedURL("https://github.com/cosZone/MoePeek/releases/latest/download/appcast.xml"))
        #expect(!UpdaterController.isAllowedFeedURL("http://github.com/zhuzhuyule/MoePeekPlus/releases/latest/download/appcast.xml"))
        #expect(!UpdaterController.isAllowedFeedURL("https://evil.example.com/appcast.xml"))
        #expect(!UpdaterController.isAllowedFeedURL(""))

        #expect(
            UpdaterController.sanitizedFeedURLString(from: "https://github.com/cosZone/MoePeek/releases/latest/download/appcast.xml")
                == UpdaterController.allowedFeedURLString
        )

        var checkTriggered = 0
        let updater = UpdaterController(startUpdater: false) {
            checkTriggered += 1
        }
        #expect(updater.isUpdatesEnabled)
        #expect(!updater.isUpdaterStarted)
        #expect(updater.canCheckForUpdates)
        #expect(updater.automaticallyChecksForUpdates)
        #expect(updater.automaticallyDownloadsUpdates)
        #expect(updater.feedURLString == UpdaterController.allowedFeedURLString)

        updater.automaticallyChecksForUpdates = false
        #expect(!updater.automaticallyChecksForUpdates)
        updater.automaticallyChecksForUpdates = true
        #expect(updater.automaticallyChecksForUpdates)

        updater.checkForUpdates()
        #expect(updater.checkForUpdatesCount == 1)
        #expect(checkTriggered == 1)

        // Default init under XCTest must also stay non-network / non-modal
        let defaultUpdater = UpdaterController()
        #expect(!defaultUpdater.isUpdaterStarted)
    }

    @Test func aboutSettingsViewInPlaceUpdateUIAndOffscreenRender() {
        let suiteName = "com.zac.MoePeekPlus.tests.about-updfreq.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let updater = UpdaterController(startUpdater: false, userDefaults: defaults)
        #expect(updater.automaticallyChecksForUpdates == true)
        #expect(updater.updateCheckFrequency == .weekly)
        // 区域设置无关断言：期望值与 UI 同源（同一 catalog key 经同一 String(localized:) 解析），
        // 并保留 zh/en 双语语义标记约束，防止接线漂移（en_US CI 与 zh_CN 本机均稳定）。
        #expect(AboutSettingsView.checkForUpdatesButtonTitle == String(localized: "检查更新"))
        #expect(AboutSettingsView.checkForUpdatesButtonTitle.contains("更新")
            || AboutSettingsView.checkForUpdatesButtonTitle.localizedCaseInsensitiveContains("update"))
        #expect(AboutSettingsView.automaticChecksToggleTitle == String(localized: "自动检查更新"))
        #expect(AboutSettingsView.automaticChecksToggleTitle.contains("自动")
            || AboutSettingsView.automaticChecksToggleTitle.localizedCaseInsensitiveContains("automatically"))
        #expect(AboutSettingsView.updateFrequencyLabelTitle == String(localized: "检查频率"))
        #expect(AboutSettingsView.updateFrequencyLabelTitle.contains("频率")
            || AboutSettingsView.updateFrequencyLabelTitle.localizedCaseInsensitiveContains("frequenc"))
        #expect(AboutSettingsView.secondaryReleaseNotesTitle.contains("Releases"))
        #expect(AboutSettingsView.releasesPageURL == GitHubReleaseUpdateChecker.releasesURL)

        // Frequency picker disabled state tracks nil controller & automatic checks toggle
        #expect(AboutSettingsView.isFrequencyPickerDisabled(updaterController: nil) == true)
        #expect(AboutSettingsView.isFrequencyPickerDisabled(updaterController: updater) == false)
        updater.automaticallyChecksForUpdates = false
        #expect(AboutSettingsView.isFrequencyPickerDisabled(updaterController: updater) == true)
        updater.automaticallyChecksForUpdates = true
        #expect(AboutSettingsView.isFrequencyPickerDisabled(updaterController: updater) == false)

        // Dynamic description reflects selected cadence (zh/en marker, locale-independent)
        let hourlyDescription = AboutSettingsView.automaticUpdateDescription(for: .hourly)
        let dailyDescription = AboutSettingsView.automaticUpdateDescription(for: .daily)
        let weeklyDescription = AboutSettingsView.automaticUpdateDescription(for: .weekly)
        #expect(hourlyDescription.contains("每小时") || hourlyDescription.localizedCaseInsensitiveContains("hourly"))
        #expect(dailyDescription.contains("每天") || dailyDescription.localizedCaseInsensitiveContains("daily"))
        #expect(weeklyDescription.contains("每周") || weeklyDescription.localizedCaseInsensitiveContains("weekly"))

        for state in [true, false] {
            updater.automaticallyChecksForUpdates = state
            let hosting = NSHostingView(rootView: AboutSettingsView(updaterController: updater, registry: nil))
            hosting.appearance = NSAppearance(named: .aqua)
            hosting.frame = NSRect(x: 0, y: 0, width: 720, height: 680)
            hosting.layoutSubtreeIfNeeded()
            #expect(hosting.fittingSize.width > 0)
            #expect(hosting.fittingSize.height > 0)
        }
    }

    @Test func updateCheckFrequencyMappingAndUserDefaultsPersistenceAcrossRestarts() throws {
        // 1. Enum raw intervals match Sparkle 2 seconds contract
        #expect(UpdateCheckFrequency.hourly.rawValue == 3_600)
        #expect(UpdateCheckFrequency.daily.rawValue == 86_400)
        #expect(UpdateCheckFrequency.weekly.rawValue == 604_800)
        #expect(UpdateCheckFrequency.defaultFrequency == .weekly)
        #expect(UpdateCheckFrequency.allCases == [.hourly, .daily, .weekly])

        // Boundary & fallback matching
        #expect(UpdateCheckFrequency.matching(interval: 3_600) == .hourly)
        #expect(UpdateCheckFrequency.matching(interval: 1_800) == .hourly)
        #expect(UpdateCheckFrequency.matching(interval: 86_400) == .daily)
        #expect(UpdateCheckFrequency.matching(interval: 43_200) == .daily)
        #expect(UpdateCheckFrequency.matching(interval: 604_800) == .weekly)
        #expect(UpdateCheckFrequency.matching(interval: 999_999) == .weekly)
        #expect(UpdateCheckFrequency.matching(interval: 0) == .weekly)

        // 2. Isolated UserDefaults persistence under SUScheduledCheckInterval & simulated relaunch restore
        let suiteName = "com.zac.MoePeekPlus.tests.updfreq.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let firstSession = UpdaterController(startUpdater: false, userDefaults: defaults)
        #expect(firstSession.updateCheckFrequency == .weekly)

        firstSession.updateCheckFrequency = .hourly
        #expect(defaults.double(forKey: UpdaterController.scheduledCheckIntervalDefaultsKey) == 3_600)

        let relaunchedHourly = UpdaterController(startUpdater: false, userDefaults: defaults)
        #expect(relaunchedHourly.updateCheckFrequency == .hourly)

        relaunchedHourly.updateCheckFrequency = .daily
        #expect(defaults.double(forKey: UpdaterController.scheduledCheckIntervalDefaultsKey) == 86_400)

        let relaunchedDaily = UpdaterController(startUpdater: false, userDefaults: defaults)
        #expect(relaunchedDaily.updateCheckFrequency == .daily)

        relaunchedDaily.updateCheckFrequency = .weekly
        #expect(defaults.double(forKey: UpdaterController.scheduledCheckIntervalDefaultsKey) == 604_800)

        let relaunchedWeekly = UpdaterController(startUpdater: false, userDefaults: defaults)
        #expect(relaunchedWeekly.updateCheckFrequency == .weekly)
    }

    @Test func appcastXMLStructureAndVersionComparisonContract() throws {
        // SemVer comparison covering 0.21.1 -> 0.22.0 upgrade path
        #expect(GitHubReleaseUpdateChecker.isVersion("v0.22.0", newerThan: "0.21.1") == true)
        #expect(GitHubReleaseUpdateChecker.isVersion("0.22.0", newerThan: "0.21.1") == true)
        #expect(GitHubReleaseUpdateChecker.isVersion("0.22.0", newerThan: "0.22.0") == false)
        #expect(GitHubReleaseUpdateChecker.isVersion("0.21.1", newerThan: "0.22.0") == false)
        #expect(GitHubReleaseUpdateChecker.isVersion("v0.22.1-beta.1", newerThan: "0.22.0") == true)

        let sampleAppcast = """
        <?xml version="1.0" encoding="utf-8"?>
        <rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle" xmlns:dc="http://purl.org/dc/elements/1.1/">
          <channel>
            <title>MoePeekPlus</title>
            <link>https://github.com/zhuzhuyule/MoePeekPlus/releases</link>
            <item>
              <title>MoePeekPlus v0.22.0</title>
              <pubDate>Sat, 05 Dec 2026 04:00:00 +0000</pubDate>
              <sparkle:version>42</sparkle:version>
              <sparkle:shortVersionString>0.22.0</sparkle:shortVersionString>
              <sparkle:minimumSystemVersion>15.0</sparkle:minimumSystemVersion>
              <sparkle:releaseNotesLink>https://github.com/zhuzhuyule/MoePeekPlus/releases/tag/v0.22.0</sparkle:releaseNotesLink>
              <enclosure url="https://github.com/zhuzhuyule/MoePeekPlus/releases/download/v0.22.0/MoePeekPlus-v0.22.0-macOS.zip" sparkle:edSignature="AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA==" length="12345678" type="application/octet-stream" />
            </item>
          </channel>
        </rss>
        """

        let doc = try XMLDocument(xmlString: sampleAppcast, options: [])
        let enclosure = try #require(try doc.nodes(forXPath: "//channel/item/enclosure").first as? XMLElement)
        let url = try #require(enclosure.attribute(forName: "url")?.stringValue)
        let signature = try #require(enclosure.attribute(forName: "sparkle:edSignature")?.stringValue)
        let length = try #require(enclosure.attribute(forName: "length")?.stringValue)
        let mimeType = try #require(enclosure.attribute(forName: "type")?.stringValue)

        #expect(url == "https://github.com/zhuzhuyule/MoePeekPlus/releases/download/v0.22.0/MoePeekPlus-v0.22.0-macOS.zip")
        #expect(!url.localizedCaseInsensitiveContains("coszone"))
        #expect(!signature.isEmpty)
        #expect(Int(length) == 12_345_678)
        #expect(mimeType == "application/octet-stream")
    }

    @Test func lightThemeTokensMeetSpecValuesAndWCAGAA() {
        #expect(LightThemeTokens.glassOverlayToken.hex == "#F6F8FB")
        #expect(LightThemeTokens.glassOverlayOpacity == 0.78)
        #expect(LightThemeTokens.cardBackgroundToken.hex == "#FFFFFF")
        #expect(LightThemeTokens.cardBorderToken.hex == "#E2E8F0")
        #expect(LightThemeTokens.cardBorderWidth == 1.0)
        #expect(LightThemeTokens.toastBackgroundToken.hex == "#FFFFFF")
        #expect(LightThemeTokens.toastBackgroundOpacity == 0.94)
        #expect(LightThemeTokens.toastBorderToken.hex == "#CBD5E1")
        #expect(LightThemeTokens.toastCheckmarkToken.hex == "#047857")
        #expect(LightThemeTokens.pinnedAccentToken.hex == "#2563EB")
        #expect(LightThemeTokens.pinnedAccentHeight == 2.0)

        // All core text & badge pairs must meet WCAG AA >= 5.10:1
        #expect(LightThemeTokens.textPrimaryToken.contrastRatio(against: LightThemeTokens.cardBackgroundToken) >= 16.0)
        #expect(LightThemeTokens.textSecondaryToken.contrastRatio(against: LightThemeTokens.cardBackgroundToken) >= 7.0)
        #expect(LightThemeTokens.textTertiaryToken.contrastRatio(against: LightThemeTokens.cardBackgroundToken) >= 5.10)
        #expect(LightThemeTokens.activePillTextToken.contrastRatio(against: LightThemeTokens.activePillBackgroundToken) >= 5.10)
        #expect(LightThemeTokens.localBadgeTextToken.contrastRatio(against: LightThemeTokens.localBadgeBackgroundToken) >= 5.10)
        #expect(LightThemeTokens.indraBadgeTextToken.contrastRatio(against: LightThemeTokens.indraBadgeBackgroundToken) >= 5.10)
        #expect(LightThemeTokens.emptyImageGuideTextToken.contrastRatio(against: LightThemeTokens.emptyImageGuideBackgroundToken) >= 5.10)
        #expect(LightThemeTokens.fallbackBannerTextToken.contrastRatio(against: LightThemeTokens.fallbackBannerBackgroundToken) >= 5.10)
        #expect(LightThemeTokens.toastTextToken.contrastRatio(against: LightThemeTokens.toastBackgroundToken) >= 16.0)
        #expect(LightThemeTokens.toastCheckmarkToken.contrastRatio(against: LightThemeTokens.cardBackgroundToken) >= 4.5)

        // Dark mode palette pairs must ALSO satisfy WCAG AA >= 5.10:1
        #expect(LightThemeTokens.darkTextPrimaryToken.contrastRatio(against: LightThemeTokens.darkCardBackgroundToken) >= 13.0)
        #expect(LightThemeTokens.darkTextSecondaryToken.contrastRatio(against: LightThemeTokens.darkCardBackgroundToken) >= 9.0)
        #expect(LightThemeTokens.darkTextTertiaryToken.contrastRatio(against: LightThemeTokens.darkCardBackgroundToken) >= 5.10)
        #expect(LightThemeTokens.darkActivePillTextToken.contrastRatio(against: LightThemeTokens.darkActivePillBackgroundToken) >= 5.10)
        #expect(LightThemeTokens.darkLocalBadgeTextToken.contrastRatio(against: LightThemeTokens.darkLocalBadgeBackgroundToken) >= 5.10)
        #expect(LightThemeTokens.darkIndraBadgeTextToken.contrastRatio(against: LightThemeTokens.darkIndraBadgeBackgroundToken) >= 5.10)
    }

    @Test func floatingPanelsFollowSystemAppearanceAndUseFlatCrispSurfaces() {
        let triggerPanel = TriggerIconPanel()
        let popupPanel = PopupPanel(contentRect: NSRect(x: 0, y: 0, width: 360, height: 240))
        let toastPanel = CopyToastPanel()

        // Nil appearance allows macOS to adapt automatically between Light and Dark modes
        #expect(triggerPanel.appearance == nil)
        #expect(popupPanel.appearance == nil)
        #expect(toastPanel.appearance == nil)
        #expect(popupPanel.hasShadow == false)
        #expect(toastPanel.hasShadow == false)
    }

    @Test func dismissMonitorAllowsChildPopoverAndHandlesLayeredEscape() {
        let panel = PopupPanel(contentRect: NSRect(x: 0, y: 0, width: 360, height: 240))
        let childPopoverWindow = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 200, height: 120),
            styleMask: [.borderless],
            backing: .buffered,
            defer: true
        )
        childPopoverWindow.isReleasedWhenClosed = false
        let unrelatedWindow = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 200, height: 120),
            styleMask: [.titled],
            backing: .buffered,
            defer: true
        )
        unrelatedWindow.isReleasedWhenClosed = false
        panel.addChildWindow(childPopoverWindow, ordered: .above)
        defer {
            panel.removeChildWindow(childPopoverWindow)
            childPopoverWindow.orderOut(nil)
            unrelatedWindow.orderOut(nil)
            panel.orderOut(nil)
        }

        var popoverOpen = true
        var dismissedCount = 0

        let monitor = PopupDismissMonitor(
            panel: panel,
            isPinned: { false },
            onEscape: {
                if popoverOpen {
                    popoverOpen = false
                    return true
                }
                return false
            },
            onDismiss: {
                dismissedCount += 1
            }
        )

        // Clicks inside panel or child popover window must NOT dismiss the popup
        #expect(!monitor.shouldDismissForClick(in: panel, locationInWindow: NSPoint(x: 20, y: 20)))
        #expect(!monitor.shouldDismissForClick(in: childPopoverWindow, locationInWindow: NSPoint(x: 10, y: 10)))
        // Clicks in unrelated windows DO dismiss when unpinned
        #expect(monitor.shouldDismissForClick(in: unrelatedWindow, locationInWindow: NSPoint(x: 10, y: 10)))

        // First Esc closes popover only
        monitor.handleEscapeKey()
        #expect(!popoverOpen)
        #expect(dismissedCount == 0)

        // Second Esc dismisses main panel
        monitor.handleEscapeKey()
        #expect(dismissedCount == 1)
    }
}
