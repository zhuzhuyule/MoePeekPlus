import AppKit

/// A floating, non-activating panel that hosts the trigger ball / 4-action light capsule near the cursor.
final class TriggerIconPanel: NSPanel {
    static let size: CGFloat = TriggerCapsuleMetrics.collapsedWindowSize.width
    /// Elevated one layer above `.floating` (`PopupPanel`) so recursive in-app selection triggers
    /// always appear cleanly on top of the active popup window.
    static let floatingOverlayLevel = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + 1)

    init() {
        let rect = NSRect(origin: .zero, size: TriggerCapsuleMetrics.collapsedWindowSize)
        super.init(
            contentRect: rect,
            styleMask: [.nonactivatingPanel, .borderless],
            backing: .buffered,
            defer: true
        )

        isReleasedWhenClosed = false
        level = Self.floatingOverlayLevel
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        hidesOnDeactivate = false
        isMovableByWindowBackground = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        LightThemeTokens.applyLightAppearance(to: self)
    }

    override var canBecomeKey: Bool { false }
}
