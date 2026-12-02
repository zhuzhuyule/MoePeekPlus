import AppKit
import Defaults
import SwiftUI

// MARK: - Container View with .inVisibleRect Tracking

/// Hosts the SwiftUI capsule (`sizingOptions = []`) with a single `.inVisibleRect` tracking area
/// so resizing between collapsed ball and dynamic-width expanded capsule never leaves stale tracking rects.
private final class TriggerCapsuleContainerView: NSView {
    var onMouseEntered: (() -> Void)?
    var onMouseExited: (() -> Void)?

    private var trackingArea: NSTrackingArea?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingArea {
            removeTrackingArea(existing)
        }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        onMouseEntered?()
    }

    override func mouseExited(with event: NSEvent) {
        onMouseExited?()
    }
}

// MARK: - TriggerIconController

/// Manages the lifecycle of the floating trigger ball / hover-expand dynamic-width light capsule,
/// including its trailing contextual smart slot, "More ▾" popover, and QR code preview panel.
@MainActor
final class TriggerIconController: NSObject, NSPopoverDelegate {
    /// Unified slot action callback. Takes precedence when set; falls back to `onTranslateRequested` for `.translate`.
    var onActionRequested: ((PopupActionSlot, String) -> Void)?
    /// Invoked when the user clicks the collapsed trigger ball directly (Smart Mode entry).
    var onPrimaryClickRequested: ((String) -> Void)?
    /// Invoked after clicking「复制」in capsule: text has already been copied & capsule dismissed.
    var onCopyAndDismissed: ((String) -> Void)?
    /// Invoked after clicking「搜索」in capsule with a validated `http`/`https` URL.
    var onSearchOpened: ((URL) -> Void)?
    /// Invoked when a smart trailing action opens a URL or displays a custom toast message.
    var onSmartURLOpened: ((URL) -> Void)?
    var onSmartToast: ((String) -> Void)?
    /// Invoked when a user custom AI Prompt action is selected from「更多」.
    var onCustomPromptRequested: ((_ title: String, _ instruction: String, _ selectedText: String) -> Void)?
    /// Optional testing/override hook for QR code presentation.
    var onQRCodeRequested: ((_ payload: String, _ subtitle: String) -> Void)?
    /// Legacy translate-only callback kept for backward compatibility.
    var onTranslateRequested: ((String) -> Void)?
    var onDismissed: (() -> Void)?

    private let pasteboard: NSPasteboard
    private let suppressWindowOrdering: Bool
    private let capsuleConfigProvider: @MainActor () -> CapsuleActionConfig
    private let searchConfigProvider: @MainActor () -> SearchEngineConfig
    private let smartCapsuleConfigProvider: @MainActor () -> SmartCapsuleConfig
    private let urlOpener: @MainActor (URL) -> Bool
    private let fileRevealer: @MainActor (String) -> Bool
    private let onPasteboardWrite: @MainActor (String) -> Void
    private let qrCodeController = QRCodePanelController()

    private var isHeadlessVisible = false
    private var lastTriggerWasPrimaryBall = false

    private var panel: TriggerIconPanel?
    private var containerView: TriggerCapsuleContainerView?
    private var hostingView: NSHostingView<TriggerCapsuleView>?
    private var morePopover: NSPopover?
    private(set) var viewModel = TriggerCapsuleViewModel()
    private var stateMachine = TriggerCapsuleStateMachine(mode: .clickTranslateHoverExpand)

    private var collapsedFrame: CGRect = .zero
    private var activeVisibleFrame: CGRect = .zero
    private var lastAnchorPoint: NSPoint = .zero
    private var currentText: String = ""

    private var hoverExpandTimer: Timer?
    private var leaveGraceTimer: Timer?
    private var autoDismissTimer: Timer?

    init(
        pasteboard: NSPasteboard = .general,
        suppressWindowOrdering: Bool = false,
        capsuleConfigProvider: @escaping @MainActor () -> CapsuleActionConfig = { Defaults[.capsuleActionConfig] },
        searchConfigProvider: @escaping @MainActor () -> SearchEngineConfig = { Defaults[.searchEngineConfig] },
        smartCapsuleConfigProvider: @escaping @MainActor () -> SmartCapsuleConfig = { Defaults[.smartCapsuleConfig] },
        urlOpener: @escaping @MainActor (URL) -> Bool = { NSWorkspace.shared.open($0) },
        fileRevealer: @escaping @MainActor (String) -> Bool = { path in
            guard let target = LocalMicroDataDetector.safeFinderRevealURL(for: path) else {
                return false
            }
            NSWorkspace.shared.activateFileViewerSelecting([target])
            return true
        },
        onPasteboardWrite: @escaping @MainActor (String) -> Void = { ClipboardWriteCoordinator.suppressNextChange(matching: $0) }
    ) {
        self.pasteboard = pasteboard
        self.suppressWindowOrdering = suppressWindowOrdering
        self.capsuleConfigProvider = capsuleConfigProvider
        self.searchConfigProvider = searchConfigProvider
        self.smartCapsuleConfigProvider = smartCapsuleConfigProvider
        self.urlOpener = urlOpener
        self.fileRevealer = fileRevealer
        self.onPasteboardWrite = onPasteboardWrite
        super.init()
        qrCodeController.urlOpener = urlOpener
        qrCodeController.onToast = { [weak self] msg in
            self?.onSmartToast?(msg)
        }
    }

    /// Show the floating trigger near `point` with the captured selected text.
    func show(text: String, near point: NSPoint, context: TriggerCapsuleContext = .selection) {
        dismissSilently()
        qrCodeController.dismiss()

        currentText = text
        lastAnchorPoint = point
        let mode = Defaults[.triggerActivationMode]
        stateMachine = TriggerCapsuleStateMachine(mode: mode)
        viewModel = TriggerCapsuleViewModel()
        viewModel.context = context
        viewModel.actionConfig = capsuleConfigProvider()
        viewModel.smartResolution = SmartTrailingResolver.resolve(
            for: text,
            config: smartCapsuleConfigProvider()
        )

        let screen = NSScreen.screens.first(where: { $0.frame.contains(point) }) ?? NSScreen.main
        let visibleFrame = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        activeVisibleFrame = visibleFrame
        collapsedFrame = TriggerCapsuleGeometry.collapsedFrame(near: point, visibleFrame: visibleFrame)

        let panel = TriggerIconPanel()
        let container = TriggerCapsuleContainerView(frame: NSRect(origin: .zero, size: collapsedFrame.size))

        let rootView = TriggerCapsuleView(
            viewModel: viewModel,
            onPrimaryClick: { [weak self] in
                self?.lastTriggerWasPrimaryBall = true
                self?.send(.primaryCircleClicked)
            },
            onSelectAction: { [weak self] slot in
                self?.lastTriggerWasPrimaryBall = false
                self?.send(.actionClicked(slot))
            },
            onCopyAndDismiss: { [weak self] in
                self?.lastTriggerWasPrimaryBall = false
                self?.send(.copyAndDismissClicked)
            },
            onSearchInBrowser: { [weak self] in
                self?.lastTriggerWasPrimaryBall = false
                self?.send(.searchClicked)
            },
            onSmartAction: { [weak self] smartAction in
                self?.executeSmartAction(smartAction)
            },
            onToggleMoreMenu: { [weak self] in
                self?.toggleMoreMenuPopover()
            }
        )
        let hosting = NSHostingView(rootView: rootView)
        hosting.sizingOptions = []
        hosting.autoresizingMask = [.width, .height]
        hosting.frame = container.bounds
        container.addSubview(hosting)

        container.onMouseEntered = { [weak self] in
            self?.viewModel.isBallHovered = true
            self?.send(.mouseEntered)
        }
        container.onMouseExited = { [weak self] in
            guard let self else { return }
            self.viewModel.isBallHovered = false
            // Never start leave-grace collapse while the "More ▾" popover is open
            guard !self.viewModel.isMoreMenuOpen else { return }
            self.send(.mouseExited)
        }

        panel.contentView = container
        panel.setFrame(collapsedFrame, display: !suppressWindowOrdering)
        if suppressWindowOrdering {
            panel.alphaValue = 1
            isHeadlessVisible = true
        } else {
            panel.alphaValue = 0
            panel.orderFront(nil)
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.14
                panel.animator().alphaValue = 1
            }
        }

        self.panel = panel
        self.containerView = container
        self.hostingView = hosting

        send(.show)
    }

    /// Dismiss the capsule with fade-out and notify via `onDismissed`.
    func dismiss() {
        closeMorePopover()
        guard panel != nil else { return }
        send(.dismiss)
    }

    /// Dismiss silently — used when replacing with a new trigger or clicking elsewhere. Does NOT trigger `onDismissed`.
    func dismissSilently() {
        cancelAllTimers()
        closeMorePopover()
        if let panel {
            panel.contentView = nil
            panel.orderOut(nil)
        }
        cleanup()
    }

    var isVisible: Bool {
        suppressWindowOrdering ? isHeadlessVisible : (panel?.isVisible ?? false)
    }

    var testingPanelFrame: NSRect? {
        panel?.frame
    }

    /// Testing hook to expand the capsule headlessly.
    func triggerExpandForTesting() {
        send(.mouseEntered)
        send(.hoverDelayFired)
    }

    /// Testing hook to trigger the selection-mode Copy & Dismiss action headlessly.
    func triggerCopyAndDismissForTesting(optionPressed: Bool = false) {
        send(.hoverDelayFired)
        if optionPressed {
            performCopyAndDismiss(optionPressed: true)
        } else {
            send(.copyAndDismissClicked)
        }
    }

    /// Testing hook to trigger the Search-in-Browser action headlessly.
    func triggerSearchForTesting(optionPressed: Bool = false) {
        send(.hoverDelayFired)
        if optionPressed {
            performSearchInBrowser(optionPressed: true)
        } else {
            send(.searchClicked)
        }
    }

    /// Testing hook to execute a smart trailing or "More" action headlessly.
    func triggerSmartActionForTesting(_ action: SmartTrailingAction) {
        executeSmartAction(action)
    }

    // MARK: - "More ▾" Popover

    private func toggleMoreMenuPopover() {
        if morePopover?.isShown == true {
            closeMorePopover()
            return
        }
        closeMorePopover()
        guard !suppressWindowOrdering,
              let containerView,
              !viewModel.smartResolution.moreItems.isEmpty
        else { return }

        cancelLeaveGraceTimer()
        cancelAutoDismissTimer()

        let popover = NSPopover()
        popover.behavior = .transient
        popover.animates = true
        popover.delegate = self
        LightThemeTokens.applyLightAppearance(to: popover)

        let menuView = SmartMoreMenuView(
            items: viewModel.smartResolution.moreItems,
            isPreview: false
        ) { [weak self] action in
            self?.executeSmartAction(action)
        }
        let controller = NSViewController()
        let hosting = NSHostingView(rootView: menuView)
        hosting.frame.size = hosting.fittingSize
        controller.view = hosting
        popover.contentViewController = controller
        popover.contentSize = hosting.fittingSize

        // Anchor right below the trailing `▾` button inside the capsule
        let pad = TriggerCapsuleMetrics.shadowPadding
        let anchorRect = NSRect(
            x: max(pad, containerView.bounds.width - pad - TriggerCapsuleMetrics.smartMoreButtonWidth),
            y: pad,
            width: TriggerCapsuleMetrics.smartMoreButtonWidth,
            height: TriggerCapsuleMetrics.expandedHeight
        )
        viewModel.isMoreMenuOpen = true
        morePopover = popover
        popover.show(relativeTo: anchorRect, of: containerView, preferredEdge: .minY)
    }

    private func closeMorePopover() {
        if let popover = morePopover {
            popover.delegate = nil
            popover.performClose(nil)
            morePopover = nil
        }
        viewModel.isMoreMenuOpen = false
    }

    nonisolated func popoverDidClose(_ notification: Notification) {
        let closedPopover = notification.object as? NSPopover
        MainActor.assumeIsolated {
            guard closedPopover == nil || closedPopover === self.morePopover else { return }
            self.morePopover = nil
            self.viewModel.isMoreMenuOpen = false
            if let panel = self.panel, !panel.frame.contains(NSEvent.mouseLocation) {
                self.send(.mouseExited)
            }
        }
    }

    // MARK: - Smart Trailing Action Execution

    private func executeSmartAction(_ action: SmartTrailingAction) {
        let text = currentText
        let anchor = panel.map { NSPoint(x: $0.frame.midX, y: $0.frame.minY) } ?? lastAnchorPoint
        cancelAllTimers()
        closeMorePopover()

        if let panel {
            panel.contentView = nil
            panel.orderOut(nil)
        }
        cleanup()

        switch action.operation {
        case let .openURL(url):
            if LocalMicroDataDetector.isSafeWebURL(url) {
                _ = urlOpener(url)
                onSmartURLOpened?(url)
            }

        case let .openMultipleURLs(urls):
            let safeURLs = urls.filter { LocalMicroDataDetector.isSafeWebURL($0) }
            for url in safeURLs {
                _ = urlOpener(url)
                onSmartURLOpened?(url)
            }
            if !safeURLs.isEmpty {
                onSmartToast?(String(localized: "已打开 \(safeURLs.count) 个链接"))
            }

        case let .copyText(value, toastMessage):
            if !value.isEmpty {
                onPasteboardWrite(value)
                pasteboard.clearContents()
                pasteboard.setString(value, forType: .string)
                onSmartToast?(toastMessage)
            }

        case let .showQRCode(payload, displaySubtitle):
            if let onQRCodeRequested {
                onQRCodeRequested(payload, displaySubtitle)
            } else if !suppressWindowOrdering {
                qrCodeController.show(payload: payload, displaySubtitle: displaySubtitle, near: anchor)
            }

        case let .revealInFinder(path):
            if !fileRevealer(path) {
                onSmartToast?(String(localized: "路径不存在，已复制路径"))
                onPasteboardWrite(path)
                pasteboard.clearContents()
                pasteboard.setString(path, forType: .string)
            }

        case let .openInTerminal(path):
            guard let dirURL = LocalMicroDataDetector.safeTerminalDirectoryURL(
                for: path,
                isPackageCheck: { NSWorkspace.shared.isFilePackage(atPath: $0) }
            ) else {
                onPasteboardWrite(path)
                pasteboard.clearContents()
                pasteboard.setString(path, forType: .string)
                onSmartToast?(String(localized: "目录不存在，已复制路径"))
                break
            }
            if let terminalURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Terminal") {
                let cfg = NSWorkspace.OpenConfiguration()
                NSWorkspace.shared.open([dirURL], withApplicationAt: terminalURL, configuration: cfg)
            }

        case let .runCustomPrompt(title, instruction):
            onCustomPromptRequested?(title, instruction, text)
        }

        onDismissed?()
    }

    // MARK: - State Machine Driver

    private func send(_ event: TriggerCapsuleStateMachine.Event) {
        let effects = stateMachine.send(event)
        for effect in effects {
            apply(effect)
        }
    }

    private func apply(_ effect: TriggerCapsuleStateMachine.Effect) {
        switch effect {
        case let .startAutoDismissTimer(delay):
            startAutoDismissTimer(delay: delay)
        case .cancelAutoDismissTimer:
            cancelAutoDismissTimer()
        case let .startHoverExpandTimer(delay):
            startHoverExpandTimer(delay: delay)
        case .cancelHoverExpandTimer:
            cancelHoverExpandTimer()
        case let .startLeaveGraceTimer(delay):
            startLeaveGraceTimer(delay: delay)
        case .cancelLeaveGraceTimer:
            cancelLeaveGraceTimer()
        case .expandWindow:
            expandPanel()
        case .collapseWindow:
            collapsePanel()
        case .dismissWindow:
            fadeOutAndDismiss()
        case let .triggerAction(slot):
            triggerAction(slot)
        case .copyAndDismiss:
            performCopyAndDismiss(optionPressed: NSEvent.modifierFlags.contains(.option))
        case .searchInBrowser:
            performSearchInBrowser(optionPressed: NSEvent.modifierFlags.contains(.option))
        }
    }

    // MARK: - Window Transitions

    private func expandPanel() {
        guard let panel else { return }
        let placement = TriggerCapsuleGeometry.expandedFrame(
            from: collapsedFrame,
            visibleFrame: activeVisibleFrame,
            expandedVisual: viewModel.expandedVisualSize
        )
        viewModel.isExpanded = true
        panel.setFrame(placement.frame, display: !suppressWindowOrdering)
        containerView?.frame = NSRect(origin: .zero, size: placement.frame.size)
        hostingView?.frame = NSRect(origin: .zero, size: placement.frame.size)
    }

    private func collapsePanel() {
        guard let panel else { return }
        closeMorePopover()
        viewModel.isExpanded = false
        panel.setFrame(collapsedFrame, display: !suppressWindowOrdering)
        containerView?.frame = NSRect(origin: .zero, size: collapsedFrame.size)
        hostingView?.frame = NSRect(origin: .zero, size: collapsedFrame.size)
    }

    private func fadeOutAndDismiss() {
        guard let panel else { return }
        cancelAllTimers()
        closeMorePopover()

        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.14
            panel.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            Task { @MainActor in
                guard let self, self.panel === panel else { return }
                panel.contentView = nil
                panel.orderOut(nil)
                self.cleanup()
                self.onDismissed?()
            }
        })
    }

    private func performCopyAndDismiss(optionPressed: Bool) {
        let rawText = currentText
        cancelAllTimers()
        closeMorePopover()

        if let panel {
            panel.contentView = nil
            panel.orderOut(nil)
        }
        cleanup()

        guard !rawText.isEmpty else {
            onDismissed?()
            return
        }

        // Option (⌥) dual-mode: clean tracking URL or strip soft line-breaks
        if optionPressed {
            if let firstURL = LocalMicroDataDetector.detectAllURLs(in: rawText, maxCount: 1).first,
               let cleaned = LocalMicroDataDetector.cleanTrackingURL(firstURL)
            {
                onPasteboardWrite(cleaned.cleaned)
                pasteboard.clearContents()
                pasteboard.setString(cleaned.cleaned, forType: .string)
                onSmartToast?(String(localized: "已净链复制（去 \(cleaned.removedCount) 项追踪）"))
                onDismissed?()
                return
            }
            let unwrapped = LocalMicroDataDetector.stripLineBreaksForCopy(rawText)
            onPasteboardWrite(unwrapped)
            pasteboard.clearContents()
            pasteboard.setString(unwrapped, forType: .string)
            onSmartToast?(String(localized: "已去换行复制"))
            onDismissed?()
            return
        }

        onPasteboardWrite(rawText)
        pasteboard.clearContents()
        pasteboard.setString(rawText, forType: .string)
        onCopyAndDismissed?(rawText)
        onDismissed?()
    }

    private func performSearchInBrowser(optionPressed: Bool) {
        let rawText = currentText
        cancelAllTimers()
        closeMorePopover()

        if let panel {
            panel.contentView = nil
            panel.orderOut(nil)
        }
        cleanup()

        // Option (⌥) dual-mode: wrap search query in exact-phrase quotes
        let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        let query = (optionPressed && !trimmed.isEmpty && !(trimmed.hasPrefix("\"") && trimmed.hasSuffix("\"")))
            ? "\"\(trimmed)\""
            : rawText

        if let url = searchConfigProvider().searchURL(for: query) {
            _ = urlOpener(url)
            onSearchOpened?(url)
        }
        onDismissed?()
    }

    private func triggerAction(_ slot: PopupActionSlot) {
        let text = currentText
        let wasPrimaryBall = lastTriggerWasPrimaryBall
        cancelAllTimers()
        closeMorePopover()

        if let panel {
            panel.contentView = nil
            panel.orderOut(nil)
        }
        cleanup()

        if wasPrimaryBall, slot == .translate, let onPrimaryClickRequested {
            onPrimaryClickRequested(text)
        } else if let onActionRequested {
            onActionRequested(slot, text)
        } else if slot == .translate {
            onTranslateRequested?(text)
        }
    }

    private func cleanup() {
        panel = nil
        containerView = nil
        hostingView = nil
        currentText = ""
        isHeadlessVisible = false
        lastTriggerWasPrimaryBall = false
        viewModel.isExpanded = false
        viewModel.isBallHovered = false
        viewModel.isMoreMenuOpen = false
    }

    // MARK: - Timers

    private func startHoverExpandTimer(delay: TimeInterval) {
        cancelHoverExpandTimer()
        hoverExpandTimer = Timer.scheduledTimer(withTimeInterval: delay, repeats: false) { [weak self] _ in
            Task { @MainActor in
                self?.send(.hoverDelayFired)
            }
        }
    }

    private func cancelHoverExpandTimer() {
        hoverExpandTimer?.invalidate()
        hoverExpandTimer = nil
    }

    private func startLeaveGraceTimer(delay: TimeInterval) {
        cancelLeaveGraceTimer()
        leaveGraceTimer = Timer.scheduledTimer(withTimeInterval: delay, repeats: false) { [weak self] _ in
            Task { @MainActor in
                self?.send(.leaveGraceFired)
            }
        }
    }

    private func cancelLeaveGraceTimer() {
        leaveGraceTimer?.invalidate()
        leaveGraceTimer = nil
    }

    private func startAutoDismissTimer(delay: TimeInterval) {
        cancelAutoDismissTimer()
        autoDismissTimer = Timer.scheduledTimer(withTimeInterval: delay, repeats: false) { [weak self] _ in
            Task { @MainActor in
                self?.send(.autoDismissFired)
            }
        }
    }

    private func cancelAutoDismissTimer() {
        autoDismissTimer?.invalidate()
        autoDismissTimer = nil
    }

    private func cancelAllTimers() {
        cancelHoverExpandTimer()
        cancelLeaveGraceTimer()
        cancelAutoDismissTimer()
    }
}
