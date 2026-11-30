import AppKit
import SwiftUI

/// Manages the dedicated light-theme local History Board window.
@MainActor
final class HistoryWindowController {
    private var window: NSWindow?
    private let store: ActionHistoryStore
    private let onReopenRecord: (ActionHistoryRecord) -> Void
    private let onShowToast: (String) -> Void
    private let suppressWindowOrdering: Bool

    init(
        store: ActionHistoryStore = .shared,
        onReopenRecord: @escaping (ActionHistoryRecord) -> Void,
        onShowToast: @escaping (String) -> Void,
        suppressWindowOrdering: Bool = false
    ) {
        self.store = store
        self.onReopenRecord = onReopenRecord
        self.onShowToast = onShowToast
        self.suppressWindowOrdering = suppressWindowOrdering
    }

    func showWindow() {
        if let existing = window {
            LightThemeTokens.applyLightAppearance(to: existing)
            if !suppressWindowOrdering {
                NSApp.activate(ignoringOtherApps: true)
                existing.makeKeyAndOrderFront(nil)
            }
            return
        }

        let rootView = HistoryBoardView(
            store: store,
            onReopenRecord: { [weak self] record in
                self?.onReopenRecord(record)
            },
            onShowToast: onShowToast
        )

        let hostingController = NSHostingController(rootView: rootView)
        let newWindow = NSWindow(contentViewController: hostingController)
        newWindow.title = "\(AppIdentity.displayName) · 历史记录"
        newWindow.styleMask = [.titled, .closable, .resizable, .miniaturizable]
        newWindow.setContentSize(NSSize(width: 560, height: 600))
        newWindow.minSize = NSSize(width: 440, height: 400)
        newWindow.isReleasedWhenClosed = false
        LightThemeTokens.applyLightAppearance(to: newWindow)
        newWindow.center()

        if !suppressWindowOrdering {
            NSApp.activate(ignoringOtherApps: true)
            newWindow.makeKeyAndOrderFront(nil)
        }
        window = newWindow
    }

    func close() {
        window?.close()
        window = nil
    }

    var testingWindow: NSWindow? { window }
}
