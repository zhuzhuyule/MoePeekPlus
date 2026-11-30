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

    /// Tracks an active child `NSPopover` (e.g. Pure OCR 原图预览) for layered `Esc` and click allowlisting.
    weak var activePopover: NSPopover?

    /// Set when `focusSourceInput()` is called before the source text view has been mounted.
    private(set) var pendingSourceInputFocus = false

    var suppressNextMoveSave: Int = 0
    var isUserResizing = false
    var manualResizeGeneration: Int?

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
        hidesOnDeactivate = false
        isMovableByWindowBackground = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

        isReleasedWhenClosed = false
        minSize = CGSize(width: 280, height: 200)
        maxSize = CGSize(width: 800, height: 800)
        LightThemeTokens.applyLightAppearance(to: self)

        contentView?.wantsLayer = true
        contentView?.layer?.cornerRadius = 12
        contentView?.layer?.masksToBounds = true
    }

    override var canBecomeKey: Bool { true }

    /// Closes an open child `NSPopover` if present and returns `true` (consuming the first `Esc`).
    @discardableResult
    func dismissActivePopoverIfOpen() -> Bool {
        guard let popover = activePopover, popover.isShown else { return false }
        popover.performClose(nil)
        activePopover = nil
        return true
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

        if event.type == .leftMouseDown {
            if shouldStartWindowDrag(for: event) {
                performDrag(with: event)
                return
            }
            if !isKeyWindow { makeKey() }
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
}
