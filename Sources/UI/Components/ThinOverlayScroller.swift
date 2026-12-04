import AppKit
import SwiftUI

/// Refined thin overlay scrollbar for MoePeekPlus popup scroll areas.
/// - Inherits `NSScroller` to preserve `AppDelegate`'s `view is NSScroller` hit-test contract.
/// - Draws a completely transparent track (no heavy gray legacy slot even when a mouse is attached).
/// - Renders a subtle 4pt capsule knob (widening to 6pt on hover/drag), inset 2pt from the trailing edge.
/// - Never mutates frames, contentInsets, or SwiftUI state inside `layout()` / `draw(_:)`.
final class ThinOverlayScroller: NSScroller {
    private static let defaultKnobThickness: CGFloat = 4
    private static let hoverKnobThickness: CGFloat = 6
    private static let edgeInset: CGFloat = 2
    private static let longitudinalInset: CGFloat = 2
    private static let minimumKnobLength: CGFloat = 18

    private var isHovered = false
    private var isDragging = false
    private var hoverTrackingArea: NSTrackingArea?

    override class var isCompatibleWithOverlayScrollers: Bool {
        true
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        scrollerStyle = .overlay
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        scrollerStyle = .overlay
    }

    /// Suppress the opaque track/slot entirely so mouse-attached legacy style never draws a gray bar.
    override func drawKnobSlot(in slotRect: NSRect, highlight flag: Bool) {
        // Intentionally empty: transparent overlay track.
    }

    override func drawKnob() {
        let knobRect = rect(for: .knob)
        guard !knobRect.isEmpty, knobRect.width > 0, knobRect.height > 0 else { return }

        let active = isHovered || isDragging
        let thickness = active ? Self.hoverKnobThickness : Self.defaultKnobThickness
        let cornerRadius = thickness * 0.5

        let pillRect: NSRect
        if bounds.height >= bounds.width {
            let maxY = max(bounds.minY + Self.longitudinalInset, knobRect.minY + Self.longitudinalInset)
            let rawHeight = max(knobRect.height - Self.longitudinalInset * 2, Self.minimumKnobLength)
            let clampedHeight = min(rawHeight, max(bounds.height - Self.longitudinalInset * 2, 0))
            let clampedY = min(maxY, max(bounds.minY + Self.longitudinalInset, bounds.maxY - Self.longitudinalInset - clampedHeight))
            let x = max(bounds.minX, bounds.maxX - Self.edgeInset - thickness)
            pillRect = NSRect(x: x, y: clampedY, width: thickness, height: clampedHeight)
        } else {
            let maxX = max(bounds.minX + Self.longitudinalInset, knobRect.minX + Self.longitudinalInset)
            let rawWidth = max(knobRect.width - Self.longitudinalInset * 2, Self.minimumKnobLength)
            let clampedWidth = min(rawWidth, max(bounds.width - Self.longitudinalInset * 2, 0))
            let clampedX = min(maxX, max(bounds.minX + Self.longitudinalInset, bounds.maxX - Self.longitudinalInset - clampedWidth))
            let y = max(bounds.minY, bounds.maxY - Self.edgeInset - thickness)
            pillRect = NSRect(x: clampedX, y: y, width: clampedWidth, height: thickness)
        }

        guard pillRect.width > 0, pillRect.height > 0 else { return }

        let knobColor = active
            ? LightThemeTokens.scrollerKnobHoverNSColor
            : LightThemeTokens.scrollerKnobDefaultNSColor

        effectiveAppearance.performAsCurrentDrawingAppearance {
            knobColor.setFill()
            NSBezierPath(roundedRect: pillRect, xRadius: cornerRadius, yRadius: cornerRadius).fill()
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverTrackingArea {
            removeTrackingArea(hoverTrackingArea)
        }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        hoverTrackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        if !isHovered {
            isHovered = true
            needsDisplay = true
        }
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        if isHovered {
            isHovered = false
            needsDisplay = true
        }
    }

    override func mouseDown(with event: NSEvent) {
        isDragging = true
        needsDisplay = true
        super.mouseDown(with: event)
        isDragging = false
        needsDisplay = true
    }

    /// Idempotently attaches `ThinOverlayScroller` to an `NSScrollView` without triggering
    /// repeated `tile()` passes when already configured.
    @MainActor
    @discardableResult
    static func configure(_ scrollView: NSScrollView, bottomInset: CGFloat = 0) -> ThinOverlayScroller {
        let scroller: ThinOverlayScroller
        if let existing = scrollView.verticalScroller as? ThinOverlayScroller {
            scroller = existing
        } else {
            let created = ThinOverlayScroller()
            scrollView.verticalScroller = created
            scroller = created
        }

        if scrollView.scrollerStyle != .overlay {
            scrollView.scrollerStyle = .overlay
        }
        if !scrollView.autohidesScrollers {
            scrollView.autohidesScrollers = true
        }
        if scrollView.drawsBackground {
            scrollView.drawsBackground = false
        }
        if bottomInset > 0, abs(scrollView.scrollerInsets.bottom - bottomInset) > 0.5 {
            var insets = scrollView.scrollerInsets
            insets.bottom = bottomInset
            scrollView.scrollerInsets = insets
        }
        return scroller
    }
}

// MARK: - One-Shot SwiftUI ScrollView Attachment Probe

private final class PopupScrollbarHostProbeView: NSView {
    var bottomInset: CGFloat = 0
    private var hasConfigured = false

    override var isOpaque: Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil, !hasConfigured else { return }
        if attachIfPossible() {
            hasConfigured = true
        } else {
            DispatchQueue.main.async { [weak self] in
                guard let self, self.window != nil, !self.hasConfigured else { return }
                if self.attachIfPossible() {
                    self.hasConfigured = true
                }
            }
        }
    }

    private func attachIfPossible() -> Bool {
        if let scrollView = enclosingScrollView {
            ThinOverlayScroller.configure(scrollView, bottomInset: bottomInset)
            return true
        }
        if let siblingScrollView = Self.findAdjacentScrollView(from: self) {
            ThinOverlayScroller.configure(siblingScrollView, bottomInset: bottomInset)
            return true
        }
        return false
    }

    private static func findAdjacentScrollView(from view: NSView) -> NSScrollView? {
        var ancestor = view.superview
        var depth = 0
        while let container = ancestor, depth < 3 {
            if let direct = container as? NSScrollView {
                return direct
            }
            if let found = firstDescendantScrollView(in: container, maxDepth: 3) {
                return found
            }
            ancestor = container.superview
            depth += 1
        }
        return nil
    }

    private static func firstDescendantScrollView(in root: NSView, maxDepth: Int) -> NSScrollView? {
        guard maxDepth > 0 else { return nil }
        for subview in root.subviews {
            if let scrollView = subview as? NSScrollView {
                return scrollView
            }
            if let nested = firstDescendantScrollView(in: subview, maxDepth: maxDepth - 1) {
                return nested
            }
        }
        return nil
    }
}

private struct PopupScrollbarHostProbe: NSViewRepresentable {
    let bottomInset: CGFloat

    func makeNSView(context: Context) -> PopupScrollbarHostProbeView {
        let view = PopupScrollbarHostProbeView()
        view.bottomInset = bottomInset
        return view
    }

    func updateNSView(_ nsView: PopupScrollbarHostProbeView, context: Context) {
        // Intentionally avoid touching NSScrollView here to prevent macOS 26 layout/tile loops.
    }
}

extension View {
    /// Installs `ThinOverlayScroller` once when the enclosing or sibling `NSScrollView` moves to a window.
    func refinedPopupScrollbar(bottomInset: CGFloat = 0) -> some View {
        background {
            PopupScrollbarHostProbe(bottomInset: bottomInset)
                .allowsHitTesting(false)
        }
    }
}
