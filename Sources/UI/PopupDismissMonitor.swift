import AppKit

/// Monitors for clicks outside the panel (excluding allowlisted child/popover windows)
/// and Escape key (supporting layered popover dismissal before dismissing the main panel).
@MainActor
final class PopupDismissMonitor {
    private let panel: NSPanel
    private let isPinned: @MainActor () -> Bool
    private let isAllowedWindow: @MainActor (NSWindow) -> Bool
    private let onEscape: @MainActor () -> Bool
    private let onPopoverOutsideClick: @MainActor () -> Bool
    private let onDismiss: @MainActor () -> Void

    nonisolated(unsafe) private var globalClickMonitor: Any?
    nonisolated(unsafe) private var globalKeyMonitor: Any?
    nonisolated(unsafe) private var localClickMonitor: Any?
    nonisolated(unsafe) private var localKeyMonitor: Any?

    init(
        panel: NSPanel,
        isPinned: @escaping @MainActor () -> Bool = { false },
        isAllowedWindow: (@MainActor (NSWindow) -> Bool)? = nil,
        onEscape: @escaping @MainActor () -> Bool = { false },
        onPopoverOutsideClick: (@MainActor () -> Bool)? = nil,
        onDismiss: @escaping @MainActor () -> Void
    ) {
        self.panel = panel
        self.isPinned = isPinned
        self.isAllowedWindow = isAllowedWindow ?? { [weak panel] window in
            guard let panel else { return false }
            return Self.isWindowOwnedByPanel(window, panel: panel)
        }
        self.onEscape = onEscape
        self.onPopoverOutsideClick = onPopoverOutsideClick ?? onEscape
        self.onDismiss = onDismiss
    }

    /// Returns true if `window` is the panel itself or an attached child/popover window.
    static func isWindowOwnedByPanel(_ window: NSWindow, panel: NSPanel) -> Bool {
        if window === panel { return true }
        if window.parent === panel { return true }
        if panel.childWindows?.contains(where: { $0 === window }) == true { return true }
        // NSPopover windows on macOS attach as transient child windows or share the panel's
        // sheet/parent chain. Walk up parent chain to handle nested popovers cleanly.
        var ancestor = window.parent
        while let current = ancestor {
            if current === panel { return true }
            ancestor = current.parent
        }
        return false
    }

    /// Pure decision helper used by both local monitor and unit tests.
    func shouldDismissForClick(in window: NSWindow?, locationInWindow: NSPoint) -> Bool {
        guard !isPinned() else { return false }
        guard let window else { return true }
        if window === panel {
            guard let contentView = panel.contentView else { return false }
            return !contentView.frame.contains(locationInWindow)
        }
        if isAllowedWindow(window) {
            return false
        }
        return true
    }

    /// Handles Escape in layers: returns true if a child popover consumed Esc,
    /// otherwise dismisses the main popup panel.
    @discardableResult
    func handleEscapeKey() -> Bool {
        if onEscape() {
            return true
        }
        onDismiss()
        return true
    }

    /// Synchronously handles local key-down events on the MainActor (eliminates async `Task` Esc races).
    /// Returns `nil` when Escape (`keyCode == 53`) is consumed, otherwise passes the event through.
    func handleLocalKeyDown(_ event: NSEvent) -> NSEvent? {
        guard event.keyCode == 53 else { return event }
        handleEscapeKey()
        return nil
    }

    /// Synchronously handles local mouse-down events:
    /// - Outside click: cleans up any active popover and dismisses the panel when unpinned.
    /// - Click on the main panel itself (outside any child popover window): closes an open `.applicationDefined` popover.
    func handleLocalMouseDown(_ event: NSEvent) -> NSEvent? {
        let window = event.window
        let clickLocation = event.locationInWindow
        if shouldDismissForClick(in: window, locationInWindow: clickLocation) {
            dismissForOutsideClick()
        } else if let window, window === panel {
            _ = onPopoverOutsideClick()
        } else if window == nil || (window != nil && !isAllowedWindow(window!)) {
            // Pinned main panel stays open on outside click, while open popover still closes cleanly.
            _ = onPopoverOutsideClick()
        }
        return event
    }

    func start() {
        // Global monitors: clicks and keys in OTHER applications
        globalClickMonitor = NSEvent.addGlobalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown]
        ) { [weak self] _ in
            Task { @MainActor in
                self?.dismissForOutsideClick()
            }
        }

        globalKeyMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
            if event.keyCode == 53 { // Escape
                Task { @MainActor in
                    self?.handleEscapeKey()
                }
            }
        }

        // Local monitors: clicks and keys in OUR app (dispatched synchronously on the main actor)
        localClickMonitor = NSEvent.addLocalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown]
        ) { [weak self] event in
            guard let self else { return event }
            return self.handleLocalMouseDown(event)
        }

        localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self else { return event }
            return self.handleLocalKeyDown(event)
        }
    }

    private func dismissForOutsideClick() {
        _ = onPopoverOutsideClick()
        guard !isPinned() else { return }
        onDismiss()
    }

    func stop() {
        if let monitor = globalClickMonitor { NSEvent.removeMonitor(monitor) }
        if let monitor = globalKeyMonitor { NSEvent.removeMonitor(monitor) }
        if let monitor = localClickMonitor { NSEvent.removeMonitor(monitor) }
        if let monitor = localKeyMonitor { NSEvent.removeMonitor(monitor) }

        globalClickMonitor = nil
        globalKeyMonitor = nil
        localClickMonitor = nil
        localKeyMonitor = nil
    }

    deinit {
        // Safety: remove monitors if stop() wasn't called
        if let monitor = globalClickMonitor { NSEvent.removeMonitor(monitor) }
        if let monitor = globalKeyMonitor { NSEvent.removeMonitor(monitor) }
        if let monitor = localClickMonitor { NSEvent.removeMonitor(monitor) }
        if let monitor = localKeyMonitor { NSEvent.removeMonitor(monitor) }
    }
}
