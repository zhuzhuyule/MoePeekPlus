import AppKit
import Defaults

/// Three-tier fallback strategy for grabbing selected text:
/// 1. Accessibility API (most apps)
/// 2. AppleScript (Safari-specific)
/// 3. Clipboard simulation (universal fallback)
enum TextSelectionManager {
    /// Rich capture needs ⌘C simulation, which only the full detection mode permits.
    static var isRichCaptureEnabled: Bool {
        Defaults[.captureRichText] && Defaults[.textDetectionMode] == .full
    }

    /// Returns `true` when the current process is active and its key window's `firstResponder`
    /// resides inside a secure text control or `SelectionMonitorSecureBarrier` (including a
    /// revealed HMAC secret key field and its shared field editor).
    @MainActor
    static func isBlockedByLocalSecureResponder(
        isCurrentAppActive: Bool = NSRunningApplication.current.isActive,
        firstResponder: NSResponder? = NSApp.keyWindow?.firstResponder
    ) -> Bool {
        guard isCurrentAppActive else { return false }
        return SelectionMonitor.isSecureTextResponder(firstResponder)
    }

    @MainActor
    static func grabSelectedText() async -> String? {
        await grabSelectedText(
            isCurrentAppActive: NSRunningApplication.current.isActive,
            firstResponder: NSApp.keyWindow?.firstResponder
        )
    }

    @MainActor
    static func grabSelectedText(
        isCurrentAppActive: Bool,
        firstResponder: NSResponder?
    ) async -> String? {
        if isBlockedByLocalSecureResponder(
            isCurrentAppActive: isCurrentAppActive,
            firstResponder: firstResponder
        ) {
            return nil
        }

        // Tier 1: Accessibility API
        if let text = AccessibilityGrabber.grabSelectedText() {
            return text
        }

        // Tier 2: Safari AppleScript
        if let text = await AppleScriptGrabber.grabFromSafari() {
            return text
        }

        // Tier 3: Clipboard simulation
        return await ClipboardGrabber.grabViaClipboard()
    }

    /// Rich capture goes straight to the clipboard because the Accessibility API only exposes
    /// plain text. When the copy yields nothing, the plain-text tiers run as usual.
    @MainActor
    static func grabSelectedDocument() async -> RichSourceDocument? {
        await grabSelectedDocument(
            isCurrentAppActive: NSRunningApplication.current.isActive,
            firstResponder: NSApp.keyWindow?.firstResponder
        )
    }

    @MainActor
    static func grabSelectedDocument(
        isCurrentAppActive: Bool,
        firstResponder: NSResponder?
    ) async -> RichSourceDocument? {
        if isBlockedByLocalSecureResponder(
            isCurrentAppActive: isCurrentAppActive,
            firstResponder: firstResponder
        ) {
            return nil
        }

        if isRichCaptureEnabled, let document = await ClipboardGrabber.grabRichViaClipboard() {
            return document
        }
        return await grabSelectedText(
            isCurrentAppActive: isCurrentAppActive,
            firstResponder: firstResponder
        ).map(RichSourceDocument.plain)
    }
}
