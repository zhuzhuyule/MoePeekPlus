import AppKit

/// A floating, non-activating panel that hosts the trigger ball / 4-action light capsule near the cursor.
final class TriggerIconPanel: NSPanel {
    static let size: CGFloat = TriggerCapsuleMetrics.collapsedWindowSize.width

    init() {
        let rect = NSRect(origin: .zero, size: TriggerCapsuleMetrics.collapsedWindowSize)
        super.init(
            contentRect: rect,
            styleMask: [.nonactivatingPanel, .borderless],
            backing: .buffered,
            defer: true
        )

        isReleasedWhenClosed = false
        level = .floating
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
