import AppKit
import Defaults
import SwiftUI

/// Manages the Settings window lifecycle using AppKit NSWindow + NSHostingView,
/// avoiding SwiftUI's Settings scene which resets activation policy to .regular
/// on launch and causes the dock icon to appear despite LSUIElement=YES.
@MainActor
final class SettingsWindowController: NSObject, NSWindowDelegate {
    private var window: NSWindow?
    private let registry: TranslationProviderRegistry
    private let ttsRegistry: TTSProviderRegistry
    private let ttsCoordinator: TTSCoordinator
    private let updaterController: UpdaterController?
    private let suppressWindowOrdering: Bool

    init(
        registry: TranslationProviderRegistry,
        ttsRegistry: TTSProviderRegistry,
        ttsCoordinator: TTSCoordinator,
        updaterController: UpdaterController?,
        suppressWindowOrdering: Bool = false
    ) {
        self.registry = registry
        self.ttsRegistry = ttsRegistry
        self.ttsCoordinator = ttsCoordinator
        self.updaterController = updaterController
        self.suppressWindowOrdering = suppressWindowOrdering
    }

    func showWindow(selecting tab: SettingsTab) {
        Defaults[.selectedSettingsTab] = tab
        showWindow()
    }

    func showWindow() {
        if let window {
            if window.isMiniaturized {
                window.deminiaturize(nil)
            }
            if window.isVisible {
                if !suppressWindowOrdering {
                    NSApp.activate(ignoringOtherApps: true)
                    window.makeKeyAndOrderFront(nil)
                }
                return
            }
        }

        let settingsView = SettingsView(
            registry: registry,
            ttsRegistry: ttsRegistry,
            ttsCoordinator: ttsCoordinator,
            updaterController: updaterController
        )
        let hostingView = NSHostingView(rootView: settingsView)
        // Prevent SwiftUI intrinsic size from locking NSWindow or snapping window height on tab switch.
        hostingView.sizingOptions = []

        let targetScreen = Self.activeScreen()
        let visibleFrame = targetScreen?.visibleFrame

        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: SettingsWindowSizing.defaultContentSize),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "MoePeekPlus \(String(localized: "Settings"))"
        window.collectionBehavior.insert(.fullScreenNone)
        LightThemeTokens.applyLightAppearance(to: window)
        window.contentView = hostingView

        let chromeHeight = Self.chromeHeight(for: window)
        let effectiveMinSize = SettingsWindowSizing.effectiveMinContentSize(
            visibleFrame: visibleFrame,
            chromeHeight: chromeHeight
        )
        let initialContentSize = SettingsWindowSizing.resolvedContentSizeFromDefaults(
            visibleFrame: visibleFrame,
            chromeHeight: chromeHeight
        )

        window.contentMinSize = effectiveMinSize
        window.setContentSize(initialContentSize)

        if let visibleFrame {
            let targetFrame = SettingsWindowSizing.centeredWindowFrame(
                contentSize: initialContentSize,
                chromeHeight: chromeHeight,
                visibleFrame: visibleFrame
            )
            window.setFrame(targetFrame, display: false)
        } else {
            window.center()
        }

        window.isReleasedWhenClosed = false
        window.delegate = self
        self.window = window

        if !suppressWindowOrdering {
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
        }
    }

    // MARK: - Helpers

    private static func activeScreen() -> NSScreen? {
        let mouseLocation = NSEvent.mouseLocation
        return NSScreen.screens.first(where: { NSMouseInRect(mouseLocation, $0.frame, false) })
            ?? NSScreen.main
            ?? NSScreen.screens.first
    }

    private static func chromeHeight(for window: NSWindow) -> CGFloat {
        let sampleContent = NSRect(origin: .zero, size: SettingsWindowSizing.defaultContentSize)
        let frameRect = window.frameRect(forContentRect: sampleContent)
        return max(0, frameRect.height - sampleContent.height)
    }

    private func persistCurrentWindowSize(from window: NSWindow) {
        SettingsWindowSizing.persistContentSize(
            window.contentLayoutRect.size,
            isMiniaturized: window.isMiniaturized
        )
    }

    // MARK: - NSWindowDelegate

    nonisolated func windowDidEndLiveResize(_: Notification) {
        MainActor.assumeIsolated {
            guard let window = self.window else { return }
            self.persistCurrentWindowSize(from: window)
        }
    }

    nonisolated func windowDidChangeScreen(_: Notification) {
        MainActor.assumeIsolated {
            guard let window = self.window else { return }
            let chromeHeight = Self.chromeHeight(for: window)
            window.contentMinSize = SettingsWindowSizing.effectiveMinContentSize(
                visibleFrame: window.screen?.visibleFrame,
                chromeHeight: chromeHeight
            )
        }
    }

    nonisolated func windowWillClose(_: Notification) {
        MainActor.assumeIsolated {
            if let closingWindow = self.window {
                self.persistCurrentWindowSize(from: closingWindow)
            }
            self.window?.contentView = nil
            self.window = nil
            if !Defaults[.showInDock] {
                NSApp.setActivationPolicy(.accessory)
            }
        }
    }
}
