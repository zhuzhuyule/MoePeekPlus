import AppKit
import Defaults
import SwiftUI

/// Manages the lifecycle and positioning of the popup translation panel.
@MainActor
final class PopupPanelController {
    var onDismiss: (() -> Void)?
    /// Invoked before in-popup interactive controls fire actions so `SelectionMonitor` suppresses accidental self-triggers.
    var onSelectionMonitorSuppress: (() -> Void)?
    /// Optional override for presenting a QR code from inside the popup (defaults to internal `QRCodePanelController`).
    var onShowQRCode: ((_ payload: String, _ subtitle: String) -> Void)?
    /// Allows auxiliary floating windows (e.g. recursive trigger ball / radial wheel / Smart menu / QR preview)
    /// to receive clicks without causing an unpinned popup panel to dismiss.
    var isAuxiliaryWindowAllowed: ((NSWindow) -> Bool)?

    private var panel: PopupPanel?
    private let qrCodeController = QRCodePanelController()
    private var dismissMonitor: PopupDismissMonitor?
    private var copyShortcutDismissTask: Task<Void, Never>?
    nonisolated(unsafe) private var panelMoveObserver: NSObjectProtocol?
    private var resultLayout = PopupResultLayout()
    private var resizeTask: Task<Void, Never>?

    private let coordinator: TranslationCoordinator
    private let ttsCoordinator: TTSCoordinator?
    private let settingsController: SettingsWindowController?
    private let historyController: HistoryWindowController?
    private let copyToastController: CopyToastController
    private let suppressWindowOrdering: Bool
    private var isHeadlessVisible = false

    /// The app that was frontmost before we activated ourselves for input mode.
    private var previouslyActiveApp: NSRunningApplication?

    init(
        coordinator: TranslationCoordinator,
        ttsCoordinator: TTSCoordinator? = nil,
        settingsController: SettingsWindowController? = nil,
        historyController: HistoryWindowController? = nil,
        copyToastController: CopyToastController = CopyToastController(),
        suppressWindowOrdering: Bool = false
    ) {
        self.coordinator = coordinator
        self.ttsCoordinator = ttsCoordinator
        self.settingsController = settingsController
        self.historyController = historyController
        self.copyToastController = copyToastController
        self.suppressWindowOrdering = suppressWindowOrdering
    }

    deinit {
        resizeTask?.cancel()
        if let observer = panelMoveObserver {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    func showAtCursor(preservePositionIfVisible: Bool = false) {
        let initialSize = setupPanel()
        guard let panel else { return }

        if preservePositionIfVisible, isVisible {
            if suppressWindowOrdering {
                panel.contentView?.layoutSubtreeIfNeeded()
                scheduleResultResize()
            } else {
                panel.orderFront(nil)
                scheduleResultResize()
                startDismissMonitor()
            }
            return
        }

        // Coordinator auto-unpins on non-nil globalError via didSet, so checking isPinned alone is safe.
        if coordinator.isPinned, isVisible {
            if !suppressWindowOrdering {
                panel.orderFront(nil)
                startDismissMonitor()
            }
            return
        }

        let frame: NSRect
        if let origin = restoredOrigin(for: initialSize) {
            frame = NSRect(origin: origin, size: initialSize)
        } else {
            let cursorPos = NSEvent.mouseLocation
            guard let screen = NSScreen.screens.first(where: { $0.frame.contains(cursorPos) })
                ?? NSScreen.main
                ?? NSScreen.screens.first
            else { return }
            frame = PopupPositioning.panelFrame(
                contentSize: initialSize,
                cursor: cursorPos,
                screen: screen
            )
        }
        panel.suppressNextMoveSave += 1
        panel.setFrame(frame, display: !suppressWindowOrdering)
        if suppressWindowOrdering {
            isHeadlessVisible = true
            panel.contentView?.layoutSubtreeIfNeeded()
            scheduleResultResize()
        } else {
            // Non-activating: don't steal focus from the user's active app.
            // The panel will accept key events (and ⌘1...⌘9 copy shortcuts) once the user clicks
            // into it, since PopupPanel.canBecomeKey is true.
            panel.orderFront(nil)
            scheduleResultResize()
            startDismissMonitor()
        }
    }

    /// Presents the popup panel near the cursor in lightweight offline Codec Workbench mode.
    func showCodecWorkbenchAtCursor() {
        let workbenchSize = CGSize(
            width: max(CGFloat(Defaults[.popupDefaultWidth]), 440),
            height: min(max(CGFloat(Defaults[.popupDefaultHeight]), 460), PopupPanelSizing.autoResizeDefaultCeiling)
        )
        let initialSize = setupPanel(overrideSize: workbenchSize)
        guard let panel else { return }
        panel.configureMinimumSize(forLookupMode: false)

        let frame: NSRect
        if let origin = restoredOrigin(for: initialSize) {
            frame = NSRect(origin: origin, size: initialSize)
        } else {
            let cursorPos = NSEvent.mouseLocation
            let screen = NSScreen.screens.first(where: { $0.frame.contains(cursorPos) })
                ?? NSScreen.main
                ?? NSScreen.screens.first
            if let screen {
                frame = PopupPositioning.panelFrame(
                    contentSize: initialSize,
                    cursor: cursorPos,
                    screen: screen
                )
            } else {
                frame = NSRect(origin: NSPoint(x: 200, y: 200), size: initialSize)
            }
        }

        panel.suppressNextMoveSave += 1
        panel.setFrame(frame, display: !suppressWindowOrdering)
        if suppressWindowOrdering {
            isHeadlessVisible = true
            panel.contentView?.layoutSubtreeIfNeeded()
        } else {
            previouslyActiveApp = NSWorkspace.shared.frontmostApplication
            NSApp.activate(ignoringOtherApps: true)
            panel.makeKeyAndOrderFront(nil)
            startDismissMonitor()
        }
    }

    /// Presents the popup panel near the cursor in lightweight temporary editor mode and activates
    /// the scratchpad text view so the user can edit immediately with full `⌘Z`/`⇧⌘Z` and IME support.
    func showTempEditorAtCursor() {
        let scratchSize = CGSize(
            width: max(CGFloat(Defaults[.popupDefaultWidth]), 440),
            height: max(CGFloat(Defaults[.popupDefaultHeight]), 340)
        )
        let initialSize = setupPanel(overrideSize: scratchSize)
        guard let panel else { return }
        panel.configureMinimumSize(forLookupMode: false)

        let frame: NSRect
        if let origin = restoredOrigin(for: initialSize) {
            frame = NSRect(origin: origin, size: initialSize)
        } else {
            let cursorPos = NSEvent.mouseLocation
            let screen = NSScreen.screens.first(where: { $0.frame.contains(cursorPos) })
                ?? NSScreen.main
                ?? NSScreen.screens.first
            if let screen {
                frame = PopupPositioning.panelFrame(
                    contentSize: initialSize,
                    cursor: cursorPos,
                    screen: screen
                )
            } else {
                frame = NSRect(origin: NSPoint(x: 200, y: 200), size: initialSize)
            }
        }

        panel.suppressNextMoveSave += 1
        panel.setFrame(frame, display: !suppressWindowOrdering)
        if suppressWindowOrdering {
            isHeadlessVisible = true
            panel.contentView?.layoutSubtreeIfNeeded()
        } else {
            previouslyActiveApp = NSWorkspace.shared.frontmostApplication
            NSApp.activate(ignoringOtherApps: true)
            panel.makeKeyAndOrderFront(nil)
            panel.focusTempEditorInput()
            startDismissMonitor()
        }
    }

    /// Present the lightweight Lookup (`输入查词`) popup centered on screen with 440pt width
    /// and compact 132pt empty height (or active result height when pre-populated via URL/CLI).
    func showLookupAtScreenCenter() {
        let hasQuery = !coordinator.sourceText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let initialSize = setupPanel(overrideSize: PopupPanelSizing.lookupInitialSize(hasQuery: hasQuery))
        guard let panel else { return }
        panel.configureMinimumSize(forLookupMode: true)

        let cursorPos = NSEvent.mouseLocation
        let screen = NSScreen.screens.first(where: { $0.frame.contains(cursorPos) })
            ?? NSScreen.main
            ?? NSScreen.screens.first
        let visibleFrame = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let origin = NSPoint(
            x: visibleFrame.midX - initialSize.width / 2,
            y: visibleFrame.midY + (visibleFrame.height * 0.12) - initialSize.height / 2
        )
        let clampedOrigin = clampOrigin(origin, size: initialSize, into: visibleFrame)

        panel.suppressNextMoveSave += 1
        panel.setFrame(NSRect(origin: clampedOrigin, size: initialSize), display: !suppressWindowOrdering)
        if suppressWindowOrdering {
            isHeadlessVisible = true
            panel.contentView?.layoutSubtreeIfNeeded()
            scheduleResultResize()
        } else {
            previouslyActiveApp = NSWorkspace.shared.frontmostApplication
            NSApp.activate(ignoringOtherApps: true)
            panel.makeKeyAndOrderFront(nil)
            scheduleResultResize()
            panel.focusSourceInput()
            startDismissMonitor()
        }
    }

    func showAtScreenCenter() {
        let initialSize = setupPanel()
        guard let panel else { return }

        let origin: NSPoint
        if let saved = restoredOrigin(for: initialSize) {
            origin = saved
        } else {
            let cursorPos = NSEvent.mouseLocation
            guard let screen = NSScreen.screens.first(where: { $0.frame.contains(cursorPos) })
                ?? NSScreen.main
                ?? NSScreen.screens.first
            else { return }
            let visibleFrame = screen.visibleFrame
            origin = NSPoint(
                x: visibleFrame.midX - initialSize.width / 2,
                y: visibleFrame.midY - initialSize.height / 2
            )
        }
        panel.suppressNextMoveSave += 1
        panel.setFrame(NSRect(origin: origin, size: initialSize), display: !suppressWindowOrdering)
        if suppressWindowOrdering {
            isHeadlessVisible = true
            panel.contentView?.layoutSubtreeIfNeeded()
            scheduleResultResize()
        } else {
            // Input mode needs the app activated so the panel can receive keyboard events.
            // Without this, makeKeyAndOrderFront alone won't route keystrokes to our panel
            // because macOS keeps delivering them to the previously active app.
            // Remember the previously active app so we can restore focus after dismissal.
            previouslyActiveApp = NSWorkspace.shared.frontmostApplication
            NSApp.activate(ignoringOtherApps: true)
            panel.makeKeyAndOrderFront(nil)
            scheduleResultResize()
            panel.focusSourceInput()
            startDismissMonitor()
        }
    }

    func dismiss() {
        resizeTask?.cancel()
        resizeTask = nil
        copyShortcutDismissTask?.cancel()
        copyShortcutDismissTask = nil
        dismissMonitor?.stop()
        dismissMonitor = nil
        if let observer = panelMoveObserver {
            NotificationCenter.default.removeObserver(observer)
            panelMoveObserver = nil
        }
        ttsCoordinator?.stop()
        qrCodeController.dismiss()
        panel?.dismissActivePopoverIfOpen()
        isHeadlessVisible = false
        panel?.contentView = nil
        panel?.close()
        // Recreate panel on next show to ensure a fresh SwiftUI view tree,
        // avoiding stale @Observable state from previous translation sessions.
        panel = nil
        resultLayout = PopupResultLayout()
        coordinator.dismiss()
        onDismiss?()

        // Restore focus only when MoePeekPlus is still frontmost (user hasn't switched away manually).
        if let previousApp = previouslyActiveApp, NSRunningApplication.current.isActive {
            previousApp.activate()
        }
        previouslyActiveApp = nil
    }

    var isVisible: Bool {
        if suppressWindowOrdering {
            return panel != nil && isHeadlessVisible
        }
        return panel?.isVisible ?? false
    }

    var testingPanel: PopupPanel? {
        panel
    }

    func applyResultLayoutForTesting(_ layout: PopupResultLayout) {
        resultLayout = layout
        scheduleResultResize()
    }

    // MARK: - Private

    @discardableResult
    private func setupPanel(overrideSize: CGSize? = nil) -> CGSize {
        let initialSize = overrideSize ?? CGSize(
            width: CGFloat(Defaults[.popupDefaultWidth]),
            height: CGFloat(Defaults[.popupDefaultHeight])
        )

        if panel == nil {
            let newPanel = PopupPanel(contentRect: NSRect(origin: .zero, size: initialSize))
            newPanel.onCopyResultShortcut = { [weak self] index in
                self?.copyResultFromShortcut(atDisplayIndex: index) ?? false
            }
            newPanel.onPopupShortcut = { [weak self] shortcut in
                self?.handlePopupShortcut(shortcut) ?? false
            }
            newPanel.onUserResizeEnded = { [weak self, weak newPanel] region, initialFrame, finalFrame in
                guard let self, let panel = newPanel else { return }
                self.handlePanelUserResizeEnded(
                    panel: panel,
                    region: region,
                    initialFrame: initialFrame,
                    finalFrame: finalFrame
                )
            }
            let contentView = PopupView(
                coordinator: coordinator,
                onDismiss: { [weak self] in
                    self?.dismiss()
                },
                onOpenSettings: { [weak self] in
                    self?.dismiss()
                    self?.settingsController?.showWindow()
                },
                onOpenHistory: { [weak self] in
                    self?.dismiss()
                    self?.historyController?.showWindow()
                },
                onShowCopyToast: { [weak self] message in
                    self?.copyToastController.show(message: message)
                },
                onShowQRCode: { [weak self] payload, subtitle in
                    guard let self else { return }
                    if let onShowQRCode = self.onShowQRCode {
                        onShowQRCode(payload, subtitle)
                    } else if !self.suppressWindowOrdering {
                        self.qrCodeController.show(
                            payload: payload,
                            displaySubtitle: subtitle,
                            near: NSEvent.mouseLocation
                        )
                    }
                },
                onSuppressSelection: { [weak self] in
                    self?.onSelectionMonitorSuppress?()
                },
                onResultLayoutChange: { [weak self] layout in
                    self?.resultLayout = layout
                    self?.scheduleResultResize()
                }
            )
            .environment(\.popupPanel, newPanel)
            .environment(\.ttsCoordinator, ttsCoordinator)
            let hostingView = NSHostingView(rootView: contentView)
            // Prevent NSHostingView from auto-resizing the window on content changes,
            // which causes an infinite constraint update loop during streaming.
            hostingView.sizingOptions = []
            newPanel.contentView = hostingView
            panel = newPanel
            panelMoveObserver = NotificationCenter.default.addObserver(
                forName: NSWindow.didMoveNotification,
                object: newPanel,
                queue: .main
            ) { [weak self, weak newPanel] _ in
                guard let panel = newPanel else { return }
                MainActor.assumeIsolated {
                    self?.handlePanelMove(panel)
                }
            }
        }

        return initialSize
    }

    private func handlePanelMove(_ panel: PopupPanel) {
        if panel.suppressNextMoveSave > 0 {
            panel.suppressNextMoveSave -= 1
            return
        }
        guard !panel.isUserResizing else { return }
        guard Defaults[.popupRememberPosition] else { return }
        let f = panel.frame
        Defaults[.popupLastTopLeftX] = Double(f.origin.x)
        Defaults[.popupLastTopLeftY] = Double(f.origin.y + f.height)
        Defaults[.popupHasSavedPosition] = true
    }

    private func handlePanelUserResizeEnded(
        panel: PopupPanel,
        region: PopupResizeRegion,
        initialFrame: NSRect,
        finalFrame: NSRect
    ) {
        Defaults[.popupDefaultWidth] = Int(finalFrame.width.rounded())
        let heightDelta = abs(finalFrame.height - initialFrame.height)
        if region.affectsHeight || heightDelta > 4 {
            Defaults[.popupDefaultHeight] = Int(finalFrame.height.rounded())
            panel.manualResizeGeneration = coordinator.translationGeneration
        }
        if Defaults[.popupRememberPosition],
           abs(finalFrame.origin.x - initialFrame.origin.x) > 0.5
            || abs(finalFrame.maxY - initialFrame.maxY) > 0.5
        {
            Defaults[.popupLastTopLeftX] = Double(finalFrame.origin.x)
            Defaults[.popupLastTopLeftY] = Double(finalFrame.maxY)
            Defaults[.popupHasSavedPosition] = true
        }
    }

    private func scheduleResultResize() {
        guard resizeTask == nil else { return }
        // Leave SwiftUI's update transaction before setFrame can trigger another layout.
        // Coalesce pending measurements and read the latest snapshot when the task runs.
        resizeTask = Task { @MainActor [weak self] in
            guard !Task.isCancelled, let self else { return }
            self.resizeTask = nil
            self.resizeForResultContent()
        }
    }

    private func resizeForResultContent() {
        guard !coordinator.isTempEditorMode,
              !coordinator.isCodecWorkbenchMode,
              let panel, isVisible, !panel.isUserResizing,
              panel.manualResizeGeneration != coordinator.translationGeneration,
              let resultContentHeight = resultLayout.contentHeight,
              let resultViewportHeight = resultLayout.viewportHeight,
              let measuredContainerHeight = resultLayout.containerHeight,
              resultViewportHeight > 0,
              let screen = panel.screen
                ?? NSScreen.screens.first(where: { $0.frame.intersects(panel.frame) })
                ?? NSScreen.main
                ?? NSScreen.screens.first
        else { return }

        let isEmptyLookup = coordinator.isLookupMode
            && coordinator.sourceText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && coordinator.globalError == nil
        let baselineHeight: CGFloat = if coordinator.isLookupMode {
            isEmptyLookup ? PopupPanelSizing.lookupEmptyHeight : PopupPanelSizing.lookupActiveBaselineHeight
        } else {
            CGFloat(Defaults[.popupDefaultHeight])
        }

        let frame: NSRect
        if isEmptyLookup {
            let padding: CGFloat = 8
            let height = PopupPanelSizing.lookupEmptyHeight
            let top = panel.frame.maxY
            let minY = screen.visibleFrame.minY + padding
            let maxY = screen.visibleFrame.maxY - height - padding
            let y = maxY >= minY ? min(max(top - height, minY), maxY) : minY
            frame = NSRect(x: panel.frame.minX, y: y, width: panel.frame.width, height: height)
        } else {
            let autoMaxHeight = PopupPanelSizing.autoResizeMaximumHeight(
                visibleFrame: screen.visibleFrame,
                baselineHeight: baselineHeight,
                panelMaximumHeight: panel.maxSize.height
            )
            frame = PopupPanelSizing.frameToFit(
                currentFrame: panel.frame,
                contentHeight: resultContentHeight,
                viewportHeight: resultViewportHeight,
                measuredContainerHeight: measuredContainerHeight,
                baselineHeight: baselineHeight,
                maximumHeight: autoMaxHeight,
                visibleFrame: screen.visibleFrame
            )
        }
        guard abs(frame.height - panel.frame.height) > 0.5
            || abs(frame.origin.y - panel.frame.origin.y) > 0.5
        else { return }
        if abs(frame.origin.y - panel.frame.origin.y) > 0.5 {
            panel.suppressNextMoveSave += 1
        }
        panel.setFrame(frame, display: !suppressWindowOrdering)
    }

    private func copyResultFromShortcut(atDisplayIndex index: Int) -> Bool {
        guard coordinator.copyResult(atDisplayIndex: index) else { return false }

        copyShortcutDismissTask?.cancel()
        copyShortcutDismissTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(280))
            guard !Task.isCancelled else { return }
            self?.dismiss()
        }
        return true
    }

    /// Returns the persisted last-dragged origin if the feature is enabled and a position has been
    /// saved. The persisted point is the top-left corner, so we derive the NSWindow origin
    /// (bottom-left) by subtracting the current panel height — this keeps the visual position
    /// anchored even when the panel's width or height differs from the previously saved session.
    /// The result is clamped to the visible frame of the screen containing the saved top-left so a
    /// resized-larger panel doesn't spill off the edge.
    private func restoredOrigin(for size: CGSize) -> NSPoint? {
        guard Defaults[.popupRememberPosition], Defaults[.popupHasSavedPosition] else { return nil }
        let topLeft = NSPoint(
            x: Defaults[.popupLastTopLeftX],
            y: Defaults[.popupLastTopLeftY]
        )
        let origin = NSPoint(x: topLeft.x, y: topLeft.y - size.height)
        let candidate = NSRect(origin: origin, size: size)

        // Prefer the screen that contained the saved top-left point; otherwise any screen the
        // candidate rect still overlaps. If neither holds (e.g. external display disconnected),
        // fall back to cursor/center logic.
        guard let screen = NSScreen.screens.first(where: { $0.visibleFrame.contains(topLeft) })
            ?? NSScreen.screens.first(where: { $0.visibleFrame.intersects(candidate) })
        else { return nil }

        return clampOrigin(origin, size: size, into: screen.visibleFrame)
    }

    private func clampOrigin(_ origin: NSPoint, size: CGSize, into bounds: NSRect) -> NSPoint {
        let padding: CGFloat = 8
        let minX = bounds.minX + padding
        let maxX = bounds.maxX - size.width - padding
        let minY = bounds.minY + padding
        let maxY = bounds.maxY - size.height - padding
        // If the screen is smaller than the panel along an axis, fall back to the min edge.
        let clampedX = maxX >= minX ? min(max(origin.x, minX), maxX) : minX
        let clampedY = maxY >= minY ? min(max(origin.y, minY), maxY) : minY
        return NSPoint(x: clampedX, y: clampedY)
    }

    private func handlePopupShortcut(_ shortcut: PopupPanelShortcut) -> Bool {
        if coordinator.isCodecWorkbenchMode {
            switch shortcut {
            case .togglePin:
                coordinator.isPinned.toggle()
                return true
            default:
                return false
            }
        }

        if coordinator.isTempEditorMode {
            switch shortcut {
            case .copyAndClose:
                if coordinator.copyTempEditorText() != nil {
                    copyToastController.show(message: String(localized: "已复制"))
                    dismiss()
                    return true
                }
                return false
            case .togglePin:
                coordinator.isPinned.toggle()
                return true
            case .focusLookupInput:
                panel?.focusTempEditorInput()
                return true
            default:
                return false
            }
        }

        switch shortcut {
        case let .selectSlot(slot):
            coordinator.selectAction(slot)
            return true

        case let .copyProviderCard(index):
            guard coordinator.activeAction == .translate else { return false }
            return copyResultFromShortcut(atDisplayIndex: index)

        case .quickCopy:
            if coordinator.copyActiveResult(preferSelection: true, cleanLineBreaks: false) != nil {
                copyToastController.show(message: String(localized: "已复制"))
                return true
            }
            return false

        case .copyFullResult:
            if coordinator.copyActiveResult(preferSelection: false, cleanLineBreaks: false) != nil {
                copyToastController.show(message: String(localized: "已复制全部"))
                return true
            }
            return false

        case .copyCleanedResult:
            if coordinator.copyActiveResult(preferSelection: true, cleanLineBreaks: true) != nil {
                copyToastController.show(message: String(localized: "已去换行复制"))
                return true
            }
            return false

        case .copyAndClose:
            if coordinator.copyActiveResult(preferSelection: true, cleanLineBreaks: false) != nil {
                copyToastController.show(message: String(localized: "已复制"))
                dismiss()
                return true
            }
            return false

        case .togglePin:
            coordinator.isPinned.toggle()
            return true

        case .toggleSourceCollapsed:
            coordinator.toggleSourceCollapsed()
            return true

        case .focusLookupInput:
            panel?.focusSourceInput(selectAll: true)
            return true
        }
    }

    func isWindowAllowedByDismissMonitor(_ window: NSWindow) -> Bool {
        guard let panel else { return false }
        if PopupDismissMonitor.isWindowOwnedByPanel(window, panel: panel) {
            return true
        }
        if let popoverWindow = panel.activePopover?.contentViewController?.view.window,
           window === popoverWindow {
            return true
        }
        if qrCodeController.ownsWindow(window) {
            return true
        }
        if isAuxiliaryWindowAllowed?(window) == true {
            return true
        }
        return false
    }

    private func startDismissMonitor() {
        guard let panel else { return }
        dismissMonitor?.stop()
        dismissMonitor = PopupDismissMonitor(
            panel: panel,
            isPinned: { [weak self] in self?.coordinator.isPinned ?? false },
            isAllowedWindow: { [weak self] window in
                self?.isWindowAllowedByDismissMonitor(window) ?? false
            },
            onEscape: { [weak panel] in
                panel?.dismissActivePopoverIfOpen() ?? false
            },
            onPopoverOutsideClick: { [weak panel] in
                panel?.dismissActivePopoverIfOpen() ?? false
            }
        ) { [weak self] in
            self?.dismiss()
        }
        dismissMonitor?.start()
    }
}
