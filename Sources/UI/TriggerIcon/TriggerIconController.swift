import AppKit
import Defaults
import SwiftUI

// MARK: - Container View with .inVisibleRect Tracking

/// Hosts the SwiftUI capsule (`sizingOptions = []`) with a single `.inVisibleRect` tracking area
/// so resizing between `42×42pt` (collapsed) and `260×46pt` (expanded) never leaves stale tracking rects.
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

/// Manages the lifecycle of the floating trigger ball / hover-expand 4-action light capsule.
@MainActor
final class TriggerIconController {
    /// Unified 4-action callback. Takes precedence when set; falls back to `onTranslateRequested` for `.translate`.
    var onActionRequested: ((PopupActionSlot, String) -> Void)?
    /// Legacy translate-only callback kept for backward compatibility.
    var onTranslateRequested: ((String) -> Void)?
    var onDismissed: (() -> Void)?

    private var panel: TriggerIconPanel?
    private var containerView: TriggerCapsuleContainerView?
    private var hostingView: NSHostingView<TriggerCapsuleView>?
    private var viewModel = TriggerCapsuleViewModel()
    private var stateMachine = TriggerCapsuleStateMachine(mode: .clickTranslateHoverExpand)

    private var collapsedFrame: CGRect = .zero
    private var activeVisibleFrame: CGRect = .zero
    private var currentText: String = ""

    private var hoverExpandTimer: Timer?
    private var leaveGraceTimer: Timer?
    private var autoDismissTimer: Timer?

    /// Show the floating trigger near `point` with the captured selected text.
    func show(text: String, near point: NSPoint) {
        dismissSilently()

        currentText = text
        let mode = Defaults[.triggerActivationMode]
        stateMachine = TriggerCapsuleStateMachine(mode: mode)
        viewModel = TriggerCapsuleViewModel()

        let screen = NSScreen.screens.first(where: { $0.frame.contains(point) }) ?? NSScreen.main
        let visibleFrame = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        activeVisibleFrame = visibleFrame
        collapsedFrame = TriggerCapsuleGeometry.collapsedFrame(near: point, visibleFrame: visibleFrame)

        let panel = TriggerIconPanel()
        let container = TriggerCapsuleContainerView(frame: NSRect(origin: .zero, size: collapsedFrame.size))

        let rootView = TriggerCapsuleView(
            viewModel: viewModel,
            onPrimaryClick: { [weak self] in
                self?.send(.primaryCircleClicked)
            },
            onSelectAction: { [weak self] slot in
                self?.send(.actionClicked(slot))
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
            self?.viewModel.isBallHovered = false
            self?.send(.mouseExited)
        }

        panel.contentView = container
        panel.setFrame(collapsedFrame, display: true)
        panel.alphaValue = 0
        panel.orderFront(nil)

        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.14
            panel.animator().alphaValue = 1
        }

        self.panel = panel
        self.containerView = container
        self.hostingView = hosting

        send(.show)
    }

    /// Dismiss the capsule with fade-out and notify via `onDismissed`.
    func dismiss() {
        guard panel != nil else { return }
        send(.dismiss)
    }

    /// Dismiss silently — used when replacing with a new trigger or clicking elsewhere. Does NOT trigger `onDismissed`.
    func dismissSilently() {
        cancelAllTimers()
        if let panel {
            panel.contentView = nil
            panel.orderOut(nil)
        }
        cleanup()
    }

    var isVisible: Bool {
        panel?.isVisible ?? false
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
        }
    }

    // MARK: - Window Transitions

    private func expandPanel() {
        guard let panel else { return }
        let placement = TriggerCapsuleGeometry.expandedFrame(
            from: collapsedFrame,
            visibleFrame: activeVisibleFrame
        )
        viewModel.isExpanded = true
        panel.setFrame(placement.frame, display: true)
        containerView?.frame = NSRect(origin: .zero, size: placement.frame.size)
        hostingView?.frame = NSRect(origin: .zero, size: placement.frame.size)
    }

    private func collapsePanel() {
        guard let panel else { return }
        viewModel.isExpanded = false
        panel.setFrame(collapsedFrame, display: true)
        containerView?.frame = NSRect(origin: .zero, size: collapsedFrame.size)
        hostingView?.frame = NSRect(origin: .zero, size: collapsedFrame.size)
    }

    private func fadeOutAndDismiss() {
        guard let panel else { return }
        cancelAllTimers()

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

    private func triggerAction(_ slot: PopupActionSlot) {
        let text = currentText
        cancelAllTimers()

        if let panel {
            panel.contentView = nil
            panel.orderOut(nil)
        }
        cleanup()

        if let onActionRequested {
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
        viewModel.isExpanded = false
        viewModel.isBallHovered = false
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
