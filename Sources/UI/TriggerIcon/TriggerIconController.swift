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
    /// Invoked when the user clicks the collapsed trigger ball directly (Direct Translate).
    var onPrimaryClickRequested: ((String) -> Void)?
    /// Invoked when the user triggers Smart Mode via right-click / long-press right-click or Smart menu `#1`.
    var onSmartModeRequested: ((String) -> Void)?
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
    /// Invoked when「信息编解码」or a local decode action opens the offline Codec Workbench (preview first, copy on demand).
    var onCodecWorkbenchRequested: ((_ text: String, _ initialMode: CodecWorkbenchMode?, _ isAutoDetected: Bool) -> Void)?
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
    private let smartIntentConfigProvider: @MainActor () -> SmartIntentConfig
    private let frontmostBundleIDProvider: @MainActor () -> String?
    private let popupToolbarConfigProvider: @MainActor () -> PopupToolbarConfig
    private let visualThemeProvider: @MainActor () -> TriggerVisualTheme
    private let radialShowLabelsProvider: @MainActor () -> Bool
    private let rightLongPressThreshold: TimeInterval
    private let urlOpener: @MainActor (URL) -> Bool
    private let fileRevealer: @MainActor (String) -> Bool
    private let onPasteboardWrite: @MainActor (String) -> Void
    private let qrCodeController = QRCodePanelController()

    private var isHeadlessVisible = false
    private var lastTriggerWasPrimaryBall = false
    private(set) var isCurrentSelectionLocal = false
    /// Preserves the local-origin flag across `cleanup()` so action callbacks invoked immediately
    /// after dismissal know whether to skip rich `⌘C` capture and preserve popup position.
    private(set) var lastTriggeredSelectionWasLocal = false

    private var isTrackingCollapsedRightHold = false
    private var collapsedRightHoldIsControlLeft = false
    private var didTriggerCollapsedRightLongPress = false
    private var isRadialWheelHolding = false
    nonisolated(unsafe) private var collapsedRightLongPressTimer: Timer?
    nonisolated(unsafe) private var collapsedRightHoldEventMonitor: Any?
    nonisolated(unsafe) private var collapsedRightHoldGlobalMonitor: Any?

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
        smartIntentConfigProvider: @escaping @MainActor () -> SmartIntentConfig = {
            let resolvedTarget = SupportedLanguages.resolvedTarget(
                Defaults[.targetLanguage],
                favoriteCodes: Defaults[.favoriteTargetLanguages]
            )
            return SmartIntentConfig(
                isEnabled: true,
                foreignLanguageThreshold: Defaults[.smartModeForeignThreshold],
                useFrontmostAppContext: Defaults[.smartModeUseAppContext],
                targetLanguage: resolvedTarget
            )
        },
        frontmostBundleIDProvider: @escaping @MainActor () -> String? = {
            NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        },
        popupToolbarConfigProvider: @escaping @MainActor () -> PopupToolbarConfig = { Defaults[.popupToolbarConfig] },
        visualThemeProvider: @escaping @MainActor () -> TriggerVisualTheme = { Defaults[.triggerVisualTheme] },
        radialShowLabelsProvider: @escaping @MainActor () -> Bool = { Defaults[.radialWheelShowLabels] },
        rightLongPressThreshold: TimeInterval = RadialWheelInteractiveNSView.defaultRightLongPressThreshold,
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
        self.smartIntentConfigProvider = smartIntentConfigProvider
        self.frontmostBundleIDProvider = frontmostBundleIDProvider
        self.popupToolbarConfigProvider = popupToolbarConfigProvider
        self.visualThemeProvider = visualThemeProvider
        self.radialShowLabelsProvider = radialShowLabelsProvider
        self.rightLongPressThreshold = rightLongPressThreshold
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
        collapsedRightLongPressTimer?.invalidate()
        if let collapsedRightHoldEventMonitor { NSEvent.removeMonitor(collapsedRightHoldEventMonitor) }
        if let collapsedRightHoldGlobalMonitor { NSEvent.removeMonitor(collapsedRightHoldGlobalMonitor) }
        if let moreLocalKeyMonitor { NSEvent.removeMonitor(moreLocalKeyMonitor) }
        if let moreGlobalKeyMonitor { NSEvent.removeMonitor(moreGlobalKeyMonitor) }
        if let moreLocalClickMonitor { NSEvent.removeMonitor(moreLocalClickMonitor) }
        if let moreGlobalClickMonitor { NSEvent.removeMonitor(moreGlobalClickMonitor) }
    }

    /// Returns `true` if `window` belongs to the trigger ball/wheel, Smart "More" menu, or QR preview panel.
    func ownsWindow(_ window: NSWindow) -> Bool {
        if let panel, window === panel { return true }
        if let moreMenuPanel, window === moreMenuPanel { return true }
        if qrCodeController.ownsWindow(window) { return true }
        if window is TriggerIconPanel || window is MoreMenuPanel { return true }
        return false
    }

    /// Show the floating trigger near `point` with the captured selected text.
    func show(
        text: String,
        near point: NSPoint,
        context: TriggerCapsuleContext = .selection,
        isLocalSelection: Bool = false
    ) {
        dismissSilently()
        qrCodeController.dismiss()

        currentText = text
        isCurrentSelectionLocal = isLocalSelection
        lastTriggeredSelectionWasLocal = isLocalSelection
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
        viewModel.smartIntentAction = SmartTrailingResolver.smartModeAction(
            for: text,
            config: smartIntentConfigProvider(),
            frontmostBundleID: isLocalSelection ? AppIdentity.bundleIdentifier : frontmostBundleIDProvider()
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
            onHubRightShortClick: { [weak self] in
                self?.handleRadialHubRightShortClick()
            },
            onHubRightLongPress: { [weak self] in
                self?.handleRadialHubRightLongPress()
            },
            onCollapsedRightSmartPressStart: { [weak self] isControlLeft in
                self?.beginCollapsedRightSmartHold(isControlLeft: isControlLeft)
            },
            onRadialWheelHoldingChanged: { [weak self] isHolding in
                self?.handleRadialWheelHoldingChanged(isHolding)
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
            if self.isTrackingCollapsedRightHold || self.isRadialWheelHolding {
                return
            }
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
        isRadialWheelHolding = false
        stopCollapsedRightSmartHoldTracking()
        closeMoreMenu(notifyExitIfOutside: false)
        guard panel != nil else { return }
        send(.dismiss)
    }

    /// Dismiss silently — used when replacing with a new trigger or clicking elsewhere. Does NOT trigger `onDismissed`.
    func dismissSilently() {
        isRadialWheelHolding = false
        stopCollapsedRightSmartHoldTracking()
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

    var testingPanel: TriggerIconPanel? {
        panel
    }

    var testingIsTrackingCollapsedRightHold: Bool {
        isTrackingCollapsedRightHold
    }

    var testingIsRadialWheelHolding: Bool {
        isRadialWheelHolding
    }

    var testingHasActiveCollapsedRightHoldLocalMonitor: Bool {
        collapsedRightHoldEventMonitor != nil
    }

    var testingHasAnyCollapsedRightHoldMonitor: Bool {
        collapsedRightHoldEventMonitor != nil || collapsedRightHoldGlobalMonitor != nil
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

    /// Builds the merged menu resolution shown when right-clicking the radial wheel or collapsed ball:
    /// - When a contextual micro-data `primary` exists, prepends `primary` as `#1`;
    /// - Otherwise, when `smartIntentAction` exists, prepends `smartIntentAction` (`.runSmartMode`) as `#1`;
    /// - Strictly zero duplicates (by `id` and `operation`) and capped at `SmartTrailingResolver.maxMoreItems` (8).
    static func radialMoreMenuResolution(
        for resolution: SmartTrailingResolution,
        smartIntentAction: SmartTrailingAction? = nil
    ) -> SmartTrailingResolution {
        guard let topAction = resolution.primary ?? smartIntentAction else {
            return resolution
        }
        let filteredMore = resolution.moreItems.filter {
            $0.id != topAction.id && $0.operation != topAction.operation
        }
        var merged = [topAction]
        merged.append(contentsOf: filteredMore)
        return SmartTrailingResolution(
            primary: resolution.primary,
            moreItems: Array(merged.prefix(SmartTrailingResolver.maxMoreItems))
        )
    }

    /// Testing hook to simulate short right-clicking the expanded radial wheel hub
    /// (maps 1:1 to `executeLastSmartSectorClick()`).
    func triggerRadialHubRightShortClickForTesting() {
        handleRadialHubRightShortClick()
    }

    /// Testing hook to simulate clicking (left or right) the trailing Smart sector directly
    /// (`radialItems.last(where: \.isSmartSlot)`), executing the exact same path as hub short right-click.
    func triggerLastSmartSectorClickForTesting() {
        executeLastSmartSectorClick()
    }

    /// Testing hook to simulate long-pressing right-click on the expanded radial wheel hub / smart sector
    /// (opens click-locked `SmartMoreMenuView` with `primary` / `smartIntentAction` at top).
    func triggerRadialHubRightLongPressForTesting() {
        handleRadialHubRightLongPress()
    }

    /// Legacy testing hook alias for long-press menu opening.
    func triggerRadialHubRightClickForTesting() {
        handleRadialHubRightLongPress()
    }

    /// Testing hooks for collapsed-ball right-click / long-press right-click cross-expansion tracking.
    func triggerCollapsedRightSmartPressStartForTesting(isControlLeft: Bool = false) {
        beginCollapsedRightSmartHold(isControlLeft: isControlLeft)
    }

    func triggerCollapsedRightSmartDragForTesting(to screenPoint: NSPoint) {
        handleCollapsedRightHoldDragged(at: screenPoint)
    }

    func triggerCollapsedRightSmartReleaseForTesting(at screenPoint: NSPoint) {
        handleCollapsedRightHoldEnded(at: screenPoint)
    }

    func triggerCollapsedRightLongPressFireForTesting() {
        handleCollapsedRightLongPressTimerFired()
    }

    func triggerContainerMouseExitedForTesting() {
        containerView?.onMouseExited?()
    }

    func triggerRadialWheelHoldingChangedForTesting(_ isHolding: Bool, pointerLocation: NSPoint? = nil) {
        handleRadialWheelHoldingChanged(isHolding, pointerLocation: pointerLocation)
    }

    @discardableResult
    func triggerCollapsedRightHoldKeyDownForTesting(
        keyCode: UInt16,
        modifierFlags: NSEvent.ModifierFlags = [],
        pointerLocation: NSPoint? = nil
    ) -> Bool {
        handleCollapsedRightHoldKeyDown(
            keyCode: keyCode,
            modifierFlags: modifierFlags,
            pointerLocation: pointerLocation
        )
    }

    func triggerCollapsedRightHoldGlobalMouseUpForTesting(
        type eventType: NSEvent.EventType,
        at screenPoint: NSPoint
    ) {
        handleCollapsedRightHoldGlobalMouseUp(type: eventType, at: screenPoint)
    }

    private func handleRadialWheelHoldingChanged(_ isHolding: Bool, pointerLocation: NSPoint? = nil) {
        let wasHolding = isRadialWheelHolding
        isRadialWheelHolding = isHolding
        if isHolding {
            if stateMachine.state == .leavingGrace {
                send(.mouseEntered)
            } else {
                cancelLeaveGraceTimer()
            }
            return
        }
        guard wasHolding,
              !isTrackingCollapsedRightHold,
              viewModel.isExpanded,
              !viewModel.isMoreMenuOpen,
              let panel
        else {
            return
        }
        let currentPointer = pointerLocation ?? NSEvent.mouseLocation
        if !panel.frame.contains(currentPointer) {
            send(.mouseExited)
        }
    }

    /// Begins a cross-expansion right-button / Control+left hold gesture directly on the collapsed ball:
    /// expands immediately via `.rightSmartHoldExpand`, shows live Smart Mode preview in the center hub,
    /// starts the `0.28s` long-press timer, and installs a temporary local `NSEvent` monitor so unmounting
    /// the collapsed ball never drops drag/release events.
    func beginCollapsedRightSmartHold(isControlLeft: Bool = false) {
        guard panel != nil else { return }
        stopCollapsedRightSmartHoldTracking()

        isTrackingCollapsedRightHold = true
        collapsedRightHoldIsControlLeft = isControlLeft
        didTriggerCollapsedRightLongPress = false

        send(.rightSmartHoldExpand)
        viewModel.externalWheelPressState = .holdingRightSmart(inside: true)
        startCollapsedRightLongPressTimer()
        installCollapsedRightHoldEventMonitor()
    }

    private func isScreenPointInsideExpandedPanel(_ screenPoint: NSPoint) -> Bool {
        guard let panel else { return false }
        switch viewModel.visualTheme {
        case .radialWheel:
            let itemCount = max(1, viewModel.radialItems.count)
            let outerRadius = TriggerRadialWheelMetrics.outerRadius(
                forItemCount: itemCount,
                showLabels: viewModel.showRadialLabels
            )
            let hitRadius = outerRadius + TriggerRadialWheelMetrics.hitOuterMargin
            let dx = screenPoint.x - panel.frame.midX
            let dy = screenPoint.y - panel.frame.midY
            return hypot(dx, dy) <= hitRadius
        case .capsule:
            let visualRect = panel.frame.insetBy(
                dx: TriggerCapsuleMetrics.shadowPadding,
                dy: TriggerCapsuleMetrics.shadowPadding
            )
            return visualRect.insetBy(dx: -4, dy: -4).contains(screenPoint)
        }
    }

    private func startCollapsedRightLongPressTimer() {
        cancelCollapsedRightLongPressTimer()
        let threshold = max(0, rightLongPressThreshold)
        let timer = Timer(timeInterval: threshold, repeats: false) { [weak self] _ in
            Task { @MainActor in
                self?.handleCollapsedRightLongPressTimerFired()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        collapsedRightLongPressTimer = timer
    }

    private func cancelCollapsedRightLongPressTimer() {
        collapsedRightLongPressTimer?.invalidate()
        collapsedRightLongPressTimer = nil
    }

    private func handleCollapsedRightLongPressTimerFired() {
        collapsedRightLongPressTimer = nil
        guard isTrackingCollapsedRightHold, !didTriggerCollapsedRightLongPress else { return }
        guard viewModel.externalWheelPressState == .holdingRightSmart(inside: true) else { return }
        didTriggerCollapsedRightLongPress = true
        viewModel.externalWheelPressState = nil
        handleRadialHubRightLongPress()
    }

    private func handleCollapsedRightHoldDragged(at screenPoint: NSPoint) {
        guard isTrackingCollapsedRightHold else { return }
        guard !didTriggerCollapsedRightLongPress else { return }
        let isInside = isScreenPointInsideExpandedPanel(screenPoint)
        let wasInside = (viewModel.externalWheelPressState == .holdingRightSmart(inside: true))
        viewModel.externalWheelPressState = .holdingRightSmart(inside: isInside)
        if !isInside {
            cancelCollapsedRightLongPressTimer()
        } else if !wasInside {
            startCollapsedRightLongPressTimer()
        }
    }

    private func handleCollapsedRightHoldEnded(at screenPoint: NSPoint) {
        guard isTrackingCollapsedRightHold else { return }
        let alreadyTriggered = didTriggerCollapsedRightLongPress
        let isInside = isScreenPointInsideExpandedPanel(screenPoint)
        stopCollapsedRightSmartHoldTracking()

        if alreadyTriggered {
            // Already triggered at 0.28s hold threshold: never double-fire or close the menu.
            return
        }
        if isInside {
            handleRadialHubRightShortClick()
        } else if viewModel.isExpanded, !viewModel.isMoreMenuOpen {
            send(.mouseExited)
        }
    }

    @discardableResult
    private func handleCollapsedRightHoldKeyDown(
        keyCode: UInt16,
        modifierFlags: NSEvent.ModifierFlags,
        pointerLocation: NSPoint? = nil
    ) -> Bool {
        guard isTrackingCollapsedRightHold else { return false }
        let disallowed: NSEvent.ModifierFlags = [.command, .control, .option, .shift]
        guard keyCode == 53, modifierFlags.intersection(disallowed).isEmpty else {
            return false
        }
        stopCollapsedRightSmartHoldTracking()
        if viewModel.isExpanded, !viewModel.isMoreMenuOpen, let panel {
            let currentPointer = pointerLocation ?? NSEvent.mouseLocation
            if !panel.frame.contains(currentPointer) {
                send(.mouseExited)
            }
        }
        return true
    }

    private func handleCollapsedRightHoldGlobalMouseUp(
        type eventType: NSEvent.EventType,
        at screenPoint: NSPoint
    ) {
        guard isTrackingCollapsedRightHold else { return }
        let isMatchingUp = collapsedRightHoldIsControlLeft
            ? (eventType == .leftMouseUp)
            : (eventType == .rightMouseUp)
        guard isMatchingUp else { return }
        handleCollapsedRightHoldEnded(at: screenPoint)
    }

    private func installCollapsedRightHoldEventMonitor() {
        removeCollapsedRightHoldEventMonitor()
        collapsedRightHoldEventMonitor = NSEvent.addLocalMonitorForEvents(
            matching: [.rightMouseDragged, .rightMouseUp, .leftMouseDragged, .leftMouseUp, .keyDown]
        ) { [weak self] event in
            guard let self, self.isTrackingCollapsedRightHold else { return event }
            if event.type == .keyDown {
                if self.handleCollapsedRightHoldKeyDown(
                    keyCode: event.keyCode,
                    modifierFlags: event.modifierFlags
                ) {
                    return nil
                }
                return event
            }
            let isMatchingDrag: Bool
            let isMatchingUp: Bool
            if self.collapsedRightHoldIsControlLeft {
                isMatchingDrag = (event.type == .leftMouseDragged)
                isMatchingUp = (event.type == .leftMouseUp)
            } else {
                isMatchingDrag = (event.type == .rightMouseDragged)
                isMatchingUp = (event.type == .rightMouseUp)
            }
            guard isMatchingDrag || isMatchingUp else { return event }

            let screenPoint: NSPoint
            if let window = event.window {
                screenPoint = window.convertPoint(toScreen: event.locationInWindow)
            } else {
                screenPoint = NSEvent.mouseLocation
            }

            if isMatchingDrag {
                self.handleCollapsedRightHoldDragged(at: screenPoint)
            } else {
                self.handleCollapsedRightHoldEnded(at: screenPoint)
            }
            return nil
        }

        // Cross-window fallback: if the user drags outside and releases the mouse button over another app
        // (or presses Escape while another app is active), still clean up tracking state deterministically.
        collapsedRightHoldGlobalMonitor = NSEvent.addGlobalMonitorForEvents(
            matching: [.rightMouseUp, .leftMouseUp, .keyDown]
        ) { [weak self] event in
            let eventType = event.type
            let keyCode = event.keyCode
            let flags = event.modifierFlags
            let screenPoint = NSEvent.mouseLocation
            Task { @MainActor in
                guard let self, self.isTrackingCollapsedRightHold else { return }
                if eventType == .keyDown {
                    _ = self.handleCollapsedRightHoldKeyDown(keyCode: keyCode, modifierFlags: flags)
                    return
                }
                self.handleCollapsedRightHoldGlobalMouseUp(type: eventType, at: screenPoint)
            }
        }
    }

    private func removeCollapsedRightHoldEventMonitor() {
        if let monitor = collapsedRightHoldEventMonitor {
            NSEvent.removeMonitor(monitor)
            collapsedRightHoldEventMonitor = nil
        }
        if let monitor = collapsedRightHoldGlobalMonitor {
            NSEvent.removeMonitor(monitor)
            collapsedRightHoldGlobalMonitor = nil
        }
    }

    private func stopCollapsedRightSmartHoldTracking() {
        cancelCollapsedRightLongPressTimer()
        removeCollapsedRightHoldEventMonitor()
        isTrackingCollapsedRightHold = false
        collapsedRightHoldIsControlLeft = false
        didTriggerCollapsedRightLongPress = false
        viewModel.externalWheelPressState = nil
    }

    /// Resolves the action executed immediately by the trailing Smart sector (`radialItems.last(where: \.isSmartSlot)`)
    /// and by a short right-click on the radial hub (or collapsed ball), staying 1:1 aligned with
    /// `radialHubRightAction` and `radialMoreMenuResolution`:
    /// 1. Contextual Smart Block `primary` (URL / file path / color / timestamp / math / FX / JSON / Base64 / JWT ...)
    /// 2. `SmartIntentRouter` previewed `smartIntentAction` (`.runSmartMode`)
    /// 3. First item in `smartResolution.moreItems` when neither `primary` nor `smartIntentAction` exists.
    static func radialRightShortClickAction(
        for resolution: SmartTrailingResolution,
        smartIntentAction: SmartTrailingAction? = nil
    ) -> SmartTrailingAction? {
        resolution.primary ?? smartIntentAction ?? resolution.moreItems.first
    }

    /// Canonical single-click execution function for the trailing Smart sector (`radialItems.last(where: \.isSmartSlot)`).
    /// Shared 1:1 by:
    /// - Left-click / right-click on the trailing Smart sector itself;
    /// - Short right-click on the radial center hub (and collapsed ball) as a zero-swipe shortcut.
    func executeLastSmartSectorClick() {
        if let firstAction = Self.radialRightShortClickAction(
            for: viewModel.smartResolution,
            smartIntentAction: viewModel.smartIntentAction
        ) {
            executeSmartAction(firstAction)
        } else {
            triggerSmartModeDirectly()
        }
    }

    private func handleRadialHubRightShortClick() {
        executeLastSmartSectorClick()
    }

    private func handleRadialHubRightLongPress() {
        cancelMoreHoverOpenTimer()
        cancelMoreBridgeCloseTimer()
        let menuResolution = Self.radialMoreMenuResolution(
            for: viewModel.smartResolution,
            smartIntentAction: viewModel.smartIntentAction
        )
        if !menuResolution.moreItems.isEmpty {
            openMoreMenu(
                clickLocked: true,
                resolutionOverride: menuResolution,
                highlightFirst: true,
                focusRadialSmart: true
            )
        } else {
            triggerSmartModeDirectly()
        }
    }

    private func triggerSmartModeDirectly() {
        let text = currentText
        let wasLocal = isCurrentSelectionLocal
        stopCollapsedRightSmartHoldTracking()
        cancelAllTimers()
        closeMoreMenu(notifyExitIfOutside: false)

        if let panel {
            panel.contentView = nil
            panel.orderOut(nil)
        }
        cleanup()
        lastTriggeredSelectionWasLocal = wasLocal

        onSmartModeRequested?(text)
        onDismissed?()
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
        menuPanel.level = TriggerIconPanel.floatingOverlayLevel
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
        let wasLocal = isCurrentSelectionLocal
        let anchor = panel.map { NSPoint(x: $0.frame.midX, y: $0.frame.minY) } ?? lastAnchorPoint
        stopCollapsedRightSmartHoldTracking()
        cancelAllTimers()
        closeMoreMenu(notifyExitIfOutside: false)

        if let panel {
            panel.contentView = nil
            panel.orderOut(nil)
        }
        cleanup()
        lastTriggeredSelectionWasLocal = wasLocal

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

        case let .openCodecWorkbench(initialMode, isAutoDetected):
            onCodecWorkbenchRequested?(text, initialMode, isAutoDetected)

        case .runSmartMode:
            onSmartModeRequested?(text)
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
        stopCollapsedRightSmartHoldTracking()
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
        stopCollapsedRightSmartHoldTracking()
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
        stopCollapsedRightSmartHoldTracking()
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
        let wasLocal = isCurrentSelectionLocal
        stopCollapsedRightSmartHoldTracking()
        cancelAllTimers()
        closeMoreMenu(notifyExitIfOutside: false)

        if let panel {
            panel.contentView = nil
            panel.orderOut(nil)
        }
        cleanup()
        lastTriggeredSelectionWasLocal = wasLocal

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
        let wasLocal = isCurrentSelectionLocal
        stopCollapsedRightSmartHoldTracking()
        cancelAllTimers()
        closeMoreMenu(notifyExitIfOutside: false)

        if let panel {
            panel.contentView = nil
            panel.orderOut(nil)
        }
        cleanup()
        lastTriggeredSelectionWasLocal = wasLocal

        onStyledExplainRequested?(style, text)
        onDismissed?()
    }

    private func cleanup() {
        panel = nil
        containerView = nil
        hostingView = nil
        currentText = ""
        isCurrentSelectionLocal = false
        isHeadlessVisible = false
        isRadialWheelHolding = false
        lastTriggerWasPrimaryBall = false
        viewModel.isExpanded = false
        viewModel.isBallHovered = false
        viewModel.isMoreMenuOpen = false
        viewModel.isRadialSmartFocused = false
        viewModel.externalWheelPressState = nil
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
