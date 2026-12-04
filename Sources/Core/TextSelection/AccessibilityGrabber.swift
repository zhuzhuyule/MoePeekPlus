import AppKit
import ApplicationServices
import os

enum AccessibilityGrabber {
    private static let log = Logger(subsystem: AppIdentity.bundleIdentifier, category: "AccessibilityGrabber")

    enum AXSelectionReadResult: Equatable, Sendable {
        case text(String)
        case empty
        case blockedSecure
    }

    /// Read the selected text from the frontmost application using the Accessibility API.
    /// Returns nil if no text is selected, the element is a secure text field, or the app doesn't support AX text selection.
    ///
    /// - Parameter clickPoint: If provided, validates that the click occurred within (or near)
    ///   the focused element's bounds. This filters out stale selections from distant text fields
    ///   when the user clicks on non-text elements. Uses `NSEvent.mouseLocation` coordinate space
    ///   (bottom-left origin).
    @MainActor
    static func grabSelectedText(near clickPoint: CGPoint? = nil) -> String? {
        guard let focusedElement = copyFocusedElement() else { return nil }
        guard !isSecureElementOrAncestor(focusedElement, maxParentHops: 4) else {
            return nil
        }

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
    /// 2) Short-circuits immediately (`return nil`) if any hit or focused node (or its ancestor chain)
    ///    carries `kAXSecureTextFieldSubrole` (`"AXSecureTextField"`) or a secure role.
    /// 3) Falls back to `copyFocusedUIElement(of: appElement)` ONLY if `clickPoint` or `fallbackPoint`
    ///    lies within the focused element's AX frame (+ 20pt tolerance) when frame bounds are available.
    @MainActor
    static func grabSelectedTextFromCurrentProcess(
        near clickPoint: CGPoint,
        fallbackPoint: CGPoint? = nil
    ) -> String? {
        let pid = ProcessInfo.processInfo.processIdentifier
        let appElement = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(appElement, 0.15)

        switch selectedTextAtScreenPoint(clickPoint, in: appElement, expectedPID: pid) {
        case let .text(hitText):
            return hitText
        case .blockedSecure:
            return nil
        case .empty:
            break
        }

        if let fallbackPoint,
           abs(fallbackPoint.x - clickPoint.x) > 0.5 || abs(fallbackPoint.y - clickPoint.y) > 0.5
        {
            switch selectedTextAtScreenPoint(fallbackPoint, in: appElement, expectedPID: pid) {
            case let .text(fallbackText):
                return fallbackText
            case .blockedSecure:
                return nil
            case .empty:
                break
            }
        }

        if let focusedElement = copyFocusedUIElement(of: appElement) {
            var focusedPID: pid_t = 0
            guard AXUIElementGetPid(focusedElement, &focusedPID) == .success, focusedPID == pid else {
                return nil
            }
            AXUIElementSetMessagingTimeout(focusedElement, 0.15)
            guard let text = selectedText(of: focusedElement) else {
                return nil
            }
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

    /// Pure classifier for Accessibility role/subrole attributes identifying secure text inputs
    /// (`kAXSecureTextFieldSubrole` / `"AXSecureTextField"` or secure role variants).
    static func isSecureAXAttributes(role: String?, subrole: String?) -> Bool {
        let secureSubrole = kAXSecureTextFieldSubrole as String
        if let subrole {
            if subrole == secureSubrole
                || subrole.localizedCaseInsensitiveContains("SecureText")
                || subrole.localizedCaseInsensitiveContains("SecureField")
            {
                return true
            }
        }
        if let role {
            if role == secureSubrole
                || role.localizedCaseInsensitiveContains("SecureText")
                || role.localizedCaseInsensitiveContains("SecureField")
            {
                return true
            }
        }
        return false
    }

    /// Pure, unit-testable hierarchy reader:
    /// - Scans `startNode` and up to `max(maxParentHops, 4)` ancestors for secure AX attributes first.
    ///   If ANY node in the chain is secure, immediately short-circuits with `.blockedSecure` without
    ///   reading `selectedTextOf` on any node or walking past the secure boundary.
    /// - Otherwise returns the first non-whitespace `selectedTextOf` within `0...maxParentHops`.
    static func readSelectedTextInHierarchy<Node>(
        startingAt startNode: Node,
        maxParentHops: Int,
        roleOf: (Node) -> String?,
        subroleOf: (Node) -> String?,
        selectedTextOf: (Node) -> String?,
        parentOf: (Node) -> Node?
    ) -> AXSelectionReadResult {
        let readHops = max(0, maxParentHops)
        let securityHops = max(readHops, 4)
        var chain: [Node] = []
        chain.reserveCapacity(readHops + 1)

        var current: Node? = startNode
        for hop in 0...securityHops {
            guard let node = current else { break }
            if isSecureAXAttributes(role: roleOf(node), subrole: subroleOf(node)) {
                return .blockedSecure
            }
            if hop <= readHops {
                chain.append(node)
            }
            current = parentOf(node)
        }

        for node in chain {
            if let text = selectedTextOf(node),
               !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            {
                return .text(text)
            }
        }
        return .empty
    }

    @MainActor
    private static func selectedTextAtScreenPoint(
        _ screenPoint: CGPoint,
        in appElement: AXUIElement,
        expectedPID pid: pid_t
    ) -> AXSelectionReadResult {
        let screenHeight = NSScreen.screens.first?.frame.height ?? 0
        let axY = screenHeight - screenPoint.y

        var hitElement: AXUIElement?
        let hitResult = AXUIElementCopyElementAtPosition(
            appElement,
            Float(screenPoint.x),
            Float(axY),
            &hitElement
        )
        guard hitResult == .success, let hitElement else { return .empty }
        var hitPID: pid_t = 0
        guard AXUIElementGetPid(hitElement, &hitPID) == .success, hitPID == pid else {
            return .empty
        }
        AXUIElementSetMessagingTimeout(hitElement, 0.15)
        return selectedTextInHierarchyResult(startingAt: hitElement, maxParentHops: 4)
    }

    private static func selectedTextInHierarchyResult(
        startingAt element: AXUIElement,
        maxParentHops: Int
    ) -> AXSelectionReadResult {
        readSelectedTextInHierarchy(
            startingAt: element,
            maxParentHops: maxParentHops,
            roleOf: { copyStringAttribute(kAXRoleAttribute as CFString, of: $0) },
            subroleOf: { copyStringAttribute(kAXSubroleAttribute as CFString, of: $0) },
            selectedTextOf: { rawSelectedText(of: $0) },
            parentOf: { copyParentUIElement(of: $0) }
        )
    }

    static func selectedTextInHierarchy(startingAt element: AXUIElement, maxParentHops: Int) -> String? {
        switch selectedTextInHierarchyResult(startingAt: element, maxParentHops: maxParentHops) {
        case let .text(text):
            return text
        case .empty, .blockedSecure:
            return nil
        }
    }

    static func selectedText(of element: AXUIElement) -> String? {
        guard !isSecureElementOrAncestor(element, maxParentHops: 4) else {
            return nil
        }
        return rawSelectedText(of: element)
    }

    private static func rawSelectedText(of element: AXUIElement) -> String? {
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

    private static func copyStringAttribute(_ attribute: CFString, of element: AXUIElement) -> String? {
        var value: CFTypeRef?
        let result = AXUIElementCopyAttributeValue(element, attribute, &value)
        guard result == .success else { return nil }
        return value as? String
    }

    private static func isSecureElementOrAncestor(_ element: AXUIElement, maxParentHops: Int = 4) -> Bool {
        var current: AXUIElement? = element
        for _ in 0...max(0, maxParentHops) {
            guard let node = current else { break }
            let role = copyStringAttribute(kAXRoleAttribute as CFString, of: node)
            let subrole = copyStringAttribute(kAXSubroleAttribute as CFString, of: node)
            if isSecureAXAttributes(role: role, subrole: subrole) {
                return true
            }
            current = copyParentUIElement(of: node)
        }
        return false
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
