import AppKit
import Foundation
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

    @Test func hostBundleInfoPlistIsIsolatedAndHasNoSparkleKeys() throws {
        let info = try #require(Bundle.main.infoDictionary)
        #expect(Bundle.main.bundleIdentifier == "com.zac.MoePeekPlus")
        #expect(info["CFBundleDisplayName"] as? String == "MoePeekPlus")
        #expect(info["SUFeedURL"] == nil)
        #expect(info["SUPublicEDKey"] == nil)

        let urlTypes = try #require(info["CFBundleURLTypes"] as? [[String: Any]])
        let schemes = urlTypes.flatMap { ($0["CFBundleURLSchemes"] as? [String]) ?? [] }
        let names = urlTypes.compactMap { $0["CFBundleURLName"] as? String }
        #expect(schemes == ["moepeekplus", "mopeekplus"])
        #expect(names == ["com.zac.MoePeekPlus"])

        let ats = try #require(info["NSAppTransportSecurity"] as? [String: Any])
        #expect(ats["NSAllowsArbitraryLoads"] as? Bool == true)
        #expect(ats["NSAllowsLocalNetworking"] as? Bool == true)
    }

    @Test func updaterControllerIsPermanentlyDisabled() {
        let updater = UpdaterController()
        #expect(!updater.isUpdatesEnabled)
        #expect(!updater.canCheckForUpdates)
        #expect(!updater.automaticallyChecksForUpdates)

        updater.automaticallyChecksForUpdates = true
        #expect(!updater.automaticallyChecksForUpdates)
        updater.checkForUpdates()
        #expect(!updater.canCheckForUpdates)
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
