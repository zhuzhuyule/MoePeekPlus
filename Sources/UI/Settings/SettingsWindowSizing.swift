import AppKit
import Defaults
import Foundation

/// Pure geometry, clamping, placement, and persistence helpers for the Settings window.
/// Kept UI-independent so every edge case (default size, minimum floor, invalid persisted
/// values, 13" / tiny / multi-monitor visibleFrame clamping, and persistence round-trip)
/// can be verified deterministically in unit tests without spawning AppKit windows.
enum SettingsWindowSizing: Sendable {
    /// Minimum usable content size on standard displays.
    static let minContentSize = NSSize(width: 760, height: 560)

    /// Spacious initial default content size on first launch (or after reset).
    static let defaultContentSize = NSSize(width: 880, height: 700)

    /// Total horizontal and vertical safety margin reserved inside `screen.visibleFrame`
    /// (20pt per edge) so titlebar and resize edges remain comfortably accessible.
    static let screenSafetyMargin: CGFloat = 40

    /// Fallback macOS titled-window chrome height (titlebar) when no live `NSWindow` exists.
    static let defaultChromeHeight: CGFloat = 28

    /// Sanitizes raw persisted width/height values.
    /// Returns `nil` for unset (`0`), negative, `NaN`, or infinite values so callers fall
    /// back cleanly to `defaultContentSize`.
    static func sanitizedPersistedSize(width: Double, height: Double) -> NSSize? {
        guard width.isFinite, height.isFinite, width > 0, height > 0 else {
            return nil
        }
        return NSSize(width: CGFloat(width), height: CGFloat(height))
    }

    /// Computes the maximum safe content size that fits inside `visibleFrame` with breathing
    /// room (`screenSafetyMargin`), accounting for window titlebar `chromeHeight`.
    /// Returns `nil` when `visibleFrame` is absent or invalid.
    static func maxSafeContentSize(
        visibleFrame: NSRect?,
        chromeHeight: CGFloat = defaultChromeHeight
    ) -> NSSize? {
        guard let visibleFrame,
              visibleFrame.width.isFinite,
              visibleFrame.height.isFinite,
              visibleFrame.width > 0,
              visibleFrame.height > 0
        else {
            return nil
        }

        let safeChrome = chromeHeight.isFinite && chromeHeight >= 0 ? chromeHeight : defaultChromeHeight
        let availableWidth: CGFloat = visibleFrame.width > screenSafetyMargin * 2
            ? visibleFrame.width - screenSafetyMargin
            : visibleFrame.width
        let availableFrameHeight: CGFloat = visibleFrame.height > (screenSafetyMargin * 2 + safeChrome)
            ? visibleFrame.height - screenSafetyMargin
            : visibleFrame.height
        let availableContentHeight = max(1, availableFrameHeight - safeChrome)

        return NSSize(
            width: max(1, availableWidth.rounded(.down)),
            height: max(1, availableContentHeight.rounded(.down))
        )
    }

    /// Returns the effective `contentMinSize` for `NSWindow`.
    /// On normal screens this equals `minContentSize` (`760 × 560`).
    /// On unusually small displays whose `visibleFrame` is smaller than `minContentSize`,
    /// this shrinks down to `maxSafeContentSize` so the window never overflows the screen.
    static func effectiveMinContentSize(
        visibleFrame: NSRect?,
        chromeHeight: CGFloat = defaultChromeHeight
    ) -> NSSize {
        guard let maxSafe = maxSafeContentSize(visibleFrame: visibleFrame, chromeHeight: chromeHeight) else {
            return minContentSize
        }
        return NSSize(
            width: min(minContentSize.width, maxSafe.width),
            height: min(minContentSize.height, maxSafe.height)
        )
    }

    /// Resolves the initial/restored content size from persisted values and target screen.
    /// - Falls back to `defaultContentSize` (`880 × 700`) when persisted values are unset or invalid.
    /// - Clamps to `[effectiveMinContentSize, maxSafeContentSize]` so normal displays guarantee
    ///   `>= 760 × 560` while preserving large user-resized windows up to screen safe bounds,
    ///   and compact/multi-monitor displays never overflow `visibleFrame`.
    static func resolvedContentSize(
        persistedWidth: Double,
        persistedHeight: Double,
        visibleFrame: NSRect?,
        chromeHeight: CGFloat = defaultChromeHeight
    ) -> NSSize {
        let base = sanitizedPersistedSize(width: persistedWidth, height: persistedHeight) ?? defaultContentSize
        let minSize = effectiveMinContentSize(visibleFrame: visibleFrame, chromeHeight: chromeHeight)

        var width = max(base.width, minSize.width)
        var height = max(base.height, minSize.height)

        if let maxSafe = maxSafeContentSize(visibleFrame: visibleFrame, chromeHeight: chromeHeight) {
            width = min(width, maxSafe.width)
            height = min(height, maxSafe.height)
        }

        return NSSize(width: width.rounded(), height: height.rounded())
    }

    /// Computes a centered outer `NSWindow` frame inside `visibleFrame` and guarantees the
    /// resulting rectangle stays completely within `visibleFrame` (including secondary displays
    /// with negative origins).
    static func centeredWindowFrame(
        contentSize: NSSize,
        chromeHeight: CGFloat = defaultChromeHeight,
        visibleFrame: NSRect
    ) -> NSRect {
        let safeChrome = chromeHeight.isFinite && chromeHeight >= 0 ? chromeHeight : defaultChromeHeight
        let frameWidth = min(max(1, contentSize.width), visibleFrame.width)
        let frameHeight = min(max(1, contentSize.height + safeChrome), visibleFrame.height)

        let centeredX = visibleFrame.origin.x + (visibleFrame.width - frameWidth) / 2
        let centeredY = visibleFrame.origin.y + (visibleFrame.height - frameHeight) / 2

        let maxOriginX = max(visibleFrame.minX, visibleFrame.maxX - frameWidth)
        let maxOriginY = max(visibleFrame.minY, visibleFrame.maxY - frameHeight)

        let clampedX = min(max(centeredX, visibleFrame.minX), maxOriginX).rounded()
        let clampedY = min(max(centeredY, visibleFrame.minY), maxOriginY).rounded()

        return NSRect(x: clampedX, y: clampedY, width: frameWidth.rounded(), height: frameHeight.rounded())
    }

    /// Returns `true` when `contentSize` is a valid non-miniaturized size safe to persist.
    static func shouldPersist(contentSize: NSSize, isMiniaturized: Bool) -> Bool {
        guard !isMiniaturized else { return false }
        return contentSize.width.isFinite
            && contentSize.height.isFinite
            && contentSize.width > 0
            && contentSize.height > 0
    }

    /// Persists a user-adjusted content size into `Defaults` when valid and not miniaturized.
    static func persistContentSize(_ contentSize: NSSize, isMiniaturized: Bool = false) {
        guard shouldPersist(contentSize: contentSize, isMiniaturized: isMiniaturized) else { return }
        Defaults[.settingsWindowWidth] = Double(contentSize.width.rounded())
        Defaults[.settingsWindowHeight] = Double(contentSize.height.rounded())
    }

    /// Resolves the initial content size directly from `Defaults`.
    static func resolvedContentSizeFromDefaults(
        visibleFrame: NSRect?,
        chromeHeight: CGFloat = defaultChromeHeight
    ) -> NSSize {
        resolvedContentSize(
            persistedWidth: Defaults[.settingsWindowWidth],
            persistedHeight: Defaults[.settingsWindowHeight],
            visibleFrame: visibleFrame,
            chromeHeight: chromeHeight
        )
    }
}
