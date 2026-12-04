import AppKit
import Defaults
import SwiftUI
import Testing
@testable import MoePeekPlus

private final class UnconstrainedOffscreenWindow: NSWindow {
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        frameRect
    }
}

@Suite("SettingsWindowSizing & Adaptive Persistence", .serialized)
struct SettingsWindowSizingTests {
    @MainActor
    private static func pumpMainRunLoop(for duration: TimeInterval) {
        _ = RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(duration))
    }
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

    @Test("Offscreen GeneralSettingsView at 1209x945 with non-step persisted height converges cleanly without control churn")
    @MainActor
    func offscreenGeneralSettingsRunLoopConvergesWithoutControlChurn() async {
        let originalTab = Defaults[.selectedSettingsTab]
        let originalHeight = Defaults[.popupDefaultHeight]
        let originalWidth = Defaults[.popupDefaultWidth]
        let originalMarkdown = Defaults[.renderMarkdownResults]
        defer {
            Defaults[.selectedSettingsTab] = originalTab
            Defaults[.popupDefaultHeight] = originalHeight
            Defaults[.popupDefaultWidth] = originalWidth
            Defaults[.renderMarkdownResults] = originalMarkdown
        }

        Defaults[.selectedSettingsTab] = .general
        Defaults[.popupDefaultHeight] = 558
        Defaults[.popupDefaultWidth] = 445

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

        let targetSize = NSSize(width: 1209, height: 945)
        let window = UnconstrainedOffscreenWindow(
            contentRect: NSRect(x: 100, y: 100, width: targetSize.width, height: targetSize.height),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        LightThemeTokens.applyLightAppearance(to: window)
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        window.contentView = hostingView
        window.setContentSize(targetSize)
        window.orderBack(nil)
        defer {
            window.contentView = nil
            window.orderOut(nil)
        }
        window.layoutIfNeeded()
        window.displayIfNeeded()

        func collectViews<T: NSView>(in view: NSView, type: T.Type) -> [T] {
            var result: [T] = []
            if let v = view as? T { result.append(v) }
            for sub in view.subviews {
                result.append(contentsOf: collectViews(in: sub, type: type))
            }
            return result
        }

        // Allow onAppear + async system font family load to settle.
        for _ in 0..<5 {
            Self.pumpMainRunLoop(for: 0.015)
            window.layoutIfNeeded()
        }
        try? await Task.sleep(for: .milliseconds(120))
        for _ in 0..<4 {
            Self.pumpMainRunLoop(for: 0.015)
            window.layoutIfNeeded()
        }

        let baselinePopups = Set(collectViews(in: hostingView, type: NSPopUpButton.self).map(ObjectIdentifier.init))
        let baselineSliders = Set(collectViews(in: hostingView, type: NSSlider.self).map(ObjectIdentifier.init))
        #expect(!baselinePopups.isEmpty)
        #expect(baselineSliders.count >= 4)

        // Scroll across top, middle, and bottom and verify eager VStack never destroys/rebuilds AppKit controls.
        if let scrollView = collectViews(in: hostingView, type: NSScrollView.self).first,
           let docView = scrollView.documentView
        {
            let maxY = max(0, docView.bounds.height - scrollView.contentView.bounds.height)
            for frac in [0.0, 0.35, 0.7, 1.0, 0.0] {
                scrollView.contentView.scroll(to: NSPoint(x: 0, y: maxY * frac))
                scrollView.reflectScrolledClipView(scrollView.contentView)
                window.layoutIfNeeded()
                CATransaction.flush()
                Self.pumpMainRunLoop(for: 0.01)

                let currentPopups = Set(collectViews(in: hostingView, type: NSPopUpButton.self).map(ObjectIdentifier.init))
                let currentSliders = Set(collectViews(in: hostingView, type: NSSlider.self).map(ObjectIdentifier.init))
                #expect(currentPopups == baselinePopups)
                #expect(currentSliders == baselineSliders)
            }
        }

        // Mutating an unrelated @Default must not rebuild AppKit controls or alter persisted non-step slider values.
        let convergenceStart = CFAbsoluteTimeGetCurrent()
        for _ in 0..<6 {
            Defaults[.renderMarkdownResults].toggle()
            Self.pumpMainRunLoop(for: 0.01)
            window.layoutIfNeeded()
            CATransaction.flush()
        }
        let elapsed = CFAbsoluteTimeGetCurrent() - convergenceStart
        #expect(elapsed < 2.0)
        #expect(!hostingView.needsLayout)
        #expect(hostingView.frame.size == targetSize)
        #expect(Defaults[.popupDefaultHeight] == 558)
        #expect(Defaults[.popupDefaultWidth] == 445)
        #expect(Set(collectViews(in: hostingView, type: NSPopUpButton.self).map(ObjectIdentifier.init)) == baselinePopups)
        #expect(Set(collectViews(in: hostingView, type: NSSlider.self).map(ObjectIdentifier.init)) == baselineSliders)
    }

    @Test("SettingsSliderBinding rounds, clamps, aligns steps, and suppresses redundant writes")
    func sliderBindingNormalizationAndIdempotentWrites() {
        final class Box<T>: @unchecked Sendable {
            var value: T
            var writeCount = 0
            init(_ value: T) { self.value = value }
        }

        // Int slider (e.g. popupDefaultHeight 200...800 step 10 with non-step persisted 558)
        let heightBox = Box(558)
        let heightBinding = SettingsSliderBinding.intBinding(
            Binding(
                get: { heightBox.value },
                set: {
                    heightBox.value = $0
                    heightBox.writeCount += 1
                }
            ),
            in: 200...800,
            step: 10
        )

        #expect(heightBinding.wrappedValue == 560.0)
        // Re-emitting aligned value or same bucket must not mutate persisted 558.
        heightBinding.wrappedValue = 560.0
        heightBinding.wrappedValue = 558.4
        #expect(heightBox.value == 558)
        #expect(heightBox.writeCount == 0)

        // Rounding instead of Int($0) truncation: 569.6 -> 570.
        heightBinding.wrappedValue = 569.6
        #expect(heightBox.value == 570)
        #expect(heightBox.writeCount == 1)

        // Redundant write with same snapped value is ignored.
        heightBinding.wrappedValue = 570.0
        #expect(heightBox.writeCount == 1)

        // Out-of-bounds and non-finite clamping.
        heightBinding.wrappedValue = 9999
        #expect(heightBox.value == 800)
        heightBinding.wrappedValue = -50
        #expect(heightBox.value == 200)
        #expect(SettingsSliderBinding.snappedInt(.nan, in: 200...800, step: 10) == 200)
        #expect(SettingsSliderBinding.snappedInt(.infinity, in: 200...800, step: 10) == 200)

        // Double slider (e.g. smartModeForeignThreshold 0.60...0.95 step 0.05)
        let thresholdBox = Box(0.73)
        let thresholdBinding = SettingsSliderBinding.doubleBinding(
            Binding(
                get: { thresholdBox.value },
                set: {
                    thresholdBox.value = $0
                    thresholdBox.writeCount += 1
                }
            ),
            in: 0.60...0.95,
            step: 0.05
        )

        #expect(abs(thresholdBinding.wrappedValue - 0.75) < 1e-6)
        thresholdBinding.wrappedValue = 0.7500001
        #expect(thresholdBox.value == 0.73)
        #expect(thresholdBox.writeCount == 0)

        thresholdBinding.wrappedValue = 0.849
        #expect(abs(thresholdBox.value - 0.85) < 1e-6)
        #expect(thresholdBox.writeCount == 1)

        thresholdBinding.wrappedValue = 0.85
        #expect(thresholdBox.writeCount == 1)

        thresholdBinding.wrappedValue = 1.5
        #expect(abs(thresholdBox.value - 0.95) < 1e-6)
    }

    @Test("TargetLanguageSettingsView onAppear reconciliation is idempotent for valid defaults and repairs invalid defaults")
    @MainActor
    func targetLanguageReconcileIsIdempotent() {
        let originalTarget = Defaults[.targetLanguage]
        let originalFavorites = Defaults[.favoriteTargetLanguages]
        defer {
            Defaults[.targetLanguage] = originalTarget
            Defaults[.favoriteTargetLanguages] = originalFavorites
        }

        // Case 1: Already valid persisted values should remain unchanged with zero spurious mutations.
        let validFavorites = SupportedLanguages.defaultTargetCodes
        let validTarget = validFavorites[0]
        Defaults[.favoriteTargetLanguages] = validFavorites
        Defaults[.targetLanguage] = validTarget

        let validHost = NSHostingView(rootView: TargetLanguageSettingsView())
        let window = NSWindow(
            contentRect: NSRect(x: 100, y: 100, width: 600, height: 300),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        window.contentView = validHost
        window.orderBack(nil)
        defer {
            window.contentView = nil
            window.orderOut(nil)
        }

        for _ in 0..<5 {
            Self.pumpMainRunLoop(for: 0.01)
            window.layoutIfNeeded()
        }
        #expect(Defaults[.favoriteTargetLanguages] == validFavorites)
        #expect(Defaults[.targetLanguage] == validTarget)

        // Case 2: Invalid persisted values are reconciled once to valid defaults.
        Defaults[.favoriteTargetLanguages] = []
        Defaults[.targetLanguage] = "invalid-lang-code"

        let repairHost = NSHostingView(rootView: TargetLanguageSettingsView())
        window.contentView = repairHost
        for _ in 0..<5 {
            Self.pumpMainRunLoop(for: 0.01)
            window.layoutIfNeeded()
        }
        #expect(Defaults[.favoriteTargetLanguages] == SupportedLanguages.defaultTargetCodes)
        #expect(Defaults[.targetLanguage] == SupportedLanguages.defaultTargetCodes[0])
    }

    @Test("All Settings tabs converge across RunLoop offscreen at 1209x945 without frame drift")
    @MainActor
    func offscreenAllSettingsTabsConvergeAcrossRunLoop() {
        let originalTab = Defaults[.selectedSettingsTab]
        defer { Defaults[.selectedSettingsTab] = originalTab }

        let registry = TranslationProviderRegistry.builtIn()
        let ttsRegistry = TTSProviderRegistry(providers: [AppleTTSProvider()])
        let ttsCoordinator = TTSCoordinator(registry: ttsRegistry)

        let hostingView = NSHostingView(
            rootView: SettingsView(
                registry: registry,
                ttsRegistry: ttsRegistry,
                ttsCoordinator: ttsCoordinator,
                updaterController: nil
            )
        )
        hostingView.sizingOptions = []

        let targetSize = NSSize(width: 1209, height: 945)
        let window = UnconstrainedOffscreenWindow(
            contentRect: NSRect(x: 100, y: 100, width: targetSize.width, height: targetSize.height),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        LightThemeTokens.applyLightAppearance(to: window)
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        window.contentView = hostingView
        window.setContentSize(targetSize)
        window.orderBack(nil)
        defer {
            window.contentView = nil
            window.orderOut(nil)
        }

        let start = CFAbsoluteTimeGetCurrent()
        for tab in SettingsTab.allCases {
            Defaults[.selectedSettingsTab] = tab
            for _ in 0..<3 {
                Self.pumpMainRunLoop(for: 0.01)
                window.layoutIfNeeded()
                CATransaction.flush()
            }
            #expect(hostingView.frame.size == targetSize)
        }
        #expect(CFAbsoluteTimeGetCurrent() - start < 4.0)
    }
}
