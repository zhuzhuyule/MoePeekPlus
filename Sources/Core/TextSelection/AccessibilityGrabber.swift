import AppKit
import ApplicationServices
import os

enum AccessibilityGrabber {
    private static let log = Logger(subsystem: AppIdentity.bundleIdentifier, category: "AccessibilityGrabber")

    /// Read the selected text from the frontmost application using the Accessibility API.
    /// Returns nil if no text is selected or the app doesn't support AX text selection.
    ///
    /// - Parameter clickPoint: If provided, validates that the click occurred within (or near)
    ///   the focused element's bounds. This filters out stale selections from distant text fields
    ///   when the user clicks on non-text elements. Uses `NSEvent.mouseLocation` coordinate space
    ///   (bottom-left origin).
    @MainActor
    static func grabSelectedText(near clickPoint: CGPoint? = nil) -> String? {
        guard let focusedElement = copyFocusedElement() else { return nil }

        var selectedValue: CFTypeRef?
        let selectResult = AXUIElementCopyAttributeValue(
            focusedElement,
            kAXSelectedTextAttribute as CFString,
            &selectedValue
        )
        guard selectResult == .success, let text = selectedValue as? String, !text.isEmpty else {
            log.debug("kAXSelectedTextAttribute unavailable (status: \(selectResult.rawValue, privacy: .public))")
            return nil
        }

        // If a click point is provided, verify the click is within the focused element's bounds.
        // This prevents returning stale selected text from a distant text field when the user
        // clicks on a non-text element (button, icon, etc.).
        if let clickPoint,
           let elementFrame = axFrame(of: focusedElement)
        {
            let screenHeight = NSScreen.screens.first?.frame.height ?? 0
            if !isPoint(clickPoint, orFallback: nil, withinAXFrame: elementFrame, screenHeight: screenHeight, tolerance: 20) {
                return nil
            }
        }

        return text
    }

    /// Reads the selected text from the current process (MoePeekPlus itself) using Accessibility APIs
    /// without touching the clipboard or simulating `⌘C`.
    /// 1) Prioritizes `AXUIElementCopyElementAtPosition` at `clickPoint` (then `fallbackPoint`),
    ///    walking up `kAXParentAttribute` up to 4 ancestor hops so drag-selecting SwiftUI `.textSelection(.enabled)`
    ///    / `Textual` result cards never gets shadowed by a stale selection in an upper input field.
    /// 2) Falls back to `copyFocusedUIElement(of: appElement)` ONLY if `clickPoint` or `fallbackPoint`
    ///    lies within the focused element's AX frame (+ 20pt tolerance) when frame bounds are available.
    @MainActor
    static func grabSelectedTextFromCurrentProcess(
        near clickPoint: CGPoint,
        fallbackPoint: CGPoint? = nil
    ) -> String? {
        let appElement = AXUIElementCreateApplication(ProcessInfo.processInfo.processIdentifier)

        if let hitText = selectedTextAtScreenPoint(clickPoint, in: appElement) {
            return hitText
        }

        if let fallbackPoint,
           abs(fallbackPoint.x - clickPoint.x) > 0.5 || abs(fallbackPoint.y - clickPoint.y) > 0.5,
           let fallbackText = selectedTextAtScreenPoint(fallbackPoint, in: appElement)
        {
            return fallbackText
        }

        if let focusedElement = copyFocusedUIElement(of: appElement),
           let text = selectedText(of: focusedElement)
        {
            if let elementFrame = axFrame(of: focusedElement) {
                let screenHeight = NSScreen.screens.first?.frame.height ?? 0
                guard isPoint(
                    clickPoint,
                    orFallback: fallbackPoint,
                    withinAXFrame: elementFrame,
                    screenHeight: screenHeight,
                    tolerance: 20
                ) else {
                    return nil
                }
            }
            return text
        }

        return nil
    }

    /// Pure coordinate-space bounds check converting AppKit bottom-left screen points into AX top-left space.
    static func isPoint(
        _ clickPoint: CGPoint,
        orFallback fallbackPoint: CGPoint?,
        withinAXFrame frame: CGRect,
        screenHeight: CGFloat,
        tolerance: CGFloat = 20
    ) -> Bool {
        let expanded = frame.insetBy(dx: -tolerance, dy: -tolerance)
        let axClick = CGPoint(x: clickPoint.x, y: screenHeight - clickPoint.y)
        if expanded.contains(axClick) {
            return true
        }
        if let fallbackPoint {
            let axFallback = CGPoint(x: fallbackPoint.x, y: screenHeight - fallbackPoint.y)
            if expanded.contains(axFallback) {
                return true
            }
        }
        return false
    }

    private static func axFrame(of element: AXUIElement) -> CGRect? {
        var positionValue: CFTypeRef?
        var sizeValue: CFTypeRef?
        AXUIElementCopyAttributeValue(element, kAXPositionAttribute as CFString, &positionValue)
        AXUIElementCopyAttributeValue(element, kAXSizeAttribute as CFString, &sizeValue)

        guard let positionValue, let sizeValue,
              CFGetTypeID(positionValue) == AXValueGetTypeID(),
              CFGetTypeID(sizeValue) == AXValueGetTypeID()
        else {
            return nil
        }

        var position = CGPoint.zero
        var size = CGSize.zero
        AXValueGetValue(positionValue as! AXValue, .cgPoint, &position)
        AXValueGetValue(sizeValue as! AXValue, .cgSize, &size)
        return CGRect(origin: position, size: size)
    }

    @MainActor
    private static func selectedTextAtScreenPoint(_ screenPoint: CGPoint, in appElement: AXUIElement) -> String? {
        let screenHeight = NSScreen.screens.first?.frame.height ?? 0
        let axY = screenHeight - screenPoint.y

        var hitElement: AXUIElement?
        let hitResult = AXUIElementCopyElementAtPosition(
            appElement,
            Float(screenPoint.x),
            Float(axY),
            &hitElement
        )
        guard hitResult == .success, let hitElement else { return nil }
        return selectedTextInHierarchy(startingAt: hitElement, maxParentHops: 4)
    }

    private static func selectedTextInHierarchy(startingAt element: AXUIElement, maxParentHops: Int) -> String? {
        var current: AXUIElement? = element
        for _ in 0...max(0, maxParentHops) {
            guard let node = current else { break }
            if let text = selectedText(of: node) {
                return text
            }
            current = copyParentUIElement(of: node)
        }
        return nil
    }

    private static func selectedText(of element: AXUIElement) -> String? {
        var selectedValue: CFTypeRef?
        let selectResult = AXUIElementCopyAttributeValue(
            element,
            kAXSelectedTextAttribute as CFString,
            &selectedValue
        )
        guard selectResult == .success,
              let text = selectedValue as? String,
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else {
            return nil
        }
        return text
    }

    private static func copyParentUIElement(of element: AXUIElement) -> AXUIElement? {
        var parentValue: CFTypeRef?
        let parentResult = AXUIElementCopyAttributeValue(
            element,
            kAXParentAttribute as CFString,
            &parentValue
        )
        guard parentResult == .success,
              let parentRef = parentValue,
              CFGetTypeID(parentRef) == AXUIElementGetTypeID()
        else { return nil }

        // Safe: CFGetTypeID verified above; as?/as! cannot express CF type casts cleanly.
        return unsafeBitCast(parentRef, to: AXUIElement.self)
    }

    /// Resolve the currently focused UI element. Tries the frontmost app's element first, then
    /// falls back to the system-wide element — some apps (and newer macOS releases) expose the
    /// focused element only via the system-wide accessibility object. See issue #75.
    @MainActor
    private static func copyFocusedElement() -> AXUIElement? {
        guard let frontApp = NSWorkspace.shared.frontmostApplication else {
            log.debug("no frontmost application")
            return nil
        }

        let appElement = AXUIElementCreateApplication(frontApp.processIdentifier)
        if let element = copyFocusedUIElement(of: appElement) {
            return element
        }
        log.debug("app-level focused element unavailable for \(frontApp.bundleIdentifier ?? "?", privacy: .public)")

        guard let element = copyFocusedUIElement(of: AXUIElementCreateSystemWide()) else {
            log.debug("system-wide focused element unavailable")
            return nil
        }

        // The system-wide object can hand back an element owned by another process — a
        // non-activating panel holding key focus, for instance. Callers scope exclusions and
        // stale-selection checks to the frontmost app, so reject anything outside it.
        var elementPID: pid_t = 0
        guard AXUIElementGetPid(element, &elementPID) == .success,
              elementPID == frontApp.processIdentifier
        else {
            log.debug("system-wide focused element belongs to another process")
            return nil
        }
        return element
    }

    private static func copyFocusedUIElement(of element: AXUIElement) -> AXUIElement? {
        var focusedValue: CFTypeRef?
        let focusResult = AXUIElementCopyAttributeValue(
            element,
            kAXFocusedUIElementAttribute as CFString,
            &focusedValue
        )
        guard focusResult == .success,
              let focusedRef = focusedValue,
              CFGetTypeID(focusedRef) == AXUIElementGetTypeID()
        else { return nil }

        // Safe: CFGetTypeID verified above; as?/as! cannot express CF type casts cleanly.
        return unsafeBitCast(focusedRef, to: AXUIElement.self)
    }
}
