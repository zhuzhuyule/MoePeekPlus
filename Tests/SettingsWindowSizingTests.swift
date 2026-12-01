import AppKit
import Defaults
import SwiftUI
import Testing
@testable import MoePeekPlus

@Suite("SettingsWindowSizing & Adaptive Persistence", .serialized)
struct SettingsWindowSizingTests {
    private let standardScreen = NSRect(x: 0, y: 40, width: 1512, height: 900)
    private let compact13InchScreen = NSRect(x: 0, y: 50, width: 1280, height: 700)
    private let ultraSmallScreen = NSRect(x: 0, y: 20, width: 680, height: 500)
    private let large4KScreen = NSRect(x: 0, y: 40, width: 2560, height: 1380)
    private let leftSecondaryScreen = NSRect(x: -1440, y: -120, width: 1440, height: 840)

    @Test("Default constants and uncustomized resolution return 880x700 with 760x560 floor")
    func defaultSizeAndFloorOnStandardScreen() {
        #expect(SettingsWindowSizing.minContentSize == NSSize(width: 760, height: 560))
        #expect(SettingsWindowSizing.defaultContentSize == NSSize(width: 880, height: 700))

        let resolved = SettingsWindowSizing.resolvedContentSize(
            persistedWidth: 0,
            persistedHeight: 0,
            visibleFrame: standardScreen
        )
        #expect(resolved == NSSize(width: 880, height: 700))

        let minSize = SettingsWindowSizing.effectiveMinContentSize(visibleFrame: standardScreen)
        #expect(minSize == NSSize(width: 760, height: 560))
    }

    @Test("Persisted values smaller than minimum are clamped up to 760x560 on normal screens")
    func clampsBelowMinimumToFloor() {
        let resolved = SettingsWindowSizing.resolvedContentSize(
            persistedWidth: 500,
            persistedHeight: 380,
            visibleFrame: standardScreen
        )
        #expect(resolved == NSSize(width: 760, height: 560))
    }

    @Test("Invalid persisted values (0, negative, NaN, infinity) fall back to 880x700 then clamp")
    func invalidPersistedValuesFallBackToDefault() {
        let invalidPairs: [(Double, Double)] = [
            (0, 0),
            (-100, 700),
            (900, -50),
            (.nan, 700),
            (900, .nan),
            (.infinity, 700),
            (900, -.infinity),
            (0, 820),
            (920, 0),
        ]

        for (width, height) in invalidPairs {
            #expect(SettingsWindowSizing.sanitizedPersistedSize(width: width, height: height) == nil)
            let resolved = SettingsWindowSizing.resolvedContentSize(
                persistedWidth: width,
                persistedHeight: height,
                visibleFrame: standardScreen
            )
            #expect(resolved == NSSize(width: 880, height: 700))
        }
    }

    @Test("13-inch compact, ultra-small, and negative-origin secondary screens stay inside visibleFrame")
    func compactUltraSmallAndMultiMonitorClamping() {
        // 13" scaled screen (1280 x 700 visibleFrame): width stays 880, height clamps to 700 - 40 - 28 = 632.
        let compactResolved = SettingsWindowSizing.resolvedContentSize(
            persistedWidth: 0,
            persistedHeight: 0,
            visibleFrame: compact13InchScreen
        )
        #expect(compactResolved.width == 880)
        #expect(compactResolved.height == 632)
        #expect(compactResolved.height + SettingsWindowSizing.defaultChromeHeight <= compact13InchScreen.height)
        #expect(SettingsWindowSizing.effectiveMinContentSize(visibleFrame: compact13InchScreen) == NSSize(width: 760, height: 560))

        // Extreme tiny display (680 x 500): effective min and resolved size both shrink below 760x560 so nothing overflows.
        let tinyMin = SettingsWindowSizing.effectiveMinContentSize(visibleFrame: ultraSmallScreen)
        let tinyResolved = SettingsWindowSizing.resolvedContentSize(
            persistedWidth: 0,
            persistedHeight: 0,
            visibleFrame: ultraSmallScreen
        )
        #expect(tinyMin.width <= ultraSmallScreen.width)
        #expect(tinyMin.height + SettingsWindowSizing.defaultChromeHeight <= ultraSmallScreen.height)
        #expect(tinyResolved == tinyMin)

        // Multi-monitor negative-origin secondary display: centered outer frame fits strictly inside visibleFrame.
        let secondarySize = SettingsWindowSizing.resolvedContentSize(
            persistedWidth: 1100,
            persistedHeight: 740,
            visibleFrame: leftSecondaryScreen
        )
        let placed = SettingsWindowSizing.centeredWindowFrame(
            contentSize: secondarySize,
            visibleFrame: leftSecondaryScreen
        )
        #expect(placed.minX >= leftSecondaryScreen.minX)
        #expect(placed.maxX <= leftSecondaryScreen.maxX)
        #expect(placed.minY >= leftSecondaryScreen.minY)
        #expect(placed.maxY <= leftSecondaryScreen.maxY)
    }

    @Test("Large user-resized dimensions are preserved on big displays and re-clamped on smaller displays")
    func preservesLargeUserSizeAndReclampsWhenScreenShrinks() {
        let enlarged = SettingsWindowSizing.resolvedContentSize(
            persistedWidth: 1420,
            persistedHeight: 1040,
            visibleFrame: large4KScreen
        )
        #expect(enlarged == NSSize(width: 1420, height: 1040))

        let reclampedOn13Inch = SettingsWindowSizing.resolvedContentSize(
            persistedWidth: Double(enlarged.width),
            persistedHeight: Double(enlarged.height),
            visibleFrame: compact13InchScreen
        )
        #expect(reclampedOn13Inch.width <= compact13InchScreen.width - SettingsWindowSizing.screenSafetyMargin)
        #expect(
            reclampedOn13Inch.height + SettingsWindowSizing.defaultChromeHeight
                <= compact13InchScreen.height - SettingsWindowSizing.screenSafetyMargin
        )
        #expect(reclampedOn13Inch.width >= SettingsWindowSizing.minContentSize.width)
        #expect(reclampedOn13Inch.height >= SettingsWindowSizing.minContentSize.height)
    }

    @Test("Defaults persistence round-trip saves valid sizes and ignores miniaturized or invalid sizes")
    func defaultsPersistenceRoundTripAndGuards() {
        let savedWidth = Defaults[.settingsWindowWidth]
        let savedHeight = Defaults[.settingsWindowHeight]
        defer {
            Defaults[.settingsWindowWidth] = savedWidth
            Defaults[.settingsWindowHeight] = savedHeight
        }

        Defaults[.settingsWindowWidth] = 0
        Defaults[.settingsWindowHeight] = 0

        // Unset defaults resolve to 880x700.
        #expect(
            SettingsWindowSizing.resolvedContentSizeFromDefaults(visibleFrame: large4KScreen)
                == NSSize(width: 880, height: 700)
        )

        // Valid enlarged user size persists and restores verbatim.
        SettingsWindowSizing.persistContentSize(NSSize(width: 1184.4, height: 836.6), isMiniaturized: false)
        #expect(Defaults[.settingsWindowWidth] == 1184)
        #expect(Defaults[.settingsWindowHeight] == 837)
        #expect(
            SettingsWindowSizing.resolvedContentSizeFromDefaults(visibleFrame: large4KScreen)
                == NSSize(width: 1184, height: 837)
        )

        // Miniaturized or invalid sizes must NOT overwrite valid persisted dimensions.
        SettingsWindowSizing.persistContentSize(NSSize(width: 200, height: 100), isMiniaturized: true)
        SettingsWindowSizing.persistContentSize(NSSize(width: 0, height: 600), isMiniaturized: false)
        SettingsWindowSizing.persistContentSize(NSSize(width: CGFloat.nan, height: 600), isMiniaturized: false)
        SettingsWindowSizing.persistContentSize(NSSize(width: -10, height: -20), isMiniaturized: false)
        #expect(Defaults[.settingsWindowWidth] == 1184)
        #expect(Defaults[.settingsWindowHeight] == 837)
    }

    @Test("SettingsView and all tabs render offscreen at minimum and enlarged sizes without mutating host frame")
    @MainActor
    func offscreenHostingAtMinAndEnlargedSizesPreservesFrameAcrossTabs() {
        let originalTab = Defaults[.selectedSettingsTab]
        defer { Defaults[.selectedSettingsTab] = originalTab }

        let registry = TranslationProviderRegistry.builtIn()
        let ttsRegistry = TTSProviderRegistry(providers: [AppleTTSProvider()])
        let ttsCoordinator = TTSCoordinator(registry: ttsRegistry)

        let rootView = SettingsView(
            registry: registry,
            ttsRegistry: ttsRegistry,
            ttsCoordinator: ttsCoordinator,
            updaterController: nil
        )
        let hostingView = NSHostingView(rootView: rootView)
        hostingView.sizingOptions = []

        for size in [SettingsWindowSizing.minContentSize, NSSize(width: 1220, height: 860)] {
            let expectedFrame = NSRect(origin: .zero, size: size)
            hostingView.frame = expectedFrame

            for tab in SettingsTab.allCases {
                Defaults[.selectedSettingsTab] = tab
                hostingView.layoutSubtreeIfNeeded()
                #expect(hostingView.frame.size == size)
            }
        }
    }
}
