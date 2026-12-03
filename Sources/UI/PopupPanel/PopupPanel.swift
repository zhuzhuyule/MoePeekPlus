import AppKit
import SwiftUI

// MARK: - Environment Key

private struct PopupPanelKey: EnvironmentKey {
    static let defaultValue: PopupPanel? = nil
}

extension EnvironmentValues {
    var popupPanel: PopupPanel? {
        get { self[PopupPanelKey.self] }
        set { self[PopupPanelKey.self] = newValue }
    }
}

enum PopupPanelViewIdentifier {
    static let sourceInputTextView = "SourceInputTextView"
    static let pureOCRTextView = "PureOCRTextView"
    static let tempEditorTextView = "TempEditorTextView"
}

/// Conflict-free popup-local keyboard shortcuts (Phase 1 spec).
enum PopupPanelShortcut: Equatable, Sendable {
    case selectSlot(PopupActionSlot)       // ⌘1 ~ ⌘4
    case copyProviderCard(Int)             // ⌘⇧1 ~ ⌘⇧9 (0-based index)
    case quickCopy                         // ⌘C (only when no active text selection)
    case copyFullResult                    // ⌘⇧C
    case copyCleanedResult                 // ⌘⇧N
    case copyAndClose                      // ⌘↵
    case togglePin                         // ⌘P
    case toggleSourceCollapsed             // ⌘E
    case focusLookupInput                  // ⌘L

    /// Pure keyCode + modifier matcher (uses hardware keyCodes so Shift+digit works across layouts).
    static func match(
        keyCode: UInt16,
        charactersIgnoringModifiers: String?,
        modifiers: NSEvent.ModifierFlags,
        hasActiveTextSelection: Bool,
        hasMarkedText: Bool = false
    ) -> PopupPanelShortcut? {
        guard !hasMarkedText else { return nil }

        let relevant = modifiers.intersection([.command, .shift, .option, .control])
        guard relevant.contains(.command),
              !relevant.contains(.option),
              !relevant.contains(.control)
        else { return nil }

        let isShift = relevant.contains(.shift)

        // Digit keyCodes (main row + numeric keypad)
        if let digit = digitForKeyCode(keyCode) {
            if !isShift, let slot = PopupActionSlot.fromShortcutDigit(digit) {
                return .selectSlot(slot)
            }
            if isShift, (1...9).contains(digit) {
                return .copyProviderCard(digit - 1)
            }
            return nil
        }

        // Return / Enter: ⌘↵ copy & close
        if (keyCode == 36 || keyCode == 76), !isShift {
            return .copyAndClose
        }

        let lowerChar = charactersIgnoringModifiers?.lowercased()
        switch (lowerChar, isShift) {
        case ("c", false):
            return hasActiveTextSelection ? nil : .quickCopy
        case ("c", true):
            return .copyFullResult
        case ("n", true):
            return .copyCleanedResult
        case ("p", false):
            return .togglePin
        case ("e", false):
            return .toggleSourceCollapsed
        case ("l", false):
            return .focusLookupInput
        default:
            return nil
        }
    }

    static func digitForKeyCode(_ keyCode: UInt16) -> Int? {
        switch keyCode {
        case 18, 83: 1
        case 19, 84: 2
        case 20, 85: 3
        case 21, 86: 4
        case 23, 87: 5
        case 22, 88: 6
        case 26, 89: 7
        case 28, 91: 8
        case 25, 92: 9
        default: nil
        }
    }
}

/// A floating, non-activating panel for showing translation & multi-action results near the cursor.
final class PopupPanel: NSPanel {
    var onPopupShortcut: ((PopupPanelShortcut) -> Bool)?
    var onCopyResultShortcut: ((Int) -> Bool)?
    var onSwapLanguagesShortcut: ((NSEvent) -> Bool)?
    var onUserResizeEnded: ((_ region: PopupResizeRegion, _ initialFrame: NSRect, _ finalFrame: NSRect) -> Void)?

    /// Tracks an active child `NSPopover` (e.g. Pure OCR 原图预览) for layered `Esc` and click allowlisting.
    /// Strongly retained while shown and cleared on close/delegate callback to avoid premature deallocation.
    var activePopover: NSPopover?
    private var isDismissingPopover = false

    /// Set when `focusSourceInput()` is called before the source text view has been mounted.
    private(set) var pendingSourceInputFocus = false
    /// Set when `focusTempEditorInput()` is called before the temp editor text view has been mounted.
    private(set) var pendingTempEditorFocus = false

    var suppressNextMoveSave: Int = 0
    var isUserResizing = false
    var manualResizeGeneration: Int?

    // Native 8-direction border/corner drag-resize state
    private var activeResizeRegion: PopupResizeRegion?
    private var resizeStartMouseLocation: NSPoint?
    private var resizeStartFrame: NSRect?
    private var isResizeCursorActive = false
    private weak var trackedContentView: NSView?
    private var resizeTrackingArea: NSTrackingArea?

    init(contentRect: NSRect) {
        super.init(
            contentRect: contentRect,
            styleMask: [.nonactivatingPanel, .fullSizeContentView, .borderless, .resizable],
            backing: .buffered,
            defer: true
        )

        level = .floating
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        hidesOnDeactivate = false
        isMovableByWindowBackground = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

        isReleasedWhenClosed = false
        acceptsMouseMovedEvents = true
        minSize = CGSize(width: 280, height: 200)
        maxSize = PopupPanelResizeGeometry.defaultMaxSize
        LightThemeTokens.applySystemAppearance(to: self)

        contentView?.wantsLayer = true
        contentView?.layer?.cornerRadius = 10
        contentView?.layer?.masksToBounds = true
    }

    override var canBecomeKey: Bool { true }

    override var contentView: NSView? {
        didSet {
            installResizeTrackingArea()
        }
    }

    override func close() {
        dismissActivePopoverIfOpen()
        cancelActiveResize()
        super.close()
    }

    override func resignKey() {
        if activeResizeRegion != nil {
            finishActiveResize()
        } else {
            isUserResizing = false
            suppressNextMoveSave = 0
            resetResizeCursorIfNeeded()
        }
        if firstResponder !== self, !(firstResponder is NSTextView) {
            makeFirstResponder(nil)
        }
        super.resignKey()
    }

    /// Invoked by both native border/corner drag-resize and `ResizeGripView` to finish a resize session uniformly.
    func finishUserResize(region: PopupResizeRegion, initialFrame: NSRect) {
        isUserResizing = false
        suppressNextMoveSave = 0
        resetResizeCursorIfNeeded()
        onUserResizeEnded?(region, initialFrame, frame)
    }

    /// Resolves the screen `visibleFrame` containing `referenceFrame` for geometry clamping.
    func visibleFrameForResize(referenceFrame: NSRect) -> NSRect {
        let targetScreen = screen
            ?? NSScreen.screens.first(where: { $0.frame.intersects(referenceFrame) })
            ?? NSScreen.main
            ?? NSScreen.screens.first
        return targetScreen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
    }

    /// Presents a panel-controlled `.applicationDefined` popover so `PopupDismissMonitor` + `PopupPanel`
    /// remain the single source of truth for layered `Esc` handling without `.transient` race conditions.
    @discardableResult
    func presentControlledPopover(
        _ popover: NSPopover,
        relativeTo positioningRect: NSRect,
        of positioningView: NSView,
        preferredEdge: NSRectEdge
    ) -> Bool {
        guard positioningView.window != nil else { return false }
        dismissActivePopoverIfOpen()
        popover.behavior = .applicationDefined
        popover.delegate = self
        activePopover = popover
        popover.show(relativeTo: positioningRect, of: positioningView, preferredEdge: preferredEdge)
        return true
    }

    /// Closes an open child `NSPopover` if present and returns `true` (consuming the first `Esc`).
    @discardableResult
    func dismissActivePopoverIfOpen() -> Bool {
        guard !isDismissingPopover, let popover = activePopover else { return false }
        let wasShown = popover.isShown
        isDismissingPopover = true
        activePopover = nil
        if wasShown {
            popover.performClose(nil)
        }
        isDismissingPopover = false
        return wasShown
    }

    func configureMinimumSize(forLookupMode isLookupMode: Bool) {
        minSize = isLookupMode
            ? CGSize(width: PopupPanelSizing.lookupMinWidth, height: 120)
            : CGSize(width: 280, height: 200)
    }

    func focusSourceInput(selectAll: Bool = false) {
        if let contentView, let textView = findSourceInputTextView(in: contentView) {
            makeKey()
            _ = makeFirstResponder(textView)
            if selectAll {
                textView.selectAll(nil)
            }
            return
        }
        pendingSourceInputFocus = true
    }

    func consumePendingSourceInputFocus(into textView: NSTextView) {
        guard pendingSourceInputFocus else { return }
        pendingSourceInputFocus = false
        Task { @MainActor [weak self, weak textView] in
            guard let self, let textView, textView.window === self else { return }
            self.makeKey()
            _ = self.makeFirstResponder(textView)
        }
    }

    func focusTempEditorInput() {
        if let contentView, let textView = findTempEditorTextView(in: contentView) {
            makeKey()
            _ = makeFirstResponder(textView)
            return
        }
        pendingTempEditorFocus = true
    }

    func consumePendingTempEditorFocus(into textView: NSTextView) {
        guard pendingTempEditorFocus else { return }
        pendingTempEditorFocus = false
        Task { @MainActor [weak self, weak textView] in
            guard let self, let textView, textView.window === self else { return }
            self.makeKey()
            _ = self.makeFirstResponder(textView)
        }
    }

    // MARK: - Selective Window Dragging & Shortcut Dispatch

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown {
            if onSwapLanguagesShortcut?(event) == true {
                return
            }

            let textView = firstResponder as? NSTextView
            let hasSelection = (textView?.selectedRange().length ?? 0) > 0
            let hasMarked = textView?.hasMarkedText() ?? false

            if let shortcut = PopupPanelShortcut.match(
                keyCode: event.keyCode,
                charactersIgnoringModifiers: event.charactersIgnoringModifiers,
                modifiers: event.modifierFlags,
                hasActiveTextSelection: hasSelection,
                hasMarkedText: hasMarked
            ) {
                if onPopupShortcut?(shortcut) == true {
                    return
                }
                if case let .copyProviderCard(index) = shortcut,
                   onCopyResultShortcut?(index) == true {
                    return
                }
            }
        }

        switch event.type {
        case .mouseMoved:
            if activeResizeRegion == nil {
                updateResizeCursor(forWindowPoint: event.locationInWindow)
            }

        case .mouseExited:
            if activeResizeRegion == nil {
                resetResizeCursorIfNeeded()
            }

        case .leftMouseDown:
            let windowBounds = NSRect(origin: .zero, size: frame.size)
            if let region = PopupPanelResizeGeometry.hitTest(
                pointInWindow: event.locationInWindow,
                bounds: windowBounds
            ) {
                activeResizeRegion = region
                resizeStartMouseLocation = NSEvent.mouseLocation
                resizeStartFrame = frame
                isUserResizing = true
                applyResizeCursor(for: region)
                if !isKeyWindow { makeKey() }
                return
            }
            if shouldStartWindowDrag(for: event) {
                performDrag(with: event)
                return
            }
            if !isKeyWindow { makeKey() }

        case .leftMouseDragged:
            if let region = activeResizeRegion,
               let startMouse = resizeStartMouseLocation,
               let startFrame = resizeStartFrame
            {
                let currentMouse = NSEvent.mouseLocation
                let deltaX = currentMouse.x - startMouse.x
                let deltaY = currentMouse.y - startMouse.y
                let visibleFrame = visibleFrameForResize(referenceFrame: startFrame)
                let newFrame = PopupPanelResizeGeometry.resizedFrame(
                    initialFrame: startFrame,
                    region: region,
                    deltaX: deltaX,
                    deltaY: deltaY,
                    minSize: minSize,
                    maxSize: maxSize,
                    visibleFrame: visibleFrame
                )
                if abs(newFrame.origin.x - frame.origin.x) > 0.5
                    || abs(newFrame.origin.y - frame.origin.y) > 0.5
                {
                    suppressNextMoveSave += 1
                }
                setFrame(newFrame, display: true)
                applyResizeCursor(for: region)
                return
            }

        case .leftMouseUp:
            if activeResizeRegion != nil {
                finishActiveResize()
                return
            }

        default:
            break
        }
        super.sendEvent(event)
    }

    private func shouldStartWindowDrag(for event: NSEvent) -> Bool {
        guard let contentView else { return true }
        let point = contentView.convert(event.locationInWindow, from: nil)
        guard let hitView = contentView.hitTest(point) else { return true }

        var view: NSView? = hitView
        while let v = view, v !== contentView {
            if !v.mouseDownCanMoveWindow { return false }
            view = v.superview
        }

        let windowPoint = event.locationInWindow
        return !hasInteractiveMarker(in: contentView, containing: windowPoint)
    }

    private func hasInteractiveMarker(in view: NSView, containing point: NSPoint) -> Bool {
        guard !view.isHidden else { return false }
        if let marker = view as? InteractiveMarkerView {
            let rect = marker.convert(marker.bounds, to: nil)
            if rect.contains(point) { return true }
        }
        for subview in view.subviews {
            if hasInteractiveMarker(in: subview, containing: point) { return true }
        }
        return false
    }

    private func findSourceInputTextView(in view: NSView) -> NSTextView? {
        guard !view.isHidden else { return nil }
        if view.identifier?.rawValue == PopupPanelViewIdentifier.sourceInputTextView,
           let textView = view as? NSTextView {
            return textView
        }
        for subview in view.subviews {
            if let textView = findSourceInputTextView(in: subview) {
                return textView
            }
        }
        return nil
    }

    private func findTempEditorTextView(in view: NSView) -> NSTextView? {
        guard !view.isHidden else { return nil }
        if view.identifier?.rawValue == PopupPanelViewIdentifier.tempEditorTextView,
           let textView = view as? NSTextView {
            return textView
        }
        for subview in view.subviews {
            if let textView = findTempEditorTextView(in: subview) {
                return textView
            }
        }
        return nil
    }

    // MARK: - 8-Direction Resize Tracking & Cursor Helpers

    private func installResizeTrackingArea() {
        if let oldView = trackedContentView, let oldArea = resizeTrackingArea {
            oldView.removeTrackingArea(oldArea)
        }
        trackedContentView = nil
        resizeTrackingArea = nil

        guard let contentView else { return }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        contentView.addTrackingArea(area)
        trackedContentView = contentView
        resizeTrackingArea = area
    }

    private func finishActiveResize() {
        let region = activeResizeRegion
        let initialFrame = resizeStartFrame
        activeResizeRegion = nil
        resizeStartMouseLocation = nil
        resizeStartFrame = nil
        if let region, let initialFrame {
            finishUserResize(region: region, initialFrame: initialFrame)
        } else {
            isUserResizing = false
            suppressNextMoveSave = 0
            resetResizeCursorIfNeeded()
        }
    }

    private func cancelActiveResize() {
        activeResizeRegion = nil
        resizeStartMouseLocation = nil
        resizeStartFrame = nil
        isUserResizing = false
        suppressNextMoveSave = 0
        resetResizeCursorIfNeeded()
    }

    private func updateResizeCursor(forWindowPoint point: NSPoint) {
        let windowBounds = NSRect(origin: .zero, size: frame.size)
        if let region = PopupPanelResizeGeometry.hitTest(pointInWindow: point, bounds: windowBounds) {
            applyResizeCursor(for: region)
        } else {
            resetResizeCursorIfNeeded()
        }
    }

    private func applyResizeCursor(for region: PopupResizeRegion) {
        Self.cursor(for: region).set()
        isResizeCursorActive = true
    }

    private func resetResizeCursorIfNeeded() {
        guard isResizeCursorActive else { return }
        isResizeCursorActive = false
        NSCursor.arrow.set()
    }

    static func cursor(for region: PopupResizeRegion) -> NSCursor {
        let position: NSCursor.FrameResizePosition = switch region {
        case .top: .top
        case .bottom: .bottom
        case .left: .left
        case .right: .right
        case .topLeft: .topLeft
        case .topRight: .topRight
        case .bottomLeft: .bottomLeft
        case .bottomRight: .bottomRight
        }
        return NSCursor.frameResize(position: position, directions: .all)
    }
}

// MARK: - NSPopoverDelegate

extension PopupPanel: NSPopoverDelegate {
    func popoverDidClose(_ notification: Notification) {
        if let closed = notification.object as? NSPopover, closed === activePopover {
            activePopover = nil
        }
    }
}
