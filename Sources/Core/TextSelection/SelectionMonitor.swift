import AppKit
import Defaults

/// Marker protocol for sensitive views/controls (such as the Codec Workbench HMAC key field,
/// even when toggled to plaintext visibility) that must never be captured by `SelectionMonitor`.
@MainActor
protocol SelectionMonitorSecureBarrier: AnyObject {}

/// Pure, unit-testable per-app selection trigger policy:
/// - Blocklisted apps (`excludedBundleIDs`) never auto-trigger on mouse selection.
/// - Option-only apps (`optionOnlyBundleIDs`) auto-trigger ONLY when holding `⌥ Option` at selection release.
/// - All other apps auto-trigger normally.
enum SelectionTriggerAppPolicy: Sendable {
    enum Mode: String, CaseIterable, Sendable {
        case disabled
        case optionOnly
    }

    static func shouldAllowAutoDetect(
        bundleID: String,
        excludedBundleIDs: Set<String>,
        optionOnlyBundleIDs: Set<String>,
        modifierFlags: NSEvent.ModifierFlags
    ) -> Bool {
        guard !bundleID.isEmpty else { return true }
        if excludedBundleIDs.contains(bundleID) {
            return false
        }
        if optionOnlyBundleIDs.contains(bundleID) {
            return modifierFlags.contains(.option)
        }
        return true
    }
}

/// Monitors global and local (in-app) mouse events and detects text selection:
/// - External apps: 3-tier fallback (AX API → AppleScript (Safari) → Clipboard `⌘C` simulation).
/// - Current process (recursive in-app selection): non-invasive direct `NSTextView` / AX read only;
///   NEVER runs AppleScript or simulates `⌘C`.
@MainActor
final class SelectionMonitor {
    var onTextSelected: ((String, CGPoint) -> Void)?
    /// Extended callback passing `isLocalSelection == true` for recursive in-app text selection.
    var onTextSelectedWithOrigin: ((String, CGPoint, Bool) -> Void)?
    var onMouseDown: ((CGPoint) -> Void)?
    var shouldSkipClipboardAccess: (() -> Bool)?
    /// Predicate invoked synchronously on local mouse down/up events; returning `true` ignores the event
    /// (does not record start point, does not invoke `onMouseDown`, and does not grab text).
    var shouldIgnoreLocalEvent: ((NSEvent) -> Bool)?
    /// Optional testable hook overriding local text extraction (defaults to `NSTextView` -> local AX read).
    var localTextGrabber: ((_ window: NSWindow?, _ screenPoint: CGPoint, _ downPoint: CGPoint?) -> String?)?
    /// Settle delay before reading local selection so SwiftUI/AppKit finalizes selection state.
    var localSelectionSettleDelay: Duration = .milliseconds(60)

    nonisolated(unsafe) private var globalMonitor: Any?
    nonisolated(unsafe) private var mouseDownMonitor: Any?
    nonisolated(unsafe) private var localMouseMonitor: Any?
    private var mouseDownPoint: CGPoint?
    private var mouseDownHadOption = false
    private var localMouseDownPoint: CGPoint?
    private weak var localMouseDownWindow: NSWindow?
    private var localMouseDownWindowFrame: NSRect?
    private var localMouseDownHadOption = false
    private var isSuppressed = false
    nonisolated(unsafe) private var suppressTask: Task<Void, Never>?
    nonisolated(unsafe) private var grabTask: Task<Void, Never>?

    deinit {
        if let monitor = mouseDownMonitor { NSEvent.removeMonitor(monitor) }
        if let monitor = globalMonitor { NSEvent.removeMonitor(monitor) }
        if let monitor = localMouseMonitor { NSEvent.removeMonitor(monitor) }
        suppressTask?.cancel()
        grabTask?.cancel()
    }

    func start() {
        guard globalMonitor == nil else { return }
        mouseDownMonitor = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseDown) { [weak self] event in
            let screenPoint = NSEvent.mouseLocation
            let hadOption = event.modifierFlags.contains(.option)
            Task { @MainActor in
                self?.mouseDownPoint = screenPoint
                self?.mouseDownHadOption = hadOption
                self?.onMouseDown?(screenPoint)
            }
        }

        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseUp) { [weak self] event in
            let screenPoint = NSEvent.mouseLocation
            let clickCount = event.clickCount
            let modifierFlags = event.modifierFlags
            Task { @MainActor in
                self?.handleMouseUp(at: screenPoint, clickCount: clickCount, modifierFlags: modifierFlags)
            }
        }

        localMouseMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseUp]) { [weak self] event in
            switch event.type {
            case .leftMouseDown:
                self?.handleLocalMouseDown(event)
            case .leftMouseUp:
                self?.handleLocalMouseUp(event)
            default:
                break
            }
            return event
        }
    }

    func stop() {
        if let monitor = mouseDownMonitor {
            NSEvent.removeMonitor(monitor)
            mouseDownMonitor = nil
        }
        if let monitor = globalMonitor {
            NSEvent.removeMonitor(monitor)
            globalMonitor = nil
        }
        if let monitor = localMouseMonitor {
            NSEvent.removeMonitor(monitor)
            localMouseMonitor = nil
        }
        clearLocalMouseDownState()
        suppressTask?.cancel()
        suppressTask = nil
        grabTask?.cancel()
        grabTask = nil
    }

    /// Suppress detection for 0.5s — called after dismissing popup/icon to prevent re-trigger.
    func suppressBriefly() {
        isSuppressed = true
        suppressTask?.cancel()
        suppressTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled else { return }
            self?.isSuppressed = false
        }
    }

    /// Handles a local in-app `.leftMouseDown` event synchronously on `@MainActor`.
    /// Exposed internally for deterministic unit testing without global monitors.
    func handleLocalMouseDown(_ event: NSEvent) {
        if shouldIgnoreLocalEvent?(event) == true || Self.isSecureLocalEvent(event) {
            clearLocalMouseDownState()
            return
        }
        let screenPoint = Self.screenPoint(for: event)
        localMouseDownPoint = screenPoint
        localMouseDownWindow = event.window
        localMouseDownWindowFrame = event.window?.frame
        localMouseDownHadOption = event.modifierFlags.contains(.option)
        onMouseDown?(screenPoint)
    }

    /// Handles a local in-app `.leftMouseUp` event synchronously on `@MainActor`.
    /// Reads selected text directly from `NSTextView` or in-process AX APIs with zero clipboard / `⌘C` access.
    func handleLocalMouseUp(_ event: NSEvent) {
        let downPoint = localMouseDownPoint
        let downWindow = localMouseDownWindow
        let downFrame = localMouseDownWindowFrame
        let hadOptionAtDown = localMouseDownHadOption
        clearLocalMouseDownState()

        if shouldIgnoreLocalEvent?(event) == true || Self.isSecureLocalEvent(event) {
            return
        }
        guard Defaults[.isAutoDetectEnabled], !isSuppressed else { return }

        let targetWindow = event.window ?? downWindow
        if let downWindow, let upWindow = event.window, downWindow !== upWindow {
            return
        }
        if let initialFrame = downFrame,
           let currentFrame = targetWindow?.frame,
           !Self.framesApproximatelyEqual(initialFrame, currentFrame)
        {
            return
        }

        let upPoint = Self.screenPoint(for: event)
        var wasDragOrMultiClick = event.clickCount >= 2
        if !wasDragOrMultiClick, let downPoint {
            let dx = upPoint.x - downPoint.x
            let dy = upPoint.y - downPoint.y
            wasDragOrMultiClick = hypot(dx, dy) > 5
        }
        guard wasDragOrMultiClick else { return }

        var effectiveFlags = event.modifierFlags
        if hadOptionAtDown {
            effectiveFlags.insert(.option)
        }

        guard SelectionTriggerAppPolicy.shouldAllowAutoDetect(
            bundleID: AppIdentity.bundleIdentifier,
            excludedBundleIDs: Defaults[.excludedAppBundleIDs],
            optionOnlyBundleIDs: Defaults[.optionOnlyTriggerAppBundleIDs],
            modifierFlags: effectiveFlags
        ) else { return }

        let settleDelay = localSelectionSettleDelay
        grabTask?.cancel()
        grabTask = Task { @MainActor [weak self, weak targetWindow] in
            if settleDelay > .zero {
                try? await Task.sleep(for: settleDelay)
            }
            guard let self, !Task.isCancelled else { return }
            guard Defaults[.isAutoDetectEnabled], !self.isSuppressed else { return }
            if let initialFrame = downFrame,
               let currentFrame = targetWindow?.frame,
               !Self.framesApproximatelyEqual(initialFrame, currentFrame)
            {
                return
            }

            let text: String?
            if let customGrabber = self.localTextGrabber {
                text = customGrabber(targetWindow, upPoint, downPoint)
            } else {
                text = Self.grabLocalSelectedText(
                    in: targetWindow,
                    at: upPoint,
                    fallbackPoint: downPoint
                )
            }
            _ = self.deliver(text, at: upPoint, isLocalSelection: true)
        }
    }

    private static let secureTextViewClass: AnyClass? = NSClassFromString("NSSecureTextView")

    /// Detects whether an AppKit/SwiftUI class name represents a secure text input control.
    static func isSecureClassName(_ className: String) -> Bool {
        className.contains("SecureTextField")
            || className.contains("SecureTextView")
            || className.contains("SecureField")
    }

    /// Detects whether an AppKit object (`NSView`, `NSResponder`, `NSCell`, field-editor `delegate`, etc.)
    /// is a secure text control (`NSSecureTextField`, `NSSecureTextView`, `NSSecureTextFieldCell`,
    /// SwiftUI `SecureField` backing view, or `AXSecureTextField` subrole).
    static func isSecureTextObject(_ object: AnyObject?) -> Bool {
        guard let object else { return false }
        if object is SelectionMonitorSecureBarrier
            || object is NSSecureTextField
            || object is NSSecureTextFieldCell
        {
            return true
        }
        if let secureTextViewClass,
           let nsObject = object as? NSObject,
           nsObject.isKind(of: secureTextViewClass)
        {
            return true
        }
        if let control = object as? NSControl,
           let cell = control.cell,
           isSecureTextObject(cell)
        {
            return true
        }
        let className = NSStringFromClass(type(of: object))
        if isSecureClassName(className) {
            return true
        }
        if let view = object as? NSView,
           view.accessibilitySubrole() == .secureTextField
        {
            return true
        }
        if let cell = object as? NSCell,
           cell.accessibilitySubrole() == .secureTextField
        {
            return true
        }
        if let nsObject = object as? NSObject {
            let secureFieldSelector = Selector(("isSecureTextField"))
            if nsObject.responds(to: secureFieldSelector),
               (nsObject.value(forKey: "isSecureTextField") as? Bool) == true
            {
                return true
            }
        }
        return false
    }

    /// Returns `true` if `view` or any ancestor in its superview chain is a secure text input
    /// (including field-editor `NSTextView` instances whose `delegate` is an `NSSecureTextField`).
    static func isSecureTextHierarchy(startingAt view: NSView?) -> Bool {
        var current = view
        while let node = current {
            if isSecureTextObject(node) {
                return true
            }
            if let text = node as? NSText,
               let delegate = text.delegate,
               isSecureTextObject(delegate)
            {
                return true
            }
            current = node.superview
        }
        return false
    }

    /// Returns `true` if `responder` (e.g. `window.firstResponder`) is a secure text view,
    /// secure text field, field editor editing a secure text field, or lives inside a secure ancestor chain.
    static func isSecureTextResponder(_ responder: NSResponder?) -> Bool {
        guard let responder else { return false }
        if isSecureTextObject(responder) {
            return true
        }
        if let text = responder as? NSText,
           let delegate = text.delegate,
           isSecureTextObject(delegate)
        {
            return true
        }
        if let view = responder as? NSView,
           isSecureTextHierarchy(startingAt: view)
        {
            return true
        }
        return false
    }

    /// Returns `true` if `event`'s window has a secure `firstResponder` or the event hits a secure control.
    static func isSecureLocalEvent(_ event: NSEvent) -> Bool {
        guard let window = event.window else { return false }
        if isSecureTextResponder(window.firstResponder) {
            return true
        }
        return containsSecureTextHit(in: window, locationInWindow: event.locationInWindow)
    }

    /// Returns `true` if `locationInWindow` hits a secure text control or a descendant inside one.
    /// `NSView.hitTest(_:)` expects a point in `contentView`'s *superview* coordinate space; converting
    /// into `contentView` itself would double-flip Y on flipped `NSHostingView` content views.
    static func containsSecureTextHit(in window: NSWindow, locationInWindow: NSPoint) -> Bool {
        guard let contentView = window.contentView else { return false }
        let pointInSuperview = contentView.superview?.convert(locationInWindow, from: nil) ?? locationInWindow
        guard let hitView = contentView.hitTest(pointInSuperview) else { return false }
        return isSecureTextHierarchy(startingAt: hitView)
    }

    static func selectedText(from textView: NSTextView) -> String? {
        guard !isSecureTextResponder(textView) else { return nil }
        let range = textView.selectedRange()
        guard range.location != NSNotFound, range.length > 0 else { return nil }
        let fullString = textView.string as NSString
        let totalLength = fullString.length
        guard range.location >= 0,
              range.location < totalLength,
              range.length <= totalLength - range.location
        else {
            return nil
        }
        let selected = fullString.substring(with: range)
        return selected.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : selected
    }

    static func isPointNearTextView(
        _ screenPoint: CGPoint,
        fallbackPoint: CGPoint?,
        textView: NSTextView,
        tolerance: CGFloat = 24
    ) -> Bool {
        guard let window = textView.window else { return false }
        guard !textView.isHiddenOrHasHiddenAncestor else { return false }
        // On macOS 14+, NSView.clipsToBounds defaults to false so `visibleRect` can expand to the
        // entire window. Intersecting with `bounds` clamps both standalone and scroll-hosted text views
        // strictly to the visible portion of the text view itself; never fall back to full `bounds`
        // when scrolled off-screen or clipped to empty.
        let clippedVisible = textView.visibleRect.intersection(textView.bounds)
        guard !clippedVisible.isNull, !clippedVisible.isEmpty else { return false }
        let rectInWindow = textView.convert(clippedVisible, to: nil)
        let screenRect = window.convertToScreen(rectInWindow).insetBy(dx: -tolerance, dy: -tolerance)
        if screenRect.contains(screenPoint) {
            return true
        }
        if let fallbackPoint, screenRect.contains(fallbackPoint) {
            return true
        }
        return false
    }

    static func grabLocalSelectedText(
        in window: NSWindow?,
        at screenPoint: CGPoint,
        fallbackPoint: CGPoint?,
        axFallback: @MainActor (_ clickPoint: CGPoint, _ fallbackPoint: CGPoint?) -> String? = AccessibilityGrabber.grabSelectedTextFromCurrentProcess
    ) -> String? {
        // Hard security short-circuit: never read or fall back to AX when a secure text control
        // (`NSSecureTextField` / `NSSecureTextView` / SwiftUI `SecureField`) is focused or hit.
        if let window {
            if isSecureTextResponder(window.firstResponder) {
                return nil
            }
            let upInWindow = window.convertPoint(fromScreen: screenPoint)
            if containsSecureTextHit(in: window, locationInWindow: upInWindow) {
                return nil
            }
            if let fallbackPoint {
                let downInWindow = window.convertPoint(fromScreen: fallbackPoint)
                if containsSecureTextHit(in: window, locationInWindow: downInWindow) {
                    return nil
                }
            }
        }

        if let textView = window?.firstResponder as? NSTextView,
           isPointNearTextView(screenPoint, fallbackPoint: fallbackPoint, textView: textView),
           let directSelection = selectedText(from: textView)
        {
            return directSelection
        }
        return axFallback(screenPoint, fallbackPoint)
    }

    private static func screenPoint(for event: NSEvent) -> CGPoint {
        if let window = event.window {
            return window.convertPoint(toScreen: event.locationInWindow)
        }
        return event.locationInWindow
    }

    private static func framesApproximatelyEqual(_ lhs: NSRect, _ rhs: NSRect) -> Bool {
        abs(lhs.origin.x - rhs.origin.x) <= 0.5
            && abs(lhs.origin.y - rhs.origin.y) <= 0.5
            && abs(lhs.size.width - rhs.size.width) <= 0.5
            && abs(lhs.size.height - rhs.size.height) <= 0.5
    }

    private func clearLocalMouseDownState() {
        localMouseDownPoint = nil
        localMouseDownWindow = nil
        localMouseDownWindowFrame = nil
        localMouseDownHadOption = false
    }

    private func handleMouseUp(at point: CGPoint, clickCount: Int, modifierFlags: NSEvent.ModifierFlags) {
        let hadOptionAtDown = mouseDownHadOption
        mouseDownHadOption = false
        guard Defaults[.isAutoDetectEnabled], !isSuppressed else { return }

        var effectiveFlags = modifierFlags
        if hadOptionAtDown {
            effectiveFlags.insert(.option)
        }

        let frontBundleID = NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? ""
        guard SelectionTriggerAppPolicy.shouldAllowAutoDetect(
            bundleID: frontBundleID,
            excludedBundleIDs: Defaults[.excludedAppBundleIDs],
            optionOnlyBundleIDs: Defaults[.optionOnlyTriggerAppBundleIDs],
            modifierFlags: effectiveFlags
        ) else { return }

        let isFinderFrontmost = frontBundleID == "com.apple.finder"
        let mode = Defaults[.textDetectionMode]

        // Determine if the gesture looks like a text selection (drag or multi-click)
        var wasDragOrMultiClick = clickCount >= 2
        if !wasDragOrMultiClick, let downPoint = mouseDownPoint {
            let dx = point.x - downPoint.x
            let dy = point.y - downPoint.y
            let distance = sqrt(dx * dx + dy * dy)
            wasDragOrMultiClick = distance > 5
        }
        mouseDownPoint = nil

        grabTask?.cancel()
        grabTask = Task { @MainActor [weak self] in
            // Snapshot clipboard state at mouse-up so we can detect if the user
            // presses ⌘+C during the wait / Tier 1-2 evaluation window.
            let clipboardCountAtMouseUp = NSPasteboard.general.changeCount

            // Wait 100ms for the target app to update its AX selection state
            try? await Task.sleep(for: .milliseconds(100))
            guard let self, !Task.isCancelled else { return }

            // Tier 1: Accessibility API — fast, non-invasive
            if self.deliver(AccessibilityGrabber.grabSelectedText(near: point), at: point) { return }

            // Only attempt fallback tiers if the gesture looks like a selection
            guard wasDragOrMultiClick else { return }

            // Double-click word selection updates the AX selection with a delay; the first
            // Tier 1 read can miss it and fall through to the clipboard tiers, which may
            // surface stale clipboard content instead. Retry Tier 1 once. See issue #59.
            if clickCount >= 2 {
                try? await Task.sleep(for: .milliseconds(120))
                guard !Task.isCancelled else { return }
                if self.deliver(AccessibilityGrabber.grabSelectedText(near: point), at: point) { return }
            }

            // Conservative mode: only AX API, stop here
            guard mode != .conservative else { return }

            // Tier 2: AppleScript — Safari-specific JS selection (Finder won't match)
            if self.deliver(await AppleScriptGrabber.grabFromSafari(), at: point) { return }

            guard !Task.isCancelled else { return }

            // Tier 3 gate: require full mode, exclude Finder
            guard mode == .full, !isFinderFrontmost else { return }
            guard self.shouldSkipClipboardAccess?() != true else { return }

            // Short-circuit before Tier 3: if the clipboard changed since mouse-up,
            // the user already pressed ⌘+C — read directly without simulating another copy.
            if NSPasteboard.general.changeCount != clipboardCountAtMouseUp {
                // If the clipboard currently contains file URLs, treat it as non-text selection.
                if NSPasteboard.general.canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) {
                    return
                }

                if self.deliver(NSPasteboard.general.string(forType: .string), at: point) { return }
            }

            // Tier 3: Clipboard — simulate ⌘C, read pasteboard, restore
            _ = self.deliver(await ClipboardGrabber.grabViaClipboard(), at: point)
        }
    }

    /// Hands `text` to `onTextSelected` / `onTextSelectedWithOrigin` when it carries non-whitespace content,
    /// keeping the acceptance rule every grab tier shares in one place. Returns true when delivered.
    private func deliver(_ text: String?, at point: CGPoint, isLocalSelection: Bool = false) -> Bool {
        guard let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        onTextSelected?(text, point)
        onTextSelectedWithOrigin?(text, point, isLocalSelection)
        return true
    }
}
