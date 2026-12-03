import AppKit
import Defaults
import SwiftUI

// MARK: - Container View with .inVisibleRect Tracking

/// Hosts a SwiftUI overlay (`sizingOptions = []`) with a single `.inVisibleRect` tracking area
/// so resizing never leaves stale tracking rects.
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

/// Borderless, strictly non-activating and non-key floating panel (matching `TriggerIconPanel`).
/// Because it can never become key, AppKit/SwiftUI can never draw a system focus ring on menu rows
/// or steal focus / cause flicker in the frontmost application.
private final class MoreMenuPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

// MARK: - TriggerIconController

/// Manages the lifecycle of the floating trigger ball / hover-expand dynamic-width light capsule,
/// its trailing contextual smart slot, borderless "More ▾" floating panel (hover corridor + 1–9 keys),
/// and offline QR code preview panel.
@MainActor
final class TriggerIconController: NSObject {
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
    /// Invoked when a built-in targeted translation preset is selected (e.g. `en`, `zh-Hans`, `ja`).
    var onTargetedTranslationRequested: ((_ targetLanguageCode: String, _ selectedText: String) -> Void)?
    /// Invoked when ELI5 or KISS styled explanation is triggered from the capsule or「更多 ▾」menu.
    var onStyledExplainRequested: ((_ style: SmartPromptStyle, _ selectedText: String) -> Void)?
    /// Invoked when a built-in or user custom AI Prompt action is selected from「更多」.
    var onCustomPromptRequested: ((_ title: String, _ instruction: String, _ selectedText: String) -> Void)?
    /// Invoked when「临时编辑」is selected from「更多」to open the popup lightweight scratchpad.
    var onTempEditorRequested: ((String) -> Void)?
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
    private let popupToolbarConfigProvider: @MainActor () -> PopupToolbarConfig
    private let visualThemeProvider: @MainActor () -> TriggerVisualTheme
    private let radialShowLabelsProvider: @MainActor () -> Bool
    private let urlOpener: @MainActor (URL) -> Bool
    private let fileRevealer: @MainActor (String) -> Bool
    private let onPasteboardWrite: @MainActor (String) -> Void
    private let qrCodeController = QRCodePanelController()

    private var isHeadlessVisible = false
    private var lastTriggerWasPrimaryBall = false

    private var panel: TriggerIconPanel?
    private var containerView: TriggerCapsuleContainerView?
    private var hostingView: NSHostingView<TriggerCapsuleView>?

    // Borderless floating "More ▾" panel state (replaces double-bordered NSPopover)
    private var moreMenuPanel: NSPanel?
    private var moreMenuContainer: TriggerCapsuleContainerView?
    private var moreMenuViewModel: SmartMoreMenuViewModel?
    private var lastComputedMoreMenuFrame: NSRect?
    private var isMouseInsideMoreMenu = false
    private var isMoreMenuClickLocked = false
    nonisolated(unsafe) private var moreLocalKeyMonitor: Any?
    nonisolated(unsafe) private var moreGlobalKeyMonitor: Any?
    nonisolated(unsafe) private var moreLocalClickMonitor: Any?
    nonisolated(unsafe) private var moreGlobalClickMonitor: Any?

    private(set) var viewModel = TriggerCapsuleViewModel()
    private var stateMachine = TriggerCapsuleStateMachine(mode: .clickTranslateHoverExpand)

    private var collapsedFrame: CGRect = .zero
    private var activeVisibleFrame: CGRect = .zero
    private var lastAnchorPoint: NSPoint = .zero
    private var currentText: String = ""

    private var hoverExpandTimer: Timer?
    private var leaveGraceTimer: Timer?
    private var autoDismissTimer: Timer?
    private var moreHoverOpenTimer: Timer?
    private var moreBridgeCloseTimer: Timer?

    private static let moreHoverOpenDelay: TimeInterval = 0.15
    private static let moreBridgeCloseDelay: TimeInterval = 0.32

    init(
        pasteboard: NSPasteboard = .general,
        suppressWindowOrdering: Bool = false,
        capsuleConfigProvider: @escaping @MainActor () -> CapsuleActionConfig = { Defaults[.capsuleActionConfig] },
        searchConfigProvider: @escaping @MainActor () -> SearchEngineConfig = { Defaults[.searchEngineConfig] },
        smartCapsuleConfigProvider: @escaping @MainActor () -> SmartCapsuleConfig = { Defaults[.smartCapsuleConfig] },
        popupToolbarConfigProvider: @escaping @MainActor () -> PopupToolbarConfig = { Defaults[.popupToolbarConfig] },
        visualThemeProvider: @escaping @MainActor () -> TriggerVisualTheme = { Defaults[.triggerVisualTheme] },
        radialShowLabelsProvider: @escaping @MainActor () -> Bool = { Defaults[.radialWheelShowLabels] },
        urlOpener: @escaping @MainActor (URL) -> Bool = { NSWorkspace.shared.open($0) },
        fileRevealer: @escaping @MainActor (String) -> Bool = { path in
            guard let target = LocalMicroDataDetector.safeFinderRevealURL(for: path) else {
                return false
            }
            LocalMicroDataDetector.revealInFinderAndActivate(target)
            return true
        },
        onPasteboardWrite: @escaping @MainActor (String) -> Void = { ClipboardWriteCoordinator.suppressNextChange(matching: $0) }
    ) {
        self.pasteboard = pasteboard
        self.suppressWindowOrdering = suppressWindowOrdering
        self.capsuleConfigProvider = capsuleConfigProvider
        self.searchConfigProvider = searchConfigProvider
        self.smartCapsuleConfigProvider = smartCapsuleConfigProvider
        self.popupToolbarConfigProvider = popupToolbarConfigProvider
        self.visualThemeProvider = visualThemeProvider
        self.radialShowLabelsProvider = radialShowLabelsProvider
        self.urlOpener = urlOpener
        self.fileRevealer = fileRevealer
        self.onPasteboardWrite = onPasteboardWrite
        super.init()
        qrCodeController.urlOpener = urlOpener
        qrCodeController.onToast = { [weak self] msg in
            self?.onSmartToast?(msg)
        }
    }

    deinit {
        if let moreLocalKeyMonitor { NSEvent.removeMonitor(moreLocalKeyMonitor) }
        if let moreGlobalKeyMonitor { NSEvent.removeMonitor(moreGlobalKeyMonitor) }
        if let moreLocalClickMonitor { NSEvent.removeMonitor(moreLocalClickMonitor) }
        if let moreGlobalClickMonitor { NSEvent.removeMonitor(moreGlobalClickMonitor) }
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
        let capsuleConfig = capsuleConfigProvider()
        let visualTheme = visualThemeProvider()
        let visibleActions = Set(
            TriggerCapsuleAction.actions(for: context, config: capsuleConfig, theme: visualTheme)
        )
        viewModel.context = context
        viewModel.actionConfig = capsuleConfig
        viewModel.visualTheme = visualTheme
        viewModel.showRadialLabels = radialShowLabelsProvider()
        viewModel.smartResolution = SmartTrailingResolver.resolve(
            for: text,
            config: smartCapsuleConfigProvider(),
            visibleTriggerActions: visibleActions,
            defaultExplainLensID: popupToolbarConfigProvider().effectiveDefaultLensID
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
            onHubLeftClick: { [weak self] in
                self?.lastTriggerWasPrimaryBall = false
                self?.send(.actionClicked(.translate))
            },
            onHubRightClick: { [weak self] in
                self?.handleRadialHubRightClick()
            },
            onSelectStyledExplain: { [weak self] style in
                self?.lastTriggerWasPrimaryBall = false
                self?.send(.styledExplainClicked(style))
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
                self?.handleMoreButtonClick()
            },
            onHoverMoreButton: { [weak self] hovering in
                self?.handleMoreButtonHover(hovering)
            }
        )
        let hosting = NSHostingView(rootView: rootView)
        hosting.sizingOptions = []
        hosting.autoresizingMask = [.width, .height]
        hosting.frame = container.bounds
        container.addSubview(hosting)

        container.onMouseEntered = { [weak self] in
            guard let self else { return }
            self.viewModel.isBallHovered = true
            self.cancelMoreBridgeCloseTimer()
            self.send(.mouseEntered)
        }
        container.onMouseExited = { [weak self] in
            guard let self else { return }
            self.viewModel.isBallHovered = false
            self.cancelMoreHoverOpenTimer()
            if self.viewModel.isMoreMenuOpen {
                if !self.isMoreMenuClickLocked {
                    self.scheduleMoreBridgeClose()
                }
                return
            }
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
        closeMoreMenu(notifyExitIfOutside: false)
        guard panel != nil else { return }
        send(.dismiss)
    }

    /// Dismiss silently — used when replacing with a new trigger or clicking elsewhere. Does NOT trigger `onDismissed`.
    func dismissSilently() {
        cancelAllTimers()
        closeMoreMenu(notifyExitIfOutside: false)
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

    var testingMoreMenuFrame: NSRect? {
        moreMenuPanel?.frame ?? lastComputedMoreMenuFrame
    }

    var testingMoreMenuVisible: Bool {
        viewModel.isMoreMenuOpen && (moreMenuViewModel != nil)
    }

    var testingMoreMenuHighlightedIndex: Int? {
        moreMenuViewModel?.highlightedIndex
    }

    var testingMoreMenuItems: [SmartTrailingAction] {
        moreMenuViewModel?.resolution.moreItems ?? []
    }

    /// Testing hook to expand the capsule or radial wheel headlessly.
    func triggerExpandForTesting() {
        send(.mouseEntered)
        send(.hoverDelayFired)
    }

    /// Testing hook to collapse the expanded trigger headlessly via leave-grace completion.
    func triggerCollapseForTesting() {
        send(.mouseExited)
        send(.leaveGraceFired)
    }

    /// Testing hook to trigger a slot action (e.g. `.translate`, `.explain`) headlessly.
    func triggerActionForTesting(_ slot: PopupActionSlot) {
        lastTriggerWasPrimaryBall = false
        send(.actionClicked(slot))
    }

    /// Testing hook to trigger a styled explain action (e.g. `.kiss`, `.eli5`) headlessly.
    func triggerStyledExplainForTesting(_ style: SmartPromptStyle) {
        lastTriggerWasPrimaryBall = false
        send(.styledExplainClicked(style))
    }

    /// Testing hook to simulate clicking the collapsed trigger ball directly (Smart Mode).
    func triggerPrimaryClickForTesting() {
        lastTriggerWasPrimaryBall = true
        send(.primaryCircleClicked)
    }

    /// Testing hook to simulate left-clicking the expanded radial wheel center hub (Direct Translate).
    func triggerRadialHubLeftClickForTesting() {
        lastTriggerWasPrimaryBall = false
        send(.actionClicked(.translate))
    }

    /// Builds the merged menu resolution shown when right-clicking the radial wheel:
    /// when a contextual `primary` exists, prepends `primary` as the top entry (`#1`, zero duplicates),
    /// strictly capped at `SmartTrailingResolver.maxMoreItems` (8).
    static func radialMoreMenuResolution(for resolution: SmartTrailingResolution) -> SmartTrailingResolution {
        guard let primary = resolution.primary else {
            return resolution
        }
        let filteredMore = resolution.moreItems.filter {
            $0.id != primary.id && $0.operation != primary.operation
        }
        var merged = [primary]
        merged.append(contentsOf: filteredMore)
        return SmartTrailingResolution(
            primary: primary,
            moreItems: Array(merged.prefix(SmartTrailingResolver.maxMoreItems))
        )
    }

    /// Testing hook to simulate right-clicking the expanded radial wheel (jumps focus to the
    /// trailing Smart/More sector and opens click-locked `SmartMoreMenuView` with `primary` at top).
    func triggerRadialHubRightClickForTesting() {
        handleRadialHubRightClick()
    }

    private func handleRadialHubRightClick() {
        cancelMoreHoverOpenTimer()
        cancelMoreBridgeCloseTimer()
        let menuResolution = Self.radialMoreMenuResolution(for: viewModel.smartResolution)
        if !menuResolution.moreItems.isEmpty {
            openMoreMenu(
                clickLocked: true,
                resolutionOverride: menuResolution,
                highlightFirst: true,
                focusRadialSmart: true
            )
        } else {
            lastTriggerWasPrimaryBall = true
            send(.primaryCircleClicked)
        }
    }

    /// Testing hook to open the borderless "More ▾" menu headlessly.
    func triggerOpenMoreMenuForTesting() {
        triggerExpandForTesting()
        openMoreMenu(clickLocked: true)
    }

    /// Testing hook to dispatch `1–9`, `↑/↓`, `Enter`, `Esc` keys into the open "More ▾" menu.
    @discardableResult
    func triggerMoreMenuKeyForTesting(
        keyCode: UInt16,
        characters: String? = nil,
        modifierFlags: NSEvent.ModifierFlags = []
    ) -> Bool {
        handleMoreMenuKey(keyCode: keyCode, characters: characters, modifierFlags: modifierFlags)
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

    // MARK: - Borderless "More ▾" Floating Panel (Hover Corridor + Keyboard 1–9)

    private func handleMoreButtonHover(_ hovering: Bool) {
        if hovering {
            cancelMoreBridgeCloseTimer()
            guard !viewModel.isMoreMenuOpen, !viewModel.smartResolution.moreItems.isEmpty else { return }
            startMoreHoverOpenTimer()
        } else {
            cancelMoreHoverOpenTimer()
        }
    }

    private func handleMoreButtonClick() {
        cancelMoreHoverOpenTimer()
        cancelMoreBridgeCloseTimer()
        if viewModel.isMoreMenuOpen {
            if isMoreMenuClickLocked {
                closeMoreMenu()
            } else {
                // Simply lock the already-open menu in place: zero focus change, zero UI mutation, zero flicker.
                isMoreMenuClickLocked = true
            }
        } else {
            openMoreMenu(clickLocked: true)
        }
    }

    private func openMoreMenu(
        clickLocked: Bool,
        resolutionOverride: SmartTrailingResolution? = nil,
        highlightFirst: Bool = false,
        focusRadialSmart: Bool = false
    ) {
        let effectiveResolution = resolutionOverride ?? viewModel.smartResolution
        guard !effectiveResolution.moreItems.isEmpty else { return }
        closeMoreMenu(notifyExitIfOutside: false)

        cancelLeaveGraceTimer()
        cancelAutoDismissTimer()
        cancelMoreBridgeCloseTimer()

        let menuVM = SmartMoreMenuViewModel(
            resolution: effectiveResolution,
            highlightedIndex: highlightFirst ? 0 : nil,
            showsShortcutBadges: false
        )
        moreMenuViewModel = menuVM
        isMoreMenuClickLocked = clickLocked
        viewModel.isMoreMenuOpen = true
        viewModel.isRadialSmartFocused = focusRadialSmart

        let shadowPad: CGFloat = 4
        let panelSize = SmartMoreMenuView.measuredPanelSize(for: menuVM, includesShadowPadding: true)
        let computedFrame: CGRect? = panel.map { capsulePanel in
            TriggerCapsuleGeometry.moreMenuFrame(
                anchorPanelFrame: capsulePanel.frame,
                menuPanelSize: panelSize,
                visibleFrame: activeVisibleFrame,
                theme: viewModel.visualTheme,
                menuShadowPad: shadowPad
            )
        }
        lastComputedMoreMenuFrame = computedFrame

        guard !suppressWindowOrdering, let capsulePanel = panel, let computedFrame else {
            return
        }

        let menuView = SmartMoreMenuView(
            viewModel: menuVM,
            isPreview: false,
            includesShadowPadding: true
        ) { [weak self] action in
            self?.executeSmartAction(action)
        }

        let menuPanel = MoreMenuPanel(
            contentRect: NSRect(origin: .zero, size: panelSize),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        menuPanel.isOpaque = false
        menuPanel.backgroundColor = .clear
        menuPanel.hasShadow = false
        menuPanel.level = .floating
        menuPanel.hidesOnDeactivate = false
        menuPanel.isMovableByWindowBackground = false
        menuPanel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        LightThemeTokens.applySystemAppearance(to: menuPanel)

        let container = TriggerCapsuleContainerView(frame: NSRect(origin: .zero, size: panelSize))
        let hosting = NSHostingView(rootView: menuView)
        hosting.sizingOptions = []
        hosting.autoresizingMask = [.width, .height]
        hosting.frame = container.bounds
        container.addSubview(hosting)
        menuPanel.contentView = container

        container.onMouseEntered = { [weak self] in
            guard let self else { return }
            self.isMouseInsideMoreMenu = true
            self.cancelMoreBridgeCloseTimer()
            self.cancelLeaveGraceTimer()
            self.cancelAutoDismissTimer()
        }
        container.onMouseExited = { [weak self] in
            guard let self else { return }
            self.isMouseInsideMoreMenu = false
            if !self.isMoreMenuClickLocked {
                self.scheduleMoreBridgeClose()
            }
        }

        menuPanel.setFrameOrigin(computedFrame.origin)
        menuPanel.alphaValue = 1
        menuPanel.order(.below, relativeTo: capsulePanel.windowNumber)

        moreMenuPanel = menuPanel
        moreMenuContainer = container
        installMoreMenuEventMonitors()
    }

    private func closeMoreMenu(notifyExitIfOutside: Bool = true) {
        cancelMoreHoverOpenTimer()
        cancelMoreBridgeCloseTimer()
        removeMoreMenuEventMonitors()
        if let moreMenuPanel {
            moreMenuPanel.contentView = nil
            moreMenuPanel.orderOut(nil)
            self.moreMenuPanel = nil
        }
        moreMenuContainer = nil
        moreMenuViewModel = nil
        lastComputedMoreMenuFrame = nil
        isMouseInsideMoreMenu = false
        isMoreMenuClickLocked = false
        viewModel.isMoreMenuOpen = false
        viewModel.isRadialSmartFocused = false

        if notifyExitIfOutside,
           viewModel.isExpanded,
           !suppressWindowOrdering,
           let panel,
           !panel.frame.contains(NSEvent.mouseLocation)
        {
            send(.mouseExited)
        }
    }

    private func installMoreMenuEventMonitors() {
        removeMoreMenuEventMonitors()

        // Local monitor swallows `1–9`, `↑/↓`, `Enter`, `Esc` when the non-activating keyable menu panel
        // is key (opened via click), guaranteeing zero keystroke leakage into the frontmost application.
        moreLocalKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.viewModel.isMoreMenuOpen else { return event }
            if self.handleMoreMenuKey(
                keyCode: event.keyCode,
                characters: event.charactersIgnoringModifiers,
                modifierFlags: event.modifierFlags
            ) {
                return nil
            }
            return event
        }

        // Global monitor ONLY observes Escape to dismiss a hover-opened menu without stealing key focus.
        // Never bind `1–9` / `↑↓` / `Enter` globally because global monitors are observe-only and would
        // leak characters into the frontmost app's active selection!
        moreGlobalKeyMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard event.keyCode == 53 else { return }
            let flags = event.modifierFlags
            Task { @MainActor in
                guard let self, self.viewModel.isMoreMenuOpen else { return }
                let disallowed: NSEvent.ModifierFlags = [.command, .control, .option, .shift]
                if flags.intersection(disallowed).isEmpty {
                    self.closeMoreMenu()
                }
            }
        }

        moreLocalClickMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
            guard let self, self.viewModel.isMoreMenuOpen else { return event }
            let loc = NSEvent.mouseLocation
            let inCapsule = self.panel?.frame.contains(loc) ?? false
            let inMenu = self.moreMenuPanel?.frame.contains(loc) ?? false
            if !inCapsule && !inMenu {
                self.closeMoreMenu()
            }
            return event
        }

        moreGlobalClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.viewModel.isMoreMenuOpen else { return }
                let loc = NSEvent.mouseLocation
                let inCapsule = self.panel?.frame.contains(loc) ?? false
                let inMenu = self.moreMenuPanel?.frame.contains(loc) ?? false
                if !inCapsule && !inMenu {
                    self.closeMoreMenu()
                }
            }
        }
    }

    private func removeMoreMenuEventMonitors() {
        if let moreLocalKeyMonitor {
            NSEvent.removeMonitor(moreLocalKeyMonitor)
            self.moreLocalKeyMonitor = nil
        }
        if let moreGlobalKeyMonitor {
            NSEvent.removeMonitor(moreGlobalKeyMonitor)
            self.moreGlobalKeyMonitor = nil
        }
        if let moreLocalClickMonitor {
            NSEvent.removeMonitor(moreLocalClickMonitor)
            self.moreLocalClickMonitor = nil
        }
        if let moreGlobalClickMonitor {
            NSEvent.removeMonitor(moreGlobalClickMonitor)
            self.moreGlobalClickMonitor = nil
        }
    }

    @discardableResult
    private func handleMoreMenuKey(
        keyCode: UInt16,
        characters: String?,
        modifierFlags: NSEvent.ModifierFlags
    ) -> Bool {
        guard viewModel.isMoreMenuOpen, let menuVM = moreMenuViewModel else { return false }
        let disallowed: NSEvent.ModifierFlags = [.command, .control, .option, .shift]
        if !modifierFlags.intersection(disallowed).isEmpty {
            return false
        }

        switch keyCode {
        case 53: // Escape
            closeMoreMenu()
            return true
        case 125: // Down arrow
            menuVM.moveHighlight(delta: 1)
            return true
        case 126: // Up arrow
            menuVM.moveHighlight(delta: -1)
            return true
        case 36, 76: // Return / Enter
            if let action = menuVM.highlightedAction ?? menuVM.resolution.moreItems.first {
                executeSmartAction(action)
                return true
            }
            return false
        default:
            if let chars = characters, chars.count == 1, let digit = Int(chars),
               (1...SmartTrailingResolver.maxMoreItems).contains(digit)
            {
                let idx = digit - 1
                if menuVM.resolution.moreItems.indices.contains(idx) {
                    executeSmartAction(menuVM.resolution.moreItems[idx])
                    return true
                }
            }
            return false
        }
    }

    private func startMoreHoverOpenTimer() {
        cancelMoreHoverOpenTimer()
        moreHoverOpenTimer = Timer.scheduledTimer(withTimeInterval: Self.moreHoverOpenDelay, repeats: false) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.viewModel.isExpanded, !self.viewModel.isMoreMenuOpen else { return }
                self.openMoreMenu(clickLocked: false)
            }
        }
    }

    private func cancelMoreHoverOpenTimer() {
        moreHoverOpenTimer?.invalidate()
        moreHoverOpenTimer = nil
    }

    private func scheduleMoreBridgeClose() {
        cancelMoreBridgeCloseTimer()
        moreBridgeCloseTimer = Timer.scheduledTimer(withTimeInterval: Self.moreBridgeCloseDelay, repeats: false) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.viewModel.isMoreMenuOpen, !self.isMoreMenuClickLocked else { return }
                let loc = NSEvent.mouseLocation
                let inCapsule = self.panel?.frame.contains(loc) ?? false
                let inMenu = self.moreMenuPanel?.frame.contains(loc) ?? false
                if !inCapsule && !inMenu && !self.isMouseInsideMoreMenu && !self.viewModel.isBallHovered {
                    self.closeMoreMenu(notifyExitIfOutside: false)
                    self.send(.mouseExited)
                }
            }
        }
    }

    private func cancelMoreBridgeCloseTimer() {
        moreBridgeCloseTimer?.invalidate()
        moreBridgeCloseTimer = nil
    }

    // MARK: - Smart Trailing Action Execution

    private func executeSmartAction(_ action: SmartTrailingAction) {
        let text = currentText
        let anchor = panel.map { NSPoint(x: $0.frame.midX, y: $0.frame.minY) } ?? lastAnchorPoint
        cancelAllTimers()
        closeMoreMenu(notifyExitIfOutside: false)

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

        case let .copyText(value, toastMessage, isSensitive):
            if !value.isEmpty {
                onPasteboardWrite(value)
                pasteboard.clearContents()
                if isSensitive {
                    let pbItem = NSPasteboardItem()
                    pbItem.setString(value, forType: .string)
                    pbItem.setData(Data(), forType: NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"))
                    pbItem.setData(Data(), forType: NSPasteboard.PasteboardType("org.nspasteboard.TransientType"))
                    pasteboard.writeObjects([pbItem])
                } else {
                    pasteboard.setString(value, forType: .string)
                }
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
                cfg.activates = true
                NSWorkspace.shared.open([dirURL], withApplicationAt: terminalURL, configuration: cfg)
            }

        case let .translateToLanguage(code, _):
            onTargetedTranslationRequested?(code, text)

        case let .explainWithStyle(style):
            onStyledExplainRequested?(style, text)

        case let .runCustomPrompt(title, instruction):
            onCustomPromptRequested?(title, instruction, text)

        case .openTempEditor:
            onTempEditorRequested?(text)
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
        case let .triggerStyledExplain(style):
            triggerStyledExplain(style)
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
            expandedVisual: viewModel.expandedVisualSize,
            theme: viewModel.visualTheme
        )
        viewModel.isExpanded = true
        panel.setFrame(placement.frame, display: !suppressWindowOrdering)
        containerView?.frame = NSRect(origin: .zero, size: placement.frame.size)
        hostingView?.frame = NSRect(origin: .zero, size: placement.frame.size)
    }

    private func collapsePanel() {
        guard let panel else { return }
        closeMoreMenu()
        viewModel.isExpanded = false
        panel.setFrame(collapsedFrame, display: !suppressWindowOrdering)
        containerView?.frame = NSRect(origin: .zero, size: collapsedFrame.size)
        hostingView?.frame = NSRect(origin: .zero, size: collapsedFrame.size)
    }

    private func fadeOutAndDismiss() {
        guard let panel else { return }
        cancelAllTimers()
        closeMoreMenu()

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
        closeMoreMenu(notifyExitIfOutside: false)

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
        closeMoreMenu(notifyExitIfOutside: false)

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
        closeMoreMenu(notifyExitIfOutside: false)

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

    private func triggerStyledExplain(_ style: SmartPromptStyle) {
        let text = currentText
        cancelAllTimers()
        closeMoreMenu(notifyExitIfOutside: false)

        if let panel {
            panel.contentView = nil
            panel.orderOut(nil)
        }
        cleanup()

        onStyledExplainRequested?(style, text)
        onDismissed?()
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
        viewModel.isRadialSmartFocused = false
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
        cancelMoreHoverOpenTimer()
        cancelMoreBridgeCloseTimer()
    }
}
